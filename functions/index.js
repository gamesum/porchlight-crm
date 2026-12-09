// Porchlight Cloud Functions: every push notification, plus cleanup.
//
// Each event fans out to the people who should hear about it. For every
// recipient we (1) always write an entry to users/{uid}/inbox, so nothing is
// lost, and (2) send a push to their phones unless they switched that kind
// off in users/{uid}.notify. Kinds match NotifyKind in lib/team.dart:
// schedule, appointments, reminders, team.
//
// The `data` payload tells the app where to go when the push is tapped
// (see _ShellState._route in lib/main.dart): kind = appt | day | callback |
// team | zone, plus the ids it needs. FCM data values must be strings.
//
// Deploy: firebase deploy --only functions   (needs the Blaze plan)

import { AsyncLocalStorage } from 'node:async_hooks';
import { createHash, createHmac, randomBytes, timingSafeEqual } from 'node:crypto';
import { lookup as dnsLookup } from 'node:dns/promises';
import net from 'node:net';

import { initializeApp } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
import { FieldValue, getFirestore, Timestamp } from 'firebase-admin/firestore';
import { getMessaging } from 'firebase-admin/messaging';
import { getStorage } from 'firebase-admin/storage';
import { logger, setGlobalOptions } from 'firebase-functions/v2';
import { onDocumentCreated, onDocumentDeleted, onDocumentUpdated, onDocumentWritten } from 'firebase-functions/v2/firestore';
import { HttpsError, onCall, onRequest } from 'firebase-functions/v2/https';
import { onSchedule } from 'firebase-functions/v2/scheduler';
import { defineSecret } from 'firebase-functions/params';
import * as v1 from 'firebase-functions/v1';
// Mail and Claude libraries load on first use, not at start: every function
// loads this whole file, and these four added over a second to each cold
// start (2026-12-02: "everything that has to load feels slow").
const lazy = (m, pick) => { let p; return () => (p ??= import(m).then(pick)); };
const loadImapFlow = lazy('imapflow', (x) => x.ImapFlow);
const loadParser = lazy('mailparser', (x) => x.simpleParser);
const loadMailer = lazy('nodemailer', (x) => x.default);
const loadAnthropic = lazy('@anthropic-ai/sdk', (x) => x.default);
import { makeAssistant } from './assistant.js';
import { makeMcp } from './mcp.js';

initializeApp();
setGlobalOptions({ region: 'us-central1', maxInstances: 10 });

const db = getFirestore();

// The company's time zone. Times in messages use it. Set COMPANY_TZ in
// functions/.env to change it (an IANA name, e.g. America/Chicago).
const TZ = (() => {
  const z = String(process.env.COMPANY_TZ || '').trim();
  try { if (z) { new Intl.DateTimeFormat('en-US', { timeZone: z }); return z; } } catch { /* bad name: default */ }
  return 'America/Denver';
})();

// The office line customers call. Each company sets its own (Business settings →
// Address & links, Office phone); this is used until it does.
// SETUP: COMPANY_STATE (functions/.env) is the two-letter state used when an address has none.
const COMPANY_STATE = (String(process.env.COMPANY_STATE || '').trim().toUpperCase().match(/^[A-Z]{2}$/) || [''])[0];
const OFFICE_FALLBACK = '';

// SETUP: Anthropic, for Ask Claude and the Claude connector. An API key from
// console.anthropic.com (prepaid credit, pay per use, ~10 minutes), saved with
// `firebase functions:secrets:set ANTHROPIC_API_KEY`, then redeploy. Daily caps
// per person and per company are in functions/shared.js. Defined up here
// because it is used in more than one section. SERVICES.md#anthropic-claude.
const ANTHROPIC_API_KEY = defineSecret('ANTHROPIC_API_KEY');

/** The company's office phone, as people should see it. '' if none. */
async function officePhone(org) {
  const p = org ? (await db.doc(`orgs/${org}/automations/settings`).get()).get('officePhone') : '';
  return String(p || '').trim().slice(0, 30) || OFFICE_FALLBACK;
}


const fmtDay = (d) =>
  new Intl.DateTimeFormat('en-US', { timeZone: TZ, weekday: 'short', month: 'short', day: 'numeric' }).format(d);
const fmtTime = (d) =>
  new Intl.DateTimeFormat('en-US', { timeZone: TZ, hour: 'numeric', minute: '2-digit' }).format(d);
/**
 * What a customer is told about when we arrive: a half-hour window, never a
 * time to the minute (2026-12-08). 2:10 PM -> "between 2 and 2:30 PM".
 */
const fmtWindow = (d) => {
  const half = 30 * 60 * 1000;
  const a = new Date(Math.floor(d.getTime() / half) * half), b = new Date(a.getTime() + half);
  const t = (x) => fmtTime(x).replace(/\s+/g, ' ').replace(':00', '');
  const [an, ap] = t(a).split(' '), [bn, bp] = t(b).split(' ');
  return ap === bp ? `between ${an} and ${bn} ${bp}` : `between ${t(a)} and ${t(b)}`;
};
/** How far out the crew is, as a range: 20 -> "20 to 30 minutes", 120 -> "about 2 hours". */
export const etaRange = (m) => {
  if (m < 55) {
    const lo = Math.max(10, Math.round(m / 5) * 5), hi = lo + (lo < 30 ? 10 : 15);
    return hi >= 60 ? `${lo} minutes to an hour` : `${lo} to ${hi} minutes`;
  }
  if (m < 90) return 'about an hour';
  if (m < 120) return 'about an hour and a half';
  return `about ${Math.round(m / 60)} hours`;
};
export { fmtWindow };
const fmtMinutes = (m) => {
  const h = Math.floor(m / 60), mm = String(m % 60).padStart(2, '0');
  return `${((h + 11) % 12) + 1}:${mm} ${h < 12 ? 'AM' : 'PM'}`;
};
/** '2026-09-30' -> 'Wed, Sep 30' without timezone drift. */
const fmtDateKey = (k) => {
  const [y, m, d] = k.split('-').map(Number);
  return new Intl.DateTimeFormat('en-US', { timeZone: 'UTC', weekday: 'short', month: 'short', day: 'numeric' })
    .format(new Date(Date.UTC(y, m - 1, d)));
};

const ROLE_LABEL = {
  owner: 'Owner', manager: 'Manager', marketing: 'Marketing', closer: 'Closer', setter: 'Setter',
  installer: 'Installer', bookkeeper: 'Bookkeeper',
};

// ------------------------------------------------------------------ helpers

/** Active members of an org: [{uid, role, name}]. */
async function roster(org) {
  const q = await db.collection(`orgs/${org}/members`).where('active', '==', true).get();
  return q.docs.map((d) => ({ uid: d.id, role: d.get('role'), roles: d.get('roles') || [], name: d.get('name') || '' }));
}

/** A member's roles: the main one plus any extras (members.roles). */
export const rolesOf = (m) => [m?.role, ...(Array.isArray(m?.roles) ? m.roles : [])].filter(Boolean);
/** True when the member holds any of [rs]. Works on member data or a roster row. */
export const hasRole = (m, ...rs) => rolesOf(m).some((r) => rs.includes(r));

const isManager = (m) => hasRole(m, 'manager', 'owner');

/**
 * Sends one notification to several people. [kind] is the settings switch it
 * falls under; [exclude] is whoever caused it (nobody needs a push about
 * their own tap). [inbox] false skips the in-app inbox (chat messages have
 * their own unread state; they would bury everything else there).
 */
async function send(uids, kind, { title, body, data = {} }, exclude = [], { inbox = true } = {}) {
  const targets = [...new Set(uids)].filter((u) => u && !exclude.includes(u));
  const strData = Object.fromEntries(Object.entries(data).map(([k, v]) => [k, String(v ?? '')]));
  await Promise.all(targets.map(async (uid) => {
    const user = db.doc(`users/${uid}`);
    if (inbox) {
      await user.collection('inbox').add({
        title, body, kind: strData.kind || '', data: strData, at: FieldValue.serverTimestamp(), read: false,
      });
    }
    const prefs = (await user.get()).get('notify') || {};
    if (prefs[kind] === false) return;
    const tokens = (await user.collection('tokens').get()).docs.map((d) => d.id);
    if (tokens.length === 0) return;
    const res = await getMessaging().sendEachForMulticast({
      tokens,
      notification: { title, body },
      data: strData,
      android: { priority: 'high', notification: { sound: 'default' } },
      apns: { payload: { aps: { sound: 'default' } } },
    });
    // Forget phones that uninstalled or rotated their token; log anything
    // else (an iPhone with no APNs key in Firebase fails with an auth error).
    await Promise.all(res.responses.map((r, i) => {
      const code = r.error?.code || '';
      if (code.includes('registration-token-not-registered') || code.includes('invalid-registration-token')) {
        return user.collection('tokens').doc(tokens[i]).delete();
      }
      if (code) logger.warn('push failed', { uid, code, message: String(r.error?.message || '').slice(0, 200) });
      return null;
    }));
  }));
}

/** What a push failure means, in words. Exported for tests. */
export function pushWhy(code = '', platform = '') {
  if (code.includes('third-party-auth-error') || code.includes('mismatched-credential')) {
    return platform === 'ios' || !platform
      ? 'Apple refused it: the APNs key is not set up in Firebase (Project settings > Cloud Messaging > Apple app configuration).'
      : 'Google refused the sender.';
  }
  if (code.includes('registration-token-not-registered') || code.includes('invalid-registration-token')) {
    return 'This phone is no longer signed up (app deleted or reinstalled). Open Porchlight on it again.';
  }
  return `It did not go through (${code || 'unknown error'}).`;
}

/** Notifications > Send me a test: a push to each of my phones, with what Apple/Google said. */
export const testPush = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const user = db.doc(`users/${uid}`);
  const docs = (await user.collection('tokens').get()).docs;
  if (!docs.length) return { devices: [] };
  const res = await getMessaging().sendEachForMulticast({
    tokens: docs.map((d) => d.id),
    notification: { title: 'Porchlight test', body: 'Notifications work on this phone.' },
    data: { kind: 'test' },
    android: { priority: 'high', notification: { sound: 'default' } },
    apns: { payload: { aps: { sound: 'default' } } },
  });
  return {
    devices: await Promise.all(res.responses.map(async (r, i) => {
      const platform = docs[i].get('platform') || '';
      const code = r.error?.code || '';
      if (code) logger.warn('test push failed', { uid, platform, code, message: String(r.error?.message || '').slice(0, 300) });
      if (code.includes('registration-token-not-registered') || code.includes('invalid-registration-token')) await docs[i].ref.delete();
      return { platform, ok: r.success, why: r.success ? '' : pushWhy(code, platform) };
    })),
  };
});

// ---------------------------------------------------------------- calendar

// ---------------------------------------------------------------- job man-hours

/** 12 h, like the app: a forgotten clock-out never counts as more, unless a
 * manager saved the shift's real times (editedBy), then all of it counts. */
const MAX_SHIFT_MS = 12 * 3600000;

/** A job's man-hours from its shifts (finished ones only). Exported for tests. */
export function manHours(shifts) {
  let ms = 0;
  const people = new Set();
  let count = 0;
  for (const s of shifts) {
    const a = s.start?.toMillis?.() ?? 0, b = s.end?.toMillis?.() ?? 0;
    if (!a || !b || b <= a) continue;
    ms += s.editedBy ? b - a : Math.min(b - a, MAX_SHIFT_MS);
    people.add(s.repId);
    count++;
  }
  return { minutes: Math.round(ms / 60000), people: people.size, shifts: count };
}

/** A shift clocked into a job changed: re-add that job's man-hours (and the old job's, if it moved). */
export const jobHours = onDocumentWritten('orgs/{org}/sessions/{id}', async (event) => {
  const { org } = event.params;
  const ids = new Set([event.data?.before?.get('jobId'), event.data?.after?.get('jobId')].filter((x) => typeof x === 'string' && x));
  for (const jobId of ids) {
    if (!/^[\w-]{1,64}$/.test(jobId)) continue;
    const shifts = (await db.collection(`orgs/${org}/sessions`).where('jobId', '==', jobId).get()).docs.map((d) => d.data());
    await db.doc(`orgs/${org}/jobHours/${jobId}`).set({ ...manHours(shifts), updatedAt: FieldValue.serverTimestamp() });
  }
});

/** A manager published a day: tell the people who book and run them. */
export const dayPublished = onDocumentWritten('orgs/{org}/days/{date}', async (event) => {
  const before = event.data?.before?.data();
  const after = event.data?.after?.data();
  if (!after || after.published !== true || before?.published === true) return;
  const { org, date } = event.params;
  const today = new Intl.DateTimeFormat('en-CA', { timeZone: TZ }).format(new Date());
  if (date < today) return;
  const closed = new Set(after.closed || []);
  let blocks = 0;
  for (let m = after.start; m <= after.last; m += after.step) if (!closed.has(m)) blocks++;
  const people = await roster(org);
  await send(
    people.filter((m) => !isManager(m)).map((m) => m.uid),
    'schedule',
    {
      title: `New times open ${fmtDateKey(date)}`,
      body: `${blocks * (after.seats || 1)} appointment spots from ${fmtMinutes(after.start)}. Book them before they go.`,
      data: { kind: 'day', date },
    },
    [after.updatedBy],
  );
});

/** A setter booked: managers and closers hear about it. */
export const apptBooked = onDocumentCreated('orgs/{org}/appointments/{id}', async (event) => {
  const a = event.data?.data();
  if (!a) return;
  const { org, id } = event.params;
  const people = await roster(org);
  const when = a.label || `${fmtDay(a.startAt.toDate())} at ${fmtTime(a.startAt.toDate())}`;
  await send(
    people.filter((m) => hasRole(m, 'manager', 'owner', 'closer')).map((m) => m.uid),
    'appointments',
    {
      title: 'New appointment',
      body: `${a.setterName || 'A setter'} booked ${a.customer || 'a customer'} for ${when}${a.address ? `, ${a.address}` : ''}.`,
      data: { kind: 'appt', date: a.date, apptId: id },
    },
    [a.setterId],
  );
});

/** Cancelled, handed to a closer, or given an outcome. */
export const apptChanged = onDocumentUpdated('orgs/{org}/appointments/{id}', async (event) => {
  const b = event.data?.before?.data();
  const a = event.data?.after?.data();
  if (!a || !b) return;
  const { org, id } = event.params;
  const by = a.updatedBy;
  const data = { kind: 'appt', date: a.date, apptId: id };
  const who = a.customer || 'the customer';
  const when = a.label || fmtDay(a.startAt.toDate());

  if (a.status !== b.status && a.status === 'cancelled') {
    const managers = (await roster(org)).filter(isManager).map((m) => m.uid);
    await send([a.setterId, a.closerId, ...managers], 'appointments', {
      title: 'Appointment cancelled',
      body: `${who}, ${when}. The time is open again.`,
      data,
    }, [by]);
    return;
  }

  if (a.closerId && a.closerId !== b.closerId) {
    await send([a.closerId], 'appointments', {
      title: 'You are closing a new appointment',
      body: `${who}, ${when}${a.address ? `, ${a.address}` : ''}. Set by ${a.setterName || 'a setter'}.`,
      data,
    }, [by]);
  }

  if (a.status !== b.status && ['sold', 'noSale', 'noShow'].includes(a.status)) {
    const text = {
      sold: { title: 'Sold!', body: `${who} bought. Nice set.` },
      noSale: { title: 'No sale', body: `${who} did not buy this time.` },
      noShow: { title: 'No show', body: `${who} was not there for ${when}.` },
    }[a.status];
    await send([a.setterId], 'appointments', { ...text, data }, [by]);
  }
});

// -------------------------------------------------------------------- team

export const memberJoined = onDocumentCreated('orgs/{org}/members/{uid}', async (event) => {
  const m = event.data?.data();
  if (!m || m.role === 'owner') return;
  const { org, uid } = event.params;
  const orgName = (await db.doc(`orgs/${org}`).get()).get('name') || 'the team';
  const managers = (await roster(org)).filter(isManager).map((x) => x.uid);
  await send(managers, 'team', {
    title: `${m.name || 'Someone'} joined ${orgName}`,
    body: `They start as a ${(ROLE_LABEL[m.role] || 'setter').toLowerCase()}. Change their role on the Team screen.`,
    data: { kind: 'team' },
  }, [uid]);
});

export const memberRoleChanged = onDocumentUpdated('orgs/{org}/members/{uid}', async (event) => {
  const b = event.data?.before?.data();
  const a = event.data?.after?.data();
  if (!a || !b || a.active === false) return;
  const added = rolesOf(a).filter((r) => !rolesOf(b).includes(r) && r !== a.role);
  if (a.role === b.role) {
    if (!added.length) return;
    await send([event.params.uid], 'team', {
      title: `You are now also a ${added.map((r) => ROLE_LABEL[r] || r).join(' and ')}`,
      body: 'Your access has been updated. You can do everything each of your roles can.',
      data: { kind: 'team' },
    });
    return;
  }
  await send([event.params.uid], 'team', {
    title: `You are now a ${ROLE_LABEL[a.role] || a.role}`,
    body: a.role === 'closer'
      ? 'You can see every appointment on the Calendar tab and take the ones you will run.'
      : a.role === 'manager'
        ? 'You can now publish calendar times, see every rep, and manage the team.'
        : a.role === 'marketing'
          ? 'You can now work every customer, quote and invoice, and run automations, email blasts and texts.'
          : a.role === 'installer'
            ? 'Clock in and out on Home. Your installs are on the Calendar and Installs tabs.'
            : a.role === 'bookkeeper'
              ? 'You can now keep the Books, see timesheets, and use the money calendar.'
              : 'Your access has been updated.',
    data: { kind: 'team' },
  });
});

// Mirrors Team.defaultInviteMessage in lib/team.dart.
const DEFAULT_INVITE = 'Hi {name}, {from} added you to the {company} team on '
  + 'Porchlight, the CRM we use for our leads, customers and door knocking.\n\n'
  + 'Sign in at the link below (or in the Porchlight app) with this {via} and you will land '
  + 'on the team. Or tap "Join a business" and enter code {code}.\n\n{link}';

/**
 * Emails an invite the moment a manager saves it, so nobody has to send it
 * from their own mail app. Fires again when the same address is re-invited
 * (the app rewrites createdAt). Phone invites are texted from the app instead.
 */
export const inviteEmailed = onDocumentWritten('invites/{key}', async (event) => {
  const b = event.data?.before?.data();
  const a = event.data?.after?.data();
  const to = event.params.key;
  if (!a || !to.includes('@')) return;
  if (b && b.createdAt?.isEqual?.(a.createdAt)) return;
  const [orgDoc, by] = await Promise.all([
    db.doc(`orgs/${a.orgId}`).get(),
    a.createdBy ? db.doc(`orgs/${a.orgId}/members/${a.createdBy}`).get() : null,
  ]);
  const company = orgDoc.get('name') || 'the';
  const tpl = String(orgDoc.get('inviteMessage') || '').trim() || DEFAULT_INVITE;
  const first = a.name && a.name !== to ? String(a.name).trim().split(' ')[0] : 'there';
  const body = merge(tpl, {}, {
    name: first, from: by?.get('name') || 'Your manager', company,
    code: orgDoc.get('joinCode') || '', link: `${PUBLIC_BASE}/app/`, via: 'email address',
  });
  try {
    const { transport, from } = await mailer(a.orgId);
    await transport.sendMail({
      from, to, subject: `Join ${company === 'the' ? 'the team' : company} on Porchlight`,
      text: body, html: emailHtml(body, esc(company)),
    });
    logger.info(`inviteEmailed: ${to} -> ${a.orgId} as ${a.role}`);
  } catch (e) {
    logger.error(`inviteEmailed: could not email ${to}`, e);
  }
});

export const zoneAssigned = onDocumentWritten('orgs/{org}/territories/{zone}', async (event) => {
  const b = event.data?.before?.data();
  const a = event.data?.after?.data();
  if (!a || !a.assignedTo || a.assignedTo === b?.assignedTo) return;
  await send([a.assignedTo], 'team', {
    title: `New zone: ${a.name || 'Zone'}`,
    body: 'Your manager assigned you a zone. It is outlined on your map.',
    data: { kind: 'zone', zoneId: event.params.zone },
  }, [a.updatedBy]);
});

// --------------------------------------------------------------- team chat
//
// SETUP: GIFs are optional: a free GIPHY key (developers.giphy.com, 10
// minutes) in Firestore private/giphy { key }. SERVICES.md#giphy.
//
// orgs/{org}/chats/{chatId}/posts (lib/chat/chat.dart). The app writes the
// message; this keeps the chat's last line up to date and pushes everyone in
// it, except the author, people who muted the chat (users/{uid}/chatState)
// and people who blocked the author (users/{uid}/blocks).

const CHAT_TAG = { announcement: 'Announcement', meeting: 'Meeting', upcoming: 'Coming up', job: 'Extra job' };

/** "Sam: see you at 8" or "Sam sent a photo". */
export function chatLine(p) {
  const text = String(p.text || '').replace(/\s+/g, ' ').trim();
  const files = Array.isArray(p.files) ? p.files : [];
  const what = files.some((f) => f?.kind === 'gif') ? 'a GIF'
    : files.some((f) => f?.kind === 'image') ? (files.length > 1 ? `${files.length} photos` : 'a photo')
      : files.length ? (files.length > 1 ? `${files.length} files` : 'a file') : '';
  const tag = CHAT_TAG[p.tag] ? `${CHAT_TAG[p.tag]}: ` : '';
  return text ? `${tag}${text}`.slice(0, 180) : `sent ${what || 'something'}${tag ? ` (${CHAT_TAG[p.tag]})` : ''}`;
}

export const chatPosted = onDocumentCreated('orgs/{org}/chats/{chatId}/posts/{postId}', async (event) => {
  const p = event.data?.data();
  if (!p) return;
  const { org, chatId } = event.params;
  const ref = db.doc(`orgs/${org}/chats/${chatId}`);
  const chat = (await ref.get()).data();
  if (!chat) return;
  const line = chatLine(p);
  await ref.update({
    lastAt: p.at || FieldValue.serverTimestamp(), lastText: line, lastBy: p.uid || '', lastName: p.name || '',
  });
  const people = await roster(org);
  const active = new Set(people.map((m) => m.uid));
  const to = (chat.everyone ? people.map((m) => m.uid) : (chat.members || []).filter((u) => active.has(u)))
    .filter((u) => u !== p.uid);
  const quiet = await Promise.all(to.map(async (uid) => {
    const [state, blocks] = await Promise.all([
      db.doc(`users/${uid}/chatState/${chatId}`).get(),
      db.doc(`users/${uid}/blocks/${p.uid}`).get(),
    ]);
    return state.get('muted') === true || blocks.exists;
  }));
  const first = String(p.name || 'Someone').split(' ')[0];
  await send(to.filter((_, i) => !quiet[i]), 'chat', {
    title: chat.name || 'Team chat',
    // "Sam: see you at 8", or "Sam sent a photo" when there are no words.
    body: String(p.text || '').trim() ? `${first}: ${line}` : `${first} ${line}`,
    data: { kind: 'chat', chatId },
  }, [p.uid], { inbox: false });
});

/** Someone reported a chat message: the managers hear about it. */
export const chatReported = onDocumentCreated('orgs/{org}/chatReports/{id}', async (event) => {
  const r = event.data?.data();
  if (!r) return;
  const { org } = event.params;
  const managers = (await roster(org)).filter(isManager).map((m) => m.uid);
  await send(managers, 'team', {
    title: 'A chat message was reported',
    body: `${r.byName || 'Someone'} reported ${r.postName || 'a message'} in ${r.chatName || 'a chat'}: ${r.reason || ''}.`,
    data: { kind: 'chatReports' },
  }, [r.by]);
});

/** A chat deleted: its messages and uploaded files go with it. */
export const chatDeleted = onDocumentDeleted('orgs/{org}/chats/{chatId}', async (event) => {
  const { org, chatId } = event.params;
  await db.recursiveDelete(db.collection(`orgs/${org}/chats/${chatId}/posts`));
  await getStorage().bucket().deleteFiles({ prefix: `orgs/${org}/chat/${chatId}/` }).catch((e) =>
    logger.warn('chatDeleted: files', { org, chatId, err: String(e) }));
});

/**
 * GIF search for the chat, through GIPHY so the key never ships in the app.
 * Setup: Firestore private/giphy { key: '<GIPHY API key>' } (free at
 * developers.giphy.com). Empty q is what is trending. Rated PG.
 */
export const gifSearch = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const { org, q } = req.data || {};
  if (!org) throw new HttpsError('invalid-argument', 'Missing team.');
  await memberOf(org, uid);
  const key = (await db.doc('private/giphy').get()).get('key');
  if (!key) throw new HttpsError('failed-precondition', 'gifs-not-set-up');
  const term = String(q || '').trim().slice(0, 50);
  const url = term
    ? `https://api.giphy.com/v1/gifs/search?api_key=${encodeURIComponent(key)}&q=${encodeURIComponent(term)}&limit=30&rating=pg&lang=en`
    : `https://api.giphy.com/v1/gifs/trending?api_key=${encodeURIComponent(key)}&limit=30&rating=pg`;
  const r = await fetch(url);
  if (!r.ok) {
    logger.warn('gifSearch', { status: r.status });
    throw new HttpsError('unavailable', 'GIF search did not answer. Try again.');
  }
  const j = await r.json();
  return {
    gifs: (j.data || []).map((g) => {
      const full = g.images?.fixed_height || g.images?.original || {};
      const small = g.images?.fixed_height_small || full;
      return { url: full.url || '', preview: small.url || full.url || '', w: Number(full.width) || 200, h: Number(full.height) || 200 };
    }).filter((g) => g.url),
  };
});

// --------------------------------------------------------------- reminders

/**
 * Every 15 minutes: appointments starting 45-60 minutes from now, and call
 * backs coming due in the next 15. Windows do not overlap between runs, so
 * each reminder goes out once without marking the documents.
 */
export const reminders = onSchedule({ schedule: 'every 15 minutes', timeZone: TZ }, async () => {
  const now = Date.now();
  const soon = await db.collectionGroup('appointments')
    .where('status', '==', 'booked')
    .where('startAt', '>=', Timestamp.fromMillis(now + 45 * 60000))
    .where('startAt', '<', Timestamp.fromMillis(now + 60 * 60000))
    .get();
  await Promise.all(soon.docs.map((d) => {
    const a = d.data();
    return send([a.setterId, a.closerId], 'reminders', {
      title: `In 1 hour: ${a.customer || 'appointment'}`,
      body: `${fmtTime(a.startAt.toDate())}${a.address ? ` at ${a.address}` : ''}.`,
      data: { kind: 'appt', date: a.date, apptId: d.id },
    });
  }));

  // houses keep callbackAt in epoch millis inside the data map.
  const due = await db.collectionGroup('houses')
    .where('data.callbackAt', '>=', now)
    .where('data.callbackAt', '<', now + 15 * 60000)
    .get();
  await Promise.all(due.docs.map((d) => {
    const h = d.get('data') || {};
    if (h.status !== 'callback') return null;
    const addr = [h.num, h.street].filter(Boolean).join(' ') || 'a house';
    return send([d.get('repId')], 'reminders', {
      title: `Call back due: ${addr}`,
      body: h.callbackNote || `You said you would be back at ${fmtTime(new Date(h.callbackAt))}.`,
      data: { kind: 'callback', houseId: h.id },
    });
  }));
  // Customer follow-ups (the CRM's next step) come due.
  // Isolated: a missing or building index must not cost the reminders above.
  const tasks = await db.collectionGroup('customers')
    .where('followUpAt', '>=', Timestamp.fromMillis(now))
    .where('followUpAt', '<', Timestamp.fromMillis(now + 15 * 60000))
    .get()
    .catch((e) => {
      logger.error('follow-up query failed', e);
      return { docs: [], size: 0 };
    });
  // HighLevel leads: their follow-ups are run in HighLevel, so no push here.
  await Promise.all(tasks.docs.filter((d) => !isHighLevel(d.data())).map((d) => {
    const c = d.data();
    const who = [c.first, c.last].filter(Boolean).join(' ') || c.address || 'A customer';
    return send([c.assignedTo || c.ownerId], 'reminders', {
      title: `Follow up: ${who}`,
      body: c.nextStep || 'You set a reminder to follow up now.',
      data: { kind: 'customer', customerId: d.id },
    });
  }));
  logger.info(`reminders: ${soon.size} appointments, ${due.size} call backs, ${tasks.size} follow-ups`);
  // Invoices a person sent for now (sendBy): out within 15 minutes, any hour.
  for (const o of (await db.collection('orgs').get()).docs) await sendScheduledInvoices(o.id, now, true);
});

/** Nightly: inbox entries older than 60 days are removed. */
export const trimInboxes = onSchedule({ schedule: 'every day 03:00', timeZone: TZ }, async () => {
  const cutoff = Timestamp.fromMillis(Date.now() - 60 * 24 * 3600 * 1000);
  const old = await db.collectionGroup('inbox').where('at', '<', cutoff).limit(2000).get();
  const writer = db.bulkWriter();
  old.docs.forEach((d) => writer.delete(d.ref));
  await writer.close();
  logger.info(`trimInboxes: removed ${old.size}`);
});

// ------------------------------------------------------------------- texts
//
// SETUP: Twilio. Texts from the company number (confirmations, on our way,
// the lead form text, missed-call texts). You need a Twilio account, a
// number ($1-2/month) and carrier registration (toll-free verification or
// A2P 10DLC). Forms take ~45 min; carriers take 1-3 weeks to approve, so
// start early. Then in the app: Business settings -> Address & links ->
// Texting -> Connect texting. Without it, texts open on the rep's phone.
// Full steps: SERVICES.md#twilio.
//
// One-tap customer texts from the company number, so reps never text from
// their personal phones. Sent through Twilio (Google Voice has no API).
//
// Setup (no CLI): Firestore console -> collection `private`, doc `twilio`:
//   sid:   Twilio Account SID (AC...)
//   token: Twilio Auth Token
//   from:  the company number in E.164, e.g. +13855550100
//          (or messagingServiceSid: MG..., which wins if set)
// The `private` collection is unreadable to every app user (default deny).
// Until the doc exists, the app falls back to the phone's texting app.
//
// The rep never picks the number or the words: the customer's phone comes
// from the appointment/lead, and the body from the templates below, so the
// company line cannot be used to text anyone else anything else.

const firstName = (s) => String(s || '').trim().split(/\s+/)[0] || '';

// HighLevel leads (tag "HighLevel", set by the /api/v1/highlevel webhook):
// HighLevel runs their lead messages (lead follow-ups, appointment texts,
// no-answer texts, marketing). Porchlight still sends them everything about a
// sale: quotes, invoices, their reminders and follow-ups, install notices, the
// cancellation notice, and anything a rep sends by hand. Senders pass
// `hl: true` for those; without it textOut/emailCustomer skip HighLevel leads.
const isHighLevel = (c) => (c?.tags || []).some((t) => String(t).trim().toLowerCase() === 'highlevel');
async function customerIsHighLevel(org, id) {
  return !!id && isHighLevel((await db.doc(`orgs/${org}/customers/${id}`).get()).data());
}

// The company number is send-only: nobody reads replies. Every text says so
// and points to the office line. STOP still works (Twilio handles opt-outs).
const noReply = (office) =>
  `This number can't receive replies.${office ? ` Questions? Call or text ${office}.` : ''} Reply STOP to opt out.`;

/**
 * The main sentence is kept word for word in step with lib/texts.dart. That
 * fallback goes from the rep's own phone, so it leaves noReply off.
 */
const TEMPLATES = {
  confirm: ({ first, rep, company, when, office }) =>
    `Hi ${first || 'there'}, this is ${rep || 'your rep'} with ${company}. ` +
    `You're all set for your free quote${when ? ` ${when}` : ''}. ` +
    `We'll text when we're on the way. ${noReply(office)}`,
  onMyWay: ({ first, rep, company, time, office }) =>
    `Hi ${first || 'there'}, it's ${rep || 'your rep'} with ${company}. ` +
    `I'm on my way for your appointment and will be there shortly. See you soon! ${noReply(office)}`,
};

/** US numbers to E.164. Null if it does not look like one. */
function e164(raw) {
  const d = String(raw || '').replace(/[^0-9+]/g, '');
  if (/^\+[1-9][0-9]{7,14}$/.test(d)) return d;
  const n = d.replace(/\D/g, '');
  if (n.length === 10) return `+1${n}`;
  if (n.length === 11 && n.startsWith('1')) return `+${n}`;
  return null;
}

// ------------------------------------------------------------ text consent
//
// The company number is registered with Twilio as customer care texts with a
// WEB FORM opt-in only. So nothing goes out from it unless that number has a
// website checkbox consent record: orgs/{org}/smsConsent/{customerId}, written
// by intakeWebLead from the example.com quote form, with the
// checkbox's exact words and the submission time. Verbal yeses at the door,
// API/HighLevel/Zapier leads and the old "By submitting, you agree" line do
// not count. Door-booked texts go from the rep's own phone instead
// (lib/texts.dart falls back on `no-web-consent`).

export const WEB_CONSENT_SOURCE = 'example.com';
/** The start of the website's text checkbox label (docs/landing.html et al.).
 * SETUP: your form's checkbox wording must start with this. Change it with
 * WEB_CONSENT_PREFIX in functions/.env. SERVICES.md#website-lead-form. */
export const WEB_CONSENT_PREFIX = String(process.env.WEB_CONSENT_PREFIX || '').trim() || 'Text me about my quote and appointments.';

// ------------------------------------------------------------ the text filter
//
// Every text from the company number passes textFilter (twilioSend calls it),
// so no caller can skip a rule. Built on the TCPA, the CTIA Messaging
// Principles and Twilio's Messaging Policy / toll-free verification:
//   1. Opt-in: a website checkbox consent for this number (the number is
//      registered with Twilio as web-form opt-in only, see above).
//   2. Scope: that checkbox covers "my quote and appointments". Marketing
//      (review requests, offers) is NEVER texted, opt-in or not: all
//      marketing goes by email (2026-11-18).
//   3. Opt-out: STOP on this number (smsOptOuts/{e164}) or smsOk off.
//   4. Quiet hours: automated texts only in business hours, Mon-Sat 8 AM to
//      6 PM company time, COMPANY_TZ (stricter than the TCPA's 8-9 and every state rule).
//   5. Identified: starts with the company name; "Reply STOP to opt out."
//      on the first text to each number only (twilioSend, smsStopNotice).
//   6. Content: no public link shorteners (carriers block them), no
//      prohibited (SHAFT) content, at most 1,600 characters.
// A blocked text throws failed-precondition with the reason and is logged in
// orgs/{org}/textBlocks, which the Automations tab shows.

export const TEXT_BLOCK_REASONS = {
  'no-web-consent': 'No text opt-in for this number',
  'no-marketing-consent': 'Marketing is email only, never a text',
  'opted-out': 'They replied STOP',
  paused: 'Automatic messages paused for this customer (Do not disturb)',
  'quiet-hours': 'Outside business hours (Mon-Sat 8 AM to 6 PM)',
  'link-shortener': 'Public link shortener in the text',
  'prohibited-content': 'Content carriers do not allow',
  'too-long': 'Longer than 1,600 characters',
};
const SHORTENERS = /\b(bit\.ly|tinyurl\.com|t\.co|goo\.gl|ow\.ly|is\.gd|buff\.ly|rebrand\.ly|cutt\.ly|shorturl\.at|rb\.gy|tiny\.cc)\//i;
// SHAFT-C (sex, hate, alcohol, firearms, tobacco, cannabis) words a lighting
// company never needs. Whole words only, so "lights" and "shots" of a house pass.
const PROHIBITED = /\b(cannabis|marijuana|weed|cbd|thc|vape|vaping|cigarettes?|tobacco|firearms?|guns?|ammo|ammunition|beer|liquor|vodka|whiskey|casino|gambling|loan approval|payday)\b/i;

/** Marketing opt-in: a website checkbox consent that also ticked the marketing box. */
export async function hasMarketingConsent(org, to, customerId = '') {
  if (!org || !to) return false;
  const want = digits10(to);
  const docs = customerId
    ? [(await db.doc(`orgs/${org}/smsConsent/${customerId}`).get()).data()]
    : (await db.collection(`orgs/${org}/smsConsent`).get()).docs.map((d) => d.data());
  return docs.some((rec) => isCheckboxConsent(rec) && rec.marketing === true && digits10(rec.phone) === want);
}

export async function textFilter(org, to, body, customerId, { purpose = 'info', auto = false } = {}) {
  const block = async (reason) => {
    logger.info('text blocked', { org, customerId, reason, purpose });
    await db.collection(`orgs/${org}/textBlocks`).add({
      phone: to, customerId: customerId || '', reason, purpose, auto, body: String(body || '').slice(0, 300),
      at: FieldValue.serverTimestamp(),
    }).catch(() => {});
    throw new HttpsError('failed-precondition', reason);
  };
  if (!(await hasCheckboxConsent(org, to, customerId))) return block('no-web-consent');
  // No marketing by text, ever: it goes by email.
  if (purpose === 'marketing') return block('no-marketing-consent');
  if ((await db.doc(`orgs/${org}/smsOptOuts/${to}`).get()).exists) return block('opted-out');
  const cust = customerId ? (await db.doc(`orgs/${org}/customers/${customerId}`).get()).data() : null;
  if (cust?.smsOk === false) return block('opted-out');
  // Do not disturb: nothing automatic. A text someone types still goes.
  if (auto && cust?.paused === true) return block('paused');
  if (auto && !inTextHours(Date.now())) return block('quiet-hours');
  if (SHORTENERS.test(body)) return block('link-shortener');
  if (PROHIBITED.test(body)) return block('prohibited-content');
  // Automated texts say who it is and how to stop. A reply typed in a
  // conversation goes as written (the first text of it already said so).
  const company = (await db.doc(`orgs/${org}`).get()).get('name') || 'Your Company';
  const out = auto ? finishText(body, company) : String(body || '');
  if (out.length > 1600) return block('too-long');
  return out;
}

/** STOP / START on a number, for every customer who has it. */
async function setOptOut(org, phone, out) {
  const to = e164(phone);
  if (!org || !to) return;
  const ref = db.doc(`orgs/${org}/smsOptOuts/${to}`);
  if (out) await ref.set({ phone: to, at: FieldValue.serverTimestamp() });
  else await ref.delete().catch(() => {});
}

/** True if this record is a website checkbox consent: wording, time, number. */
/**
 * Where a checkbox opt-in can come from. All web forms with the same unchecked
 * box and wording (2026-12-08: customers past the website form, e.g.
 * HighLevel or door leads, need install texts): the website quote form, the
 * quote approval page (/q), the agreement signing page (/a), and the opt-in
 * page linked from customer care emails (/t). hosting/sms.html lists them.
 */
export const CONSENT_SOURCES = [WEB_CONSENT_SOURCE, 'quote-page', 'agreement-page', 'text-optin-page'];

/** The words next to the box on our own pages. Starts with WEB_CONSENT_PREFIX. */
export const optInWords = (company) => `${WEB_CONSENT_PREFIX} I agree to automated customer care texts from ${company} ` +
  'about my quote, appointments, installation and service. Msg & data rates may apply. Message frequency varies. ' +
  'Reply STOP to opt out, HELP for help. Not required to buy.';

/** "(•••) •••-1234": shown next to the box so they know which number. */
const maskPhone = (p) => { const d = digits10(p); return d.length === 10 ? `(•••) •••-${d.slice(6)}` : ''; };

/**
 * What a page shows for the text box: null if there is no number, or they
 * already agreed for this number, or they replied STOP.
 */
export async function textOffer(org, customerId) {
  if (!org || !customerId) return null;
  const c = (await db.doc(`orgs/${org}/customers/${customerId}`).get()).data();
  const to = e164(c?.phone);
  if (!to) return null;
  if (await hasCheckboxConsent(org, to, customerId)) return null;
  if ((await db.doc(`orgs/${org}/smsOptOuts/${to}`).get()).exists) return null;
  const { company } = await companyInfo(org);
  return { phone: maskPhone(c.phone), words: optInWords(company) };
}

/** They ticked the box on one of our pages: record it word for word and turn texts on. */
export async function optInTexts(org, customerId, source, byName = 'Customer') {
  if (!CONSENT_SOURCES.includes(source)) throw new Error(`unknown consent source ${source}`);
  const ref = db.doc(`orgs/${org}/customers/${customerId}`);
  const c = (await ref.get()).data();
  const to = e164(c?.phone);
  if (!to) return false;
  const { company } = await companyInfo(org);
  await db.doc(`orgs/${org}/smsConsent/${customerId}`).set({
    customerId, text: optInWords(company), phone: c.phone, source, formId: '', at: Timestamp.now(),
  });
  if (c.smsOk !== true) await ref.update({ smsOk: true, updatedAt: FieldValue.serverTimestamp(), updatedBy: 'customer' });
  await ref.collection('activity').add({
    kind: 'note', by: 'customer', byName, at: FieldValue.serverTimestamp(),
    text: `Agreed to customer care texts at ${maskPhone(c.phone)} (${source.replace('-', ' ')})`,
  });
  return true;
}

export function isCheckboxConsent(rec) {
  return !!rec && CONSENT_SOURCES.includes(rec.source) &&
    String(rec.text || '').trim().startsWith(WEB_CONSENT_PREFIX) &&
    typeof rec.at?.toMillis === 'function' && digits10(rec.phone).length === 10;
}

/** Texts on for this customer, a phone, and a website checkbox consent for it. */
async function canText(org, customerId, c) {
  return c?.smsOk === true && !!e164(c.phone) && await hasCheckboxConsent(org, e164(c.phone), customerId);
}

/** Whether [to] may get a text from the company number in [org]. */
export async function hasCheckboxConsent(org, to, customerId = '') {
  if (!org || !to) return false;
  const want = digits10(to);
  const col = db.collection(`orgs/${org}/smsConsent`);
  if (customerId) {
    const rec = (await col.doc(customerId).get()).data();
    if (isCheckboxConsent(rec) && digits10(rec.phone) === want) return true;
  }
  return (await col.get()).docs.some((d) => isCheckboxConsent(d.data()) && digits10(d.get('phone')) === want);
}

/**
 * One text from the company number. Returns Twilio's JSON on success, throws
 * texting-not-set-up if private/twilio is incomplete, no-web-consent if the
 * number has no website checkbox consent (see above), and throws an Error
 * carrying Twilio's numeric `code` otherwise (21610 = they replied STOP).
 */
/**
 * Takes the "Reply STOP to opt out." sentence out of a text. Each number gets
 * it once, on the first text that has it (2026-12-03: "only send it
 * once"); STOP still works on every text after. Exported for tests.
 */
export function dropStopLine(body) {
  return String(body || '')
    .replace(/\s*(?:Reply|Text) STOP to (?:opt[- ]out|unsubscribe|stop)[^.!?]*[.!?]?/gi, '')
    .trim();
}

async function twilioSend(org, to, body, customerId = '', { purpose = 'info', auto = false } = {}) {
  // The number is Your Company's: only a hosted company texts from it.
  await billingFns.mustHost(org);
  body = await textFilter(org, to, body, customerId, { purpose, auto });
  // The opt-out line: only on the first text a number gets (smsStopNotice/{e164}).
  const noticeRef = db.doc(`orgs/${org}/smsStopNotice/${to}`);
  const hasStop = dropStopLine(body) !== String(body || '').trim();
  if (hasStop && (await noticeRef.get()).exists) {
    const short = dropStopLine(body);
    if (short) body = short;
  }
  const cfg = (await db.doc('private/twilio').get()).data();
  if (!cfg?.sid || !cfg?.token || !(cfg.from || cfg.messagingServiceSid)) {
    throw new HttpsError('failed-precondition', 'texting-not-set-up');
  }
  const form = new URLSearchParams({ To: to, Body: body });
  if (cfg.messagingServiceSid) form.set('MessagingServiceSid', cfg.messagingServiceSid);
  else form.set('From', cfg.from);
  const res = await fetch(`https://api.twilio.com/2010-04-01/Accounts/${cfg.sid}/Messages.json`, {
    method: 'POST',
    headers: {
      Authorization: `Basic ${Buffer.from(`${cfg.sid}:${cfg.token}`).toString('base64')}`,
      'Content-Type': 'application/x-www-form-urlencoded',
    },
    body: form,
    signal: AbortSignal.timeout(15000),
  });
  const out = await res.json().catch(() => ({}));
  if (!res.ok) {
    logger.error('twilio send failed', { status: res.status, code: out.code, message: out.message });
    throw Object.assign(new Error(out.message || `Twilio HTTP ${res.status}`), { code: out.code });
  }
  if (hasStop && dropStopLine(body) !== body.trim()) {
    await noticeRef.set({ phone: to, at: FieldValue.serverTimestamp() }).catch(() => {});
  }
  return { ...out, sentBody: body };
}

export const sendText = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const { org, kind, apptId, houseId } = req.data || {};
  if (!org || !TEMPLATES[kind] || (!apptId && !houseId)) {
    throw new HttpsError('invalid-argument', 'Missing what to send.');
  }

  const me = (await db.doc(`orgs/${org}/members/${uid}`).get()).data();
  if (!me || me.active !== true) throw new HttpsError('permission-denied', 'Not on this team.');
  const manages = hasRole(me, 'manager', 'owner', 'marketing');

  // Who, where, when, and whether this person may text them.
  let phone, customer, when, time, ref, customerId = '';
  if (apptId) {
    const a = (await db.doc(`orgs/${org}/appointments/${apptId}`).get()).data();
    if (!a) throw new HttpsError('not-found', 'That appointment is gone.');
    const allowed = kind === 'confirm'
      ? a.setterId === uid || manages
      : a.closerId === uid || manages || (hasRole(me, 'closer') && !a.closerId);
    if (!allowed) throw new HttpsError('permission-denied', 'That is not your appointment.');
    if (await customerIsHighLevel(org, a.customerId)) throw new HttpsError('failed-precondition', 'This customer is in HighLevel. Text and email them from HighLevel.');
    phone = a.phone;
    customer = a.customer;
    customerId = a.customerId || '';
    const start = a.startAt.toDate();
    when = `on ${fmtDay(start)} ${fmtWindow(start)}`;
    ref = `appt_${apptId}`;
  } else {
    if (kind !== 'confirm') throw new HttpsError('invalid-argument', 'On my way needs an appointment.');
    const h = (await db.doc(`orgs/${org}/houses/${houseId}`).get()).data();
    if (!h) throw new HttpsError('not-found', 'That lead has not synced yet. Try again in a moment.');
    if (h.repId !== uid && !manages) throw new HttpsError('permission-denied', 'That is not your lead.');
    const l = h.data?.lead || {};
    phone = l.phone;
    customer = [l.first, l.last].filter(Boolean).join(' ');
    customerId = houseId;
    if (l.apptAt) when = `on ${fmtDay(new Date(l.apptAt))} ${fmtWindow(new Date(l.apptAt))}`;
    ref = `house_${houseId}`;
  }
  const to = e164(phone);
  if (!to) throw new HttpsError('failed-precondition', 'No valid phone number on this lead.');

  // Door-booked and other customers without a website checkbox consent: the
  // rep sends it from their own phone. 'texting-not-set-up' is the signal every
  // app build already falls back on; details.reason says why.
  if (!(await hasCheckboxConsent(org, to, customerId))) {
    throw new HttpsError('failed-precondition', 'texting-not-set-up', { reason: 'no-web-consent' });
  }

  // A double tap should not text the customer twice.
  const logRef = db.doc(`orgs/${org}/texts/${kind}_${ref}`);
  const last = (await logRef.get()).data();
  if (last?.at && Date.now() - last.at.toMillis() < 2 * 60 * 1000) {
    return { sent: false, duplicate: true };
  }

  const company = (await db.doc(`orgs/${org}`).get()).get('name') || 'Your Company';
  const body = TEMPLATES[kind]({ first: firstName(customer), rep: firstName(me.name), company, when, time, office: await officePhone(org) });

  let out;
  try {
    out = await twilioSend(org, to, body, customerId);
  } catch (e) {
    if (e instanceof HttpsError) throw e;
    // 21610: the customer replied STOP.
    if (e.code === 21610) throw new HttpsError('failed-precondition', 'This customer opted out of texts.');
    throw new HttpsError('internal', 'The text did not go through.');
  }
  await logRef.set({
    kind, apptId: apptId || '', houseId: houseId || '', by: uid, sid: out.sid || '',
    at: FieldValue.serverTimestamp(),
  });
  // The app logs it on the customer's history with these exact words.
  return { sent: true, body };
});

// ------------------------------------------------------------- two-way texts
//
// SETUP: nothing extra. Connecting texting (see `texts`) points the
// number's incoming texts and calls here. SERVICES.md#twilio.
//
// The company number (private/twilio) receives texts and calls here. A
// manager connects it once from the app (Automations > Connect texting),
// which points the number's webhooks at twilioInbound and twilioVoice.
//   Texts in:  saved to orgs/{org}/messages next to everything sent, matched
//     to a customer by phone, and pushed to the customer's rep and the
//     managers. STOP / START words switch smsOk (Twilio itself answers them
//     and HELP, and blocks texts after STOP). A reply stops that lead's
//     automatic follow-up: a person takes it from here.
//   Calls in:  forwarded to the office line (private/twilio.forwardTo, or
//     the Office phone setting). Nobody picks up: the caller gets the missed-call text
//     (Automations > Missed call text), and the managers a push.
//   Every call, in or out, is saved in orgs/{org}/messages as channel 'call'
//     (doc call_<CallSid>), so it sits in the Inbox with that number's texts:
//     call history, call back, and how it went (disposition, set in the app).
// Which org: private/twilio.org, else the website leads org.

const TWILIO_BASE = 'https://us-central1-your-project-id.cloudfunctions.net';
const STOP_WORDS = ['stop', 'stopall', 'unsubscribe', 'cancel', 'end', 'quit', 'optout', 'revoke'];
const START_WORDS = ['start', 'unstop', 'yes'];

async function twilioCfg() {
  const cfg = (await db.doc('private/twilio').get()).data() || {};
  const org = cfg.org || (await db.doc('private/webLeads').get()).get('org') || '';
  return { ...cfg, org };
}

/** Twilio's X-Twilio-Signature: HMAC-SHA1 of the URL plus the sorted POST fields. */
export function twilioSignature(token, url, params) {
  const data = url + Object.keys(params).sort().map((k) => k + params[k]).join('');
  return createHmac('sha1', token).update(Buffer.from(data, 'utf8')).digest('base64');
}

function twilioOk(req, token, name) {
  const got = String(req.get('x-twilio-signature') || '');
  if (!token || !got) return false;
  const params = typeof req.body === 'object' && req.body ? req.body : {};
  const qs = req.originalUrl?.includes('?') ? req.originalUrl.slice(req.originalUrl.indexOf('?')) : '';
  // The URL Twilio was given; behind Cloud Run the Host header can differ.
  const urls = [`${TWILIO_BASE}/${name}${qs}`, `https://${req.get('host')}${req.originalUrl || ''}`];
  return urls.some((u) => {
    const want = Buffer.from(twilioSignature(token, u, params));
    const have = Buffer.from(got);
    return want.length === have.length && timingSafeEqual(want, have);
  });
}

const twiml = (res, inner = '') => res.type('text/xml').send(`<?xml version="1.0" encoding="UTF-8"?><Response>${inner}</Response>`);

async function customerByPhone(org, phone) {
  const d10 = digits10(phone);
  if (d10.length !== 10) return null;
  return (await db.collection(`orgs/${org}/customers`).get()).docs.find((d) => digits10(d.get('phone')) === d10) || null;
}

async function managerIds(org) {
  return (await db.collection(`orgs/${org}/members`).get()).docs
    .filter((d) => d.get('active') !== false && hasRole(d.data(), 'owner', 'manager', 'marketing')).map((d) => d.id);
}

export const twilioInbound = onRequest({ cors: false }, async (req, res) => {
  if (req.method !== 'POST') return void res.status(405).end();
  const cfg = await twilioCfg();
  if (!twilioOk(req, cfg.token, 'twilioInbound')) {
    logger.warn('twilioInbound: bad signature');
    return void res.status(403).end();
  }
  const { From = '', Body = '', MessageSid = '' } = req.body || {};
  const org = cfg.org;
  const phone = e164(From) || String(From).slice(0, 20);
  const body = String(Body).slice(0, 1600);
  const word = body.trim().toLowerCase().replace(/[^a-z]/g, '');
  const cust = org ? await customerByPhone(org, phone) : null;
  const now = FieldValue.serverTimestamp();
  if (org) {
    await db.collection(`orgs/${org}/messages`).add({
      phone, customerId: cust?.id || '', dir: 'in', body, sid: String(MessageSid).slice(0, 64), read: false, at: now,
      by: 'customer', byName: cust ? [cust.get('first'), cust.get('last')].filter(Boolean).join(' ') : '',
    });
  }
  if (org && cust) {
    const act = (text) => cust.ref.collection('activity').add({ kind: 'text', by: 'customer', byName: 'Customer', at: now, text });
    if (STOP_WORDS.includes(word)) {
      await setOptOut(org, phone, true);
      await cust.ref.update({ smsOk: false, updatedAt: now, updatedBy: 'customer' });
      await act('Opted out of texts (replied STOP).');
    } else if (START_WORDS.includes(word) && cust.get('smsOk') === false) {
      await setOptOut(org, phone, false);
      await cust.ref.update({ smsOk: true, updatedAt: now, updatedBy: 'customer' });
      await act('Opted back in to texts (replied START).');
    } else if (word !== 'help' && word !== 'info') {
      await act(`Texted: ${body}`.slice(0, 2000));
      await cust.ref.update({ lastContactAt: now, followUpAt: Timestamp.now(), nextStep: 'Reply to their text' });
      // A real reply: people take it from here.
      await db.doc(`orgs/${org}/followUps/${cust.id}`).set({ stoppedAt: now, reason: 'replied' }, { merge: true });
    }
  }
  if (org && !STOP_WORDS.includes(word) && !START_WORDS.includes(word) && word !== 'help') {
    const who = cust ? [cust.get('first'), cust.get('last')].filter(Boolean).join(' ') || fmtPhone(phone) : fmtPhone(phone);
    await send([...(await managerIds(org)), cust?.get('ownerId')], 'appointments', {
      title: `Text from ${who}`, body: body.slice(0, 180),
      data: cust ? { kind: 'customer', customerId: cust.id } : { kind: 'texts', phone },
    });
  }
  twiml(res);
});

// ------------------------------------------------------------ calls out
//
// SETUP: nothing extra once texting is connected: the first call creates
// the Twilio API key and TwiML app it needs. Calls cost ~1-2c/minute.
// SERVICES.md#twilio.
//
// Calling from Porchlight in the browser (Twilio Voice JS SDK). The customer
// sees the company number. voiceToken hands the signed-in teammate a short
// access token (creating the API key and TwiML app in their Twilio account
// the first time); the SDK's call hits twilioCall, which dials the number
// with the company caller ID; twilioCallDone logs it on the customer.

/** Stripe payouts still on their way to the bank (not paid, failed or canceled). Exported for tests. */
export function onTheWay(list) {
  return (list || []).filter((p) => p.currency === 'usd' && (p.status === 'pending' || p.status === 'in_transit'));
}

/** Twilio access token (a JWT) for the Voice SDK: outgoing calls only. Exported for tests. */
export function voiceJwt({ accountSid, keySid, keySecret, appSid, identity, now = Date.now(), ttl = 3600 }) {
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const iat = Math.floor(now / 1000);
  const head = b64({ alg: 'HS256', typ: 'JWT', cty: 'twilio-fpa;v=1' });
  const body = b64({
    jti: `${keySid}-${iat}`, iss: keySid, sub: accountSid, iat, nbf: iat, exp: iat + ttl,
    grants: { identity, voice: { outgoing: { application_sid: appSid } } },
  });
  const sig = createHmac('sha256', keySecret).update(`${head}.${body}`).digest('base64url');
  return `${head}.${body}.${sig}`;
}

/** A number we will dial from the app: US/Canada only, never premium-rate. Exported for tests. */
export function callable(to) {
  const n = e164(to);
  if (!/^\+1[2-9]\d{9}$/.test(n)) return '';
  if (/^\+1(900|976)/.test(n)) return '';
  return n;
}

async function twilioApi(cfg, path, form) {
  const r = await fetch(`https://api.twilio.com/2010-04-01/Accounts/${cfg.sid}/${path}`, {
    method: form ? 'POST' : 'GET',
    headers: {
      Authorization: `Basic ${Buffer.from(`${cfg.sid}:${cfg.token}`).toString('base64')}`,
      ...(form ? { 'Content-Type': 'application/x-www-form-urlencoded' } : {}),
    },
    body: form ? new URLSearchParams(form) : undefined,
    signal: AbortSignal.timeout(15000),
  });
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new HttpsError('failed-precondition', j.message || `Twilio HTTP ${r.status}`);
  return j;
}

export const voiceToken = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64);
  await memberOf(org, uid);
  let cfg = await twilioCfg();
  if (cfg.org !== org || !cfg.sid || !cfg.token) throw new HttpsError('failed-precondition', 'texting-not-set-up');
  if (!e164(cfg.from)) throw new HttpsError('failed-precondition', 'No company number in private/twilio.');
  // First call: an API key and a TwiML app in their Twilio account.
  const extra = {};
  if (!cfg.apiKeySid || !cfg.apiKeySecret) {
    const k = await twilioApi(cfg, 'Keys.json', { FriendlyName: 'Porchlight calling' });
    Object.assign(extra, { apiKeySid: k.sid, apiKeySecret: k.secret });
  }
  if (!cfg.voiceAppSid) {
    const a = await twilioApi(cfg, 'Applications.json', {
      FriendlyName: 'Porchlight calling', VoiceUrl: `${TWILIO_BASE}/twilioCall`, VoiceMethod: 'POST',
    });
    extra.voiceAppSid = a.sid;
  }
  if (Object.keys(extra).length) {
    await db.doc('private/twilio').set(extra, { merge: true });
    cfg = { ...cfg, ...extra };
  }
  return {
    token: voiceJwt({ accountSid: cfg.sid, keySid: cfg.apiKeySid, keySecret: cfg.apiKeySecret, appSid: cfg.voiceAppSid, identity: uid }),
    from: e164(cfg.from),
  };
});

/** "45 sec" / "3 min". Exported for tests. */
export function callLength(secs) {
  const n = Math.max(0, Number(secs) || 0);
  return n < 60 ? `${n} sec` : `${Math.round(n / 60)} min`;
}

/**
 * One call in the Inbox: orgs/{org}/messages/call_<CallSid>, channel 'call'.
 * Merged, so the ringing entry becomes answered or missed; the time is the
 * first write's. The app sets disposition (rules allow only that and read).
 */
async function saveCall(org, sid, fields) {
  const id = String(sid || '').replace(/[^\w]/g, '').slice(0, 64);
  const ref = id ? db.doc(`orgs/${org}/messages/call_${id}`) : db.collection(`orgs/${org}/messages`).doc();
  await db.runTransaction(async (tx) => {
    const had = (await tx.get(ref)).exists;
    tx.set(ref, { channel: 'call', ...fields, ...(had ? {} : { at: FieldValue.serverTimestamp() }) }, { merge: true });
  });
}

/** The browser's call: dial the customer, company number as caller ID. */
export const twilioCall = onRequest({ cors: false }, async (req, res) => {
  const cfg = await twilioCfg();
  if (!twilioOk(req, cfg.token, 'twilioCall')) return void res.status(403).end();
  const { From = '', To = '', AccountSid = '' } = req.body || {};
  const uid = String(From).startsWith('client:') ? String(From).slice(7).replace(/[^\w-]/g, '').slice(0, 128) : '';
  const m = uid && cfg.org ? (await db.doc(`orgs/${cfg.org}/members/${uid}`).get()).data() : null;
  const to = callable(To);
  if (AccountSid !== cfg.sid || !m || m.active === false || !to || !e164(cfg.from)) {
    logger.warn('twilioCall refused', { uid, ok: !!m, to: !!to });
    return void twiml(res, '<Say>This call cannot be placed.</Say><Hangup/>');
  }
  twiml(res, `<Dial callerId="${e164(cfg.from)}" answerOnBridge="true" timeout="30" `
    + `action="${TWILIO_BASE}/twilioCallDone?u=${encodeURIComponent(uid)}&amp;to=${encodeURIComponent(to)}" method="POST">`
    + `<Number>${to}</Number></Dial>`);
});

/** Logs the call on the customer it went to. */
export const twilioCallDone = onRequest({ cors: false }, async (req, res) => {
  const cfg = await twilioCfg();
  if (!twilioOk(req, cfg.token, 'twilioCallDone')) return void res.status(403).end();
  const { DialCallStatus = '', DialCallDuration = '0' } = req.body || {};
  const uid = String(req.query.u || '').replace(/[^\w-]/g, '').slice(0, 128);
  const to = callable(req.query.to);
  try {
    const cust = cfg.org && to ? await customerByPhone(cfg.org, to) : null;
    const name = cfg.org && uid ? (await db.doc(`orgs/${cfg.org}/members/${uid}`).get()).get('name') || '' : '';
    const secs = Number(DialCallDuration) || 0;
    const talked = DialCallStatus === 'completed' && secs > 0;
    const how = talked ? `talked ${callLength(secs)}`
      : { busy: 'busy', 'no-answer': 'no answer', failed: 'did not go through', canceled: 'hung up before they answered' }[DialCallStatus] || 'no answer';
    if (cfg.org && to) {
      await saveCall(cfg.org, req.body?.CallSid, {
        dir: 'out', phone: to, customerId: cust?.id || '', by: uid, byName: name, read: true,
        status: talked ? 'answered' : (DialCallStatus || 'no-answer'), secs, body: `Outgoing call: ${how}`,
      });
    }
    if (cust) {
      await cust.ref.collection('activity').add({
        kind: 'call', by: uid, byName: name, at: FieldValue.serverTimestamp(), text: `Called from the company line: ${how}.`,
      });
      if (talked) await cust.ref.update({ lastContactAt: FieldValue.serverTimestamp() });
    }
  } catch (e) {
    logger.error('call log failed', String(e.message || e));
  }
  twiml(res, '<Hangup/>');
});

/** A call to the company number: ring the office, and if nobody answers, text them. */
export const twilioVoice = onRequest({ cors: false }, async (req, res) => {
  const cfg = await twilioCfg();
  if (!twilioOk(req, cfg.token, 'twilioVoice')) return void res.status(403).end();
  const to = e164(cfg.forwardTo) || e164(await officePhone(cfg.org));
  if (!to) return void twiml(res, '<Say>Sorry, nobody can take your call right now. Please send a text.</Say><Hangup/>');
  const { From = '', CallSid = '' } = req.body || {};
  if (cfg.org) {
    // Saved before it rings, so a call shows up even if the rest fails.
    await saveCall(cfg.org, CallSid, {
      dir: 'in', phone: e164(From) || String(From).slice(0, 20) || 'Unknown', by: 'customer',
      status: 'ringing', secs: 0, read: true, body: 'Incoming call',
    }).catch((e) => logger.error('call save failed', String(e.message || e)));
  }
  twiml(res, `<Dial timeout="20" action="${TWILIO_BASE}/twilioVoiceDone" method="POST">${to}</Dial>`);
});

export const twilioVoiceDone = onRequest({ cors: false }, async (req, res) => {
  const cfg = await twilioCfg();
  if (!twilioOk(req, cfg.token, 'twilioVoiceDone')) return void res.status(403).end();
  const { From = '', DialCallStatus = '', DialCallDuration = '0', CallSid = '' } = req.body || {};
  if (!cfg.org) return void twiml(res, '<Hangup/>');
  const org = cfg.org;
  const answered = DialCallStatus === 'completed';
  try {
    const cust = await customerByPhone(org, From);
    const who = cust ? [cust.get('first'), cust.get('last')].filter(Boolean).join(' ') || fmtPhone(From) : fmtPhone(From);
    const secs = Number(DialCallDuration) || 0;
    const now = FieldValue.serverTimestamp();
    // Missed calls are unread until someone opens them in the Inbox.
    await saveCall(org, CallSid, {
      dir: 'in', phone: e164(From) || String(From).slice(0, 20) || 'Unknown', customerId: cust?.id || '',
      by: 'customer', byName: cust ? who : '', status: answered ? 'answered' : 'missed', secs, read: answered,
      body: answered ? `Incoming call: talked ${callLength(secs)}` : 'Missed call',
    });
    if (cust) {
      await cust.ref.collection('activity').add({
        kind: 'call', by: 'customer', byName: 'Customer', at: now,
        text: answered ? `Called the company line: talked ${callLength(secs)}.` : 'Called the company line: missed.',
      });
      await cust.ref.update(answered ? { lastContactAt: now }
        : { lastContactAt: now, followUpAt: Timestamp.now(), nextStep: 'Call them back' });
    }
    if (answered) return void twiml(res, '<Hangup/>');
    const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
    const rule = { ...AUTOMATION_DEFAULTS.missedCall, ...(s.missedCall || {}) };
    const { company } = await companyInfo(org);
    // Only callers with a website checkbox consent get the text (see text consent).
    const texted = rule.on && !!e164(From) && cust?.get('smsOk') !== false &&
      await hasCheckboxConsent(org, e164(From), cust?.id || '');
    if (texted) {
      const body = finishText(merge(rule.text, cust?.data() || {}, { company, first: firstName(cust?.get('first')) || 'there' }), company);
      await once(org, `missedCall_${String(CallSid).slice(0, 64)}`, () => textOut(org, { customerId: cust?.id || '', phone: From, body }));
    }
    await send([...(await managerIds(org)), cust?.get('ownerId')], 'appointments', {
      title: `Missed call from ${who}`, body: texted ? 'They got the missed-call text. Tap to call back.' : 'Tap to call back.',
      data: { kind: 'texts', phone: e164(From) || '' },
    });
  } catch (e) {
    logger.error('missed call text failed', String(e.message || e));
    if (answered) return void twiml(res, '<Hangup/>');
  }
  twiml(res, '<Say>Sorry we missed you. We will text you right back.</Say><Hangup/>');
});

/** A rep's reply from the Texts inbox or a customer page. Closers and managers. */
export const replyText = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const { org, phone, body } = req.data || {};
  const text = String(body || '').trim().slice(0, 600);
  const to = e164(phone);
  if (!org || !to || !text) throw new HttpsError('invalid-argument', 'Add a message.');
  const me = await memberOf(org, uid);
  const cust = await customerByPhone(org, to);
  if (!me.sells && cust?.get('ownerId') !== uid) throw new HttpsError('permission-denied', 'Only closers and managers can text from the company number.');
  if (cust?.get('smsOk') === false) throw new HttpsError('failed-precondition', 'This customer opted out of texts.');
  if (!(await hasCheckboxConsent(org, to, cust?.id || ''))) {
    throw new HttpsError('failed-precondition', 'No website text consent for this number. Call them, or text from your own phone.');
  }
  try {
    // By hand, so it goes to HighLevel leads too (see isHighLevel).
    await textOut(org, { customerId: cust?.id || '', phone: to, body: text, by: uid, byName: me.name || '', hl: true, now: true });
  } catch (e) {
    if (e instanceof HttpsError) throw e;
    if (e.code === 21610) throw new HttpsError('failed-precondition', 'This customer opted out of texts.');
    throw new HttpsError('internal', 'The text did not go through.');
  }
  return { sent: true };
});

/**
 * Points the company number at twilioInbound / twilioVoice, so replies and
 * missed calls reach Porchlight. Managers, once (safe to run again).
 */
export const connectTwilio = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const me = await memberOf(req.data?.org, uid);
  if (!me.crm) throw new HttpsError('permission-denied', 'Only a manager can connect texting.');
  return connectNumber(req.data.org);
});

/**
 * Managers: one test text from the company number to the phone on their own
 * profile (users/{uid}.phone), never to anyone else, then what Twilio says
 * became of it (delivered, or undelivered with the carrier's reason, such as
 * a toll-free number not verified yet). Added 2026-12-02.
 */
export const testText = onCall({ timeoutSeconds: 60 }, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const me = await memberOf(str(req.data?.org, 64), uid);
  if (!me.manages) throw new HttpsError('permission-denied', 'Only a manager can send a test text.');
  const to = e164((await db.doc(`users/${uid}`).get()).get('phone') || '');
  if (!to) throw new HttpsError('failed-precondition', 'Add your mobile number to your profile (Account) first. The test goes there.');
  const cfg = (await db.doc('private/twilio').get()).data();
  if (!cfg?.sid || !cfg?.token || !(cfg.from || cfg.messagingServiceSid)) throw new HttpsError('failed-precondition', 'Texting is not connected yet.');
  const auth = `Basic ${Buffer.from(`${cfg.sid}:${cfg.token}`).toString('base64')}`;
  const api = `https://api.twilio.com/2010-04-01/Accounts/${cfg.sid}`;
  const company = (await db.doc(`orgs/${req.data.org}`).get()).get('name') || 'Your Company';
  const form = new URLSearchParams({ To: to, Body: `${company}: test text from the company number, sent by ${me.name || 'a manager'} from Porchlight. Reply STOP to opt out.` });
  if (cfg.messagingServiceSid) form.set('MessagingServiceSid', cfg.messagingServiceSid); else form.set('From', cfg.from);
  const res = await fetch(`${api}/Messages.json`, {
    method: 'POST', headers: { Authorization: auth, 'Content-Type': 'application/x-www-form-urlencoded' }, body: form, signal: AbortSignal.timeout(15000),
  });
  const m = await res.json().catch(() => ({}));
  if (!res.ok) return { to, from: cfg.from || '', status: 'refused', code: m.code || res.status, error: m.message || `Twilio HTTP ${res.status}` };
  // Follow it for up to ~30 s: "queued" or "sent" is not delivered.
  let s = m;
  for (let i = 0; i < 10 && !['delivered', 'undelivered', 'failed'].includes(s.status); i++) {
    await new Promise((ok) => setTimeout(ok, 3000));
    s = await (await fetch(`${api}/Messages/${m.sid}.json`, { headers: { Authorization: auth }, signal: AbortSignal.timeout(10000) })).json().catch(() => s);
  }
  logger.info('test text', { org: req.data.org, uid, sid: m.sid, status: s.status, code: s.error_code });
  return { to, from: s.from || cfg.from || '', status: s.status, code: s.error_code || null, error: s.error_message || '' };
});

/**
 * A manager enters the Twilio Account SID, Auth Token and company number in
 * the app. Checked with Twilio, saved to private/twilio, then connected.
 */
export const saveTwilio = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = req.data?.org;
  const me = await memberOf(org, uid);
  if (!me.crm) throw new HttpsError('permission-denied', 'Only a manager can set up texting.');
  const cfg = await twilioCfg();
  if (cfg.org && cfg.org !== org) throw new HttpsError('permission-denied', 'Texting is set up for another team.');
  const sid = String(req.data?.sid || '').trim(), token = String(req.data?.token || '').trim();
  const from = e164(req.data?.from);
  if (!/^AC[0-9a-f]{32}$/i.test(sid)) throw new HttpsError('invalid-argument', 'The Account SID starts with AC and is 34 characters.');
  if (!/^[0-9a-f]{32}$/i.test(token)) throw new HttpsError('invalid-argument', 'The Auth Token is 32 letters and numbers.');
  if (!from) throw new HttpsError('invalid-argument', 'Enter the company texting number.');
  const r = await fetch(`https://api.twilio.com/2010-04-01/Accounts/${sid}.json`, {
    headers: { Authorization: `Basic ${Buffer.from(`${sid}:${token}`).toString('base64')}` },
    signal: AbortSignal.timeout(15000),
  });
  if (r.status === 401 || r.status === 404) throw new HttpsError('failed-precondition', 'Twilio did not accept that Account SID and Auth Token.');
  if (!r.ok) throw new HttpsError('unavailable', `Twilio did not answer (HTTP ${r.status}). Try again.`);
  await db.doc('private/twilio').set({ sid, token, from, org, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
  return connectNumber(org);
});

async function connectNumber(org) {
  const cfg = await twilioCfg();
  if (!cfg.sid || !cfg.token) throw new HttpsError('failed-precondition', 'texting-not-set-up');
  const api = async (path, form) => {
    const r = await fetch(`https://api.twilio.com/2010-04-01/Accounts/${cfg.sid}/${path}`, {
      method: form ? 'POST' : 'GET',
      headers: {
        Authorization: `Basic ${Buffer.from(`${cfg.sid}:${cfg.token}`).toString('base64')}`,
        ...(form ? { 'Content-Type': 'application/x-www-form-urlencoded' } : {}),
      },
      body: form ? new URLSearchParams(form) : undefined,
      signal: AbortSignal.timeout(15000),
    });
    const j = await r.json().catch(() => ({}));
    if (!r.ok) throw new HttpsError('failed-precondition', j.message || `Twilio HTTP ${r.status}`);
    return j;
  };
  let number = e164(cfg.from);
  if (!number && cfg.messagingServiceSid) {
    // Only a messaging service: its first number.
    const r = await fetch(`https://messaging.twilio.com/v1/Services/${cfg.messagingServiceSid}/PhoneNumbers`, {
      headers: { Authorization: `Basic ${Buffer.from(`${cfg.sid}:${cfg.token}`).toString('base64')}` },
      signal: AbortSignal.timeout(15000),
    }).then((x) => x.json()).catch(() => ({}));
    number = r.phone_numbers?.[0]?.phone_number || '';
  }
  if (!number) throw new HttpsError('failed-precondition', 'No company number in private/twilio.');
  const found = await api(`IncomingPhoneNumbers.json?PhoneNumber=${encodeURIComponent(number)}`);
  const pn = found.incoming_phone_numbers?.[0];
  if (!pn) throw new HttpsError('failed-precondition', `${number} is not in this Twilio account.`);
  await api(`IncomingPhoneNumbers/${pn.sid}.json`, {
    SmsUrl: `${TWILIO_BASE}/twilioInbound`, SmsMethod: 'POST',
    VoiceUrl: `${TWILIO_BASE}/twilioVoice`, VoiceMethod: 'POST',
  });
  if (cfg.messagingServiceSid) {
    // A messaging service routes inbound texts itself unless told to defer to the number.
    const r = await fetch(`https://messaging.twilio.com/v1/Services/${cfg.messagingServiceSid}`, {
      method: 'POST',
      headers: {
        Authorization: `Basic ${Buffer.from(`${cfg.sid}:${cfg.token}`).toString('base64')}`,
        'Content-Type': 'application/x-www-form-urlencoded',
      },
      body: new URLSearchParams({ InboundRequestUrl: `${TWILIO_BASE}/twilioInbound`, InboundMethod: 'POST', UseInboundWebhookOnNumber: 'true' }),
      signal: AbortSignal.timeout(15000),
    });
    if (!r.ok) logger.warn('connectTwilio: messaging service not updated', { status: r.status });
  }
  await db.doc(`orgs/${org}/automations/settings`).set({ textingConnectedAt: FieldValue.serverTimestamp(), textingNumber: number }, { merge: true });
  return { number, connected: true };
}

// ----------------------------------------------------------------- cleanup

/**
 * Backstop for accounts deleted outside the app (console, or a crash half
 * way through in-app deletion): the private profile, tokens, inbox and
 * picture go too. Business records (doors, appointments, timesheets) stay
 * with the company, as the privacy policy says.
 */
export const userDeleted = v1.auth.user().onDelete(async (user) => {
  await db.recursiveDelete(db.doc(`users/${user.uid}`));
  try {
    await getStorage().bucket().deleteFiles({ prefix: `users/${user.uid}/` });
  } catch (e) {
    logger.warn(`avatar cleanup for ${user.uid} failed`, e);
  }
});

// ------------------------------------------------- customer-facing quotes
//
// The quote and invoice links customers open (hosting/q.html, hosting/i.html)
// call these through the /api rewrites in firebase.json. Nothing about a
// quote is public in Firestore: the token in the link is checked here and
// only what the customer needs to see goes back.

const cleanLines = (lines) => (lines || []).map((l) => ({
  name: String(l.name || ''), description: String(l.description || ''), unit: String(l.unit || 'each'),
  qty: Number(l.qty) || 0, rate: Math.round(Number(l.rate) || 0),
  // Only our own bucket's download links reach a customer's page.
  image: typeof l.image === 'string' && l.image.startsWith(PHOTO_PREFIX) ? l.image : '',
}));
const lineTotal = (l) => Math.round(l.qty * l.rate);

/**
 * Same math as Quote.total in lib/crm/quote.dart. [extras] = ticked add-ons:
 * not discounted, taxed with the option. [off] = cents off (discountOf).
 * [depositAmount] (cents), when above 0, is the deposit instead of
 * [depositPct], never more than the total.
 */
function optionTotals(o, taxPct, depositPct, extras = 0, depositAmount = 0, off = Math.round(o.discount || 0)) {
  const subtotal = o.lines.reduce((s, l) => s + lineTotal(l), 0);
  const taxable = Math.max(0, subtotal - off) + extras;
  const tax = Math.round((taxable * taxPct) / 100);
  const total = taxable + tax;
  const deposit = depositAmount > 0 ? Math.min(total, Math.round(depositAmount)) : Math.round((total * depositPct) / 100);
  return { subtotal, discount: off, tax, total, deposit };
}

/**
 * Cents off option [o] of [subtotal]: its own discount, then the quote's
 * percent off, then the quote's flat amount off. The flat amount comes off
 * the whole purchase, so on a list quote only the kept options together
 * ([whole]) carry it, never each option alone. Same as Quote.discountOf and
 * discountOf() in hosting/q.html.
 */
function discountOf(q, own, subtotal, whole) {
  const after = Math.max(0, subtotal - own);
  const pct = Math.round((after * Math.min(100, Math.max(0, Number(q.discountPct) || 0))) / 100);
  const flat = whole ? Math.max(0, Math.round(Number(q.discountAmount) || 0)) : 0;
  return own + Math.min(after, pct + flat);
}

/** A quote's totals for option [o]: its tax, deposit, discounts and ticked add-ons. */
function quoteTotals(q, o, extras = addonInfo(q).extras) {
  const lines = cleanLines(o.lines);
  const subtotal = lines.reduce((s, l) => s + lineTotal(l), 0);
  const off = discountOf(q, Math.round(o.discount || 0), subtotal, !isList(q) || o.whole === true);
  return optionTotals({ ...o, lines }, Number(q.taxPct) || 0, Number(q.depositPct) || 0, extras,
    Math.max(0, Number(q.depositAmount) || 0), off);
}

const isList = (q) => q.mode === 'list';
const hasDeposit = (q) => Number(q.depositAmount) > 0 || Number(q.depositPct) > 0;
const depositLabel = (q) => (Number(q.depositAmount) > 0 ? 'Deposit' : `Deposit (${q.depositPct}%)`);

/** Valid, deduped, sorted option indexes. */
function keptIds(q, ids = q.kept) {
  const n = (q.options || []).length;
  return [...new Set((ids || []).filter((i) => Number.isInteger(i) && i >= 0 && i < n))].sort((a, b) => a - b);
}

/**
 * What the customer bought. A list quote combines the options they kept
 * (lines and discounts together, "Front + Garage"); an older quote is the one
 * they picked. Null until approved. Same as Quote.chosenOption in the app.
 */
function boughtOption(q) {
  const opts = q.options || [];
  if (isList(q)) {
    const ids = keptIds(q);
    if (!ids.length) return null;
    return {
      name: ids.map((i) => String(opts[i].name || `Option ${i + 1}`)).join(' + '),
      note: '', photos: [], whole: true,
      discount: ids.reduce((t, i) => t + Math.round(opts[i].discount || 0), 0),
      lines: ids.flatMap((i) => cleanLines(opts[i].lines)),
    };
  }
  const o = opts[q.chosen];
  return o ? { ...o, lines: cleanLines(o.lines) } : null;
}

async function loadByToken(kind, org, id, token) {
  if (typeof org !== 'string' || typeof id !== 'string' || typeof token !== 'string' || token.length < 16) return null;
  if (!/^[\w-]{1,64}$/.test(org) || !/^[\w-]{1,64}$/.test(id)) return null;
  const ref = db.doc(`orgs/${org}/${kind}/${id}`);
  const snap = await ref.get();
  const want = Buffer.from(String(snap.get('token') || '')), have = Buffer.from(token);
  if (!snap.exists || want.length !== have.length || !timingSafeEqual(want, have)) return null;
  return { ref, d: snap.data() };
}

/** Card convenience fee, 0..3 % (card-brand rules cap surcharges at 3 %). */
const fmtUsd = (c) => `$${(c / 100).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const cardFeeOf = (pct, cents) => Math.round((cents * Math.min(3, Math.max(0, Number(pct) || 0))) / 100);

/**
 * A manager waived the card fee for this customer: orgs/{org}/feeWaivers/{customerId}
 * (server-only; written by the cardFeeWaiver callable).
 */
async function feeWaived(org, customerId) {
  if (!org || !customerId) return false;
  return (await db.doc(`orgs/${org}/feeWaivers/${customerId}`).get()).get('waived') === true;
}

async function companyInfo(org) {
  const [o, s, sales] = await Promise.all([
    db.doc(`orgs/${org}`).get(), db.doc(`orgs/${org}/automations/settings`).get(), db.doc(`orgs/${org}/settings/sales`).get(),
  ]);
  const f = s.get('financingUrl'), a = s.get('postalAddress'), note = sales.get('invoiceNote'), logo = o.get('logoUrl');
  // Brand colors, checked so only "#RRGGBB" reaches a page's CSS. Same
  // defaults as brandDefaults in lib/crm/company_logo.dart.
  const hex = (k, d) => (/^#[0-9A-Fa-f]{6}$/.test(String(o.get(k) || '')) ? o.get(k) : d);
  return {
    brand: { primary: hex('brandPrimary', '#0F2842'), secondary: hex('brandSecondary', '#EEF2F8'), accent: hex('brandAccent', '#0B5CFF') },
    // Only our own bucket's download URLs, so a page never loads something odd.
    logoUrl: typeof logo === 'string' && logo.startsWith('https://firebasestorage.googleapis.com/') ? logo : '',
    cardFeePct: Math.min(3, Math.max(0, Number(sales.get('cardFeePct')) || 0)),
    // Venmo username for "Pay with Venmo" on invoices; '' hides it.
    venmo: /^[A-Za-z0-9_-]{2,30}$/.test(String(sales.get('venmo') || '')) ? sales.get('venmo') : '',
    invoiceNote: typeof note === 'string' ? note.slice(0, 2000) : '',
    // Exactly what goes on a check's Pay to line. The bank rejects anything else
    // (a misspelled payee bounces).
    checkPayee: String(sales.get('checkPayee') || '').trim().slice(0, 80) || o.get('name') || '',
    company: o.get('name') || 'Your Company', phone: String(s.get('officePhone') || '').trim().slice(0, 30) || OFFICE_FALLBACK,
    financingUrl: typeof f === 'string' && f.startsWith('https://') ? f : '',
    // CAN-SPAM: every commercial email carries the sender's postal address.
    postalAddress: typeof a === 'string' ? a.trim().slice(0, 200) : '',
  };
}

/**
 * Counts an open of a customer link. The first one tells the rep and goes on
 * the customer's timeline ("Pat opened quote Q-..."), so they know when to call.
 */
async function noteView(org, ref, d, kind) {
  try {
    await ref.update({ views: FieldValue.increment(1), viewedAt: FieldValue.serverTimestamp() });
    if (d.viewedAt) return;
    const who = d.customerName || 'The customer';
    if (d.customerId) {
      await db.doc(`orgs/${org}/customers/${d.customerId}/activity/viewed-${kind}-${ref.id}`).set({
        kind: 'note', by: 'customer', byName: who, at: FieldValue.serverTimestamp(),
        text: `Opened ${kind} ${d.number}`,
      });
    }
    await send([d.ownerId].filter(Boolean), 'appointments', {
      title: `${kind === 'quote' ? 'Quote' : 'Invoice'} opened`,
      body: `${who} just opened ${kind} ${d.number}.`,
      data: { kind: 'customer', customerId: d.customerId || '' },
    });
  } catch (e) {
    logger.warn('noteView failed', { kind, id: ref.id, err: String(e) });
  }
}

/** Add-on lines, and the cents of the ones in [picked] (deduped, in range). */
function addonInfo(q, picked = q.picked) {
  const addons = cleanLines(q.addons).map((l) => ({ ...l, total: lineTotal(l) }));
  const ids = [...new Set((picked || []).filter((i) => Number.isInteger(i) && i >= 0 && i < addons.length))];
  return { addons, ids, extras: ids.reduce((s, i) => s + addons[i].total, 0) };
}

const PHOTO_PREFIX = 'https://firebasestorage.googleapis.com/v0/b/your-project-id.firebasestorage.app/o/';

function publicQuoteJson(q, extra) {
  const taxPct = Number(q.taxPct) || 0, depositPct = Number(q.depositPct) || 0;
  const { addons, ids, extras } = addonInfo(q);
  return {
    addons, picked: ids,
    number: q.number, customerName: q.customerName || '', message: q.message || '', status: q.status,
    // The home picture (their house with the lights rendered): our own Storage links only.
    coverUrl: typeof q.coverUrl === 'string' && q.coverUrl.startsWith(PHOTO_PREFIX) ? q.coverUrl : '',
    chosen: typeof q.chosen === 'number' ? q.chosen : -1, signedName: q.signedName || '',
    validUntil: q.validUntil ? q.validUntil.toMillis() : null,
    approvedAt: q.approvedAt ? q.approvedAt.toMillis() : null,
    taxPct, depositPct, depositAmount: Math.max(0, Number(q.depositAmount) || 0),
    discountPct: Math.min(100, Math.max(0, Number(q.discountPct) || 0)),
    discountAmount: Math.max(0, Math.round(Number(q.discountAmount) || 0)),
    discountLabel: String(q.discountLabel || '').slice(0, 60),
    mode: isList(q) ? 'list' : 'pick', kept: keptIds(q),
    // Only in-person sales at the home carry the right to cancel. Missing = true (older quotes).
    homeSale: q.homeSale !== false,
    cancelBy: q.homeSale !== false && q.status === 'approved' && q.approvedAt ? cancelByDate(q.approvedAt.toMillis()).label : null,
    options: (q.options || []).map((o) => {
      const opt = {
        name: String(o.name || ''), note: String(o.note || ''), discount: Math.round(o.discount || 0), lines: cleanLines(o.lines),
        // Parts of one area ("Front": upper, lower) show together under it.
        group: String(o.group || '').slice(0, 60),
        // The option's own discount; [discount] (from quoteTotals) is all of it.
        own: Math.round(o.discount || 0),
        // Only our own bucket's download links reach the customer's page.
        photos: (o.photos || []).filter((u) => typeof u === 'string' && u.startsWith(PHOTO_PREFIX)).slice(0, 6),
      };
      return { ...opt, ...quoteTotals(q, opt, extras) };
    }),
    ...extra,
  };
}

export const publicQuote = onRequest({ cors: false }, async (req, res) => {
  res.set('Cache-Control', 'no-store');
  const body = req.method === 'POST' ? (req.body || {}) : req.query;
  const found = await loadByToken('quotes', body.o, body.id, body.t);
  if (!found) return void res.status(404).json({ error: 'This quote link is not valid.' });
  const { ref, d: q } = found;
  const org = body.o;
  const info = await companyInfo(org);

  if (req.method === 'GET') {
    // ?preview=1 is the team looking (Preview in the app): not an open.
    if (q.status === 'sent' && body.preview !== '1') await noteView(org, ref, q, 'quote');
    let depositLink = '';
    if (q.status === 'approved') {
      const dep = await db.doc(`orgs/${org}/invoices/dep-${ref.id}`).get();
      if (dep.exists && dep.get('status') === 'sent') depositLink = `${PUBLIC_BASE}/i?o=${org}&id=${dep.id}&t=${dep.get('token')}`;
    }
    const texts = q.status === 'approved' ? null : await textOffer(org, q.customerId).catch(() => null);
    return void res.json({ ...publicQuoteJson(q, { ...info, depositLink, ...(await cloudPlanQuote(org, q)) }), textOffer: texts });
  }
  if (req.method !== 'POST') return void res.status(405).end();

  // Approve: on a list quote the customer kept some options; on an older
  // quote they picked one (plus any add-ons). Either way they typed their name.
  const name = String(body.name || '').trim().slice(0, 120);
  const askedKeep = Array.isArray(body.keep) ? body.keep.map(Number) : [];
  const kept = isList(q) ? keptIds(q, askedKeep) : [];
  const option = isList(q) ? (kept[0] ?? -1) : Number(body.option);
  const asked = isList(q) ? [] : (Array.isArray(body.addons) ? body.addons.map(Number) : []);
  const { addons, ids: picked } = addonInfo(q, asked);
  if (picked.length !== new Set(asked).size) return void res.status(400).json({ error: 'That add-on is not on this quote.' });
  if (isList(q) && (!kept.length || kept.length !== new Set(askedKeep).size)) {
    return void res.status(400).json({ error: 'Tick at least one option to keep.' });
  }
  if (!Number.isInteger(option) || option < 0 || option >= (q.options || []).length || name.length < 2) {
    return void res.status(400).json({ error: 'Pick an option and type your name.' });
  }
  if (q.status === 'approved') return void res.status(409).json({ error: 'This quote is already approved.' });
  if (q.status === 'declined') return void res.status(409).json({ error: 'This quote is closed. Please contact us.' });
  if (q.validUntil && q.validUntil.toMillis() < Date.now() - 24 * 3600 * 1000) {
    return void res.status(409).json({ error: 'This quote has expired. Please contact us for an updated one.' });
  }

  const now = FieldValue.serverTimestamp();
  // Control from anywhere (cloud_plan.js): the pre-ticked box, kept unless unticked.
  const planOffer = await cloudPlanFns.quoteOffer(org).catch(() => null);
  const planChosen = !!planOffer && body.cloudPlan !== false;
  await ref.update({
    status: 'approved', chosen: option, picked, kept, signedName: name, approvedAt: now,
    updatedAt: now, updatedBy: 'customer',
    ...(planOffer ? { cloudPlan: planChosen } : {}),
  });
  if (planOffer) {
    await cloudPlanFns.quoteApproved(org, q, ref.id, planChosen)
      .catch((e) => logger.error('publicQuote: cloud plan choice failed', { org, id: ref.id, err: String(e) }));
  }
  const o = boughtOption({ ...q, chosen: option, kept });
  const t = quoteTotals({ ...q, picked }, o);
  const plus = picked.length ? ` + ${picked.map((i) => addons[i].name).join(', ')}` : '';
  const money = (c) => `$${(c / 100).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

  const cRef = db.doc(`orgs/${org}/customers/${q.customerId}`);
  const c = (await cRef.get()).data();
  const order = STAGES;
  if (c) {
    const upd = { updatedAt: now, updatedBy: 'customer', lastContactAt: now };
    if ((order.indexOf(c.stage) < order.indexOf('sold') || c.stage === 'backburner') && c.stage !== 'lost') upd.stage = 'sold';
    await cRef.update(upd);
    await cRef.collection('activity').add({
      kind: 'stage', by: 'customer', byName: name, at: now,
      text: `Approved quote ${q.number} online: ${o.name}${plus}, ${money(t.total)} (signed by ${name})`,
    });
  }
  const who = [q.ownerId];
  if (c?.ownerId) who.push(c.ownerId);
  await send(who, 'appointments', {
    title: 'Quote approved',
    body: `${q.customerName || name} approved ${o.name}${plus} for ${money(t.total)}.`,
    data: { kind: 'customer', customerId: q.customerId },
  });
  if (body.texts === true && q.customerId) {
    await optInTexts(org, q.customerId, 'quote-page', name).catch((e) => logger.warn('quote text opt-in failed', { org, err: String(e) }));
  }
  const fresh = (await ref.get()).data();
  let depositLink = '';
  try {
    depositLink = await ensureDepositInvoice(org, ref.id, fresh);
  } catch (e) {
    logger.error('publicQuote: deposit invoice failed', { org, id: ref.id, err: String(e) });
  }
  res.json(publicQuoteJson(fresh, { ...info, depositLink, ...(await cloudPlanQuote(org, fresh)) }));
});

/** The Control from anywhere box on a quote page: offered, and ticked or not. */
async function cloudPlanQuote(org, q) {
  const offer = await cloudPlanFns.quoteOffer(org).catch(() => null);
  return offer ? { cloudPlan: { ...offer, chosen: q.cloudPlan !== false } } : {};
}

/** The Bill To block: who the invoice is for, as their customer record has it. */
async function billTo(org, cid) {
  if (!cid) return null;
  const c = (await db.doc(`orgs/${org}/customers/${cid}`).get()).data();
  if (!c) return null;
  return {
    name: [c.first, c.last].filter(Boolean).join(' '), address: c.address || '', city: c.city || '',
    email: c.email || '', phone: c.phone || '',
  };
}

export const publicInvoice = onRequest({ cors: false }, async (req, res) => {
  res.set('Cache-Control', 'no-store');
  if (req.method !== 'GET') return void res.status(405).end();
  const found = await loadByToken('invoices', req.query.o, req.query.id, req.query.t);
  if (!found || found.d.status === 'void') return void res.status(404).json({ error: 'This invoice link is not valid.' });
  const i = found.d;
  if (i.status === 'sent' && req.query.paid !== '1' && req.query.preview !== '1') await noteView(req.query.o, found.ref, i, 'invoice');
  const lines = cleanLines(i.lines);
  const subtotal = lines.reduce((s, l) => s + lineTotal(l), 0);
  const total = Number(i.total) || 0, paid = Number(i.paid) || 0;
  const st = await payState(req.query.o, req.query.id, i);
  res.json({
    number: i.number, customerName: i.customerName || '', title: i.title || '', message: i.message || '',
    status: i.status, lines, subtotal, discount: Math.round(i.discount || 0), taxPct: Number(i.taxPct) || 0,
    total, paid, balance: st.balance,
    payments: (i.payments || []).map((p) => ({ amount: p.amount, method: p.method, at: p.at?.toMillis?.() ?? null })),
    // Bank payments still clearing, and what is left to pay around them.
    pending: st.pending, due: st.due,
    // A deposit invoice can also pay the whole job: deposit plus the rest.
    fullAmount: st.rest > 0 ? st.due + st.rest : 0,
    dueAt: i.dueAt ? i.dueAt.toMillis() : null,
    issuedAt: (i.sentAt || i.createdAt)?.toMillis?.() ?? null,
    paidAt: i.paidAt ? i.paidAt.toMillis() : null,
    billTo: await billTo(req.query.o, i.customerId),
    canPay: !!(await stripeConfig(req.query.o))?.secret && i.status === 'sent' && st.due >= 50,
    // The job's agreement, so a customer who just paid goes straight to signing it.
    hasQuote: !!i.quoteId,
    agreement: await agreementFor(req.query.o, i.quoteId),
    review: await invoiceReview(req.query.o, req.query.id, i, st),
    ...(await companyInfo(req.query.o)),
    // Waived for this customer: the page shows card at the plain price.
    ...((await feeWaived(req.query.o, i.customerId)) ? { cardFeePct: 0 } : {}),
    // Paying by card starts Control from anywhere (chosen on the quote): the line under the card button.
    cloudPlan: await cloudPlanFns.invoiceOffer(req.query.o, i.customerId).catch(() => null),
  });
});

/** Paid in full (not a deposit): the rating link for the bottom of the invoice. */
async function invoiceReview(org, id, i, st) {
  if (st.balance > 0 || !(Number(i.paid) > 0) || !i.customerId) return null;
  if (id.startsWith('dep-') || /^deposit/i.test(i.title || '')) return null;
  const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
  if (!googleReviewUrl(s)) return null;
  const link = await reviewLinkFor(org, i.customerId);
  const rated = (await db.doc(`orgs/${org}/reviews/${i.customerId}`).get()).get('rating') || 0;
  return { link: link.replace(PUBLIC_BASE, ''), rated };
}

/** The signing link and state of a quote's agreement, or null before it is made. */
async function agreementFor(org, quoteId) {
  if (!quoteId) return null;
  const a = (await db.doc(`orgs/${org}/agreements/agr-${quoteId}`).get()).data();
  if (!a || a.status === 'void') return null;
  return { link: `/a?o=${org}&id=agr-${quoteId}&t=${a.token}`, signed: a.status === 'signed' };
}

/**
 * What a customer can still pay on invoice [id]: the balance less any bank
 * payment still clearing (so nobody pays twice while one is in flight), and on
 * a deposit invoice the rest of the job, for "pay in full".
 */
async function payState(org, id, i) {
  const balance = Math.max(0, (Number(i.total) || 0) - (Number(i.paid) || 0));
  const pend = (await db.collection(`orgs/${org}/stripePayments`)
    .where('invoiceId', '==', id).where('status', '==', 'processing').get()).docs.map((d) => d.data());
  const processing = pend.reduce((n, p) => n + (Number(p.amount) || 0), 0);
  const due = Math.max(0, balance - processing);
  const rest = i.status === 'sent' && due >= 50 ? await restOfJob(org, id, i) : 0;
  return {
    balance, processing, due, rest,
    pending: pend.map((p) => ({ amount: Number(p.amount) || 0, method: p.method || 'bank', at: p.createdAt?.toMillis?.() ?? null })),
  };
}

/**
 * The rest of the job past the deposit, in cents, on a deposit invoice
 * (dep-<quote>). 0 when it is not a deposit invoice, or the job is already
 * billed another way (a balance or itemized invoice), so it is never billed twice.
 */
async function restOfJob(org, id, i) {
  if (!id.startsWith('dep-') || !i.quoteId) return 0;
  const [qs, others] = await Promise.all([
    db.doc(`orgs/${org}/quotes/${i.quoteId}`).get(),
    db.collection(`orgs/${org}/invoices`).where('quoteId', '==', i.quoteId).get(),
  ]);
  if (others.docs.some((d) => d.id !== id && d.get('status') !== 'void')) return 0;
  const q = qs.data();
  const o = q && boughtOption(q);
  if (!o) return 0;
  return Math.max(0, quoteTotals(q, o).total - (Number(i.total) || 0));
}

// ------------------------------------------------------------------ customer portal
//
// /c?o&c&t (hosting/c.html): one page per customer with their quotes,
// invoices and install date. `portalToken` on the customer doc is the key;
// the app makes it the first time a rep copies the link.

export const publicCustomer = onRequest({ cors: false }, async (req, res) => {
  res.set('Cache-Control', 'no-store');
  if (req.method !== 'GET') return void res.status(405).end();
  const { o: org, c: cid, t } = req.query;
  if (![org, cid].every((v) => typeof v === 'string' && /^[\w-]{1,64}$/.test(v)) || typeof t !== 'string' || t.length < 16) {
    return void res.status(404).json({ error: 'This link is not valid.' });
  }
  const snap = await db.doc(`orgs/${org}/customers/${cid}`).get();
  if (!snap.exists || snap.get('portalToken') !== t) return void res.status(404).json({ error: 'This link is not valid.' });
  const c = snap.data();
  const [qs, is, js, info, sp] = await Promise.all([
    db.collection(`orgs/${org}/quotes`).where('customerId', '==', cid).get(),
    db.collection(`orgs/${org}/invoices`).where('customerId', '==', cid).get(),
    db.collection(`orgs/${org}/jobs`).where('customerId', '==', cid).get(),
    companyInfo(org),
    db.collection(`orgs/${org}/stripePayments`).where('status', '==', 'processing').get(),
  ]);
  // Bank payments still clearing, per invoice: not past due while they clear.
  const clearing = {};
  for (const p of sp.docs) clearing[p.get('invoiceId')] = (clearing[p.get('invoiceId')] || 0) + (Number(p.get('amount')) || 0);
  const ms = (v) => (v?.toMillis ? v.toMillis() : null);

  // Drafts and voided bills are the team's business, not the customer's.
  const quotes = qs.docs.map((d) => ({ id: d.id, ...d.data() }))
    .filter((q) => q.status !== 'draft' && q.token)
    .map((q) => {
      const totals = (q.options || []).map((o) => quoteTotals(q, o).total);
      const bought = q.status === 'approved' ? boughtOption(q) : null;
      const boughtTotal = bought ? quoteTotals(q, bought).total : 0;
      // A list quote runs from its cheapest option to all of them together.
      const all = isList(q) ? quoteTotals({ ...q, kept: totals.map((_, i) => i) }, boughtOption({ ...q, kept: totals.map((_, i) => i) }) || { lines: [] }).total : Math.max(...totals);
      return {
        number: q.number, status: q.status, at: ms(q.sentAt) ?? ms(q.createdAt),
        option: bought ? String(bought.name || '') : '',
        low: bought ? boughtTotal : Math.min(...totals), high: bought ? boughtTotal : all,
        link: `/q?o=${org}&id=${q.id}&t=${q.token}`,
      };
    })
    .sort((a, b) => (b.at || 0) - (a.at || 0));
  const invoices = is.docs.map((d) => ({ id: d.id, ...d.data() }))
    .filter((i) => i.status !== 'draft' && i.status !== 'void' && i.token)
    .map((i) => ({
      number: i.number, title: i.title || '', status: i.status, total: Number(i.total) || 0,
      balance: Math.max(0, (Number(i.total) || 0) - (Number(i.paid) || 0)), dueAt: ms(i.dueAt), at: ms(i.sentAt) ?? ms(i.createdAt),
      clearing: clearing[i.id] || 0,
      link: `/i?o=${org}&id=${i.id}&t=${i.token}`,
    }))
    .sort((a, b) => (b.at || 0) - (a.at || 0));
  const installs = js.docs.map((d) => d.data())
    .map((j) => ({ startAt: ms(j.startAt), hours: Number(j.hours) || 0, status: j.status === 'done' ? 'done' : 'scheduled' }))
    .sort((a, b) => (a.startAt || 0) - (b.startAt || 0));

  res.json({
    name: [c.first, c.last].filter(Boolean).join(' '), first: c.first || '',
    address: [c.address, c.city].filter(Boolean).join(', '),
    quotes, invoices, installs, ...info,
  });
});

// ------------------------------------------------------------------ website leads
//
// SETUP: your own website's quote form. No outside account. Put a long
// random key and your company id in Firestore private/webLeads { key, org },
// then have the form POST JSON here with the header x-lead-key. 30-60 min.
// Request body and an example: SERVICES.md#website-lead-form and
// functions/smoke-weblead.mjs.
//
// example.com's quote forms land in its own Firebase project
// (contact_submissions); its trigger POSTs each one here. Settings in
// private/webLeads (no client access): key (shared secret, sent as the
// x-lead-key header) and org (which team gets the leads).

const digits10 = (p) => String(p || '').replace(/\D/g, '').slice(-10);

function fmtPhone(p) {
  const d = digits10(p);
  return d.length === 10 ? `(${d.slice(0, 3)}) ${d.slice(3, 6)}-${d.slice(6)}` : String(p || '').slice(0, 32);
}

/** Where a lead came from: the website form, or an API key (see the API section). */
/** Which ad an online lead came through: 'google', 'meta' or plain 'web'. The
 * landing page is the Meta ads' destination; the site's other forms are not. */
function leadChannel(lead, fromHighLevel = false) {
  const t = (v) => String(v ?? '').toLowerCase();
  const utm = t(lead.utmSource), form = t(lead.source);
  if (lead.gclid || utm.includes('google') || form.includes('google')) return 'google';
  if (lead.fbclid || lead.fbc || /facebook|instagram|meta|\bfb\b|\big\b/.test(utm)) return 'meta';
  if (fromHighLevel || form.includes('landing')) return 'meta';
  return 'web';
}

const WEB_VIA = { prefix: 'w', by: 'web', name: 'Website', where: 'example.com', tag: 'Website', kind: 'website lead' };

/** Turns a website submission into a Porchlight customer. Exported for the smoke test. */
export async function intakeWebLead(org, lead, via = WEB_VIA) {
  const s = (v, n) => String(v ?? '').trim().slice(0, n);
  const web = via === WEB_VIA;
  const id = `${via.prefix}${s(lead.id, 60).replace(/[^\w-]/g, '')}`;
  if (id.length < 3) throw new Error('lead id missing');
  const name = s(lead.name, 160);
  const sp = name.lastIndexOf(' ');
  const first = s(lead.first, 80) || (sp < 0 ? name : name.slice(0, sp));
  const last = s(lead.last, 80) || (sp < 0 ? '' : name.slice(sp + 1));
  const email = s(lead.email, 160).toLowerCase();
  const phone = fmtPhone(lead.phone);
  const street = s(lead.street, 160), city = s(lead.city, 60), state = s(lead.state, 20), zip = s(lead.zip, 12);
  const col = db.collection(`orgs/${org}/customers`);

  // Same person already here (a repeat form, or someone the team added)?
  // Note it on them instead of making a second customer.
  const ref = col.doc(id);
  if ((await ref.get()).exists) return { id, duplicate: true };
  let existing = null;
  if (email.includes('@')) existing = (await col.where('email', '==', email).limit(1).get()).docs[0] || null;
  if (!existing && digits10(phone).length === 10) {
    existing = (await col.get()).docs.find((d) => digits10(d.get('phone')) === digits10(phone)) || null;
  }

  const source = s(lead.source, 80) || 'website';
  // The consent line beside the website's submit button. Without it, no texts.
  const consentText = lead.smsConsent === true ? s(lead.consentText, 600) : '';
  const utm = [s(lead.utmSource, 60), s(lead.utmCampaign, 80)].filter(Boolean).join(' / ');
  const details = [
    lead.interest && `Interested in: ${s(lead.interest, 100)}`,
    lead.message && `Message: ${s(lead.message, 1200)}`,
    `Form: ${source}`,
    utm && `Ad: ${utm}`,
    consentText && (web ? 'Agreed to texts on the website form.' : `Agreed to texts (sent by ${via.name}).`),
  ].filter(Boolean).join('\n');
  const now = FieldValue.serverTimestamp();

  if (existing) {
    // Keyed by the submission, so a re-send (backfill) notes it only once.
    const note = existing.ref.collection('activity').doc(id);
    if ((await note.get()).exists) return { id: existing.id, existing: true, duplicate: true };
    await saveAdClick(org, existing.id, lead);
    if (consentText) await saveSmsConsent(org, existing.id, lead, consentText, phone, via.where);
    await note.set({
      kind: 'note', by: via.by, byName: via.name, at: now,
      text: `${web ? 'Asked for a quote again on the website.' : `Came in again from ${via.name}.`}\n${details}`.slice(0, 2000),
    });
    // HighLevel works its own leads: no call-back task here.
    const callBack = via.tag === HL_VIA.tag ? {} : { followUpAt: Timestamp.now(), nextStep: web ? 'Call back: new website request' : 'Call back: new request' };
    await existing.ref.update({
      ...callBack, updatedAt: now, updatedBy: 'web',
      ...(consentText ? { smsOk: true } : {}),
    });
    await linkSubscriber(org, email, existing.id).catch((e) => logger.warn('link subscriber failed', String(e)));
    return { id: existing.id, existing: true };
  }

  const o = (await db.doc(`orgs/${org}`).get()).data() || {};
  const owner = o.ownerUid || '';
  const ownerName = owner ? ((await db.doc(`orgs/${org}/members/${owner}`).get()).get('name') || '') : '';
  await ref.set({
    id, first, last, phone, email, address: street,
    city: [city, [state, zip].filter(Boolean).join(' ')].filter(Boolean).join(', '),
    notes: details.slice(0, 2000), source: leadChannel(lead, via.tag === HL_VIA.tag), lat: null, lng: null, houseId: '', stage: 'lead',
    tags: [...new Set([via.tag, ...(web || !Array.isArray(lead.tags) ? [] : lead.tags.map((t) => s(t, 40)).filter(Boolean))])].slice(0, 20),
    emailOk: true, smsOk: !!consentText, apptAt: null, lastContactAt: null,
    ...(via.tag === HL_VIA.tag ? { nextStep: '', followUpAt: null } : { nextStep: `Call new ${via.kind}`, followUpAt: Timestamp.now() }),
    ownerId: owner, ownerName, updatedBy: 'web', updatedAt: now, createdAt: now,
  });
  await saveAdClick(org, id, lead);
  if (consentText) await saveSmsConsent(org, id, lead, consentText, phone, via.where);
  await ref.collection('activity').add({
    kind: 'note', by: via.by, byName: via.name, at: now,
    text: web ? `Requested a quote on example.com (${source}).` : `Came in from ${via.name} (${source}).`,
  });
  await linkSubscriber(org, email, id).catch((e) => logger.warn('link subscriber failed', String(e)));
  const managers = (await db.collection(`orgs/${org}/members`).get()).docs
    .filter((d) => d.get('active') !== false && hasRole(d.data(), 'owner', 'manager', 'closer')).map((d) => d.id);
  await send(managers, 'appointments', {
    title: `New ${via.kind}`,
    body: `${[first, last].filter(Boolean).join(' ') || 'Someone'}${city ? ` in ${city}` : ''} asked for a quote. Call them.`,
    data: { kind: 'customer', customerId: id },
  });
  // The day-0 follow-up (text and/or email) right away. Never fails the
  // intake: the hourly run sends anything that did not go.
  if (!via.quiet) await followUpNow(org, id);
  return { id, created: true };
}

/**
 * The record of a website lead's text consent: the words they saw, when, and
 * the number. Server only (no client rule), like adClicks. The first consent
 * is kept; a later form does not restart the series.
 */
async function saveSmsConsent(org, customerId, lead, text, phone, where = 'example.com') {
  const ref = db.doc(`orgs/${org}/smsConsent/${customerId}`);
  if ((await ref.get()).exists) return;
  await ref.set({
    customerId, text, phone, source: where,
    formId: String(lead.id || '').slice(0, 60),
    at: Timestamp.fromMillis(Number(lead.submittedAt) || Date.now()),
  });
}

// ------------------------------------------------------------------ lead follow-up
//
// Every website lead gets an automatic follow-up the manager writes in the
// app (Automations > New lead follow-up): a list of steps, each a text or an
// email, sent N days after the lead came in. Stored at
// automations/settings.leadFollowUp { on, textsOn, steps: [{ id, day,
// channel, subject, body, on }] }; DEFAULT_FOLLOW_UP until a manager saves.
//
// A step goes out only while the customer is still a website Lead, and:
//   texts:  they checked the text box (smsConsent), smsOk is not off, the
//           manager turned texts on (textsOn: once Twilio approves the
//           number), and it is 8 AM to 8 PM Mountain.
//   emails: they gave an email and have not unsubscribed. Sent as marketing
//           (unsubscribe link and mailing address).
// It all stops when they reply to a text (a person takes over), when a rep
// pauses it on the customer (followUps/{id}.paused), or when they leave Lead.
// A step more than two days late is skipped, so old leads never get a burst.
// Each step goes once per lead (automationLog <stepId>_<customerId>; the
// first texts keep the old leadText0..3 ids so nobody gets one twice).

export const DEFAULT_FOLLOW_UP = [
  { id: 'leadText0', day: 0, channel: 'text', on: true, subject: '',
    body: "Hi {first}, this is {company}. Thanks for your quote request! We'll call you shortly to set up your free quote. Questions? Just reply to this text." },
  { id: 'leadEmail0', day: 0, channel: 'email', on: true, subject: 'Your free quote from {company}',
    body: "Hi {first},\n\nThanks for requesting a free quote from {company}! We'll call you shortly to set up a time to come by, take a look, and give you an exact price. No obligation.\n\n" +
      `Questions before then? Just reply to this email or call {office}.\n\n{company}` },
  // Texts are for the personal moments (the form, on our way, bins out);
  // the rest of the series is email (2026-11-19).
  { id: 'leadText1', day: 1, channel: 'email', on: true, subject: 'When can we come by?',
    body: "Hi {first},\n\nFollowing up on your quote request. When is a good day for us to come by and take a look? It takes about 20 minutes and you get an exact price on the spot.\n\n" +
      `Just reply with a day and time that works, or call {office}.\n\n{company}` },
  { id: 'leadText2', day: 3, channel: 'email', on: true, subject: 'Pricing for your project',
    body: "Hi {first},\n\nEvery home is different, so we give you an exact price after a quick look.\n\n" +
      `Reply to this email or call {office} and we will get you an exact price for your home.\n\n{company}` },
  { id: 'leadEmail1', day: 4, channel: 'email', on: true, subject: 'What your home could look like',
    body: "Hi {first},\n\nHere is some of our recent work:\n\n[link to your photos]\n\n" +
      `Want your exact price? Reply to this email or call {office}.\n\n{company}` },
  { id: 'leadText3', day: 7, channel: 'email', on: true, subject: 'Whenever you are ready',
    body: "Hi {first},\n\nLast note from us about your quote request. If now isn't the right time, no problem at all.\n\n" +
      `Whenever you're ready, just reply to this email or call {office}.\n\n{company}` },
];

/** The follow-up settings with defaults filled in and bad steps dropped. */
export function followUpConfig(s = {}) {
  const f = s.leadFollowUp && typeof s.leadFollowUp === 'object' ? s.leadFollowUp : null;
  const raw = Array.isArray(f?.steps) ? f.steps : DEFAULT_FOLLOW_UP;
  const steps = raw.slice(0, 20).map((x, i) => ({
    id: /^[\w-]{1,40}$/.test(String(x?.id || '')) ? String(x.id) : `step${i}`,
    day: Math.min(60, Math.max(0, Math.round(Number(x?.day) || 0))),
    channel: x?.channel === 'email' ? 'email' : 'text',
    on: x?.on !== false,
    subject: String(x?.subject || '').slice(0, 200),
    body: String(x?.body || '').slice(0, x?.channel === 'email' ? 20000 : 600),
  })).filter((x) => x.body.trim() && (x.channel === 'text' || x.subject.trim()));
  return {
    on: f ? f.on !== false : true,
    // The texts switch (off until the number is approved). Unsaved: on once
    // texting is connected, for the one text when they fill in the form.
    textsOn: f ? f.textsOn === true : (s.leadTexts?.on === true || !!s.textingConnectedAt),
    steps,
  };
}

/**
 * Every text says who it is from and how to stop, whatever the manager
 * wrote: the company name up front if it is missing, and "Reply STOP to opt
 * out." at the end if STOP is not mentioned.
 */
export function finishText(body, company) {
  let t = String(body || '').trim();
  if (company && !t.toLowerCase().includes(company.toLowerCase())) t = `${company}: ${t}`;
  if (!/\bstop\b/i.test(t)) t = `${t} Reply STOP to opt out.`;
  return t;
}

// Business hours (2026-11-20: "communications only go out during
// business hours"): every automated text and email waits for them. Monday
// to Saturday, 8 AM up to 6 PM, company time (COMPANY_TZ). Messages a person sends by hand
// go when they send them.
export const BUSINESS_HOURS = { start: 8, end: 18, days: [1, 2, 3, 4, 5, 6], label: 'Mon-Sat 8 AM to 6 PM' };

/** The day of [t] (company time) has business hours. */
export function isBusinessDay(t) {
  const wd = new Intl.DateTimeFormat('en-US', { timeZone: TZ, weekday: 'short' }).format(new Date(t));
  return BUSINESS_HOURS.days.includes(['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'].indexOf(wd));
}

/** Inside business hours (see BUSINESS_HOURS). */
export function inTextHours(now) {
  // Emulator smoke tests only (a demo- project): run as if open, whatever the clock says.
  if (process.env.PORCHLIGHT_TEST_OPEN === '1' && String(process.env.GCLOUD_PROJECT || '').startsWith('demo-')) return true;
  const parts = new Intl.DateTimeFormat('en-US', { timeZone: TZ, hour: 'numeric', hourCycle: 'h23', weekday: 'short' }).formatToParts(new Date(now));
  const h = Number(parts.find((p) => p.type === 'hour')?.value);
  const wd = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'].indexOf(parts.find((p) => p.type === 'weekday')?.value);
  return BUSINESS_HOURS.days.includes(wd) && h >= BUSINESS_HOURS.start && h < BUSINESS_HOURS.end;
}

/** Steps due at [now] for a lead that came in at [since]: due, and not more than two days late. */
export function dueSteps(steps, since, now) {
  if (!since || now < since) return [];
  return steps.filter((x) => x.on && now >= since + x.day * DAY && now - (since + x.day * DAY) < 2 * DAY);
}

/**
 * One text to one person from the company number, logged where people read
 * it: the Texts inbox (messages) and, with a customer, their timeline.
 * Returns true if sent; throws texting-not-set-up, or Twilio's error (21610
 * means they replied STOP, and then smsOk goes off).
 */
async function textOut(org, { customerId = '', phone, body, by = 'auto', byName = 'Automation', hl = false, purpose = 'info', now = false }) {
  const to = e164(phone);
  if (!to) return false;
  if (!hl && await customerIsHighLevel(org, customerId)) return false;
  // Outside business hours nothing goes to a customer, whoever sent it: it
  // waits for the next run inside them (2026-11-22). [now]: a reply
  // typed into a text conversation, or the crew's "on our way".
  if (!now && !inTextHours(Date.now())) {
    await db.collection(`orgs/${org}/pendingTexts`).add({
      generic: true, customerId, phone: to, body: String(body || '').slice(0, 1600), hl, purpose, by, byName, at: FieldValue.serverTimestamp(),
    });
    return 'queued';
  }
  let out;
  try {
    out = await twilioSend(org, to, body, customerId, { purpose, auto: by === 'auto' });
    // Log what actually went (company name added, opt-out line once).
    body = out.sentBody || body;
  } catch (e) {
    if (e.code === 21610) await setOptOut(org, to, true);
    if (e.code === 21610 && customerId) {
      await db.doc(`orgs/${org}/customers/${customerId}`).update({ smsOk: false, updatedAt: FieldValue.serverTimestamp(), updatedBy: 'auto' });
      await db.collection(`orgs/${org}/customers/${customerId}/activity`).add({
        kind: 'note', by: 'auto', byName: 'Automation', at: FieldValue.serverTimestamp(), text: 'Opted out of texts (replied STOP).',
      });
    }
    throw e;
  }
  await db.collection(`orgs/${org}/messages`).add({
    channel: 'sms', phone: to, customerId, dir: 'out', body, by, byName, sid: out.sid || '', read: true, at: FieldValue.serverTimestamp(),
  });
  await noteChannel('sms');
  if (customerId) {
    await db.collection(`orgs/${org}/customers/${customerId}/activity`).add({
      kind: 'text', channel: 'sms', by, byName, at: FieldValue.serverTimestamp(), text: body.slice(0, 2000),
    });
    await db.doc(`orgs/${org}/customers/${customerId}`).update({ lastContactAt: FieldValue.serverTimestamp() });
  }
  return true;
}

/** Sends every follow-up step due for one customer. Returns the ids sent. */
async function followUpStep(org, id, c, now, company, cfg, office = OFFICE_FALLBACK) {
  if (!cfg.on || !c || c.stage !== 'lead' || !['web', 'meta', 'google'].includes(c.source) || isHighLevel(c)) return [];
  const fu = (await db.doc(`orgs/${org}/followUps/${id}`).get()).data() || {};
  if (fu.paused === true || fu.stoppedAt) return [];
  const due = dueSteps(cfg.steps, ms(c.createdAt), now);
  if (!due.length) return [];
  const consent = due.some((x) => x.channel === 'text') ? await hasCheckboxConsent(org, e164(c.phone), id) : false;
  const sent = [];
  for (const x of due) {
    const vars = { company, first: firstName(c.first) || 'there', office };
    if (x.channel === 'text') {
      if (!cfg.textsOn || !consent || c.smsOk === false || !inTextHours(now) || !e164(c.phone)) continue;
      const body = finishText(merge(x.body, c, vars), company);
      try {
        if (await once(org, `${x.id}_${id}`, () => textOut(org, { customerId: id, phone: c.phone, body }))) sent.push(x.id);
      } catch (e) {
        logger.warn('follow-up text failed', { org, id, step: x.id, err: String(e.message || e) });
      }
    } else {
      if (!c.email || !/@/.test(c.email) || c.emailOk === false) continue;
      try {
        if (await once(org, `${x.id}_${id}`, () => emailCustomer(org, id, c, {
          subject: merge(x.subject, c, vars), body: merge(x.body, c, vars), marketing: true, company,
        }))) sent.push(x.id);
      } catch (e) {
        logger.warn('follow-up email failed', { org, id, step: x.id, err: String(e.message || e) });
      }
    }
  }
  return sent;
}

/** The day-0 steps, straight from the intake. Never fails the intake. */
async function followUpNow(org, id) {
  try {
    const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
    const c = (await db.doc(`orgs/${org}/customers/${id}`).get()).data();
    const { company, phone } = await companyInfo(org);
    return await followUpStep(org, id, c, Date.now(), company, followUpConfig(s), phone);
  } catch (e) {
    logger.warn('first follow-up failed', { org, id, err: String(e.message || e) });
    return [];
  }
}

// ------------------------------------------------------------------ Meta Conversions API
//
// SETUP: optional. A Meta dataset (pixel) and a Conversions API access
// token from Events Manager, in Firestore private/meta
// { pixelId, accessToken, enabled: true }. Free, about 30 minutes.
// SERVICES.md#meta-conversions-api.
//
// Website leads carry the Meta ad click (fbclid / _fbc, _fbp cookie). Kept at
// orgs/{org}/adClicks/{customerId}, which no client can read. When one of
// those customers moves down the pipeline, Meta hears about it, so ads can
// optimize for appointments and sales instead of form fills:
//   appointment -> Schedule, quoted -> Quoted, sold -> Purchase (with the
//   approved amount), installed -> Installed.
// Door-knock customers have no ad click and are never sent; tagging a
// customer "No ads" is the opt-out. Contact details go hashed (SHA-256), as
// Meta requires. Config, no client access:
//   private/meta { accessToken, pixelId?, testEventCode?, enabled? }
// Nothing is sent unless private/meta.enabled is true.

const META_PIXEL = ''; // your dataset (pixel) ID, or private/meta.pixelId
const META_EVENTS = { appointment: 'Schedule', quoted: 'Quoted', sold: 'Purchase', installed: 'Installed' };

/** The ad click behind a website lead. A later form keeps the first click. */
async function saveAdClick(org, customerId, lead) {
  const s = (v, n) => String(v ?? '').trim().slice(0, n);
  const fbclid = s(lead.fbclid, 200);
  const at = Number(lead.submittedAt) || Date.now();
  const click = {
    fbc: s(lead.fbc, 200) || (fbclid ? `fb.1.${at}.${fbclid}` : ''),
    fbp: s(lead.fbp, 200),
    userAgent: s(lead.userAgent, 400),
    utmSource: s(lead.utmSource, 60),
    utmCampaign: s(lead.utmCampaign, 80),
  };
  const ref = db.doc(`orgs/${org}/adClicks/${customerId}`);
  const have = (await ref.get()).data() || {};
  await ref.set({
    ...click,
    // Keep values we already had over blanks from a later, organic visit.
    ...Object.fromEntries(Object.entries(have).filter(([k, v]) => v && k in click)),
    customerId, updatedAt: FieldValue.serverTimestamp(), ...(have.createdAt ? {} : { createdAt: FieldValue.serverTimestamp() }),
  });
}

const sha = (v) => createHash('sha256').update(v).digest('hex');

/**
 * Meta's user_data from a customer and their ad click, hashed as Meta requires.
 * No phone number: numbers collected for texting are never shared with Meta
 * (the privacy policy, and the toll-free SMS registration depends on it).
 */
export function metaUserData(c, click, customerId) {
  const low = (v) => String(v || '').trim().toLowerCase();
  const h = (v) => (v ? [sha(v)] : undefined);
  // The app keeps "City, ST 84070" in one field.
  const [cityPart = '', rest = ''] = String(c.city || '').split(',');
  const st = (rest.match(/\b([A-Za-z]{2})\b/) || [])[1] || '';
  const zip = (String(c.city || '').match(/\b(\d{5})\b/) || [])[1] || '';
  const u = {
    em: low(c.email).includes('@') ? h(low(c.email)) : undefined,
    fn: h(low(c.first).replace(/[^a-z]/g, '')),
    ln: h(low(c.last).replace(/[^a-z]/g, '')),
    ct: h(low(cityPart).replace(/[^a-z]/g, '')),
    st: h(low(st)),
    zp: h(zip),
    country: h('us'),
    external_id: h(customerId),
    fbc: click.fbc || undefined,
    fbp: click.fbp || undefined,
    client_user_agent: click.userAgent || undefined,
  };
  return Object.fromEntries(Object.entries(u).filter(([, v]) => v !== undefined && v !== ''));
}

/** What the customer bought: their latest approved quote's total, in dollars. */
async function saleValue(org, customerId) {
  const qs = await db.collection(`orgs/${org}/quotes`).where('customerId', '==', customerId).get();
  const approved = qs.docs.map((d) => d.data()).filter((q) => q.status === 'approved' && boughtOption(q))
    .sort((a, b) => (ms(b.approvedAt) || 0) - (ms(a.approvedAt) || 0));
  const q = approved[0];
  if (!q) return 0;
  const o = boughtOption(q);
  if (!o) return 0;
  return quoteTotals(q, o).total / 100;
}

export const metaPipeline = onDocumentUpdated('orgs/{org}/customers/{id}', async (event) => {
  const before = event.data.before.data(), c = event.data.after.data();
  if (!c) return;
  // Opt-out (privacy policy): tag the customer "No ads". Nothing more goes to
  // Meta and the stored ad identifiers are deleted.
  const noAds = (d) => (d?.tags || []).some((t) => String(t).toLowerCase() === 'no ads');
  if (noAds(c)) {
    if (!noAds(before)) await db.doc(`orgs/${event.params.org}/adClicks/${event.params.id}`).delete().catch(() => {});
    return;
  }
  if (before?.stage === c.stage) return;
  const name = META_EVENTS[c.stage];
  if (!name) return;
  const { org, id } = event.params;
  const click = (await db.doc(`orgs/${org}/adClicks/${id}`).get()).data();
  if (!click) return; // not from the website: never sent
  const cfg = (await db.doc('private/meta').get()).data() || {};
  if (cfg.enabled !== true) return; // the pipeline is not connected to Meta
  if (!cfg.accessToken) return void logger.info('metaPipeline: private/meta.accessToken not set; skipped', { org, id, name });
  if (!String(cfg.pixelId || META_PIXEL)) return void logger.info('metaPipeline: private/meta.pixelId not set; skipped', { org, id, name });
  // Once per customer and stage, even if the stage flips back and forth.
  const mark = db.doc(`orgs/${org}/metaEvents/${id}_${c.stage}`);
  try {
    await mark.create({ name, at: FieldValue.serverTimestamp() });
  } catch {
    return;
  }
  const custom = { lead_event_source: 'Porchlight', event_source: 'crm' };
  if (name === 'Purchase') Object.assign(custom, { currency: 'USD', value: await saleValue(org, id) });
  const body = {
    data: [{
      event_name: name,
      event_time: Math.floor(Date.now() / 1000),
      event_id: `${id}_${c.stage}`,
      action_source: 'system_generated',
      user_data: metaUserData(c, click, id),
      custom_data: custom,
    }],
    ...(cfg.testEventCode ? { test_event_code: String(cfg.testEventCode) } : {}),
  };
  const pixel = String(cfg.pixelId || META_PIXEL);
  try {
    const r = await fetch(`https://graph.facebook.com/v21.0/${pixel}/events?access_token=${encodeURIComponent(cfg.accessToken)}`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
      signal: AbortSignal.timeout(15000),
    });
    const j = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(j.error?.message || `HTTP ${r.status}`);
    await mark.set({ sent: true, value: custom.value ?? null, fbtrace: j.fbtrace_id || '' }, { merge: true });
    logger.info('metaPipeline sent', { org, id, name, received: j.events_received });
  } catch (e) {
    // Let a later stage change retry this one.
    await mark.delete().catch(() => {});
    logger.error('metaPipeline failed', { org, id, name, err: String(e.message || e) });
  }
});

export const webLead = onRequest({ cors: false }, async (req, res) => {
  if (req.method !== 'POST') return void res.status(405).end();
  const cfg = (await db.doc('private/webLeads').get()).data() || {};
  const got = Buffer.from(String(req.get('x-lead-key') || ''));
  const want = Buffer.from(String(cfg.key || ''));
  if (!cfg.key || !cfg.org || got.length !== want.length || !timingSafeEqual(got, want)) {
    return void res.status(403).json({ error: 'forbidden' });
  }
  try {
    res.json(await intakeWebLead(cfg.org, req.body || {}));
  } catch (e) {
    logger.error('webLead failed', e);
    res.status(400).json({ error: String(e.message || e) });
  }
});

// ------------------------------------------------------------------ mailing list
//
// Email-only signups from example.com (the $100 offer pop-up, the
// visualizer download). They live in orgs/{org}/subscribers, apart from
// customers, so they never enter the pipeline. One per address: website
// signups use sub_<hash of the address>; ones a manager adds by hand use
// sub_<random>, and every lookup goes by the email field. Campaigns can go to
// them, and their unsubscribe link (/u, id starts with sub_) marks them
// unsubscribed. Same shared key as webLead.

const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const subIdFor = (email) => `sub_${createHash('sha256').update(email).digest('hex').slice(0, 24)}`;

async function subscriberByEmail(org, email) {
  return (await db.collection(`orgs/${org}/subscribers`).where('email', '==', email).limit(1).get()).docs[0] || null;
}

/** A website lead or a customer with this email: tie the subscriber to them. */
async function linkSubscriber(org, email, customerId) {
  if (!email || !customerId) return;
  const sub = await subscriberByEmail(org, email);
  if (!sub || sub.get('customerId') === customerId) return;
  await sub.ref.update({ customerId, updatedAt: FieldValue.serverTimestamp() });
  const since = sub.get('createdAt')?.toDate?.();
  await db.collection(`orgs/${org}/customers/${customerId}/activity`).add({
    kind: 'note', by: 'web', byName: 'Website', at: FieldValue.serverTimestamp(),
    text: `On the mailing list${since ? ` since ${since.toLocaleDateString('en-US', { timeZone: TZ })}` : ''}` +
      `${sub.get('code') ? ` (offer code ${sub.get('code')})` : ''}.`,
  });
}

/** Turns a website email signup into a subscriber. Exported for the smoke test. */
export async function intakeSubscriber(org, sub) {
  const s = (v, n) => String(v ?? '').trim().slice(0, n);
  const email = s(sub.email, 160).toLowerCase();
  if (!EMAIL_RE.test(email)) throw new Error('email missing');
  const source = s(sub.source, 60) || 'website';
  const code = s(sub.code, 20).toUpperCase();
  const now = FieldValue.serverTimestamp();
  const cust = (await db.collection(`orgs/${org}/customers`).where('email', '==', email).limit(1).get()).docs[0] || null;

  const prev = await subscriberByEmail(org, email);
  if (prev) {
    // Signing up again means they want the emails: re-subscribe them.
    await prev.ref.update({
      status: 'subscribed', lastSignupAt: now, updatedAt: now,
      ...(code && !prev.get('code') ? { code } : {}),
      ...(cust && !prev.get('customerId') ? { customerId: cust.id } : {}),
    });
    if (cust && cust.get('emailOk') === false) await cust.ref.update({ emailOk: true, updatedAt: now, updatedBy: 'web' });
    return { id: prev.id, existing: true };
  }

  const id = subIdFor(email);
  await db.doc(`orgs/${org}/subscribers/${id}`).set({
    id, email, source, code, status: 'subscribed', customerId: cust?.id || '', note: '',
    createdAt: now, updatedAt: now, lastSignupAt: now, welcomeSentAt: null, emails: 0,
  });
  if (cust) await linkSubscriber(org, email, cust.id);
  // Welcome email with the code, right away. The hourly automation run
  // retries it if mail is not set up or this fails.
  try {
    if (inTextHours(Date.now())) await welcomeSubscriber(org, id);
  } catch (e) {
    logger.warn('welcome email failed', { org, id, err: String(e.message || e) });
  }
  return { id, created: true };
}

/**
 * Sends one marketing email to one subscriber: unsubscribe link, mailing
 * address, skipped if they unsubscribed or their customer record did.
 */
async function emailSubscriber(org, id, sub, { subject, body, company }) {
  if (!sub?.email || !EMAIL_RE.test(sub.email) || sub.status === 'unsubscribed') return false;
  const { postalAddress, phone, logoUrl, brand } = await companyInfo(org);
  if (!postalAddress) throw new HttpsError('failed-precondition', 'postal-address-missing');
  const { transport, from, secret } = await mailer(org);
  const unsub = unsubUrl(secret, org, id);
  const footer = `${esc(company)} · ${esc(postalAddress)}${phone ? ` · ${esc(phone)}` : ''} · <a href="${unsub}" style="color:#8A94A3">Unsubscribe</a>`;
  await transport.sendMail({
    from, to: sub.email, subject, text: `${body}\n\nUnsubscribe: ${unsub}`,
    html: emailHtml(body, footer, logoUrl, brand),
    headers: { 'List-Unsubscribe': `<${unsub}>`, 'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click' },
  });
  await db.doc(`orgs/${org}/subscribers/${id}`).update({ lastEmailAt: FieldValue.serverTimestamp(), emails: FieldValue.increment(1) });
  return true;
}

/** The subscriberWelcome automation for one subscriber, once ever. */
async function welcomeSubscriber(org, id) {
  const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
  const rule = { ...AUTOMATION_DEFAULTS.subscriberWelcome, ...(s.subscriberWelcome || {}) };
  if (!rule.on) return false;
  const ref = db.doc(`orgs/${org}/subscribers/${id}`);
  const sub = (await ref.get()).data();
  if (!sub || sub.status === 'unsubscribed' || sub.welcomeSentAt) return false;
  const { company } = await companyInfo(org);
  const extra = { company, code: sub.code || '' };
  return once(org, `subscriberWelcome_${id}`, async () => {
    const ok = await emailSubscriber(org, id, sub, {
      subject: merge(rule.subject, {}, extra), body: merge(rule.body, {}, extra), company,
    });
    if (ok) await ref.update({ welcomeSentAt: FieldValue.serverTimestamp() });
  });
}

export const webSubscribe = onRequest({ cors: false }, async (req, res) => {
  if (req.method !== 'POST') return void res.status(405).end();
  const cfg = (await db.doc('private/webLeads').get()).data() || {};
  const got = Buffer.from(String(req.get('x-lead-key') || ''));
  const want = Buffer.from(String(cfg.key || ''));
  if (!cfg.key || !cfg.org || got.length !== want.length || !timingSafeEqual(got, want)) {
    return void res.status(403).json({ error: 'forbidden' });
  }
  try {
    res.json(await intakeSubscriber(cfg.org, req.body || {}));
  } catch (e) {
    logger.error('webSubscribe failed', e);
    res.status(400).json({ error: String(e.message || e) });
  }
});

// ------------------------------------------------------------------ right to cancel
//
// A sale a rep makes in person at the customer's home falls under the FTC
// Cooling-Off Rule (16 CFR 429) and most states' home solicitation laws: the
// (SETUP: check your state's rule; some give more days.)
// buyer may cancel until midnight of the third business day after the sale.
// That holds even when the customer asked for the visit (the rule's
// buyer-initiated exception covers repair and maintenance only). A customer
// who approves from the link with no rep at the house is not covered.
// Quote.homeSale records which it was (missing = true, the safe side); only
// home sales get the Notice of Cancellation by email and on the quote page.
// Business day = any day except Sunday and federal holidays.

/** Y-M-D of [ms] in company time. */
function localYmd(ms) {
  const p = Object.fromEntries(new Intl.DateTimeFormat('en-US', { timeZone: TZ, year: 'numeric', month: 'numeric', day: 'numeric' })
    .formatToParts(new Date(ms)).map((x) => [x.type, Number(x.value)]));
  return [p.year, p.month, p.day];
}

/** Federal holidays of [y] as 'M-D' strings, with Saturday/Sunday observances too (conservative). */
function federalHolidays(y) {
  const nth = (m, wd, n) => { // n-th weekday (0=Sun) of month m (1-12); n=-1 = last
    if (n > 0) { const d = new Date(Date.UTC(y, m - 1, 1)); return 1 + ((wd - d.getUTCDay() + 7) % 7) + (n - 1) * 7; }
    const last = new Date(Date.UTC(y, m, 0)); return last.getUTCDate() - ((last.getUTCDay() - wd + 7) % 7);
  };
  const out = new Set();
  const add = (m, d) => {
    out.add(`${m}-${d}`);
    const wd = new Date(Date.UTC(y, m - 1, d)).getUTCDay();
    const obs = wd === 6 ? new Date(Date.UTC(y, m - 1, d - 1)) : wd === 0 ? new Date(Date.UTC(y, m - 1, d + 1)) : null;
    if (obs) out.add(`${obs.getUTCMonth() + 1}-${obs.getUTCDate()}`);
  };
  add(1, 1); add(1, nth(1, 1, 3)); add(2, nth(2, 1, 3)); add(5, nth(5, 1, -1)); add(6, 19); add(7, 4);
  add(9, nth(9, 1, 1)); add(10, nth(10, 1, 2)); add(11, 11); add(11, nth(11, 4, 4)); add(12, 25);
  return out;
}

/** The last day to cancel a sale made at [ms]: 3 business days later (company dates). */
export function cancelByDate(ms) {
  let [y, m, d] = localYmd(ms);
  let left = 3;
  while (left > 0) {
    const next = new Date(Date.UTC(y, m - 1, d + 1));
    [y, m, d] = [next.getUTCFullYear(), next.getUTCMonth() + 1, next.getUTCDate()];
    if (next.getUTCDay() !== 0 && !federalHolidays(y).has(`${m}-${d}`)) left--;
  }
  return { y, m, d, label: new Date(Date.UTC(y, m - 1, d)).toLocaleDateString('en-US', { timeZone: 'UTC', weekday: 'long', month: 'long', day: 'numeric', year: 'numeric' }) };
}

const dayLabel = (ms) => new Date(ms).toLocaleDateString('en-US', { timeZone: TZ, month: 'long', day: 'numeric', year: 'numeric' });

/** The FTC notice, filled in. Plain text for email; the quote page builds its own copy. */
function cancelNotice({ company, address, email, saleMs }) {
  const by = cancelByDate(saleMs).label;
  return `YOUR RIGHT TO CANCEL
You, the buyer, may cancel this transaction at any time prior to midnight of the third business day after the date of this transaction. See the notice of cancellation below for an explanation of this right.

NOTICE OF CANCELLATION
Date of transaction: ${dayLabel(saleMs)}

You may CANCEL this transaction, without any penalty or obligation, within THREE BUSINESS DAYS from the above date.

If you cancel, any property traded in, any payments made by you under the contract or sale, and any negotiable instrument executed by you will be returned within TEN BUSINESS DAYS following receipt by the seller of your cancellation notice, and any security interest arising out of the transaction will be cancelled.

If you cancel, you must make available to the seller at your residence, in substantially as good condition as when received, any goods delivered to you under this contract or sale, or you may, if you wish, comply with the instructions of the seller regarding the return shipment of the goods at the seller's expense and risk.

If you do make the goods available to the seller and the seller does not pick them up within 20 days of the date of your notice of cancellation, you may retain or dispose of the goods without any further obligation. If you fail to make the goods available to the seller, or if you agree to return the goods to the seller and fail to do so, then you remain liable for performance of all obligations under the contract.

To cancel this transaction, mail or deliver a signed and dated copy of this cancellation notice, or any other written notice, to ${company}, at ${address || '(address on request: ' + email + ')'}, not later than midnight of ${by}. You may also email your notice to ${email}.

I HEREBY CANCEL THIS TRANSACTION.

(Date) ____________________   (Buyer's signature) ____________________`;
}

/**
 * The deposit invoice for an approved quote, made once (id dep-<quote>), so
 * the customer can pay right after approving. Returns its customer link, or
 * '' when the quote takes no deposit. Same numbers as Invoice.fromQuote.
 */
async function ensureDepositInvoice(org, quoteId, q) {
  const o = boughtOption(q);
  if (!o || !hasDeposit(q)) return '';
  const t = quoteTotals(q, o);
  if (t.deposit < 50) return '';
  const id = `dep-${quoteId}`;
  const ref = db.doc(`orgs/${org}/invoices/${id}`);
  const link = (tok) => `${PUBLIC_BASE}/i?o=${org}&id=${id}&t=${tok}`;
  const have = await ref.get();
  if (have.exists) return have.get('status') === 'void' ? '' : link(have.get('token'));
  const token = randomBytes(18).toString('base64url');
  const d = new Date();
  const ymd = `${String(d.getFullYear()).slice(2)}${String(d.getMonth() + 1).padStart(2, '0')}${String(d.getDate()).padStart(2, '0')}`;
  const what = `${depositLabel(q)} · ${o.name || 'Option'}`;
  const now = FieldValue.serverTimestamp();
  try {
    await ref.create({
      id, number: `INV-${ymd}-${randomBytes(2).toString('hex').toUpperCase()}`,
      customerId: q.customerId || '', customerName: q.customerName || '', quoteId,
      ownerId: q.ownerId || 'system', ownerName: q.ownerName || '', token, title: what, message: '',
      status: 'sent', lines: [{ name: what, description: `Quote ${q.number}`, unit: 'flat', qty: 1, rate: t.deposit }],
      discount: 0, taxPct: 0, payments: [], total: t.deposit, paid: 0,
      dueAt: Timestamp.now(), sentAt: now, paidAt: null, createdAt: now, updatedAt: now, updatedBy: 'system',
    });
  } catch (e) {
    // Made a moment ago by the other path (approval page vs trigger).
    const again = await ref.get();
    if (!again.exists) throw e;
    return link(again.get('token'));
  }
  if (q.customerId) {
    await db.doc(`orgs/${org}/customers/${q.customerId}/activity/deposit-${quoteId}`).set({
      kind: 'note', by: 'system', byName: 'Porchlight', at: now,
      text: `Deposit invoice for ${usd(t.deposit)} sent with the approval`,
    });
  }
  return link(token);
}

/**
 * Every approval, from the quote page or handed-over phone: confirmation,
 * plus the Notice of Cancellation when it was sold in person at the home.
 */
export const quoteApproved = onDocumentUpdated('orgs/{org}/quotes/{id}', async (event) => {
  const before = event.data.before.data(), q = event.data.after.data();
  if (before.status === 'approved' || q.status !== 'approved') return;
  const { org, id } = event.params;
  let payLink = '';
  try {
    payLink = await ensureDepositInvoice(org, id, q);
  } catch (e) {
    logger.error('quoteApproved: deposit invoice failed', { org, id, err: String(e) });
  }
  try {
    await enrollSeasonal(org, q);
  } catch (e) {
    logger.error('quoteApproved: seasonal list failed', { org, id, err: String(e) });
  }
  const c = q.customerId ? (await db.doc(`orgs/${org}/customers/${q.customerId}`).get()).data() : null;
  if (!c?.email || !/@/.test(c.email)) {
    logger.info('quoteApproved: no customer email; rep must hand over the paper notice', { org, id });
    return;
  }
  const { company, postalAddress } = await companyInfo(org);
  const o = boughtOption(q) || { lines: [] };
  const { addons, ids } = addonInfo(q);
  const t = quoteTotals(q, o);
  const plus = ids.length ? ` + ${ids.map((i) => addons[i].name).join(', ')}` : '';
  const saleMs = ms(q.approvedAt) || Date.now();
  // Only in-person sales at the home carry the right to cancel.
  const home = q.homeSale !== false;
  const support = (await db.doc('private/email').get()).get('user') || 'support@example.com';
  // One next step, up top. After the deposit the customer lands on the agreement.
  const body = `Hi ${c.first || 'there'},

Thank you! You approved ${o.name || 'your option'}${plus} for ${usd(t.total)}.${payLink ? `

Next step: pay your ${usd(t.deposit)} deposit to hold your install date. Bank transfer has no fee.

${payLink}

Right after, we will schedule your install.` : `

We will be in touch to schedule your install.`}

${company}

Your approved quote (${q.number}${q.signedName ? `, signed by ${q.signedName}` : ''} on ${dayLabel(saleMs)}): ${PUBLIC_BASE}/q?o=${org}&id=${id}&t=${q.token}${home ? `

----------

${cancelNotice({ company, address: postalAddress, email: support, saleMs })}` : ''}`;
  try {
    await once(org, `approvedNotice_${id}`, () => emailCustomer(org, q.customerId, c, {
      subject: `Your ${company} order`, body, marketing: false, company, hl: true,
    }));
  } catch (e) {
    logger.error('quoteApproved: notice email failed', { org, id, err: String(e) });
  }
});

// ------------------------------------------------------------------ installs

/** Tells the crew when they are put on an install (new job or added later). */
export const jobAssigned = onDocumentWritten('orgs/{org}/jobs/{id}', async (event) => {
  const before = event.data?.before?.data(), after = event.data?.after?.data();
  if (!after || after.status !== 'scheduled') return;
  const moved = before && ms(before.startAt) !== ms(after.startAt);
  const added = (after.crew || []).filter((u) => !(before?.crew || []).includes(u));
  const who = moved ? after.crew || [] : added;
  if (!who.length) return;
  const what = after.kind === 'takedown' ? 'take-down' : 'install';
  await send(who, 'appointments', {
    title: moved ? `${what === 'install' ? 'Install' : 'Take-down'} moved` : `New ${what}`,
    body: `${after.customerName || 'A customer'}, ${fmtTime(after.startAt.toDate())} ${after.startAt.toDate().toLocaleDateString('en-US', { timeZone: TZ, weekday: 'short', month: 'short', day: 'numeric' })}${after.address ? ` at ${after.address}` : ''}.`,
    data: { kind: 'customer', customerId: after.customerId || '' },
  }, [after.updatedBy]);
});

const fmtInstallDate = (t) => new Date(ms(t)).toLocaleDateString('en-US', { timeZone: TZ, weekday: 'long', month: 'long', day: 'numeric' });

/**
 * The install-booked notice for one install job, each part once per date (a
 * new date sends again). Texts go through the filter; outside texting hours
 * the text waits in pendingTexts for the hourly run. Returns what went.
 */
export async function sendInstallBooked(org, jobId, j, { manual = false, by = 'system', byName = 'Porchlight', now = Date.now() } = {}) {
  if (!j || j.kind === 'takedown' || j.status !== 'scheduled' || !j.customerId || !ms(j.startAt)) return { sent: [] };
  const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
  const r = ruleOf(s, 'installBooked');
  if (!r.on && !manual) return { sent: [] };
  const c = (await db.doc(`orgs/${org}/customers/${j.customerId}`).get()).data();
  if (!c) return { sent: [] };
  const { company, phone } = await companyInfo(org);
  const extra = { company, phone, date: fmtInstallDate(j.startAt), first: firstName(c.first) || 'there' };
  const key = `installBooked_${jobId}_${ms(j.startAt)}`;
  const run = async (k, fn) => (manual ? (await fn(), true) : once(org, k, fn));
  const sent = [];
  const textable = await canText(org, j.customerId, c);
  // Email first: a text only when there is no email to send.
  if (textable && (r.channel !== 'email' || !c.email)) {
    const body = finishText(merge(r.text, c, extra), company);
    if (inTextHours(now)) {
      if (await run(`${key}_text`, () => textOut(org, { customerId: j.customerId, phone: c.phone, body, by: manual ? by : 'auto', byName: manual ? byName : 'Automation', hl: true }))) sent.push('text');
    } else if (!manual) {
      await db.doc(`orgs/${org}/pendingTexts/${key}_text`).set({ customerId: j.customerId, jobId, start: j.startAt, body, at: FieldValue.serverTimestamp() });
    } else {
      throw new HttpsError('failed-precondition', 'Texts go out in business hours (Mon-Sat 8 AM to 6 PM). It was not texted; send it again then, or it goes by email if they have one.');
    }
  }
  if ((r.channel !== 'text' || !textable) && c.email) {
    const words = textable ? merge(r.body, c, extra) : await withTextInvite(org, j.customerId, merge(r.body, c, extra));
    if (await run(key, () => emailCustomer(org, j.customerId, c, {
      subject: merge(r.subject, c, extra),
      body: words,
      marketing: false, company, hl: true,
      by: manual ? by : 'system', byName,
    }))) sent.push('email');
  }
  if (manual && sent.length) {
    await db.collection(`orgs/${org}/customers/${j.customerId}/activity`).add({
      kind: 'note', by, byName, at: FieldValue.serverTimestamp(), text: `Install-date notice for ${extra.date} sent by ${sent.join(' and ')}`,
    });
  }
  return { sent, textable, email: !!c.email };
}

/** How long an install notice waits, so a booking can be fixed first (2026-11-18). */
/**
 * Email first (2026-11-19): texts are for the personal moments (the
 * lead form, on our way, bins out). These go by email whatever the saved
 * channel says; a text only when there is no email on file.
 */
export const EMAIL_FIRST = ['installBooked', 'balanceInvoice', 'seasonInvoice', 'quoteFollowUp', 'quoteThanks', 'invoiceReminder'];
export function ruleOf(s, key) {
  const r = { ...AUTOMATION_DEFAULTS[key], ...(s?.[key] || {}) };
  if (EMAIL_FIRST.includes(key)) r.channel = 'email';
  return r;
}

export const INSTALL_NOTICE_DELAY_MS = 5 * 60 * 1000;

/**
 * An install booked or moved: the customer hears the date 5 minutes later
 * (orgs/{org}/pendingNotices/{jobId}). Any change to the install in those
 * minutes starts the wait again; sendPendingNotices sends whatever the
 * install says then, or nothing if it is gone or cancelled.
 */
export const installBookedNotice = onDocumentWritten('orgs/{org}/jobs/{id}', async (event) => {
  const before = event.data?.before?.data(), after = event.data?.after?.data();
  const ref = db.doc(`orgs/${event.params.org}/pendingNotices/${event.params.id}`);
  if (!after || after.status !== 'scheduled' || after.kind === 'takedown') {
    // Deleted, done or a take-down while waiting: nothing to send.
    if ((await ref.get()).exists) await ref.delete();
    return;
  }
  const waiting = (await ref.get()).exists;
  const dateChanged = !before || ms(before.startAt) !== ms(after.startAt) || before.status !== 'scheduled';
  if (!dateChanged && !waiting) return;
  if (ms(after.startAt) < Date.now()) return;
  await ref.set({
    jobId: event.params.id, customerId: after.customerId || '', customerName: after.customerName || '',
    sendAt: Timestamp.fromMillis(Date.now() + INSTALL_NOTICE_DELAY_MS), at: FieldValue.serverTimestamp(),
  });
});

/** Every minute: install notices whose 5 minutes are up go out, from the install as it is now. */
export const sendPendingNotices = onSchedule({ schedule: 'every 1 minutes', timeZone: TZ }, async () => {
  const due = await db.collectionGroup('pendingNotices').where('sendAt', '<=', Timestamp.now()).limit(50).get();
  for (const d of due.docs) {
    const org = d.ref.parent.parent.id;
    const jobId = d.get('jobId');
    // Claim it first, so two runs never send it twice.
    try {
      await db.runTransaction(async (tx) => {
        const x = await tx.get(d.ref);
        if (!x.exists) throw new Error('gone');
        tx.delete(d.ref);
      });
    } catch {
      continue;
    }
    try {
      const j = (await db.doc(`orgs/${org}/jobs/${jobId}`).get()).data();
      if (j && ms(j.startAt) >= Date.now()) await sendInstallBooked(org, jobId, j);
    } catch (e) {
      logger.warn('install-booked notice failed', { org, job: jobId, err: String(e.message || e) });
    }
  }
});

/**
 * "On our way" from a job card: a text in that person's name, from the
 * company number. A personal message (not an automation), so any time of
 * day, but only to customers who agreed to texts on the website.
 */
export const onOurWay = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64), id = str(req.data?.jobId, 64), apptId = str(req.data?.apptId, 64);
  const minutes = Math.round(Number(req.data?.minutes));
  if (!org || (!id && !apptId)) throw new HttpsError('invalid-argument', 'Pick an install or appointment.');
  if (!(minutes >= 1 && minutes <= 240)) throw new HttpsError('invalid-argument', 'Pick how far out you are.');
  const me = await memberOf(org, uid);
  let j;
  if (apptId) {
    // An appointment: the setter or closer on it (or sales), to the customer it is for.
    const a = (await db.doc(`orgs/${org}/appointments/${apptId}`).get()).data();
    if (!a) throw new HttpsError('not-found', 'That appointment is gone.');
    if (!me.sells && a.setterId !== uid && a.closerId !== uid) throw new HttpsError('permission-denied', 'You are not on that appointment.');
    if (!a.customerId) throw new HttpsError('failed-precondition', `That appointment is not linked to a customer. Call them${a.phone ? ` at ${fmtPhone(a.phone)}` : ''} instead.`);
    j = { customerId: a.customerId, phone: a.phone || '' };
  } else {
    j = (await db.doc(`orgs/${org}/jobs/${id}`).get()).data();
    if (!j) throw new HttpsError('not-found', 'That install is gone.');
    if (!me.sells && !(j.crew || []).includes(uid)) throw new HttpsError('permission-denied', 'You are not on that job.');
    // Trainees do not text the customer (crewLevels, lib/crew/crew.dart).
    if (!me.sells && (await db.doc(`orgs/${org}/crewLevels/${uid}`).get()).data()?.level === 'trainee') {
      throw new HttpsError('permission-denied', 'Trainees do not text the customer. Ask your lead to send it.');
    }
  }
  const c = j.customerId ? (await db.doc(`orgs/${org}/customers/${j.customerId}`).get()).data() : null;
  if (!c?.phone && !c?.email) throw new HttpsError('failed-precondition', 'There is no phone number or email for this customer.');
  const { company } = await companyInfo(org);
  const who = String(me.name || '').split(' ')[0] || 'our crew';
  const eta = etaRange(minutes);
  const body = `Hi ${firstName(c.first) || 'there'}, it's ${who} with ${company}. We're on our way and should be there in ${eta.startsWith('about') ? eta : `about ${eta}`}.`;
  // No text opt-in (or they replied STOP): the same words by email, with the
  // link to turn texts on (2026-12-08). Never a text without one.
  const textable = await canText(org, j.customerId, c) && !(await db.doc(`orgs/${org}/smsOptOuts/${e164(c.phone)}`).get()).exists;
  if (!textable) {
    if (!c.email) {
      throw new HttpsError('failed-precondition', `They have not agreed to texts and there is no email on file. Call them${j.phone || c.phone ? ` at ${fmtPhone(j.phone || c.phone)}` : ''} instead.`);
    }
    await emailCustomer(org, j.customerId, c, {
      subject: `${company} is on the way`, body: await withTextInvite(org, j.customerId, `${body}

Thank you!
${company}`),
      marketing: false, company, hl: true, by: uid, byName: me.name || '', now: true,
    });
    return { sent: true, via: 'email' };
  }
  await textOut(org, { customerId: j.customerId, phone: c.phone, body, by: uid, byName: me.name || '', now: true });
  return { sent: true, via: 'text' };
});

/** The install's "Send install-date notice" button. */
export const installNotice = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64), id = str(req.data?.jobId, 64);
  if (!org || !id) throw new HttpsError('invalid-argument', 'Pick an install.');
  const me = await memberOf(org, uid);
  if (!me.sells) throw new HttpsError('permission-denied', 'Only closers and managers send this.');
  const j = (await db.doc(`orgs/${org}/jobs/${id}`).get()).data();
  if (!j || j.status !== 'scheduled' || j.kind === 'takedown') throw new HttpsError('failed-precondition', 'That install is not scheduled.');
  const r = await sendInstallBooked(org, id, j, { manual: true, by: uid, byName: me.name || '' });
  if (!r.sent.length) {
    throw new HttpsError('failed-precondition', r.email === false && !r.textable
      ? 'They have no email and have not agreed to texts. Call them.' : 'Nothing went out. Check their email and phone.');
  }
  return r;
});

/**
 * A job marked done. An install moves the customer to Installed (crew may not
 * edit customers). A seasonal install also asks for the take-down to be
 * scheduled and sends the invoice; a take-down closes out the season.
 */
export const jobDone = onDocumentUpdated('orgs/{org}/jobs/{id}', async (event) => {
  const before = event.data.before.data(), after = event.data.after.data();
  if (before.status === after.status || after.status !== 'done' || !after.customerId) return;
  const { org, id } = event.params;
  const ref = db.doc(`orgs/${org}/customers/${after.customerId}`);
  const c = (await ref.get()).data();
  if (!c) return;
  const now = FieldValue.serverTimestamp();
  const byName = (after.crewNames || []).join(', ') || 'Crew';
  const season = after.season || seasonOf(ms(after.startAt));
  if (after.kind === 'takedown') {
    await ref.collection('activity').add({
      kind: 'note', by: after.updatedBy || 'system', byName, at: now, text: `Take-down done. Done for the ${season} season.`,
    });
    if (c.nextStep === TAKEDOWN_STEP) await ref.update({ nextStep: '', followUpAt: null, updatedAt: now, updatedBy: 'system' });
    return;
  }
  if (c.stage !== 'installed') await ref.update({ stage: 'installed', updatedAt: now, updatedBy: 'system' });
  await ref.collection('activity').add({
    kind: 'stage', by: after.updatedBy || 'system', byName, at: now,
    text: `Install done${c.stage !== 'installed' ? `: ${c.stage} → installed` : ''}`,
  });
  const member = (await db.doc(`orgs/${org}/seasonal/${after.customerId}`).get()).data();
  if (!after.seasonal && member?.active !== true) {
    // A regular install: bill what is left on the quote (or remind us to).
    try {
      await balanceAfterInstall(org, id, after, c);
    } catch (e) {
      logger.error('jobDone: balance invoice failed', { org, id, err: String(e) });
    }
    return;
  }
  try {
    await takedownReminder(org, after, c, season);
  } catch (e) {
    logger.error('jobDone: take-down reminder failed', { org, id, err: String(e) });
  }
  const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
  const rule = ruleOf(s, 'seasonInvoice');
  if (!rule.on) return;
  try {
    await seasonInvoice(org, id, after, c, member, season, rule);
  } catch (e) {
    logger.error('jobDone: seasonal invoice failed', { org, id, err: String(e) });
  }
});

/**
 * What is left to bill on an approved quote: its total less what its live
 * invoices cover (what was paid on each, or its total if more). Same as
 * Sales.unbilled in the app. Null when the quote is not approved.
 */
async function quoteUnbilled(org, quoteId) {
  const q = (await db.doc(`orgs/${org}/quotes/${quoteId}`).get()).data();
  const o = q?.status === 'approved' ? boughtOption(q) : null;
  if (!o) return null;
  const t = quoteTotals(q, o);
  const others = await db.collection(`orgs/${org}/invoices`).where('quoteId', '==', quoteId).get();
  const billed = others.docs.filter((d) => d.get('status') !== 'void')
    .reduce((s, d) => s + Math.max(Number(d.get('paid')) || 0, Number(d.get('total')) || 0), 0);
  return { q, o, total: t.total, billed, amount: Math.max(0, t.total - billed) };
}

/**
 * A regular (not seasonal) install marked done: the balance invoice for the
 * quote it came from is made and sent (Automations > Balance invoice after
 * install). When that is off, or the customer has no email or textable phone,
 * the managers and the rep are told to send it, and it goes on the rep's list.
 */
async function balanceAfterInstall(org, jobId, job, c, now = Date.now()) {
  const cid = job.customerId;
  // The install's own quote, else their newest approved quote with money left.
  let found = job.quoteId ? await quoteUnbilled(org, job.quoteId) : null;
  let quoteId = found ? job.quoteId : '';
  if (!found) {
    const qs = await db.collection(`orgs/${org}/quotes`).where('customerId', '==', cid).get();
    const approved = qs.docs.filter((d) => d.get('status') === 'approved')
      .sort((a, b) => ms(b.get('approvedAt')) - ms(a.get('approvedAt')));
    for (const d of approved) {
      const u = await quoteUnbilled(org, d.id);
      if (u && u.amount >= 50) {
        found = u;
        quoteId = d.id;
        break;
      }
    }
  }
  const cref = db.doc(`orgs/${org}/customers/${cid}`);
  const note = (text) => cref.collection('activity').add({
    kind: 'note', by: 'system', byName: 'Porchlight', at: FieldValue.serverTimestamp(), text,
  });
  if (!found) return null; // no quote: billed some other way
  if (found.amount < 50) {
    await note('Install done. Their quote is already paid or billed in full: no balance invoice needed.');
    return null;
  }
  const who = [c.first, c.last].filter(Boolean).join(' ') || job.customerName || 'A customer';
  const remind = async (why) => {
    await cref.update({
      nextStep: `Send the balance invoice (${usd(found.amount)})`, followUpAt: Timestamp.fromMillis(now),
      updatedAt: FieldValue.serverTimestamp(), updatedBy: 'system',
    });
    const people = await roster(org);
    await send([...people.filter(isManager).map((m) => m.uid), c.ownerId, c.assignedTo], 'reminders', {
      title: `Bill ${who}: ${usd(found.amount)} left`,
      body: `Their install is done. ${why} Open their page and tap Invoice balance.`,
      data: { kind: 'customer', customerId: cid },
    });
    await note(`Install done with ${usd(found.amount)} left on quote ${found.q.number}. ${why}`);
  };
  const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
  const rule = ruleOf(s, 'balanceInvoice');
  if (!rule.on) return remind('Automatic balance invoices are off, so it was not sent.');

  // One per quote; made by the app instead (Invoice balance) counts too,
  // since that invoice is already in found.billed.
  const id = `bal-${quoteId}`;
  const ref = db.doc(`orgs/${org}/invoices/${id}`);
  const token = randomBytes(18).toString('base64url');
  const [y, m, d] = localYmd(now);
  const number = `INV-${String(y).slice(2)}${String(m).padStart(2, '0')}${String(d).padStart(2, '0')}-${randomBytes(2).toString('hex').toUpperCase()}`;
  const title = `${found.billed ? 'Balance' : 'Total'} · ${found.o.name || 'Job'}`;
  const ts = FieldValue.serverTimestamp();
  try {
    await ref.create({
      id, number, customerId: cid, customerName: who, quoteId,
      ownerId: found.q.ownerId || c.ownerId || 'system', ownerName: found.q.ownerName || c.ownerName || '', token, title, message: '',
      status: 'sent',
      lines: [{
        name: title, unit: 'flat', qty: 1, rate: found.amount,
        description: `Quote ${found.q.number}${found.billed ? ` · ${usd(found.total)} less ${usd(found.billed)} already paid or billed` : ''}`,
      }],
      discount: 0, taxPct: 0, payments: [], total: found.amount, paid: 0,
      dueAt: Timestamp.fromMillis(now + 7 * DAY), sentAt: ts, paidAt: null, createdAt: ts, updatedAt: ts, updatedBy: 'system',
    });
  } catch {
    return null; // already made for this quote
  }
  const { company } = await companyInfo(org);
  const link = `${PUBLIC_BASE}/i?o=${org}&id=${id}&t=${token}`;
  const extra = { company, amount: usd(found.amount), number, link };
  const textable = await canText(org, cid, c) && inTextHours(now);
  let sent = '';
  if (rule.channel !== 'email' && textable) {
    const body = finishText(merge(rule.text, c, { ...extra, first: firstName(c.first) || 'there' }), company);
    if (await textOut(org, { customerId: cid, phone: c.phone, body, hl: true }).catch(() => false)) sent = 'texted';
  }
  if (rule.channel !== 'text' || !sent) {
    if (await emailCustomer(org, cid, c, {
      subject: merge(rule.subject, c, extra), body: merge(rule.body, c, extra), marketing: false, company, hl: true,
    }).catch(() => false)) sent = sent ? 'texted and emailed' : 'emailed';
  }
  if (!sent) {
    // Made, but nobody could be reached: a person has to get it to them.
    await remind(`Invoice ${number} is made, but they have no email or textable phone, so it was not sent.`);
    return id;
  }
  await note(`Balance invoice ${number} for ${usd(found.amount)} made after the install and ${sent}`);
  return id;
}

// ------------------------------------------------------------------ seasonal
//
// Seasonal customers (orgs/{org}/seasonal/{customerId}) get their lights hung
// every fall and taken down every winter. Approving a quote with a seasonal
// line puts them on the list; the Routes screen schedules them. A season is
// named for the year the lights go up and runs August through July, so
// January's take-downs count with the November before. Jobs carry
// kind ('install' | 'takedown'), seasonal and season.

const TAKEDOWN_STEP = 'Schedule take-down';

/** The season a moment falls in, in company time. */
export function seasonOf(t) {
  const [y, m] = localYmd(t);
  return m >= 8 ? y : y - 1;
}

/** Every season after the first is this much off the first. Set your own. */
const SEASON_RENEWAL_DISCOUNT = 0.2;
/** The following seasons' price (cents) from the first season's. */
export const renewalPrice = (first) => Math.round((Number(first) || 0) * (1 - SEASON_RENEWAL_DISCOUNT));

/** The seasonal lines the customer bought. cleanLines drops the flag, so these are read raw. */
export function seasonalLines(q) {
  const opts = q.options || [];
  const ids = isList(q) ? keptIds(q) : (Number.isInteger(q.chosen) && opts[q.chosen] ? [q.chosen] : []);
  return ids.flatMap((i) => (opts[i].lines || []).filter((l) => l && l.seasonal === true));
}

/** An approved quote with seasonal lines puts the customer on the seasonal list (once). */
export async function enrollSeasonal(org, q) {
  if (!q.customerId) return false;
  const lines = seasonalLines(q);
  if (!lines.length) return false;
  const sub = cleanLines(lines).reduce((t, l) => t + lineTotal(l), 0);
  const price = sub + Math.round((sub * (Number(q.taxPct) || 0)) / 100);
  const c = (await db.doc(`orgs/${org}/customers/${q.customerId}`).get()).data() || {};
  const now = FieldValue.serverTimestamp();
  try {
    await db.doc(`orgs/${org}/seasonal/${q.customerId}`).create({
      id: q.customerId, customerId: q.customerId,
      name: [c.first, c.last].filter(Boolean).join(' ') || q.customerName || '',
      address: [c.address, c.city].filter(Boolean).join(', '), phone: c.phone || '',
      lat: typeof c.lat === 'number' ? c.lat : null, lng: typeof c.lng === 'number' ? c.lng : null,
      // [price] is every following season's: 20% off the first (agreement s1, 3.3).
      price: renewalPrice(price), firstPrice: price, hours: 2, takedownHours: 1.5, notes: '', active: true, since: seasonOf(Date.now()),
      // Their first season is billed from this quote (its balance after the deposit).
      quoteId: q.id || '',
      updatedBy: 'system', updatedAt: now, createdAt: now,
    });
  } catch {
    return false; // already on the list
  }
  await db.collection(`orgs/${org}/customers/${q.customerId}/activity`).add({
    kind: 'note', by: 'system', byName: 'Porchlight', at: now,
    text: `On the seasonal list: ${usd(price)} the first season (quote ${q.number || ''}), ${usd(renewalPrice(price))} each season after`,
  });
  return true;
}

/**
 * Lights are up: unless a take-down is already booked, put "Schedule
 * take-down" on the customer's follow-ups and tell the managers.
 */
async function takedownReminder(org, job, c, season) {
  const booked = await db.collection(`orgs/${org}/jobs`).where('customerId', '==', job.customerId).get();
  if (booked.docs.some((d) => d.get('kind') === 'takedown' && d.get('season') === season)) return false;
  const ref = db.doc(`orgs/${org}/customers/${job.customerId}`);
  const busy = c.nextStep && c.nextStep !== TAKEDOWN_STEP && ms(c.followUpAt) > Date.now();
  if (!busy) {
    await ref.update({ nextStep: TAKEDOWN_STEP, followUpAt: Timestamp.now(), updatedAt: FieldValue.serverTimestamp(), updatedBy: 'system' });
  }
  const who = [c.first, c.last].filter(Boolean).join(' ') || job.customerName || 'A customer';
  await send([...(await managerIds(org)), job.updatedBy], 'reminders', {
    title: 'Schedule the take-down', body: `${who}'s seasonal install is done. Pick a take-down date, or route it in Routes.`,
    data: { kind: 'customer', customerId: job.customerId },
  });
  return true;
}

/**
 * The bill after a seasonal install, once per customer per season: the
 * quote's balance when the install came from a quote (its deposit already
 * billed), else the season price on the seasonal list. Sent by email, and by
 * text to customers who agreed to texts.
 */
async function seasonInvoice(org, jobId, job, c, member, season, rule, now = Date.now()) {
  let amount = 0, title = '', lines = [], quoteId = '';
  // The first season comes from the quote even when the install was routed.
  const fromQuote = job.quoteId || (member?.quoteId && Number(member.since) === season ? member.quoteId : '');
  if (fromQuote) {
    const q = (await db.doc(`orgs/${org}/quotes/${fromQuote}`).get()).data();
    const o = q?.status === 'approved' ? boughtOption(q) : null;
    if (o) {
      const t = quoteTotals(q, o);
      // Everything the quote's invoices already cover: what was paid on each,
      // or its total if more (sent, not paid yet). A deposit paid twice counts
      // twice, so the customer is only billed the rest. Same as Sales.billedOn.
      const others = await db.collection(`orgs/${org}/invoices`).where('quoteId', '==', fromQuote).get();
      const billed = others.docs.filter((d) => d.get('status') !== 'void')
        .reduce((s, d) => s + Math.max(Number(d.get('paid')) || 0, Number(d.get('total')) || 0), 0);
      amount = Math.max(0, t.total - billed);
      title = `${o.name || 'Job'}${billed ? ' · balance' : ''}`;
      lines = [{ name: title, description: `Quote ${q.number}`, unit: 'flat', qty: 1, rate: amount }];
      quoteId = fromQuote;
    }
  }
  if (!lines.length) {
    amount = Number(member?.price) || 0;
    title = `Seasonal service · ${season} season`;
    lines = [{ name: title, description: 'Hang and take-down', unit: 'flat', qty: 1, rate: amount }];
  }
  const cref = db.doc(`orgs/${org}/customers/${job.customerId}`);
  if (amount < 50) {
    await cref.collection('activity').add({
      kind: 'note', by: 'system', byName: 'Porchlight', at: FieldValue.serverTimestamp(),
      text: lines.length && quoteId
        ? 'No invoice sent after the install: their quote is already paid or billed in full.'
        : 'No invoice sent after the install: no season price is set. Add one under Seasonal on their page.',
    });
    return null;
  }
  const id = `season-${season}-${job.customerId}`;
  const ref = db.doc(`orgs/${org}/invoices/${id}`);
  const token = randomBytes(18).toString('base64url');
  const [y, m, d] = localYmd(now);
  const number = `INV-${String(y).slice(2)}${String(m).padStart(2, '0')}${String(d).padStart(2, '0')}-${randomBytes(2).toString('hex').toUpperCase()}`;
  const ts = FieldValue.serverTimestamp();
  try {
    await ref.create({
      id, number, customerId: job.customerId, customerName: [c.first, c.last].filter(Boolean).join(' ') || job.customerName || '',
      quoteId, ownerId: c.ownerId || 'system', ownerName: c.ownerName || '', token, title, message: '',
      status: 'sent', lines, discount: 0, taxPct: 0, payments: [], total: amount, paid: 0,
      dueAt: Timestamp.fromMillis(now + 7 * DAY), sentAt: ts, paidAt: null, createdAt: ts, updatedAt: ts, updatedBy: 'system',
    });
  } catch {
    return null; // this season is already billed
  }
  const { company } = await companyInfo(org);
  const link = `${PUBLIC_BASE}/i?o=${org}&id=${id}&t=${token}`;
  const extra = { company, amount: usd(amount), number, link };
  const textable = await canText(org, job.customerId, c) && inTextHours(now);
  let sent = '';
  if (rule.channel !== 'email' && textable) {
    const body = finishText(merge(rule.text, c, { ...extra, first: firstName(c.first) || 'there' }), company);
    if (await textOut(org, { customerId: job.customerId, phone: c.phone, body, hl: true }).catch(() => false)) sent = 'texted';
  }
  if (rule.channel !== 'text' || !sent) {
    if (await emailCustomer(org, job.customerId, c, {
      subject: merge(rule.subject, c, extra), body: merge(rule.body, c, extra), marketing: false, company, hl: true,
    }).catch(() => false)) sent = sent ? 'texted and emailed' : 'emailed';
  }
  await cref.collection('activity').add({
    kind: 'note', by: 'system', byName: 'Porchlight', at: FieldValue.serverTimestamp(),
    text: `Invoice ${number} for ${usd(amount)} made after the install${sent ? ` and ${sent}` : '. Not sent: no way to reach them'}`,
  });
  return id;
}

/**
 * The evening before a seasonal install or take-down (4 to 8 PM): "please put
 * your bins out". Customers who did not agree to texts get it by email.
 * Rescheduled jobs get a fresh one for the new day.
 */
export async function binsOutReminders(org, now, { company, rule, tryOne }) {
  const h = Number(new Intl.DateTimeFormat('en-US', { timeZone: TZ, hour: 'numeric', hourCycle: 'h23' }).format(new Date(now)));
  if (h < 15 || !inTextHours(now)) return;
  // The afternoon before; before a day with no business hours (Sunday), the
  // last business day also covers the day after it (Saturday covers Monday).
  const days = [];
  for (let k = 1; k <= 3; k++) {
    days.push(localYmd(now + k * DAY).join('-'));
    if (isBusinessDay(now + k * DAY)) break;
  }
  const tomorrow = days[days.length - 1];
  const soon = await db.collection(`orgs/${org}/jobs`)
    .where('startAt', '>=', Timestamp.fromMillis(now)).where('startAt', '<', Timestamp.fromMillis(now + 4 * DAY)).get();
  for (const d of soon.docs) {
    const j = d.data();
    const start = ms(j.startAt);
    if (j.status !== 'scheduled' || !days.includes(localYmd(start).join('-'))) continue;
    if (!j.seasonal && j.kind !== 'takedown') continue;
    const r = rule(j.kind === 'takedown' ? 'binsOutTakedown' : 'binsOut');
    if (!r.on) continue;
    const c = (await db.doc(`orgs/${org}/customers/${j.customerId}`).get()).data();
    if (!c) continue;
    // A window, not a time: "between 8 and 8:30 AM". Older saved wording
    // said "around {time}", which would read "around between".
    const extra = { company, day: fmtDay(new Date(start)), time: fmtWindow(new Date(start)), first: firstName(c.first) || 'there' };
    r.text = String(r.text || '').replace(/around \{time\}/g, '{time}');
    r.body = String(r.body || '').replace(/around \{time\}/g, '{time}');
    const key = `binsOut_${d.id}_${localYmd(start).join('-')}`;
    const textable = await canText(org, j.customerId, c);
    if (r.channel !== 'email' && textable) {
      await tryOne(`${key}_text`, () => textOut(org, { customerId: j.customerId, phone: c.phone, body: finishText(merge(r.text, c, extra), company), hl: true }));
    }
    if ((r.channel !== 'text' || !textable) && c.email) {
      const bins = merge(r.body, c, extra);
      const binsBody = textable ? bins : await withTextInvite(org, j.customerId, bins);
      await tryOne(`${key}_email`, () => emailCustomer(org, j.customerId, c, {
        subject: merge(r.subject, c, extra), body: binsBody, marketing: false, company, hl: true,
      }));
    }
  }
}

/**
 * Managers hear when it is time to route the season (from September 15),
 * and once a week from December 15 while installs are done with no
 * take-down booked.
 */
async function seasonNudges(org, now, { tryOne }) {
  const [, m, d] = localYmd(now);
  const season = seasonOf(now);
  const kickoff = (m === 9 && d >= 15) || m === 10 || m === 11;
  const downs = (m === 12 && d >= 15) || m <= 3;
  if (!kickoff && !downs) return;
  const members = (await db.collection(`orgs/${org}/seasonal`).where('active', '==', true).get()).docs.map((x) => x.id);
  if (!members.length) return;
  const js = (await db.collection(`orgs/${org}/jobs`).where('season', '==', season).get()).docs.map((x) => x.data());
  const installed = new Set(js.filter((j) => j.kind !== 'takedown').map((j) => j.customerId));
  const doneInstall = new Set(js.filter((j) => j.kind !== 'takedown' && j.status === 'done').map((j) => j.customerId));
  const downBooked = new Set(js.filter((j) => j.kind === 'takedown').map((j) => j.customerId));
  const managers = await managerIds(org);
  if (kickoff) {
    const n = members.filter((id) => !installed.has(id)).length;
    if (n > 0) {
      await tryOne(`seasonKickoff_${season}`, () => send(managers, 'reminders', {
        title: `Time to route the ${season} season`,
        body: `${n} seasonal customer${n === 1 ? ' needs' : 's need'} their seasonal install. Open Routes to plan the days.`,
        data: { kind: 'routes' },
      }));
    }
  }
  if (downs) {
    const n = members.filter((id) => doneInstall.has(id) && !downBooked.has(id)).length;
    if (n > 0) {
      const week = Math.floor(now / (7 * DAY));
      await tryOne(`takedownNudge_${season}_${week}`, () => send(managers, 'reminders', {
        title: 'Take-downs to schedule',
        body: `${n} seasonal customer${n === 1 ? ' is' : 's are'} installed with no take-down booked. Open Routes to plan them.`,
        data: { kind: 'routes' },
      }));
    }
  }
}

// ------------------------------------------------------------------ card payments
//
// SETUP: Stripe. A Stripe account (stripe.com, ~30 min of forms; Stripe
// activates it in 1-3 business days), ACH Direct Debit turned on for bank
// payments, and the secret key in Firestore private/stripe { secret }.
// The webhook creates itself on first use. No monthly fee; cards ~2.9% +
// 30c, ACH ~0.8% capped at $5. SERVICES.md#stripe.
//
// Customers pay an invoice's balance by card through Stripe Checkout. Keys live
// in private/stripe (no client can read it):
//   secret:        Stripe secret key, sk_live_... or sk_test_...   (required)
//   webhookSecret: whsec_..., written by ensureWebhook() on first use
// Paid sessions land in stripeWebhook, which records the payment on the
// invoice. orgs/{org}/stripeSessions/{id} makes a redelivered event a no-op.

const STRIPE_HOOK_URL = 'https://us-central1-your-project-id.cloudfunctions.net/stripeWebhook';

async function stripeConfig(org = null) {
  // Your Company's Stripe account: invoices of any other company are not paid into it.
  if (org !== null && !(await billingFns.isHosted(org))) return null;
  return (await db.doc('private/stripe').get()).data() || null;
}

/** Stripe wants form encoding with bracketed keys: a[b][0][c]=1. */
function stripeForm(obj, prefix = '', out = new URLSearchParams()) {
  for (const [k, v] of Object.entries(obj)) {
    if (v === undefined || v === null) continue;
    const key = prefix ? `${prefix}[${k}]` : k;
    if (typeof v === 'object') stripeForm(v, key, out);
    else out.append(key, String(v));
  }
  return out;
}

async function stripe(secret, method, path, body, idempotencyKey = '') {
  // A key's id (mk_...) or the publishable key (pk_...) pasted by mistake.
  if (!/^(sk|rk)_(live|test)_/.test(String(secret || ''))) {
    throw new Error('private/stripe.secret is not a Stripe secret key; it must start with sk_live_ (or rk_live_)');
  }
  const r = await fetch(`https://api.stripe.com/v1/${path}`, {
    method,
    headers: {
      Authorization: `Bearer ${secret}`, 'Content-Type': 'application/x-www-form-urlencoded',
      ...(idempotencyKey ? { 'Idempotency-Key': idempotencyKey } : {}),
    },
    body: body ? stripeForm(body) : undefined,
  });
  const j = await r.json();
  if (!r.ok) throw new Error(`stripe ${path}: ${j.error?.message || r.status}`);
  return j;
}

// Bank (ACH) payments finish days later: completed (processing), then
// async_payment_succeeded or async_payment_failed. Refunds and disputes made
// in Stripe come back as charge events.
const HOOK_EVENTS = [
  'checkout.session.completed', 'checkout.session.async_payment_succeeded', 'checkout.session.async_payment_failed',
  'charge.refunded', 'charge.dispute.created', 'charge.dispute.closed',
  // Control from anywhere (cloud_plan.js).
  'customer.subscription.created', 'customer.subscription.updated', 'customer.subscription.deleted',
];

/**
 * Registers our webhook with Stripe the first time a payment is started, and
 * brings an older registration up to [HOOK_EVENTS].
 */
async function ensureWebhook(cfg) {
  if (cfg.webhookSecret) {
    if (cfg.webhookId && cfg.hookEvents !== HOOK_EVENTS.length) {
      await stripe(cfg.secret, 'POST', `webhook_endpoints/${cfg.webhookId}`, { enabled_events: HOOK_EVENTS });
      await db.doc('private/stripe').set({ hookEvents: HOOK_EVENTS.length }, { merge: true });
    }
    return;
  }
  const hook = await stripe(cfg.secret, 'POST', 'webhook_endpoints', {
    url: STRIPE_HOOK_URL,
    enabled_events: HOOK_EVENTS,
    description: 'Porchlight invoices',
  });
  await db.doc('private/stripe').set({ webhookSecret: hook.secret, webhookId: hook.id, hookEvents: HOOK_EVENTS.length }, { merge: true });
  cfg.webhookSecret = hook.secret;
}

/** Stripe-Signature: t=...,v1=... over `${t}.${rawBody}`. Five minute window. */
export function stripeSignatureOk(raw, header, secret, now = Date.now()) {
  if (!header || !secret) return false;
  const parts = Object.fromEntries(header.split(',').map((p) => p.split('=')).filter((p) => p.length === 2).map(([k, v]) => [k, v]));
  const sigs = header.split(',').filter((p) => p.startsWith('v1=')).map((p) => p.slice(3));
  const t = Number(parts.t);
  if (!t || Math.abs(now / 1000 - t) > 300 || sigs.length === 0) return false;
  const want = Buffer.from(createHmac('sha256', secret).update(`${t}.${raw}`).digest('hex'));
  return sigs.some((s) => s.length === want.length && timingSafeEqual(Buffer.from(s), want));
}

export const payInvoice = onRequest({ cors: false }, async (req, res) => {
  res.set('Cache-Control', 'no-store');
  if (req.method !== 'POST') return void res.status(405).end();
  const { o: org, id, t } = req.body || {};
  // Bank (ACH) pays no convenience fee; card may.
  const bank = req.body?.method === 'bank';
  const found = await loadByToken('invoices', org, id, t);
  if (!found) return void res.status(404).json({ error: 'This invoice link is not valid.' });
  const i = found.d;
  const st = await payState(org, id, i);
  if (i.status !== 'sent' || st.balance < 50) return void res.status(409).json({ error: 'Nothing is due on this invoice.' });
  if (st.due < 50) {
    return void res.status(409).json({
      error: `A bank payment of ${fmtUsd(st.processing)} on this invoice is already processing. It clears in up to 4 business days.`,
    });
  }
  // Pay in full: the deposit plus the rest of the job, on a deposit invoice.
  const rest = req.body?.full === true ? st.rest : 0;
  const balance = st.due + rest;
  const cfg = await stripeConfig(org);
  if (!cfg?.secret) return void res.status(503).json({ error: 'Online payments are not set up yet. Please call us.' });
  try {
    await ensureWebhook(cfg);
    // One checkout at a time: a session opened earlier for this invoice (a
    // second tab, a back button) is closed so it cannot be paid as well.
    const open = db.doc(`orgs/${org}/stripeOpen/${id}`);
    const prev = (await open.get()).get('sessionId');
    if (prev) await stripe(cfg.secret, 'POST', `checkout/sessions/${prev}/expire`).catch(() => null);
    const c = i.customerId ? (await db.doc(`orgs/${org}/customers/${i.customerId}`).get()).data() : null;
    const { company, cardFeePct } = await companyInfo(org);
    const back = `${PUBLIC_BASE}/i?${new URLSearchParams({ o: org, id, t })}`;
    const fee = bank || (await feeWaived(org, i.customerId)) ? 0 : cardFeeOf(cardFeePct, balance);
    // fee rides along so the webhook credits only the invoice amount.
    // rest: the part past this invoice's balance, added to it as a line once paid.
    const meta = {
      org, invoiceId: id, number: i.number || '', fee: String(fee), method: bank ? 'bank' : 'card',
      ...(rest > 0 ? { full: '1', rest: String(rest) } : {}),
    };
    const session = async (methods) => {
      const params = {
      mode: 'payment',
      ...methods,
      // instant: bank login only. No typed-in numbers, so no $0.01 microdeposit code for the customer to enter.
      ...(bank ? { payment_method_options: { us_bank_account: { verification_method: 'instant' } } } : {}),
      line_items: [{
        quantity: 1,
        price_data: {
          currency: 'usd',
          unit_amount: balance,
          product_data: {
            name: `${company} invoice ${i.number}${rest > 0 ? ' · paid in full (deposit and the rest of the job)' : i.title ? ` · ${i.title}` : ''}`,
          },
        },
      }, ...(fee > 0 ? [{
        quantity: 1,
        price_data: { currency: 'usd', unit_amount: fee, product_data: { name: `Card convenience fee (${cardFeePct}%)` } },
      }] : [])],
      customer_email: c?.email && c.email.includes('@') ? c.email : undefined,
      success_url: `${back}&paid=${bank ? 'bank' : '1'}`,
      cancel_url: back,
      metadata: meta,
      payment_intent_data: { metadata: meta, description: `Invoice ${i.number}` },
      };
      // Control from anywhere chosen on their quote: save the card for it (cloud_plan.js).
      if (!bank) {
        await cloudPlanFns.addToCardCheckout(org, i.customerId, params)
          .catch((e) => logger.warn('payInvoice: cloud plan not added', { err: String(e?.message || e) }));
      }
      return stripe(cfg.secret, 'POST', 'checkout/sessions', params);
    };
    let s;
    if (bank) {
      s = await session({ payment_method_types: ['us_bank_account'] });
    } else {
      // Card: whatever is on in the Stripe dashboard (cards, wallets, Affirm,
      // Klarna for financing), but not bank, which has its own no-fee button.
      // An account on an API version without the exclusion gets cards only.
      try {
        s = await session({ excluded_payment_method_types: ['us_bank_account'] });
      } catch (e) {
        logger.warn('payInvoice: dashboard payment methods refused; cards only', { err: String(e.message || e) });
        s = await session({ payment_method_types: ['card'] });
      }
    }
    if (s.id) await open.set({ sessionId: s.id, at: FieldValue.serverTimestamp() });
    res.json({ url: s.url });
  } catch (e) {
    logger.error('payInvoice failed', e);
    res.status(502).json({
      error: bank ? 'Could not start a bank payment. Please pay by card or call us.' : 'Could not start the payment. Please try again or call us.',
    });
  }
});

export const stripeWebhook = onRequest({ cors: false }, async (req, res) => {
  const cfg = await stripeConfig();
  const raw = req.rawBody ? req.rawBody.toString('utf8') : '';
  if (!stripeSignatureOk(raw, req.get('stripe-signature'), cfg?.webhookSecret)) {
    return void res.status(400).send('bad signature');
  }
  const ev = JSON.parse(raw);
  const s = ev.data?.object;
  // For the health check: when Stripe last reached us.
  await db.doc('private/stripe').set({ lastEventAt: FieldValue.serverTimestamp(), lastEventType: String(ev.type || '') }, { merge: true });
  // Control from anywhere subscriptions (cloud_plan.js).
  try {
    if (await cloudPlanFns.stripeEvent(ev)) return void res.json({ cloudPlan: true });
  } catch (e) {
    logger.error('stripeWebhook: cloud plan event failed', e);
    return void res.status(500).send('retry');
  }
  if (String(ev.type || '').startsWith('charge.')) {
    try {
      return void res.json(await chargeEvent(cfg, ev));
    } catch (e) {
      logger.error('stripeWebhook: charge event failed', e);
      return void res.status(500).send('retry');
    }
  }
  if (ev.type === 'checkout.session.async_payment_failed') {
    try {
      await bankPaymentFailed(s);
      await trackSession(s, 'failed', 'Bank payment failed');
    } catch (e) {
      logger.error('stripeWebhook: failed-payment note failed', e);
    }
    return void res.json({ noted: true });
  }
  const { org, invoiceId } = s?.metadata || {};
  // A bank payment was submitted and is clearing: show it now, not in 4 days.
  if (ev.type === 'checkout.session.completed' && s?.payment_status === 'unpaid' && org && invoiceId && s.payment_intent) {
    try {
      await bankPaymentStarted(s);
      return void res.json({ processing: true });
    } catch (e) {
      logger.error('stripeWebhook: processing note failed', e);
      return void res.status(500).send('retry');
    }
  }
  const paid = s?.payment_status === 'paid';
  if (!['checkout.session.completed', 'checkout.session.async_payment_succeeded'].includes(ev.type) || !paid) {
    return void res.json({ ignored: true });
  }
  if (!org || !invoiceId) return void res.json({ ignored: true });
  try {
    const { amount, fee, method, rest } = sessionMoney(s);
    const r = await recordCardPayment(org, invoiceId, s.id, amount, s.payment_intent, fee, method, rest);
    await trackSession(s, 'succeeded', method === 'bank' ? 'Bank payment cleared' : 'Paid by card');
    // Chosen on the quote: start Control from anywhere on the saved card. Never throws.
    if (method !== 'bank') await cloudPlanFns.afterCardPayment(s);
    // Waived after this checkout opened: the fee goes to their credit.
    if (fee > 0) await creditFeeIfWaived(org, invoiceId, piId(s.payment_intent));
    res.json(r);
  } catch (e) {
    logger.error('stripeWebhook failed', e);
    res.status(500).send('retry');
  }
});

/** A bank payment bounced (closed account, not enough money): tell the rep. */
async function bankPaymentFailed(s) {
  const { org, invoiceId } = s?.metadata || {};
  if (!org || !invoiceId) return;
  const i = (await db.doc(`orgs/${org}/invoices/${invoiceId}`).get()).data();
  if (!i) return;
  const money = (c) => `$${((Number(c) || 0) / 100).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
  if (i.customerId) {
    await db.doc(`orgs/${org}/customers/${i.customerId}/activity/stripe-failed-${s.id}`).set({
      kind: 'note', by: 'customer', byName: i.customerName || 'Customer', at: FieldValue.serverTimestamp(),
      text: `Bank payment of ${money(s.amount_total)} on ${i.number} failed. The invoice is still open.`,
    });
  }
  await send([i.ownerId].filter(Boolean), 'appointments', {
    title: 'Bank payment failed',
    body: `${i.customerName || 'A customer'}'s bank payment of ${money(s.amount_total)} on ${i.number} did not go through.`,
    data: { kind: 'customer', customerId: i.customerId || '' },
  });
}

// ------------------------------------------------------------------ payments by hand
//
// Cash, check, Venmo and the like, recorded on an invoice from the app. The
// rules keep payments and paid server-only, so every one of these goes
// through here: who recorded it is stamped by the server, not the phone, and
// each add or removal is kept in orgs/{org}/payAudit (no client writes).

const PAY_METHODS = ['cash', 'check', 'venmo', 'financing', 'card', 'bank', 'other'];

/** Pure: the invoice fields after its payments change. Exported for tests. */
export function invoiceAfterPayments(i, payments) {
  const paid = payments.reduce((n, p) => n + (Number(p.amount) || 0), 0);
  const total = Number(i.total) || 0;
  const out = { payments, paid };
  if (i.status !== 'void') {
    const done = total > 0 && paid >= total;
    if (done && i.status !== 'paid') Object.assign(out, { status: 'paid', paidAt: FieldValue.serverTimestamp() });
    else if (!done && i.status === 'paid') Object.assign(out, { status: 'sent', paidAt: null });
  }
  return out;
}

export const invoicePayment = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64), id = str(req.data?.id, 64), action = req.data?.action;
  if (!/^[\w-]{1,64}$/.test(org) || !/^[\w-]{1,64}$/.test(id)) throw new HttpsError('invalid-argument', 'Which invoice?');
  const me = await memberOf(org, uid);
  const books = hasRole(me, 'owner', 'bookkeeper');
  if (!me.sells && !books) throw new HttpsError('permission-denied', 'Only sales, managers and the books can record payments.');
  const ref = db.doc(`orgs/${org}/invoices/${id}`);
  const out = await db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists) throw new HttpsError('not-found', 'That invoice is gone.');
    const i = snap.data();
    const payments = [...(i.payments || [])];
    let entry;
    if (action === 'add') {
      const amount = Math.round(Number(req.data.amount));
      const method = PAY_METHODS.includes(req.data.method) ? req.data.method : 'other';
      if (!Number.isFinite(amount) || amount < 1 || amount > 100000000) throw new HttpsError('invalid-argument', 'Enter an amount.');
      if (i.status === 'void') throw new HttpsError('failed-precondition', 'That invoice is void.');
      if (payments.length >= 50) throw new HttpsError('failed-precondition', 'That invoice has too many payments.');
      const held = method === 'cash' || method === 'check';
      entry = {
        amount, method, note: str(req.data.note, 500), at: Timestamp.now(), recordedBy: uid, recordedByName: me.name || '',
        ...(held ? { held: true, by: uid, byName: me.name || '' } : {}),
      };
      payments.push(entry);
    } else if (action === 'remove') {
      const n = Number(req.data.index), at = Number(req.data.at), amount = Number(req.data.amount);
      const p = payments[n];
      if (!p || p.amount !== amount || Math.abs((p.at?.toMillis?.() ?? 0) - at) > 1000) {
        throw new HttpsError('failed-precondition', 'That payment changed. Open the invoice again.');
      }
      const online = /Stripe/.test(String(p.note || ''));
      const mine = (p.recordedBy || p.by) === uid;
      if (online ? !me.manages : !(me.manages || books || mine)) {
        throw new HttpsError('permission-denied', online
          ? 'Only a manager can take off an online payment. Refunds come off by themselves.'
          : 'Only a manager or whoever recorded it can take a payment off.');
      }
      entry = p;
      payments.splice(n, 1);
    } else {
      throw new HttpsError('invalid-argument', 'Unknown action.');
    }
    tx.update(ref, { ...invoiceAfterPayments(i, payments), updatedAt: FieldValue.serverTimestamp(), updatedBy: uid });
    tx.set(db.collection(`orgs/${org}/payAudit`).doc(), {
      action, invoiceId: id, number: i.number || '', customerId: i.customerId || '',
      amount: entry.amount, method: entry.method || '', note: String(entry.note || '').slice(0, 500),
      paymentAt: entry.at || null, by: uid, byName: me.name || '', at: FieldValue.serverTimestamp(),
    });
    return { payments, entry };
  });
  return {
    payments: out.payments.map((p) => ({ ...p, at: p.at?.toMillis?.() ?? Date.now() })),
    at: out.entry.at?.toMillis?.() ?? Date.now(),
  };
});

/**
 * Adds a Stripe payment to an invoice exactly once. [rest] is the part of a
 * pay-in-full payment past the invoice's balance: it goes on as a line first,
 * so the invoice covers the whole job. Exported for the smoke test.
 */
export async function recordCardPayment(org, invoiceId, sessionId, amount, intent, fee = 0, method = 'card', rest = 0) {
  const ref = db.doc(`orgs/${org}/invoices/${invoiceId}`);
  const mark = db.doc(`orgs/${org}/stripeSessions/${sessionId}`);
  const out = await db.runTransaction(async (tx) => {
    const [snap, seen] = await Promise.all([tx.get(ref), tx.get(mark)]);
    if (seen.exists) return { duplicate: true };
    if (!snap.exists) return { missing: true };
    const i = snap.data();
    const lines = rest > 0
      ? [...(i.lines || []), { name: 'Rest of the job, paid in full up front', description: '', unit: 'flat', qty: 1, rate: rest }]
      : i.lines || [];
    const total = (Number(i.total) || 0) + (rest > 0 ? rest : 0);
    const payments = [...(i.payments || []), {
      amount, method, at: Timestamp.now(),
      note: `Paid online${method === 'bank' ? ' by bank' : ''} (Stripe ${intent || sessionId})${fee > 0 ? `; card fee ${fmtUsd(fee)} charged on top` : ''}`,
    }];
    const paidSum = payments.reduce((n, p) => n + (Number(p.amount) || 0), 0);
    const done = paidSum >= total;
    tx.set(mark, { invoiceId, amount, at: FieldValue.serverTimestamp() });
    tx.update(ref, {
      payments, paid: paidSum,
      ...(rest > 0 ? { lines, total } : {}),
      ...(done ? { status: 'paid', paidAt: FieldValue.serverTimestamp() } : {}),
      updatedAt: FieldValue.serverTimestamp(), updatedBy: 'customer',
    });
    return { i, done, total, paidSum, balance: Math.max(0, total - paidSum) };
  });
  if (!out.i) return out;
  const { i, done, balance } = out;
  // More came in than the invoice is for: someone paid twice.
  if (out.paidSum > out.total + 49) {
    await payAlert(org, `double-${invoiceId}`, {
      kind: 'double', invoiceId, customerId: i.customerId || '',
      title: 'Possible double payment',
      body: `${i.customerName || 'A customer'} has paid ${fmtUsd(out.paidSum)} on ${i.number}, which is for ${fmtUsd(out.total)}. Refund the extra in Stripe.`,
    });
  }
  const money = (c) => `$${(c / 100).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
  if (i.customerId) {
    await db.doc(`orgs/${org}/customers/${i.customerId}/activity/stripe-${sessionId}`).set({
      kind: 'note', by: 'customer', byName: i.customerName || 'Customer', at: FieldValue.serverTimestamp(),
      text: `Paid ${money(amount)} by ${method === 'bank' ? 'bank' : 'card'} online on ${i.number}${fee > 0 ? ` (+ ${money(fee)} card fee)` : ''}`
        // A deposit invoice paid is not the job paid.
        + `${done ? (/^deposit/i.test(i.title || '') ? ', deposit paid (the rest of the job is still to bill)' : ', invoice paid') : `, ${money(balance)} left`}`,
    });
  }
  await send([i.ownerId].filter(Boolean), 'appointments', {
    title: 'Payment received',
    body: `${i.customerName || 'A customer'} paid ${money(amount)} on ${i.number}${done ? (/^deposit/i.test(i.title || '') ? ' (deposit paid)' : ' (invoice paid)') : ''}.`,
    data: { kind: 'customer', customerId: i.customerId || '' },
  });
  return { recorded: true, done };
}

// ------------------------------------------------------------------ payment tracking
//
// orgs/{org}/stripePayments/{payment intent}: every online payment and where
// it stands (processing, succeeded, failed, refunded, partially_refunded,
// disputed, lost), with its history in `events`. Server-only; the app's
// Payments screen and invoice screen read it.
// orgs/{org}/paymentAlerts/{id}: things a manager has to look at (a double
// payment, a dispute, a payment Stripe took that never reached Porchlight).
// stripeCheck compares Stripe with Porchlight every 3 hours.

const payRef = (org, pi) => db.doc(`orgs/${org}/stripePayments/${pi}`);
const piId = (v) => (typeof v === 'string' ? v : v?.id || '');

// Once a payment is settled, a late or repeated "processing" never moves it back.
const SETTLED = ['succeeded', 'failed', 'refunded', 'partially_refunded', 'disputed', 'lost', 'canceled'];

/** The invoice's share of a checkout session: total less the card fee, and any pay-in-full rest. */
function sessionMoney(s) {
  const m = s?.metadata || {};
  const fee = Math.max(0, Number(m.fee) || 0);
  return {
    amount: (Number(s?.amount_total) || 0) - fee, fee,
    method: m.method === 'bank' ? 'bank' : 'card',
    rest: m.full === '1' ? Math.max(0, Number(m.rest) || 0) : 0,
  };
}

/** Writes where a checkout session's payment stands, plus a line of history. */
export async function trackSession(s, status, note) {
  const { org, invoiceId, number } = s?.metadata || {};
  const pi = piId(s?.payment_intent);
  if (!org || !invoiceId || !pi) return;
  const ref = payRef(org, pi);
  const prev = (await ref.get()).data();
  if (status === 'processing' && SETTLED.includes(prev?.status)) return;
  if (prev?.status === status) return;
  const i = prev ? null : (await db.doc(`orgs/${org}/invoices/${invoiceId}`).get()).data();
  const { amount, fee, method, rest } = sessionMoney(s);
  await ref.set({
    id: pi, invoiceId, number: number || i?.number || '', status, amount, fee, method, rest,
    sessionId: s.id || '',
    ...(prev ? {} : {
      customerId: i?.customerId || '', customerName: i?.customerName || '',
      createdAt: s.created ? Timestamp.fromMillis(s.created * 1000) : FieldValue.serverTimestamp(),
    }),
    ...(status === 'succeeded' ? { clearedAt: FieldValue.serverTimestamp() } : {}),
    updatedAt: FieldValue.serverTimestamp(),
    events: FieldValue.arrayUnion({ at: Timestamp.now(), status, note: note || '' }),
  }, { merge: true });
}

/** A bank payment was submitted. It clears in up to 4 business days. */
async function bankPaymentStarted(s) {
  const { org, invoiceId } = s.metadata;
  await trackSession(s, 'processing', 'Bank payment started; clears in up to 4 business days');
  const i = (await db.doc(`orgs/${org}/invoices/${invoiceId}`).get()).data();
  if (!i) return;
  // Committed now, though the money clears days later: the agreement goes out.
  const { amount } = sessionMoney(s);
  if (i.customerId) {
    await db.doc(`orgs/${org}/customers/${i.customerId}/activity/stripe-started-${s.id}`).set({
      kind: 'note', by: 'customer', byName: i.customerName || 'Customer', at: FieldValue.serverTimestamp(),
      text: `Started a bank payment of ${fmtUsd(amount)} on ${i.number}. It clears in up to 4 business days.`,
    });
  }
  await send([i.ownerId].filter(Boolean), 'appointments', {
    title: 'Bank payment started',
    body: `${i.customerName || 'A customer'} is paying ${fmtUsd(amount)} on ${i.number} by bank. It clears in up to 4 business days.`,
    data: { kind: 'customer', customerId: i.customerId || '' },
  });
  await checkDouble(org, invoiceId, i);
}

/**
 * Paid plus still clearing is more than the invoice is for (counting what
 * pay-in-full payments will add): flag it before both clear.
 */
async function checkDouble(org, invoiceId, i) {
  const pend = (await db.collection(`orgs/${org}/stripePayments`)
    .where('invoiceId', '==', invoiceId).where('status', '==', 'processing').get()).docs.map((d) => d.data());
  if (!pend.length) return false;
  const coming = pend.reduce((n, p) => n + (Number(p.amount) || 0), 0);
  const total = (Number(i.total) || 0) + pend.reduce((n, p) => n + (Number(p.rest) || 0), 0);
  const all = (Number(i.paid) || 0) + coming;
  if (all <= total + 49) return false;
  await payAlert(org, `double-${invoiceId}`, {
    kind: 'double', invoiceId, customerId: i.customerId || '',
    title: 'Possible double payment',
    body: `${i.customerName || 'A customer'} has ${fmtUsd(all)} paid or clearing on ${i.number}, which is for ${fmtUsd(total)}`
      + ` (${pend.length} bank payment${pend.length > 1 ? 's' : ''} clearing). Cancel or refund the extra in Stripe.`,
  });
  return true;
}

/** Raises an alert once (by [id]) and tells the managers and the invoice's rep. */
async function payAlert(org, id, { kind, title, body, invoiceId = '', customerId = '' }) {
  try {
    await db.doc(`orgs/${org}/paymentAlerts/${id}`).create({
      id, kind, title, body, invoiceId, customerId, resolved: false, at: FieldValue.serverTimestamp(),
    });
  } catch (e) {
    if (e.code === 6) return; // already raised
    throw e;
  }
  const owner = invoiceId ? (await db.doc(`orgs/${org}/invoices/${invoiceId}`).get()).get('ownerId') : '';
  const bosses = (await roster(org)).filter(isManager).map((m) => m.uid);
  await send([...bosses, owner], 'appointments', { title, body, data: { kind: 'customer', customerId } });
}

/**
 * Money refunded in Stripe comes off the invoice as a negative payment, once:
 * [refundedTotal] is the charge's running amount_refunded. The card fee is
 * refunded first-to-last as Stripe sees it, so the invoice gives back at most
 * what it was credited.
 */
export async function refundSync(org, invoiceId, pi, refundedTotal, intent, why = 'Refunded') {
  const meta = intent?.metadata || {};
  const credited = Math.max(0, (Number(intent?.amount_received) || 0) - Math.max(0, Number(meta.fee) || 0));
  // A card fee given back (metadata.feeRefunded) is not the invoice's money.
  const feeBack = Math.max(0, Number(meta.feeRefunded) || 0);
  const back = Math.min(credited, Math.max(0, (Number(refundedTotal) || 0) - feeBack));
  const ref = db.doc(`orgs/${org}/invoices/${invoiceId}`);
  const pref = payRef(org, pi);
  const out = await db.runTransaction(async (tx) => {
    const [snap, p] = await Promise.all([tx.get(ref), tx.get(pref)]);
    const before = Number(p.data()?.refunded) || 0;
    const delta = back - before;
    if (delta <= 0 || !snap.exists) return null;
    const i = snap.data();
    const payments = [...(i.payments || []), {
      amount: -delta, method: meta.method === 'bank' ? 'bank' : 'card', at: Timestamp.now(), note: `${why} in Stripe (${pi})`,
    }];
    const paidSum = payments.reduce((n, x) => n + (Number(x.amount) || 0), 0);
    const total = Number(i.total) || 0;
    tx.update(ref, {
      payments, paid: paidSum,
      ...(i.status === 'paid' && paidSum < total ? { status: 'sent', paidAt: null } : {}),
      updatedAt: FieldValue.serverTimestamp(), updatedBy: 'system',
    });
    const status = why === 'Refunded' ? (back >= credited ? 'refunded' : 'partially_refunded') : 'lost';
    tx.set(pref, {
      id: pi, invoiceId, number: meta.number || i.number || '', refunded: back, status,
      method: meta.method === 'bank' ? 'bank' : 'card',
      ...(p.exists ? {} : {
        amount: credited, fee: Math.max(0, Number(meta.fee) || 0), customerId: i.customerId || '', customerName: i.customerName || '',
        createdAt: intent?.created ? Timestamp.fromMillis(intent.created * 1000) : FieldValue.serverTimestamp(),
      }),
      updatedAt: FieldValue.serverTimestamp(),
      events: FieldValue.arrayUnion({ at: Timestamp.now(), status, note: `${why} ${fmtUsd(delta)}` }),
    }, { merge: true });
    return { i, delta };
  });
  if (!out) return { unchanged: true };
  if (out.i.customerId) {
    await db.collection(`orgs/${org}/customers/${out.i.customerId}/activity`).add({
      kind: 'note', by: 'system', byName: 'Stripe', at: FieldValue.serverTimestamp(),
      text: `${why} ${fmtUsd(out.delta)} on ${out.i.number} in Stripe.`,
    });
  }
  await send([out.i.ownerId].filter(Boolean), 'appointments', {
    title: why === 'Refunded' ? 'Payment refunded' : 'Dispute lost',
    body: `${fmtUsd(out.delta)} on ${out.i.customerName || 'a customer'}'s ${out.i.number} was ${why === 'Refunded' ? 'refunded' : 'taken back by the bank (dispute lost)'}.`,
    data: { kind: 'customer', customerId: out.i.customerId || '' },
  });
  return { refunded: out.delta };
}

// ------------------------------------------------------------------ card fee waivers
//
// A manager can waive the card fee for one customer (Money tab). From then on
// their invoices show card at the plain price and checkout adds no fee. Card
// fees they already paid are not refunded: they are credited toward what they
// still owe (usually the final 50%), as a payment on that invoice. Nothing is
// credited twice: each Stripe payment whose fee was credited is marked
// feeCredited, and credit not yet used waits on the waiver doc (creditPending)
// until their next invoice is sent.

const FEE_PAID = ['succeeded', 'partially_refunded'];

/**
 * Moves the card fees this customer paid (and that were never credited or
 * refunded) onto the waiver's creditPending. [onlyPi]: just that payment.
 */
async function collectFeeCredit(org, cid, onlyPi = '') {
  const wref = db.doc(`orgs/${org}/feeWaivers/${cid}`);
  let refs;
  if (onlyPi) {
    refs = [payRef(org, onlyPi)];
  } else {
    const ids = (await db.collection(`orgs/${org}/invoices`).where('customerId', '==', cid).get()).docs.map((d) => d.id);
    refs = [];
    for (let k = 0; k < ids.length; k += 30) {
      const snap = await db.collection(`orgs/${org}/stripePayments`).where('invoiceId', 'in', ids.slice(k, k + 30)).get();
      refs.push(...snap.docs.map((d) => d.ref));
    }
  }
  if (!refs.length) return 0;
  return db.runTransaction(async (tx) => {
    const [w, ...ps] = await Promise.all([tx.get(wref), ...refs.map((r) => tx.get(r))]);
    if (w.get('waived') !== true) return 0;
    let add = 0;
    for (const p of ps) {
      const d = p.data();
      if (!d || d.feeCredited || d.method === 'bank' || !FEE_PAID.includes(d.status)) continue;
      const fee = Math.max(0, (Number(d.fee) || 0) - (Number(d.feeRefunded) || 0));
      if (fee <= 0) continue;
      add += fee;
      tx.update(p.ref, {
        feeCredited: true, updatedAt: FieldValue.serverTimestamp(),
        events: FieldValue.arrayUnion({ at: Timestamp.now(), status: 'fee_credited', note: `Card fee waived; ${fmtUsd(fee)} credited to their balance` }),
      });
    }
    if (add > 0) tx.update(wref, { creditPending: FieldValue.increment(add) });
    return add;
  });
}

/**
 * Puts the waiting credit on the customer's open (sent) invoices, oldest
 * first, as a payment. Whatever is left keeps waiting. Returns cents applied.
 */
export async function applyFeeCredit(org, cid) {
  const wref = db.doc(`orgs/${org}/feeWaivers/${cid}`);
  if (!((await wref.get()).get('creditPending') > 0)) return 0;
  const open = (await db.collection(`orgs/${org}/invoices`).where('customerId', '==', cid).get()).docs
    .filter((d) => d.get('status') === 'sent')
    .sort((a, b) => (a.get('createdAt')?.toMillis?.() ?? 0) - (b.get('createdAt')?.toMillis?.() ?? 0));
  let applied = 0;
  for (const d of open) {
    const r = await db.runTransaction(async (tx) => {
      const [w, snap] = await Promise.all([tx.get(wref), tx.get(d.ref)]);
      const pending = Number(w.get('creditPending')) || 0;
      const i = snap.data();
      if (pending <= 0 || !i || i.status !== 'sent') return null;
      const total = Number(i.total) || 0;
      const paidBefore = (i.payments || []).reduce((n, p) => n + (Number(p.amount) || 0), 0);
      const amount = Math.min(pending, total - paidBefore);
      if (amount <= 0) return null;
      const payments = [...(i.payments || []), {
        amount, method: 'other', at: Timestamp.now(), note: 'Card fee credit: card fee already paid, waived and counted toward this invoice',
      }];
      const paidSum = paidBefore + amount;
      const done = paidSum >= total;
      tx.update(d.ref, {
        payments, paid: paidSum,
        ...(done ? { status: 'paid', paidAt: FieldValue.serverTimestamp() } : {}),
        updatedAt: FieldValue.serverTimestamp(), updatedBy: 'system',
      });
      tx.update(wref, { creditPending: FieldValue.increment(-amount), creditApplied: FieldValue.increment(amount) });
      return { amount, number: i.number || '' };
    });
    if (!r) continue;
    applied += r.amount;
    await db.collection(`orgs/${org}/customers/${cid}/activity`).add({
      kind: 'note', by: 'system', byName: 'Porchlight', at: FieldValue.serverTimestamp(),
      text: `Card fee credit: ${fmtUsd(r.amount)} they already paid in card fees came off ${r.number || 'their invoice'}.`,
    });
  }
  return applied;
}

/** After a card payment: a waived customer's fee goes to their credit. Never throws. */
async function creditFeeIfWaived(org, invoiceId, pi) {
  try {
    const i = (await db.doc(`orgs/${org}/invoices/${invoiceId}`).get()).data();
    if (!pi || !i?.customerId || !(await feeWaived(org, i.customerId))) return;
    if (await collectFeeCredit(org, i.customerId, pi)) await applyFeeCredit(org, i.customerId);
  } catch (e) {
    logger.error('creditFeeIfWaived failed', { org, invoiceId, pi, err: String(e.message || e) });
  }
}

/** An invoice was just sent to a customer with waiting fee credit: put it on. */
export const feeCreditOnInvoice = onDocumentWritten('orgs/{org}/invoices/{id}', async (event) => {
  const before = event.data?.before?.data(), after = event.data?.after?.data();
  if (!after?.customerId || after.status !== 'sent' || before?.status === 'sent') return;
  await applyFeeCredit(event.params.org, after.customerId);
});

/**
 * The Money tab's Waive card fee switch (managers and owners only).
 * { org, customerId, waive }. Waiving credits card fees already paid toward
 * their balance; turning it back on drops credit not used yet.
 */
export const cardFeeWaiver = onCall({ timeoutSeconds: 120 }, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64), cid = str(req.data?.customerId, 64);
  if (!/^[\w-]{1,64}$/.test(org) || !/^[\w-]{1,64}$/.test(cid)) throw new HttpsError('invalid-argument', 'org or customer missing');
  const waive = req.data?.waive === true;
  const me = await memberOf(org, uid);
  if (!me.manages) throw new HttpsError('permission-denied', 'Only managers and owners can waive card fees.');
  const c = (await db.doc(`orgs/${org}/customers/${cid}`).get()).data();
  if (!c) throw new HttpsError('not-found', 'No such customer.');
  const wref = db.doc(`orgs/${org}/feeWaivers/${cid}`);
  const prev = (await wref.get()).data() || {};
  const dropped = waive ? 0 : Math.max(0, Number(prev.creditPending) || 0);
  await wref.set({
    waived: waive, by: uid, byName: me.name || '', at: FieldValue.serverTimestamp(),
    creditPending: waive ? Math.max(0, Number(prev.creditPending) || 0) : 0,
    creditApplied: Math.max(0, Number(prev.creditApplied) || 0),
  });
  let credited = 0, applied = 0;
  if (waive) {
    credited = await collectFeeCredit(org, cid);
    applied = await applyFeeCredit(org, cid);
  }
  const pending = Math.max(0, Number((await wref.get()).get('creditPending')) || 0);
  await db.collection(`orgs/${org}/customers/${cid}/activity`).add({
    kind: 'note', by: uid, byName: me.name || '', at: FieldValue.serverTimestamp(),
    text: waive
      ? `Card fee waived by ${me.name || 'a manager'}.${credited > 0 ? ` ${fmtUsd(credited)} in card fees already paid is credited toward their balance${pending > 0 ? ' (it comes off their next invoice)' : ''}.` : ''}`
      : `Card fee turned back on by ${me.name || 'a manager'}.${dropped > 0 ? ` ${fmtUsd(dropped)} of card fee credit not used yet was dropped.` : ''}`,
  });
  return { waived: waive, credited, applied, pending };
});

/** charge.refunded and charge.dispute.*: find the invoice through the payment intent. */
async function chargeEvent(cfg, ev) {
  const o = ev.data?.object || {};
  const pi = piId(o.payment_intent);
  if (!pi) return { ignored: true };
  const intent = await stripe(cfg.secret, 'GET', `payment_intents/${pi}`);
  const { org, invoiceId, number } = intent.metadata || {};
  if (!org || !invoiceId) return { ignored: true };
  if (ev.type === 'charge.refunded') return refundSync(org, invoiceId, pi, o.amount_refunded, intent);
  const ref = payRef(org, pi);
  const note = (status, text) => ref.set({
    id: pi, invoiceId, number: number || '', status, updatedAt: FieldValue.serverTimestamp(),
    events: FieldValue.arrayUnion({ at: Timestamp.now(), status, note: text }),
  }, { merge: true });
  const i = (await db.doc(`orgs/${org}/invoices/${invoiceId}`).get()).data() || {};
  if (ev.type === 'charge.dispute.created') {
    await note('disputed', `Disputed: ${String(o.reason || 'no reason given').replace(/_/g, ' ')}`);
    await payAlert(org, `dispute-${o.id}`, {
      kind: 'dispute', invoiceId, customerId: i.customerId || '',
      title: 'Payment disputed',
      body: `${i.customerName || 'A customer'} disputed ${fmtUsd(o.amount)} on ${i.number || number}. Respond in Stripe before the deadline.`,
    });
    return { disputed: true };
  }
  if (ev.type === 'charge.dispute.closed') {
    if (o.status === 'won') {
      await note('succeeded', 'Dispute won; the money stays');
      return { won: true };
    }
    if (o.status === 'lost') return refundSync(org, invoiceId, pi, o.amount, intent, 'Dispute lost');
    await note('disputed', `Dispute closed: ${o.status}`);
  }
  return { ignored: true };
}

/**
 * Compares the last 35 days of Stripe checkouts with Porchlight and fixes
 * what drifted: a payment Stripe took that never got recorded (a missed
 * webhook), one clearing we never heard about, a failure, a refund. [onlyOrg]
 * limits it to one company (the app's Check now button).
 */
export async function reconcileStripe(onlyOrg = null) {
  const cfg = await stripeConfig();
  if (!cfg?.secret) return { skipped: 'no-stripe' };
  await ensureWebhook(cfg);
  const since = Math.floor(Date.now() / 1000) - 35 * 86400;
  const out = { checked: 0, recorded: 0, updated: 0, alerts: 0 };
  let after = '';
  for (let page = 0; page < 10; page++) {
    const qs = new URLSearchParams({ limit: '100', 'created[gte]': String(since) });
    qs.append('expand[]', 'data.payment_intent.latest_charge');
    if (after) qs.set('starting_after', after);
    const list = await stripe(cfg.secret, 'GET', `checkout/sessions?${qs}`);
    for (const s of list.data || []) {
      try {
        await reconcileSession(s, onlyOrg, out);
      } catch (e) {
        logger.error('stripeCheck: session failed', { session: s.id, err: String(e.message || e) });
      }
    }
    if (!list.has_more || !list.data?.length) break;
    after = list.data.at(-1).id;
  }
  await db.doc('private/stripe').set({ checkedAt: FieldValue.serverTimestamp(), lastCheck: out }, { merge: true });
  if (onlyOrg) await db.doc(`orgs/${onlyOrg}/settings/stripeCheck`).set({ at: FieldValue.serverTimestamp(), ...out });
  return out;
}

async function reconcileSession(s, onlyOrg, out) {
  const m = s.metadata || {};
  if (!m.org || !m.invoiceId || (onlyOrg && m.org !== onlyOrg)) return;
  const intent = s.payment_intent;
  if (!intent || typeof intent !== 'object') return; // opened, never paid
  out.checked++;
  const prev = (await payRef(m.org, intent.id).get()).data();
  if (intent.status === 'processing') {
    if (prev?.status !== 'processing' && !SETTLED.includes(prev?.status)) {
      await trackSession(s, 'processing', 'Found clearing in Stripe');
      out.updated++;
      const i = (await db.doc(`orgs/${m.org}/invoices/${m.invoiceId}`).get()).data();
      if (i && await checkDouble(m.org, m.invoiceId, i)) out.alerts++;
    }
    return;
  }
  if (intent.status === 'succeeded' && s.payment_status === 'paid') {
    const { amount, fee, method, rest } = sessionMoney(s);
    const r = await recordCardPayment(m.org, m.invoiceId, s.id, amount, intent.id, fee, method, rest);
    if (r.recorded) {
      out.recorded++;
      if (fee > 0) await creditFeeIfWaived(m.org, m.invoiceId, intent.id);
      out.alerts++;
      await payAlert(m.org, `missed-${s.id}`, {
        kind: 'missed', invoiceId: m.invoiceId,
        title: 'Payment found by the Stripe check',
        body: `${fmtUsd(amount)} on ${m.number || 'an invoice'} was paid in Stripe but had not reached Porchlight. It is recorded now.`,
      });
    }
    if (!SETTLED.includes(prev?.status)) {
      await trackSession(s, 'succeeded', method === 'bank' ? 'Bank payment cleared' : 'Paid by card');
      out.updated++;
    }
    const ch = intent.latest_charge;
    if (ch && typeof ch === 'object' && ch.amount_refunded > 0) {
      const r2 = await refundSync(m.org, m.invoiceId, intent.id, ch.amount_refunded, intent);
      if (r2.refunded) out.updated++;
    }
    return;
  }
  if (['requires_payment_method', 'canceled'].includes(intent.status) && prev?.status === 'processing') {
    await trackSession(s, intent.status === 'canceled' ? 'canceled' : 'failed',
      intent.status === 'canceled' ? 'Canceled in Stripe' : 'Bank payment failed');
    out.updated++;
  }
}

export const stripeCheck = onSchedule({ schedule: 'every 3 hours', timeZone: TZ, timeoutSeconds: 300 }, async () => {
  const r = await reconcileStripe();
  logger.info('stripeCheck', r);
});

/** The Payments screen's Check now button. */
export const checkStripe = onCall({ timeoutSeconds: 300 }, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64);
  if (!org) throw new HttpsError('invalid-argument', 'org missing');
  const me = await memberOf(org, uid);
  if (!me.crm) throw new HttpsError('permission-denied', 'Only managers and marketing can run the Stripe check.');
  try {
    return await reconcileStripe(org);
  } catch (e) {
    logger.error('checkStripe failed', e);
    throw new HttpsError('unavailable', 'Could not reach Stripe. Try again in a minute.');
  }
});

// ------------------------------------------------------------------ email
//
// SETUP: a Gmail or Google Workspace address with 2-Step Verification and
// an app password, in Firestore private/email { user, pass, from, secret }.
// About 15 minutes, free with Gmail (~500 emails/day; Workspace ~2,000).
// Also set the mailing address in Business settings -> Address & links:
// marketing email needs it by law. SERVICES.md#email.
//
// Customer email goes out from the company's Google Workspace / Gmail account
// over SMTP. Settings live in private/email (no client can read it):
//   user:   the Gmail address that signs in            (required)
//   pass:   a Google app password for that account     (required)
//   from:   'Your Company <sales@...>'            (optional, defaults to user)
//   secret: random string that signs unsubscribe links (required)
// Texts stay for one-to-one customer contact; marketing is email only.

const PUBLIC_BASE = 'https://your-project-id.web.app';
let _mail = null;

async function mailer(org) {
  // The email account is Your Company's: only a hosted company sends through it.
  await billingFns.mustHost(org);
  const cfg = (await db.doc('private/email').get()).data();
  if (!cfg?.user || !cfg?.pass || !cfg?.secret) throw new HttpsError('failed-precondition', 'email-not-set-up');
  // Google shows app passwords in groups of four; tolerate them pasted that way.
  cfg.pass = String(cfg.pass).replace(/\s+/g, '');
  cfg.user = String(cfg.user).trim();
  if (!_mail || _mail.user !== cfg.user || _mail.pass !== cfg.pass) {
    const nodemailer = await loadMailer();
    _mail = {
      user: cfg.user, pass: cfg.pass,
      // transport: 'json' only exists in the emulator smoke test: nothing is sent.
      t: cfg.transport === 'json'
        ? nodemailer.createTransport({ jsonTransport: true })
        : nodemailer.createTransport({ service: 'gmail', pool: true, auth: { user: cfg.user, pass: cfg.pass } }),
    };
  }
  return { transport: _mail.t, from: cfg.from || cfg.user, secret: cfg.secret };
}

const unsubSig = (secret, org, cid) => createHmac('sha256', secret).update(`${org}/${cid}`).digest('base64url').slice(0, 22);
const unsubUrl = (secret, org, cid) => `${PUBLIC_BASE}/u?o=${org}&c=${cid}&s=${unsubSig(secret, org, cid)}`;

const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

/** Plain text in, simple HTML out. Links become clickable. */
function emailHtml(text, footer, logoUrl = '', brand = null) {
  // Colors come from companyInfo, already checked to be #RRGGBB.
  const link = brand?.accent || '#0B5CFF', bar = brand?.primary || '';
  const body = esc(text).split(/\n{2,}/).map((p) =>
    `<p style="margin:0 0 14px">${p.replace(/\n/g, '<br>').replace(/(https?:\/\/[^\s<]+)/g, `<a href="$1" style="color:${link}">$1</a>`)}</p>`).join('');
  const logo = logoUrl ? `<img src="${esc(logoUrl)}" alt="" height="56" style="display:block;height:56px;width:auto;margin:0 0 18px">` : '';
  const top = bar ? `<div style="height:6px;background:${bar};border-radius:3px;margin:0 0 18px"></div>` : '';
  return `<div style="font:15px/1.55 -apple-system,Segoe UI,Roboto,sans-serif;color:#1F2733;max-width:560px">${top}${logo}${body}` +
    `<p style="margin:28px 0 0;font-size:12px;color:#8A94A3">${footer}</p></div>`;
}

/** {first} {last} {name} {company} {rep} plus anything in [extra]. */
function merge(tpl, c, extra = {}) {
  const vals = {
    first: c.first || 'there', last: c.last || '', name: [c.first, c.last].filter(Boolean).join(' ') || 'there', ...extra,
  };
  return String(tpl || '').replace(/\{(\w+)\}/g, (m, k) => (k in vals ? String(vals[k]) : m));
}

/**
 * Sends one email to one customer and puts it on their timeline.
 * [marketing] adds the unsubscribe link and honors emailOk.
 */
async function emailCustomer(org, cid, c, { subject, body, marketing, by = 'system', byName = 'Porchlight', company, hl = false, blast = false, now = false }) {
  // Do not disturb: no automatic email or blast. One someone writes still goes.
  if ((by === 'system' || blast) && c?.paused === true) {
    logger.info('email paused', { org, customerId: cid, subject: String(subject || '').slice(0, 80) });
    return false;
  }
  if (cid && !now && by === 'system' && !inTextHours(Date.now())) {
    // Outside business hours an automatic email waits, and goes out as written
    // at the next run inside them. One someone sends by hand (a quote, an
    // invoice, Email on a customer) goes now (2026-11-30).
    if (isHighLevel(c) && !hl) return false;
    await db.collection(`orgs/${org}/pendingEmails`).add({
      customerId: cid, email: c?.email || '', subject: String(subject || '').slice(0, 300), body: String(body || '').slice(0, 20000),
      marketing: !!marketing, company: company || '', hl, blast, by, byName, at: FieldValue.serverTimestamp(),
    });
    return 'queued';
  }
  if (!c?.email || !/@/.test(c.email)) {
    // No email: an automated informational message goes by text instead, to
    // those who agreed to texts (the filter still applies). Marketing does not.
    if (marketing || blast || by !== 'system' || !cid || !(await canText(org, cid, c))) return false;
    if (isHighLevel(c) && !hl) return false;
    const url = String(body || '').match(/https:\/\/\S+/)?.[0] || '';
    return textOut(org, { customerId: cid, phone: c.phone, body: `${subject}${url ? ` ${url}` : ''}`, hl });
  }
  if (isHighLevel(c) && !hl) return false;
  if (marketing && c.emailOk === false) return false;
  const { postalAddress, phone, logoUrl, brand } = await companyInfo(org);
  if (marketing && !postalAddress) throw new HttpsError('failed-precondition', 'postal-address-missing');
  const { transport, from, secret } = await mailer(org);
  const unsub = unsubUrl(secret, org, cid);
  const footer = `${esc(company)}${postalAddress ? ` · ${esc(postalAddress)}` : ''}${phone ? ` · ${esc(phone)}` : ''}` +
    (marketing ? ` · <a href="${unsub}" style="color:#8A94A3">Unsubscribe</a>` : '');
  const info = await transport.sendMail({
    from, to: c.email, subject, text: body + (marketing ? `\n\nUnsubscribe: ${unsub}` : ''),
    html: emailHtml(body, footer, logoUrl, brand),
    headers: {
      ...(marketing ? { 'List-Unsubscribe': `<${unsub}>`, 'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click' } : {}),
      // emailSync leaves blasts out of the Inbox by this.
      ...(blast ? { 'X-Porchlight-Blast': '1' } : {}),
    },
  });
  const ref = db.doc(`orgs/${org}/customers/${cid}`);
  // Every email with a customer goes in the Inbox next to their texts, under
  // its Message-ID so the copy emailSync finds in Gmail is the same message.
  // Blasts stay on the Email blasts page, or one would bury every conversation.
  if (!blast) {
    await db.doc(`orgs/${org}/messages/${emailDocId(info?.messageId, cid)}`).set({
      channel: 'email', email: String(c.email).toLowerCase(), phone: '', customerId: cid, dir: 'out',
      subject: String(subject).slice(0, 200), body: String(body).slice(0, 5000), by, byName, read: true,
      at: FieldValue.serverTimestamp(),
    });
  }
  // The words too, so the customer's history shows what they were sent.
  await noteChannel('email');
  await ref.collection('activity').add({
    kind: 'email', channel: 'email', by, byName, at: FieldValue.serverTimestamp(), text: `Emailed: ${subject}`.slice(0, 2000),
    body: `Subject: ${subject}\n\n${body}`.slice(0, 8000),
  });
  await ref.update({ lastContactAt: FieldValue.serverTimestamp() });
  return true;
}

async function memberOf(org, uid) {
  const me = (await db.doc(`orgs/${org}/members/${uid}`).get()).data();
  if (!me || me.active !== true) throw new HttpsError('permission-denied', 'Not on this team.');
  const manages = hasRole(me, 'manager', 'owner');
  // Marketing runs the CRM like a manager, but not the team.
  const crm = manages || hasRole(me, 'marketing');
  return { ...me, manages, crm, sells: crm || hasRole(me, 'closer') };
}

/**
 * Managers only: every team member's email, for the Team screen ( * 2026-12-01). The profile email (users/{uid}) first, else their sign-in
 * email. users/ is private to each person and members/ is read by the whole
 * team, so the emails come through here and are never copied onto members.
 */
export const teamEmails = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64);
  if (!org) throw new HttpsError('invalid-argument', 'org missing');
  const me = await memberOf(org, uid);
  if (!me.manages) throw new HttpsError('permission-denied', 'Only managers see team emails.');
  const ids = (await db.collection(`orgs/${org}/members`).get()).docs.map((d) => d.id);
  const out = {};
  await Promise.all(ids.map(async (id) => {
    let email = String((await db.doc(`users/${id}`).get()).get('email') || '').trim();
    if (!email) email = (await getAuth().getUser(id).catch(() => null))?.email || '';
    if (email) out[id] = email;
  }));
  return { emails: out };
});

/** One email to one customer, from the app's Email button. */
export const sendEmail = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const { org, customerId, subject, body } = req.data || {};
  if (!org || !customerId || !String(subject || '').trim() || !String(body || '').trim()) {
    throw new HttpsError('invalid-argument', 'Add a subject and a message.');
  }
  const me = await memberOf(org, uid);
  const c = (await db.doc(`orgs/${org}/customers/${customerId}`).get()).data();
  if (!c) throw new HttpsError('not-found', 'That customer is gone.');
  if (!me.sells && c.ownerId !== uid) throw new HttpsError('permission-denied', 'That is not your customer.');
  const { company } = await companyInfo(org);
  // By hand (quotes and invoices go out this way), so HighLevel leads get it too.
  const ok = await emailCustomer(org, customerId, c, {
    subject: String(subject).slice(0, 200), body: String(body).slice(0, 20000),
    marketing: false, by: uid, byName: me.name || '', company, hl: true,
  });
  if (!ok) throw new HttpsError('failed-precondition', 'No valid email address on this customer.');
  return { sent: true, queued: ok === 'queued' };
});

/** Customers a campaign goes to: has email, not unsubscribed, matches stage and tag filters. */
function inAudience(c, a = {}) {
  if (!c.email || !/@/.test(c.email) || c.emailOk === false) return false;
  if (a.stages?.length && !a.stages.includes(c.stage)) return false;
  if (a.tags?.length && !(c.tags || []).some((t) => a.tags.includes(t))) return false;
  return true;
}

// Google Workspace allows about 2,000 messages a day, and one run has nine
// minutes. Bigger lists need a real email service.
const CAMPAIGN_MAX = 450;

/**
 * Who a campaign goes to. audience.list is 'customers' (the default, and all
 * campaigns before the mailing list existed), 'subscribers' or 'both'. Stage
 * and tag filters apply to customers only. One email per address, and an
 * address unsubscribed on either list gets nothing.
 */
async function campaignTargets(org, a = {}) {
  const list = ['subscribers', 'both'].includes(a.list) ? a.list : 'customers';
  const customers = (await db.collection(`orgs/${org}/customers`).get()).docs;
  const subs = list === 'customers' ? [] : (await db.collection(`orgs/${org}/subscribers`).get()).docs;
  const low = (e) => String(e || '').trim().toLowerCase();
  const blocked = new Set([
    ...customers.filter((d) => d.get('emailOk') === false).map((d) => low(d.get('email'))),
    ...subs.filter((d) => d.get('status') === 'unsubscribed').map((d) => low(d.get('email'))),
  ].filter(Boolean));
  const seen = new Set();
  const out = [];
  const add = (id, data, subscriber) => {
    const e = low(data.email);
    if (!e || blocked.has(e) || seen.has(e)) return;
    seen.add(e);
    out.push({ id, data, subscriber });
  };
  if (list !== 'subscribers') for (const d of customers) if (inAudience(d.data(), a)) add(d.id, d.data(), false);
  if (list !== 'customers') for (const d of subs) if (d.get('status') !== 'unsubscribed') add(d.id, d.data(), true);
  return out.slice(0, CAMPAIGN_MAX);
}

/** Sends a draft campaign (orgs/{org}/campaigns/{id}). Managers only. */
export const sendCampaign = onCall({ timeoutSeconds: 540 }, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const { org, campaignId, test } = req.data || {};
  const me = await memberOf(org, uid);
  if (!me.crm) throw new HttpsError('permission-denied', 'Only a manager can send email blasts.');
  const ref = db.doc(`orgs/${org}/campaigns/${campaignId}`);
  const k = (await ref.get()).data();
  if (!k) throw new HttpsError('not-found', 'That email is gone.');
  const { company, postalAddress, logoUrl, brand } = await companyInfo(org);
  if (!postalAddress) throw new HttpsError('failed-precondition', 'postal-address-missing');
  if (!test && !inTextHours(Date.now())) {
    throw new HttpsError('failed-precondition', 'Email blasts go out during business hours only (Mon-Sat 8 AM to 6 PM). Send it then.');
  }

  // A test goes to the sender, merged with a made-up customer.
  if (test) {
    const user = (await db.doc(`users/${uid}`).get()).data() || {};
    const to = user.email || req.auth.token?.email;
    if (!to) throw new HttpsError('failed-precondition', 'Your account has no email to test with.');
    const { transport, from } = await mailer(org);
    const body = merge(k.body, { first: 'Pat', last: 'Sample' }, { company, rep: me.name || '' });
    await transport.sendMail({ from, to, subject: `[Test] ${merge(k.subject, { first: 'Pat' }, { company })}`,
      text: body, html: emailHtml(body, `${esc(company)} · ${esc(postalAddress)} · test send`, logoUrl, brand) });
    return { test: true, to };
  }

  // Claim it, so a double tap cannot send twice.
  const claimed = await db.runTransaction(async (tx) => {
    const s = await tx.get(ref);
    if (s.get('status') !== 'draft') return false;
    tx.update(ref, { status: 'sending', sentBy: uid, sentByName: me.name || '', sendingAt: FieldValue.serverTimestamp() });
    return true;
  });
  if (!claimed) throw new HttpsError('failed-precondition', 'This email was already sent.');

  const targets = await campaignTargets(org, k.audience);
  let sent = 0, failed = 0;
  for (const { id, data: c, subscriber } of targets) {
    try {
      const vars = { company, rep: me.name || '' };
      const ok = subscriber
        ? await emailSubscriber(org, id, c, { subject: merge(k.subject, {}, vars), body: merge(k.body, {}, vars), company })
        : await emailCustomer(org, id, c, {
          subject: merge(k.subject, c, vars), body: merge(k.body, c, vars),
          marketing: true, blast: true, by: uid, byName: me.name || '', company,
        });
      if (ok) sent++;
    } catch (e) {
      failed++;
      logger.warn('campaign email failed', { org, campaignId, to: id, err: String(e) });
      if (e instanceof HttpsError) throw e; // not set up: stop now
    }
  }
  await ref.update({ status: 'sent', sentAt: FieldValue.serverTimestamp(), sent, failed, audienceSize: targets.length });
  return { sent, failed };
});

/** /u?o&c&s — the unsubscribe link in every marketing email. GET shows a page, POST is one-click. */
export const unsubscribe = onRequest(async (req, res) => {
  res.set('Cache-Control', 'no-store');
  const q = { ...req.query, ...(typeof req.body === 'object' ? req.body : {}) };
  const page = (title, msg) => res.status(200).send(`<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${title}</title>` +
    `<body style="font:16px/1.5 -apple-system,Segoe UI,Roboto,sans-serif;max-width:520px;margin:60px auto;padding:0 16px;color:#1F2733"><h1 style="font-size:1.5rem">${title}</h1><p>${msg}</p></body>`);
  const { o, c, s } = q;
  if (![o, c, s].every((v) => typeof v === 'string' && /^[\w-]{1,64}$/.test(v))) return void page('Link not valid', 'Check the link and try again.');
  const cfg = (await db.doc('private/email').get()).data();
  const want = cfg?.secret ? unsubSig(cfg.secret, o, c) : '';
  if (!want || want.length !== s.length || !timingSafeEqual(Buffer.from(want), Buffer.from(s))) {
    return void page('Link not valid', 'Check the link and try again.');
  }
  // One unsubscribe covers the address on both lists: the customer record
  // and the mailing list.
  const offCustomer = async (ref, cust) => {
    if (!cust || cust.emailOk === false) return;
    await ref.update({ emailOk: false, updatedAt: FieldValue.serverTimestamp(), updatedBy: 'customer' });
    await ref.collection('activity').add({
      kind: 'email', by: 'customer', byName: 'Customer', at: FieldValue.serverTimestamp(), text: 'Unsubscribed from marketing emails',
    });
  };
  const offSubscriber = async (ref, sub) => {
    if (!sub || sub.status === 'unsubscribed') return;
    await ref.update({ status: 'unsubscribed', unsubscribedAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp() });
  };
  let email = '';
  if (c.startsWith('sub_')) {
    const ref = db.doc(`orgs/${o}/subscribers/${c}`);
    const sub = (await ref.get()).data();
    await offSubscriber(ref, sub);
    email = String(sub?.email || '').toLowerCase();
    if (email) {
      for (const d of (await db.collection(`orgs/${o}/customers`).where('email', '==', email).get()).docs) await offCustomer(d.ref, d.data());
    }
  } else {
    const ref = db.doc(`orgs/${o}/customers/${c}`);
    const cust = (await ref.get()).data();
    await offCustomer(ref, cust);
    email = String(cust?.email || '').trim().toLowerCase();
    const sub = email ? await subscriberByEmail(o, email) : null;
    if (sub) await offSubscriber(sub.ref, sub.data());
  }
  const { company } = await companyInfo(o);
  page("You're unsubscribed", `${esc(company)} won't send you marketing emails anymore. You'll still hear from us about your appointments, quotes and invoices.`);
});

// ------------------------------------------------------------- text opt-in page
//
// /t?o&c&s: linked from customer care emails to people we cannot text yet
// ("Want text updates on install day?"). A form with the same unchecked box
// as the website; opening the link alone agrees to nothing.

const textSig = (secret, org, cid) => createHmac('sha256', secret).update(`texts:${org}/${cid}`).digest('base64url').slice(0, 22);

/** The opt-in link for a customer, or '' (no email secret, no phone, already in, or STOP). */
export async function textOptInUrl(org, cid) {
  const secret = (await db.doc('private/email').get()).get('secret');
  if (!secret || !(await textOffer(org, cid).catch(() => null))) return '';
  return `${PUBLIC_BASE}/t?o=${org}&c=${cid}&s=${textSig(secret, org, cid)}`;
}

/** Adds the opt-in line to a customer care email when they cannot get texts yet. */
async function withTextInvite(org, cid, body) {
  const url = await textOptInUrl(org, cid).catch(() => '');
  return url ? `${body}\n\nWant text updates instead, like when we are on our way? Turn them on here: ${url}` : body;
}

export const textOptIn = onRequest(async (req, res) => {
  res.set('Cache-Control', 'no-store');
  const q = { ...req.query, ...(typeof req.body === 'object' ? req.body : {}) };
  const page = (title, inner) => res.status(200).send(`<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${title}</title>` +
    `<body style="font:16px/1.5 -apple-system,Segoe UI,Roboto,sans-serif;max-width:520px;margin:60px auto;padding:0 16px;color:#1F2733"><h1 style="font-size:1.5rem">${title}</h1>${inner}</body>`);
  const { o, c, s } = q;
  if (![o, c, s].every((v) => typeof v === 'string' && /^[\w-]{1,64}$/.test(v))) return void page('Link not valid', '<p>Check the link and try again.</p>');
  const secret = (await db.doc('private/email').get()).get('secret');
  const want = secret ? textSig(secret, o, c) : '';
  if (!want || want.length !== s.length || !timingSafeEqual(Buffer.from(want), Buffer.from(s))) {
    return void page('Link not valid', '<p>Check the link and try again.</p>');
  }
  const { company } = await companyInfo(o);
  if (req.method === 'POST') {
    if (q.agree !== 'yes') return void page('Nothing changed', '<p>The box was not ticked, so we will keep using email.</p>');
    const ok = await optInTexts(o, c, 'text-optin-page');
    return void page(ok ? 'Text updates are on' : 'Nothing changed', ok
      ? `<p>${esc(company)} will text you about your appointments and installation. Reply STOP to any text to stop them.</p>`
      : '<p>We do not have a mobile number for you. Reply to our email with one.</p>');
  }
  const offer = await textOffer(o, c);
  if (!offer) return void page('You are all set', `<p>There is nothing to change here. Questions? Reply to the email from ${esc(company)}.</p>`);
  page('Text updates', `<form method="post"><input type="hidden" name="o" value="${esc(o)}"><input type="hidden" name="c" value="${esc(c)}"><input type="hidden" name="s" value="${esc(s)}">` +
    `<p>${esc(company)} can text ${esc(offer.phone)} about your appointments and installation, like when we are on our way. It is optional.</p>` +
    `<label style="display:flex;gap:10px;align-items:flex-start;margin:18px 0"><input type="checkbox" name="agree" value="yes" style="margin-top:5px;width:20px;height:20px">` +
    `<span>${esc(offer.words)}</span></label>` +
    '<button style="font:inherit;font-weight:700;padding:12px 20px;border:0;border-radius:10px;background:#1F2733;color:#fff">Save</button></form>');
});

// ------------------------------------------------------------- automations
//
// One settings doc per org, orgs/{org}/automations/settings, edited by
// managers in the app. Each rule: { on, days, subject, body }. Every action
// is recorded in orgs/{org}/automationLog/{key} so it happens once.

const AUTOMATION_DEFAULTS = {
  quoteFollowUp: {
    on: false, days: 3,
    subject: 'Any questions about your quote?',
    body: "Hi {first},\n\nJust checking in on the options we sent over. Your quote is here whenever you're ready:\n\n{link}\n\nHappy to answer any questions or adjust the design.\n\n{rep}\n{company}",
  },
  quoteThanks: {
    on: false, days: 0,
    subject: "You're all set with {company}!",
    body: "Hi {first},\n\nThank you for choosing {company}! We'll be in touch to schedule your install.\n\n{rep}",
  },
  invoiceReminder: {
    on: false, days: 3,
    subject: 'Reminder: invoice {number} from {company}',
    body: 'Hi {first},\n\nA friendly reminder that {amount} is due on invoice {number}. You can view it here:\n\n{link}\n\nThank you!\n{company}',
  },
  // The install date is booked (or moved): the date is set, nothing needed
  // from them but attic and garage access. Info, not marketing.
  installBooked: {
    on: true, days: 0, channel: 'both',
    subject: 'Your {company} install is booked for {date}',
    body: "Hi {first},\n\nYour install is booked for {date}.\n\nIf that date does not work for you, just reply or call {phone} and we will find another. Otherwise, no reply needed.\n\nThank you!\n{company}",
    text: "Hi {first}, your {company} install is booked for {date}. If the date doesn't work, reply or call {phone}; otherwise no reply needed.",
  },
  reviewRequest: {
    on: true, days: 0,
    subject: 'How did we do?',
    body: "Hi {first},\n\nWe hope you're happy with the work! If you have a minute, a review helps our small team a ton:\n\n{reviewUrl}\n\nThank you!\n{company}",
    // Marketing: always email (never texted), whatever this says.
    channel: 'email',
    text: "Hi {first}, it's {company}. We hope you're happy with the work! If you have a minute, a quick review helps our small team a ton: {reviewUrl}",
  },
  staleLead: { on: false, days: 5 },
  leadTexts: { on: false }, // replaced by leadFollowUp; its on still seeds textsOn
  // A call to the company number nobody answers gets this text right back.
  missedCall: {
    on: true, days: 0,
    text: "Hi, this is {company}. Sorry we missed your call! What can we help you with? Reply here and we'll get right back to you.",
  },
  // A rep marks a follow-up call "No answer" (noAnswer): this text right away,
  // and a call back [hours] later the same day.
  noAnswer: {
    on: true, days: 0, hours: 2,
    text: "Hi {first}, this is {rep} with {company}. Sorry we missed you just now! We'll try you again later today, or reply here with a better time to call.",
  },
  // A regular install marked done: the balance left on the quote (after the
  // deposit). 'email', 'text' or 'both'; texts only to customers who agreed
  // to texts. Off, or no way to reach them: the team is reminded instead.
  balanceInvoice: {
    on: true, days: 0, channel: 'both',
    subject: 'Your invoice from {company}',
    body: "Hi {first},\n\nYour job is done! Thank you for choosing {company}. Your invoice for the remaining {amount} is here:\n\n{link}\n\nThank you!\n{company}",
    text: 'Hi {first}, your job is done! Your {company} invoice for the remaining {amount} is here: {link}',
  },
  // Seasonal: the bill when a seasonal install is marked done. 'email',
  // 'text' or 'both'; texts only to customers who agreed to texts.
  seasonInvoice: {
    on: true, days: 0, channel: 'both',
    subject: 'Your invoice from {company}',
    body: "Hi {first},\n\nYour seasonal service is done! Thank you for choosing {company}. Your invoice for {amount} is here:\n\n{link}\n\nThank you!\n{company}",
    text: 'Hi {first}, your seasonal service is done! Your {company} invoice for {amount} is here: {link}',
  },
  // Seasonal: the evening before (4 to 8 PM), put the light bins out.
  binsOut: {
    on: true, days: 0, channel: 'text',
    subject: 'Your {company} visit is tomorrow',
    body: "Hi {first},\n\nWe'll be there tomorrow, {day}, {time} for your seasonal install.\n\nThank you!\n{company}",
    text: "Hi {first}, {company} here! We'll be there tomorrow ({day}) {time} for your seasonal install. Thank you!",
  },
  binsOutTakedown: {
    on: true, days: 0, channel: 'text',
    subject: 'Your {company} take-down is tomorrow',
    body: "Hi {first},\n\nWe'll be there tomorrow, {day}, {time} for the take-down.\n\nThank you!\n{company}",
    text: "Hi {first}, {company} here! We'll be there tomorrow ({day}) {time} for the take-down. Thank you!",
  },
  // Mailing list signups from the website get their offer code by email.
  // On by default: the website promises the code.
  subscriberWelcome: {
    on: true, days: 0,
    subject: 'Your $100 off code from {company}',
    body: "Hi there,\n\nThanks for joining the {company} list! Here's your code for $100 off your install:\n\n{code}\n\n" +
      "Mention it when we come out to quote. It can't be combined with other offers.\n\n" +
      'Ready for a free quote? https://example.com/contact\n\n{company}',
  },
};

const DAY = 24 * 3600 * 1000;
const ms = (t) => (t?.toMillis ? t.toMillis() : (typeof t === 'number' ? t : 0));
const usd = (c) => `$${(c / 100).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

/** Runs [fn] once per [key]; false if it already ran. */
/** Inside once(): the automationLog entry, so each send can say how it went (sms/email). */
const sendCtx = new AsyncLocalStorage();

/** Records on the running automation's log entry that it went out by [channel]. */
async function noteChannel(channel) {
  const ref = sendCtx.getStore();
  if (ref) await ref.set({ channels: FieldValue.arrayUnion(channel) }, { merge: true }).catch(() => {});
}

async function once(org, key, fn) {
  const ref = db.doc(`orgs/${org}/automationLog/${key}`);
  try {
    await ref.create({ at: FieldValue.serverTimestamp() });
  } catch {
    return false; // already done
  }
  try {
    await sendCtx.run(ref, fn);
    return true;
  } catch (e) {
    await ref.delete().catch(() => {}); // try again next run
    throw e;
  }
}

/**
 * The review request for one installed customer, each part once. 'text'
 * falls back to email for customers who didn't agree to texts. Texts only go
 * in texting hours; the hourly run picks up the rest.
 */
async function sendReview(org, id, c, { rv, reviewUrl, company, now, tryOne }) {
  if (!reviewUrl) return;
  // The rating page (/r): 5 stars go on to [reviewUrl], 4 or fewer stay with us.
  reviewUrl = await reviewLinkFor(org, id);
  // A review request is marketing: email only, never a text (2026-11-18).
  void now;
  await tryOne(`reviewRequest_${id}`, () => emailCustomer(org, id, c, {
    subject: merge(rv.subject, c, { company }), body: merge(rv.body, c, { company, reviewUrl }), marketing: true, company,
  }));
}

/** Marked Installed: the review request goes right away when the wait is 0 days. */
export const installedReview = onDocumentUpdated('orgs/{org}/customers/{id}', async (event) => {
  const before = event.data.before.data(), c = event.data.after.data();
  if (!c || c.stage !== 'installed' || before?.stage === 'installed') return;
  const { org, id } = event.params;
  const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
  const rv = { ...AUTOMATION_DEFAULTS.reviewRequest, ...(s.reviewRequest || {}) };
  if (!rv.on || !s.reviewUrl || rv.days > 0) return;
  const { company } = await companyInfo(org);
  const tryOne = async (key, fn) => {
    try {
      await once(org, key, fn);
    } catch (e) {
      logger.warn('review request failed; the hourly run tries again', { org, key, err: String(e.message || e) });
    }
  };
  await sendReview(org, id, c, { rv, reviewUrl: s.reviewUrl, company, now: Date.now(), tryOne });
});

/**
 * Paid in full: the same review request as Installed, whichever comes first
 * (the automationLog keys make it once per customer). Not for deposits: the
 * lights are not up yet.
 */
export const paidReview = onDocumentUpdated('orgs/{org}/invoices/{id}', async (event) => {
  const before = event.data.before.data(), i = event.data.after.data();
  if (!i || before?.status === 'paid' || i.status !== 'paid' || !i.customerId) return;
  if (event.params.id.startsWith('dep-') || /^deposit/i.test(i.title || '')) return;
  const { org } = event.params;
  const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
  const rv = { ...AUTOMATION_DEFAULTS.reviewRequest, ...(s.reviewRequest || {}) };
  if (!rv.on || !s.reviewUrl) return;
  const c = (await db.doc(`orgs/${org}/customers/${i.customerId}`).get()).data();
  if (!c) return;
  const { company } = await companyInfo(org);
  const tryOne = async (key, fn) => {
    try {
      await once(org, key, fn);
    } catch (e) {
      logger.warn('paid review request failed', { org, key, err: String(e.message || e) });
    }
  };
  await sendReview(org, i.customerId, c, { rv, reviewUrl: s.reviewUrl, company, now: Date.now(), tryOne });
});

/**
 * A customer's rating link (/r). orgs/{org}/reviews/{customerId} holds its
 * token and what they said: rating 1-5, feedback, ratedAt. Made on first use.
 */
async function reviewLinkFor(org, cid) {
  const ref = db.doc(`orgs/${org}/reviews/${cid}`);
  const token = await db.runTransaction(async (tx) => {
    const t = (await tx.get(ref)).get('token');
    if (t) return t;
    const fresh = randomBytes(16).toString('hex');
    tx.set(ref, { token: fresh, customerId: cid, createdAt: FieldValue.serverTimestamp() }, { merge: true });
    return fresh;
  });
  return `${PUBLIC_BASE}/r?o=${org}&id=${cid}&t=${token}`;
}

const googleReviewUrl = (s) => (typeof s?.reviewUrl === 'string' && s.reviewUrl.trim().startsWith('https://') ? s.reviewUrl.trim() : '');

/** The rating page: GET what to show, POST { rating, feedback }. 5 stars answer with the Google link. */
// One instance kept warm: a cold start took ~6 s (measured 2026-12-02), long
// enough that customers left before rating. Costs a few dollars a month.
export const publicReview = onRequest({ cors: false }, async (req, res) => {
  res.set('Cache-Control', 'no-store');
  const body = req.method === 'POST' ? (req.body || {}) : req.query;
  const found = await loadByToken('reviews', body.o, body.id, body.t);
  if (!found) return void res.status(404).json({ error: 'This review link is not valid.' });
  const org = body.o, cid = body.id, r = found.d;
  const [info, s, c] = await Promise.all([
    companyInfo(org), db.doc(`orgs/${org}/automations/settings`).get().then((d) => d.data() || {}),
    db.doc(`orgs/${org}/customers/${cid}`).get().then((d) => d.data() || {}),
  ]);
  const google = googleReviewUrl(s);
  if (req.method === 'GET') {
    return void res.json({ ...info, first: firstName(c.first) || '', rating: r.rating || 0, google: !!google });
  }
  if (req.method !== 'POST') return void res.status(405).end();
  const rating = Number(body.rating);
  if (!Number.isInteger(rating) || rating < 1 || rating > 5) return void res.status(400).json({ error: 'Pick a star rating.' });
  const feedback = rating < 5 ? String(body.feedback || '').trim().slice(0, 4000) : '';
  const same = r.rating === rating && (r.feedback || '') === feedback;
  await found.ref.update({
    rating, feedback, ratedAt: FieldValue.serverTimestamp(),
    ...(rating === 5 && google ? { sentToGoogleAt: FieldValue.serverTimestamp() } : {}),
  });
  if (!same) {
    const who = [c.first, c.last].filter(Boolean).join(' ') || 'The customer';
    const stars = `${rating} star${rating === 1 ? '' : 's'}`;
    const text = rating === 5
      ? `Rated us ${stars}${google ? ' and was sent to Google to post a review' : ''}`
      : `Rated us ${stars}${feedback ? `: "${feedback}"` : ' (no feedback written)'}`;
    await db.doc(`orgs/${org}/customers/${cid}/activity/review-rating`).set({
      kind: 'note', by: 'customer', byName: who, at: FieldValue.serverTimestamp(), text,
    });
    // 4 or fewer: the push waits for their words, which is what is worth a call.
    if (rating === 5 || feedback) {
      await send([c.ownerId].filter(Boolean), 'appointments', {
        title: rating === 5 ? '5-star rating' : `${stars} from ${who}`,
        body: rating === 5 ? `${who} rated us 5 stars.` : feedback.slice(0, 180),
        data: { kind: 'customer', customerId: cid },
      }).catch(() => {});
    }
  }
  res.json({ ok: true, go: rating === 5 ? google : '' });
});

/**
 * The customer page's review buttons. op 'link': the link, to copy.
 * op 'send', how 'text'|'email': sends the review request wording now. Either
 * way the automation does not send its own afterwards.
 */
export const reviewLink = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64), cid = str(req.data?.customerId, 64);
  if (!org || !cid) throw new HttpsError('invalid-argument', 'Pick a customer.');
  const me = await memberOf(org, uid);
  if (!me.sells) throw new HttpsError('permission-denied', 'Only closers and managers send review links.');
  const c = (await db.doc(`orgs/${org}/customers/${cid}`).get()).data();
  if (!c) throw new HttpsError('not-found', 'That customer is gone.');
  const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
  if (!googleReviewUrl(s)) {
    throw new HttpsError('failed-precondition', 'Add your Google review link first (Automations, Review request).');
  }
  const link = await reviewLinkFor(org, cid);
  const op = str(req.data?.op, 10);
  const markDone = () => Promise.all([`reviewRequest_${cid}`, `reviewText_${cid}`].map((k) =>
    db.doc(`orgs/${org}/automationLog/${k}`).set({ at: FieldValue.serverTimestamp(), manual: uid }, { merge: true })));
  if (op === 'link') {
    await markDone();
    return { link };
  }
  if (op !== 'send') throw new HttpsError('invalid-argument', 'Unknown op.');
  const rv = { ...AUTOMATION_DEFAULTS.reviewRequest, ...(s.reviewRequest || {}) };
  const { company } = await companyInfo(org);
  const how = str(req.data?.how, 10);
  if (how === 'text') {
    throw new HttpsError('failed-precondition', 'Review requests are marketing, and marketing goes by email only. Send it by email.');
  }
  if (how === 'email') {
    if (!c.email) throw new HttpsError('failed-precondition', 'They have no email address.');
    await emailCustomer(org, cid, c, {
      subject: merge(rv.subject, c, { company }), body: merge(rv.body, c, { company, reviewUrl: link }),
      marketing: false, by: uid, byName: me.name || '', company, hl: true,
    });
  } else throw new HttpsError('invalid-argument', 'Text or email?');
  await markDone();
  return { link, sent: how };
});

/**
 * How a customer can be reached, by the same rules the senders use: email
 * (any message; marketing also needs them not unsubscribed), informational
 * texts (checkbox opt-in, not STOP). Marketing texts: never.
 */
export async function reachOf(org, cid, c) {
  const to = e164(c?.phone);
  const email = !!c?.email && /@/.test(c.email);
  const optedOut = c?.smsOk === false || (!!to && (await db.doc(`orgs/${org}/smsOptOuts/${to}`).get()).exists);
  const text = !!to && !optedOut && await hasCheckboxConsent(org, to, cid);
  // Marketing never goes by text (email only).
  const textMarketing = false;
  return { email, emailMarketing: email && c.emailOk !== false, text, textMarketing, optedOut, phone: !!to, highLevel: isHighLevel(c) };
}

/**
 * The channel a message goes by: [prefer] when it can, else the other, else
 * none with why. Same order as the senders: text-first rules fall back to
 * email; email rules fall back to text for informational messages only.
 */
function channelFor(reach, { prefer = 'email', marketing = false } = {}) {
  const canText = marketing ? reach.textMarketing : reach.text;
  const canEmail = marketing ? reach.emailMarketing : reach.email;
  if (prefer === 'both' && canText && canEmail) return { channel: 'text and email' };
  if ((prefer === 'text' || prefer === 'both') && canText) return { channel: 'text' };
  if (canEmail) return { channel: 'email' };
  if (canText) return { channel: 'text' };
  const why = !reach.email && !reach.phone ? 'No email or phone on file'
    : reach.optedOut ? (reach.email ? 'Unsubscribed from email and replied STOP' : 'Replied STOP and has no email')
      : marketing && reach.text ? 'No email, and texts are only allowed about their quote (no marketing opt-in)'
        : reach.email ? 'Unsubscribed from marketing email, and no text opt-in'
          : 'No email, and no text opt-in';
  return { channel: 'none', why };
}

/** What will go out to one customer next, soonest first. Exported for the smoke tests. */
export async function nextAutomations(org, cid, now = Date.now()) {
  const c = (await db.doc(`orgs/${org}/customers/${cid}`).get()).data();
  if (!c) return { reach: null, next: [] };
  const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
  const rule = (k) => ruleOf(s, k);
  const reach = await reachOf(org, cid, c);
  const done = async (key) => (await db.doc(`orgs/${org}/automationLog/${key}`).get()).exists;
  const out = [];
  const add = (x) => out.push({ at: null, ...x, ...channelFor(reach, x) });

  if (reach.highLevel) {
    add({ name: 'Lead follow-up and appointment texts', when: 'HighLevel sends these', prefer: 'email', at: null, off: true });
  }
  // New lead follow-up.
  const fu = followUpConfig(s);
  if (fu.on && c.stage === 'lead' && ['web', 'meta', 'google'].includes(c.source) && !reach.highLevel) {
    const f = (await db.doc(`orgs/${org}/followUps/${cid}`).get()).data() || {};
    if (!f.paused && !f.stoppedAt) {
      for (const x of fu.steps.filter((y) => y.on)) {
        const at = ms(c.createdAt) + x.day * DAY;
        if (at + 2 * DAY < now || await done(`${x.id}_${cid}`)) continue;
        if (x.channel === 'text' && !fu.textsOn) continue;
        add({ name: `Lead follow-up, day ${x.day}`, at, when: `Day ${x.day} after they came in`, prefer: x.channel, only: x.channel, marketing: x.channel === 'email' });
        break;
      }
    }
  }
  // Quotes.
  const quotes = (await db.collection(`orgs/${org}/quotes`).where('customerId', '==', cid).get()).docs;
  const qf = rule('quoteFollowUp');
  for (const d of quotes) {
    const q = d.data();
    if (q.status === 'sent') {
      if (qf.on && ms(q.sentAt) && !(await done(`quoteFollowUp_${d.id}`))) {
        add({ name: `Quote ${q.number} follow-up`, at: ms(q.sentAt) + qf.days * DAY, when: `${qf.days} days after the quote was sent, if not approved` });
      }
      add({ name: `Deposit invoice for quote ${q.number}`, when: 'The moment they approve it', prefer: rule('depositInvoice')?.channel || 'both', system: true });
      if (rule('quoteThanks').on) add({ name: 'Thank-you for approving', when: 'When they approve the quote' });
    }
    if (q.status === 'approved') {
      const dep = (await db.doc(`orgs/${org}/invoices/dep-${d.id}`).get()).data();
      const agr = (await db.doc(`orgs/${org}/agreements/agr-${d.id}`).get()).data();
    }
  }
  // Invoices.
  const ir = rule('invoiceReminder');
  const invs = (await db.collection(`orgs/${org}/invoices`).where('customerId', '==', cid).where('status', '==', 'sent').get()).docs;
  for (const d of invs) {
    const i = d.data();
    // A bank payment clearing covers it: no reminder coming (same as runAutomations).
    if (ir.on && ms(i.dueAt) && !i.remindedAt && (i.total || 0) > (i.paid || 0) && !(await done(`invoiceReminder_${d.id}`))
      && (await payState(org, d.id, i)).due > 0) {
      add({ name: `Reminder: invoice ${i.number}`, at: ms(i.dueAt) + ir.days * DAY, when: `${ir.days} days after it is due, if still owed` });
    }
  }
  // Install booked.
  if (rule('installBooked').on) {
    const booked = (await db.collection(`orgs/${org}/jobs`).where('customerId', '==', cid).get()).docs
      .map((d) => d.data()).filter((j) => j.status === 'scheduled' && j.kind !== 'takedown' && ms(j.startAt) > now);
    if (!booked.length && ['quoted', 'sold'].includes(c.stage)) {
      add({ name: 'Install date notice', when: 'When their install is booked', prefer: rule('installBooked').channel });
    }
  }
  // After the install.
  if (['sold'].includes(c.stage) && rule('balanceInvoice').on) {
    add({ name: 'Balance invoice', when: 'When the install is marked done', prefer: rule('balanceInvoice').channel, system: false });
  }
  const rv = rule('reviewRequest');
  if (rv.on && s.reviewUrl && !(await done(`reviewRequest_${cid}`)) && !(await done(`reviewText_${cid}`)) && !reach.highLevel) {
    if (c.stage === 'installed') add({ name: 'Review request', at: ms(c.updatedAt) + rv.days * DAY, when: 'After the install', prefer: rv.channel, marketing: true });
    else if (['sold', 'quoted', 'appointment'].includes(c.stage)) add({ name: 'Review request', when: 'When Installed or paid in full', prefer: rv.channel, marketing: true });
  }
  // Seasonal jobs: bins out the evening before.
  const jobs = (await db.collection(`orgs/${org}/jobs`).where('customerId', '==', cid).get()).docs
    .map((d) => d.data()).filter((j) => j.status !== 'done' && j.status !== 'cancelled' && ms(j.startAt) > now);
  for (const j of jobs.sort((a, b) => ms(a.startAt) - ms(b.startAt)).slice(0, 1)) {
    if (rule('binsOut').on && /season|install|takedown|take-down/i.test(`${j.kind || ''} ${j.title || ''}`)) {
      add({ name: 'Bins-out reminder', at: ms(j.startAt) - 16 * 3600 * 1000, when: 'The evening before their job', prefer: 'text' });
    }
  }
  out.sort((a, b) => (a.at ?? Infinity) - (b.at ?? Infinity));
  return {
    reach,
    next: out.map(({ prefer, only, ...x }) => (only === 'text' && x.channel === 'email' ? { ...x, channel: 'none', why: 'Text step, and no text opt-in' } : x)),
  };
}

/**
 * The Automations tab and the customer page. op 'next' (customerId): what goes
 * out to them next. op 'log': the latest sends and blocked texts.
 */
export const automationInfo = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64);
  if (!org) throw new HttpsError('invalid-argument', 'org missing');
  const me = await memberOf(org, uid);
  if (!me.sells) throw new HttpsError('permission-denied', 'Only closers and managers see automations.');
  const op = str(req.data?.op, 10);
  if (op === 'next') {
    const cid = str(req.data?.customerId, 64);
    if (!cid) throw new HttpsError('invalid-argument', 'Pick a customer.');
    return nextAutomations(org, cid);
  }
  if (op === 'log') {
    if (!me.crm) throw new HttpsError('permission-denied', 'Managers see the send log.');
    const [sent, blocked] = await Promise.all([
      db.collection(`orgs/${org}/automationLog`).orderBy('at', 'desc').limit(60).get(),
      db.collection(`orgs/${org}/textBlocks`).orderBy('at', 'desc').limit(60).get(),
    ]);
    return {
      sent: sent.docs.filter((d) => !d.get('skipped')).map((d) => ({
        key: d.id, at: ms(d.get('at')), manual: !!d.get('manual'), channels: d.get('channels') || [],
      })),
      blocked: blocked.docs.map((d) => ({
        customerId: d.get('customerId') || '', reason: d.get('reason'), why: TEXT_BLOCK_REASONS[d.get('reason')] || d.get('reason'),
        purpose: d.get('purpose') || 'info', at: ms(d.get('at')), body: d.get('body') || '',
      })),
    };
  }
  throw new HttpsError('invalid-argument', 'Unknown op.');
});

/**
 * Training videos go straight to Cloud Storage in one streamed request (a
 * resumable session opened here), like Google Drive does. The Firebase
 * client SDK sends big files in small acknowledged chunks, which made a
 * 111 MB upload take most of an hour. op 'start' { size, contentType, ext }:
 * the session URI to PUT the file to, and the download URL it will have.
 */
export const videoUpload = onCall({ timeoutSeconds: 60 }, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64);
  if (!org) throw new HttpsError('invalid-argument', 'org missing');
  const me = await memberOf(org, uid);
  if (!me.manages) throw new HttpsError('permission-denied', 'Managers upload training videos.');
  const size = Number(req.data?.size) || 0;
  const type = str(req.data?.contentType, 60) || 'video/mp4';
  const ext = /^(mp4|mov|m4v|webm)$/.test(String(req.data?.ext)) ? req.data.ext : 'mp4';
  if (!/^video\/[\w.+-]+$/.test(type)) throw new HttpsError('invalid-argument', 'That is not a video.');
  if (size <= 0 || size > 1024 * 1024 * 1024) throw new HttpsError('invalid-argument', 'Videos up to 1 GB.');
  const bucket = getStorage().bucket();
  const path = `orgs/${org}/trainingVideos/${randomBytes(12).toString('hex')}.${ext}`;
  const token = randomBytes(16).toString('hex');
  const origin = String(req.rawRequest?.headers?.origin || '');
  const [uri] = await bucket.file(path).createResumableUpload({
    ...(/^https:\/\/[\w.-]+$/.test(origin) || /^http:\/\/localhost(:\d+)?$/.test(origin) ? { origin } : {}),
    metadata: { contentType: type, cacheControl: 'public, max-age=604800', metadata: { firebaseStorageDownloadTokens: token } },
  });
  return {
    uri, path,
    url: `https://firebasestorage.googleapis.com/v0/b/${bucket.name}/o/${encodeURIComponent(path)}?alt=media&token=${token}`,
  };
});

/** Exported for the smoke tests. */
/**
 * Emails invoices whose sendOn day has come (2026-12-03). The hourly
 * automations run sends them all inside business hours. One a person sent
 * (sendBy, their uid) goes now, any hour, from the 15-minute reminders run,
 * like Send in the app (2026-11-30). sendOn is cleared once it went.
 */
async function sendScheduledInvoices(org, now, onlyByHand, company) {
  const out = [];
  try {
    const sched = await db.collection(`orgs/${org}/invoices`).where('sendOn', '<=', Timestamp.fromMillis(now)).get();
    for (const d of sched.docs) {
      const i = d.data();
      if (onlyByHand && !i.sendBy) continue;
      const balance = (i.total || 0) - (i.paid || 0);
      if (i.status === 'void' || i.status === 'paid' || balance <= 0) {
        await d.ref.update({ sendOn: FieldValue.delete(), sendBy: FieldValue.delete() });
        continue;
      }
      const c = (await db.doc(`orgs/${org}/customers/${i.customerId}`).get()).data();
      if (!c) continue;
      company ||= (await companyInfo(org)).company;
      const mail = scheduledInvoiceEmail(i, c, { company, balance, now, link: `${PUBLIC_BASE}/i?o=${org}&id=${d.id}&t=${i.token}` });
      let byName = '';
      if (i.sendBy) byName = (await db.doc(`orgs/${org}/members/${i.sendBy}`).get()).get('name') || i.ownerName || '';
      const key = `invoiceSendOn_${d.id}_${ms(i.sendOn)}`;
      try {
        if (await once(org, key, () => emailCustomer(org, i.customerId, c, {
          ...mail, marketing: false, company, hl: true, now: true, ...(i.sendBy ? { by: i.sendBy, byName } : {}),
        }))) out.push(key);
      } catch (e) {
        logger.warn('scheduled invoice failed', { org, id: d.id, err: String(e) });
        continue; // sendOn stays: next run tries again
      }
      await d.ref.update({
        sendOn: FieldValue.delete(), sendBy: FieldValue.delete(), sendNote: FieldValue.delete(),
        status: i.status === 'draft' ? 'sent' : i.status,
        sentAt: FieldValue.serverTimestamp(), updatedAt: FieldValue.serverTimestamp(), updatedBy: i.sendBy || 'system',
      });
    }
  } catch (e) {
    logger.warn('scheduled invoices skipped', { org, err: String(e) });
  }
  return out;
}

/** Pure: the email for an invoice going out on its sendOn day. Exported for tests. */
export function scheduledInvoiceEmail(i, c, { company, balance, now, link }) {
  const due = ms(i.dueAt);
  const when = !due ? '' : due - now > 36 * 3600e3 ? `, due ${dayLabel(due)}` : due < now - 36 * 3600e3 ? `, due since ${dayLabel(due)}` : ', due today';
  const what = i.title ? `${i.title} for ${usd(balance)}` : `your invoice for ${usd(balance)}`;
  const note = String(i.sendNote || '').trim();
  return {
    subject: `${company} invoice ${i.number}${i.title ? `: ${i.title}` : ''}`,
    body: `Hi ${c.first || 'there'},\n\n${note ? `${note}\n\n` : ''}Here is ${what}${when}. You can view and pay it here:\n\n${link}\n\nThank you!\n${i.ownerName || company}`,
  };
}

export async function runAutomations(org, now = Date.now()) {
  // Everything here talks to customers: it all waits for business hours.
  if (!inTextHours(now)) return [];
  const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
  const rule = (k) => ruleOf(s, k);
  const { company } = await companyInfo(org);
  const reviewUrl = s.reviewUrl || '';
  const custCache = new Map();
  const customer = async (id) => {
    if (!custCache.has(id)) custCache.set(id, (await db.doc(`orgs/${org}/customers/${id}`).get()).data() || null);
    return custCache.get(id);
  };
  const done = [];
  const tryOne = async (key, fn) => {
    try {
      if (await once(org, key, fn)) done.push(key);
    } catch (e) {
      logger.warn('automation failed', { org, key, err: String(e) });
      if (e instanceof HttpsError) throw e; // email not set up: stop this org
    }
  };

  const qf = rule('quoteFollowUp'), qt = rule('quoteThanks');
  if (qf.on || qt.on) {
    const quotes = await db.collection(`orgs/${org}/quotes`).where('status', 'in', ['sent', 'approved']).get();
    for (const d of quotes.docs) {
      const q = d.data();
      const c = await customer(q.customerId);
      if (!c) continue;
      const extra = { company, rep: q.ownerName || company, link: `${PUBLIC_BASE}/q?o=${org}&id=${d.id}&t=${q.token}`, number: q.number };
      if (qf.on && q.status === 'sent' && ms(q.sentAt) && now - ms(q.sentAt) >= qf.days * DAY && now - ms(q.sentAt) < (qf.days + 14) * DAY) {
        await tryOne(`quoteFollowUp_${d.id}`, () => emailCustomer(org, q.customerId, c, {
          subject: merge(qf.subject, c, extra), body: merge(qf.body, c, extra), marketing: false, company, hl: true,
        }));
      }
      if (qt.on && q.status === 'approved' && ms(q.approvedAt) && now - ms(q.approvedAt) < 2 * DAY) {
        await tryOne(`quoteThanks_${d.id}`, () => emailCustomer(org, q.customerId, c, {
          subject: merge(qt.subject, c, extra), body: merge(qt.body, c, extra), marketing: false, company, hl: true,
        }));
      }
    }
  }

  // Invoices set to go out on a day (sendOn): payment plans, a corrected
  // invoice. Goes with no rule switch, since someone set the day by hand.
  done.push(...await sendScheduledInvoices(org, now, false, company));

  const ir = rule('invoiceReminder');
  if (ir.on) {
    const invs = await db.collection(`orgs/${org}/invoices`).where('status', '==', 'sent').get();
    for (const d of invs.docs) {
      const i = d.data();
      const due = ms(i.dueAt), balance = (i.total || 0) - (i.paid || 0);
      if (!due || balance <= 0 || now - due < ir.days * DAY || now - due > 60 * DAY) continue;
      // Someone already sent a reminder by hand (sent it again): skip.
      if (i.remindedAt) continue;
      // Paid by bank and still clearing: not past due, so no reminder.
      if ((await payState(org, d.id, i)).due <= 0) continue;
      const c = await customer(i.customerId);
      if (!c) continue;
      const extra = { company, number: i.number, amount: usd(balance), link: `${PUBLIC_BASE}/i?o=${org}&id=${d.id}&t=${i.token}` };
      await tryOne(`invoiceReminder_${d.id}`, () => emailCustomer(org, i.customerId, c, {
        subject: merge(ir.subject, c, extra), body: merge(ir.body, c, extra), marketing: false, company, hl: true,
      }));
    }
  }

  const rv = rule('reviewRequest'), sl = rule('staleLead');
  if ((rv.on && reviewUrl) || sl.on) {
    const cs = await db.collection(`orgs/${org}/customers`).where('stage', 'in', ['lead', 'contacted', 'appointment', 'quoted', 'installed']).get();
    for (const d of cs.docs) {
      const c = d.data();
      if (rv.on && reviewUrl && c.stage === 'installed' && now - ms(c.updatedAt) >= rv.days * DAY && now - ms(c.updatedAt) < 30 * DAY) {
        await sendReview(org, d.id, c, { rv, reviewUrl, company, now, tryOne });
      }
      const last = Math.max(ms(c.lastContactAt), ms(c.createdAt));
      if (sl.on && c.stage !== 'installed' && !isHighLevel(c) && last && now - last >= sl.days * DAY && c.ownerId) {
        const week = Math.floor(now / (7 * DAY));
        const who = [c.first, c.last].filter(Boolean).join(' ') || c.address || 'A customer';
        await tryOne(`staleLead_${d.id}_${week}`, () => send([c.ownerId], 'reminders', {
          title: 'Follow up', body: `${who} hasn't heard from us in ${Math.round((now - last) / DAY)} days.`,
          data: { kind: 'customer', customerId: d.id },
        }));
      }
    }
  }
  // Mailing list welcomes that did not go out at signup (mail not set up,
  // a send that failed). Only for signups from the last three days.
  if (rule('subscriberWelcome').on) {
    try {
      const waiting = await db.collection(`orgs/${org}/subscribers`).where('welcomeSentAt', '==', null).get();
      for (const d of waiting.docs) {
        if (d.get('status') === 'unsubscribed' || now - ms(d.get('createdAt')) > 3 * DAY) continue;
        try {
          if (await welcomeSubscriber(org, d.id)) done.push(`subscriberWelcome_${d.id}`);
        } catch (e) {
          logger.warn('welcome email failed', { org, id: d.id, err: String(e.message || e) });
          if (e instanceof HttpsError) break; // email not set up
        }
      }
    } catch (e) {
      logger.warn('welcomes skipped', { org, err: String(e) });
    }
  }
  // Emails that came up outside business hours, oldest first.
  try {
    const waiting = (await db.collection(`orgs/${org}/pendingEmails`).get()).docs.sort((a, b) => ms(a.get('at')) - ms(b.get('at')));
    for (const d of waiting) {
      const x = d.data();
      await d.ref.delete();
      const c = await customer(x.customerId);
      if (!c) continue;
      await tryOne(`pendingEmail_${d.id}`, () => emailCustomer(org, x.customerId, { ...c, email: x.email || c.email }, {
        subject: x.subject, body: x.body, marketing: x.marketing, company: x.company || company, hl: x.hl, blast: x.blast,
        ...(x.by ? { by: x.by, byName: x.byName || '' } : {}),
      }));
    }
  } catch (e) {
    logger.warn('pending emails skipped', { org, err: String(e) });
  }
  // Texts that came up outside business hours (install-booked ones only while the install is still ahead).
  if (inTextHours(now)) {
    try {
      for (const d of (await db.collection(`orgs/${org}/pendingTexts`).get()).docs) {
        const x = d.data();
        if (x.generic) {
          await d.ref.delete();
          await tryOne(`pendingText_${d.id}`, () => textOut(org, {
            customerId: x.customerId || '', phone: x.phone, body: x.body, hl: x.hl === true, purpose: x.purpose || 'info',
            ...(x.by ? { by: x.by, byName: x.byName || '' } : {}),
          }));
          continue;
        }
        if (ms(x.start) > now) {
          const c = await customer(x.customerId);
          if (c) await tryOne(d.id, () => textOut(org, { customerId: x.customerId, phone: c.phone, body: x.body, hl: true }));
        }
        await d.ref.delete();
      }
    } catch (e) {
      logger.warn('pending texts skipped', { org, err: String(e) });
    }
  }
  // Seasonal: bins-out reminders the evening before, and nudges to route
  // the season. On their own, like the follow-up below.
  try {
    await binsOutReminders(org, now, { company, rule, tryOne });
    await seasonNudges(org, now, { tryOne });
  } catch (e) {
    logger.warn('seasonal automations skipped', { org, err: String(e) });
  }
  // New lead follow-up last, and on its own: Twilio or mail not being set up
  // must not stop the automations above. Each step catches its own errors.
  const fu = followUpConfig(s);
  if (fu.on) {
    const office = await officePhone(org);
    try {
      const leads = await db.collection(`orgs/${org}/customers`).where('stage', '==', 'lead').get();
      for (const d of leads.docs) {
        for (const step of await followUpStep(org, d.id, d.data(), now, company, fu, office)) done.push(`${step}_${d.id}`);
      }
    } catch (e) {
      logger.warn('lead follow-up skipped', { org, err: String(e) });
    }
  }
  return done;
}

export const automations = onSchedule({ schedule: 'every 60 minutes', timeZone: TZ, timeoutSeconds: 540 }, async () => {
  const orgs = await db.collection('orgs').get();
  for (const o of orgs.docs) {
    try {
      await runAutomations(o.id);
    } catch (e) {
      logger.warn('automations skipped', { org: o.id, err: String(e) });
    }
    try {
      await clearStaleSteps(o.id);
    } catch (e) {
      logger.warn('stale steps skipped', { org: o.id, err: String(e) });
    }
  }
});

/**
 * A follow-up the customer has moved past: the new-lead call once they have
 * an appointment (or anything later), a no-answer call-back once they bought
 * or were lost, anything at all once lost, and any on a HighLevel lead or
 * appointment. Replies and take-downs stay.
 */
export function staleStep(c) {
  const step = c.nextStep || '';
  if (!step) return false;
  const at = stageRank(c.stage);
  // HighLevel follows up its own leads; Porchlight picks them up once quoted.
  if (isHighLevel(c) && at <= STAGES.indexOf('appointment')) return true;
  if (/^Call (new |back: new)/.test(step)) return at >= STAGES.indexOf('contacted');
  if (/^Call back: no answer/.test(step)) return at >= STAGES.indexOf('sold');
  return c.stage === 'lost';
}

/** A stage move clears the follow-up it made pointless. */
export const followUpResolved = onDocumentUpdated('orgs/{org}/customers/{id}', async (event) => {
  const before = event.data.before.data(), c = event.data.after.data();
  if (!c || before?.stage === c.stage || !staleStep(c)) return;
  await event.data.after.ref.update({ nextStep: '', followUpAt: null, updatedAt: FieldValue.serverTimestamp(), updatedBy: 'system' });
});

/** The same for customers already sitting on one (and any a stage move missed). Only ones with a follow-up are read. */
export async function clearStaleSteps(org) {
  const snap = await db.collection(`orgs/${org}/customers`).where('followUpAt', '!=', null).get();
  const stale = snap.docs.filter((d) => staleStep(d.data()));
  await inBatches(stale, (b, d) => b.update(d.ref, { nextStep: '', followUpAt: null, updatedAt: FieldValue.serverTimestamp(), updatedBy: 'system' }));
  return stale.length;
}

// ------------------------------------------------------------------ email inbox
//
// SETUP: nothing extra: it signs in over IMAP with the same address and app
// password as sending (private/email). SERVICES.md#email.
//
// Every email with a customer shows in the app's Inbox (orgs/{org}/messages,
// channel 'email'), next to their texts. Porchlight's own sends are logged
// by emailCustomer. Everything else comes from the company Gmail
// (private/email, the same app password that sends): emailSync reads
// "All Mail" every five minutes for new mail to or from a customer, and
// once per customer address pulls their whole history. Mail with people
// who are not customers is never copied. Marketing stays out: blasts carry
// X-Porchlight-Blast, and older ones are recognized by their campaign
// subject. A message's doc id comes from its Message-ID, so a Porchlight
// send and its copy in Gmail are one message.
// private/emailSync: { uidValidity, lastUid, history: { <addr hash>: ms } }.

const addrOf = (a) => String(a || '').replace(/^.*</, '').replace(/>.*$/, '').trim().toLowerCase();

/** The Inbox doc id for one email with one customer. */
export function emailDocId(messageId, cid) {
  const mid = String(messageId || '').replace(/[<>\s]/g, '').toLowerCase();
  const h = mid ? createHash('sha1').update(mid).digest('hex') : randomBytes(20).toString('hex');
  return `em_${h}_${cid}`.slice(0, 120);
}

/** A reply without the quoted email under it. */
export function stripQuoted(text) {
  const lines = String(text || '').replace(/\r/g, '').split('\n');
  const out = [];
  for (let i = 0; i < lines.length; i++) {
    const l = lines[i];
    if (/^On .*wrote:\s*$/.test(l) || (/^On /.test(l) && /wrote:\s*$/.test(lines[i + 1] || ''))) break;
    if (/^-{2,}\s*Original Message/i.test(l) || /^_{10,}\s*$/.test(l)) break;
    if (/^\s*>/.test(l)) continue;
    out.push(l);
  }
  return out.join('\n').replace(/\n{3,}/g, '\n\n').trim();
}

const htmlText = (h) => String(h || '').replace(/<(style|script)[\s\S]*?<\/\1>/gi, '').replace(/<br\s*\/?>/gi, '\n')
  .replace(/<\/(p|div|tr|li|h\d)>/gi, '\n').replace(/<[^>]+>/g, ' ').replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&')
  .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&#39;|&apos;/g, "'").replace(/&quot;/g, '"')
  .replace(/[ \t]+/g, ' ').replace(/\n\s+/g, '\n').trim();

/** address -> [{ org, id, name, ownerId }] for every customer with an email. */
/** The company the shared inbox belongs to: private/email.org, else the
 * install's one company (instance/lock), else the texting company. Mail is
 * only ever filed into that company, never into another one's customers. */
async function inboxOrg(cfg) {
  if (cfg?.org) return String(cfg.org);
  const lock = (await db.doc('instance/lock').get()).get('orgId');
  if (lock) return String(lock);
  return String((await db.doc('private/twilio').get()).get('org') || '');
}

async function customerAddresses(org) {
  const map = new Map();
  for (const o of [{ id: org }]) {
    for (const d of (await db.collection(`orgs/${o.id}/customers`).get()).docs) {
      const e = String(d.get('email') || '').trim().toLowerCase();
      if (!EMAIL_RE.test(e)) continue;
      if (!map.has(e)) map.set(e, []);
      map.get(e).push({ org: o.id, id: d.id, name: [d.get('first'), d.get('last')].filter(Boolean).join(' '), ownerId: d.get('ownerId') || '' });
    }
  }
  return map;
}

/** Subjects of sent blasts, as patterns ({first} matches anything). */
async function blastSubjects(org) {
  const out = [];
  for (const o of [{ id: org }]) {
    for (const d of (await db.collection(`orgs/${o.id}/campaigns`).get()).docs) {
      const s = String(d.get('subject') || '').trim();
      if (!s || d.get('status') === 'draft') continue;
      const re = s.split(/\{\w+\}/).map((p) => p.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('.*');
      out.push(new RegExp(`^${re}$`, 'i'));
    }
  }
  return out;
}

const listAddrs = (v) => (Array.isArray(v) ? v : v ? [v] : []).flatMap((x) => x.value || []).map((x) => addrOf(x.address));

/**
 * Files one parsed email under each customer it is with. [live]: it just
 * arrived, so a reply from a customer is unread, goes on their timeline and
 * follow-ups, and the team hears about it. Returns how many were filed.
 */
export async function fileEmail(parsed, { me, customers, blasts, live = false, now = Date.now() }) {
  const from = listAddrs(parsed.from)[0] || '';
  const out = me.has(from);
  const subject = String(parsed.subject || '').slice(0, 200);
  // mailparser files List-Unsubscribe under 'list' ({ unsubscribe }).
  const unsub = !!parsed.headers?.get?.('list')?.unsubscribe || parsed.headers?.has?.('list-unsubscribe');
  if (parsed.headers?.has?.('x-porchlight-blast')) return 0;
  if (out && unsub && blasts.some((re) => re.test(subject))) return 0;
  const parties = out ? [...listAddrs(parsed.to), ...listAddrs(parsed.cc)] : [from];
  const at = parsed.date instanceof Date && !isNaN(parsed.date) ? parsed.date : new Date(now);
  const fresh = live && !out && now - at.getTime() < 2 * DAY;
  const body = stripQuoted(parsed.text || htmlText(parsed.html)).slice(0, 5000);
  let n = 0;
  for (const addr of new Set(parties)) {
    for (const cust of customers.get(addr) || []) {
      const ref = db.doc(`orgs/${cust.org}/messages/${emailDocId(parsed.messageId, cust.id)}`);
      try {
        await ref.create({
          channel: 'email', email: addr, phone: '', customerId: cust.id, dir: out ? 'out' : 'in', subject, body,
          by: out ? 'gmail' : 'customer', byName: out ? 'Gmail' : cust.name, read: !fresh, at: Timestamp.fromDate(at), via: 'gmail',
        });
      } catch {
        continue; // already filed (Porchlight sent it, or an earlier run)
      }
      n++;
      if (!fresh) continue;
      const cref = db.doc(`orgs/${cust.org}/customers/${cust.id}`);
      const ts = FieldValue.serverTimestamp();
      await cref.collection('activity').add({ kind: 'email', by: 'customer', byName: 'Customer', at: ts, text: `Emailed us: ${subject || '(no subject)'}`.slice(0, 2000) });
      await cref.update({ lastContactAt: ts, followUpAt: Timestamp.now(), nextStep: 'Reply to their email' });
      await db.doc(`orgs/${cust.org}/followUps/${cust.id}`).set({ stoppedAt: ts, reason: 'replied' }, { merge: true });
      await send([...(await managerIds(cust.org)), cust.ownerId], 'appointments', {
        title: `Email from ${cust.name || addr}`, body: (subject ? `${subject}: ` : '') + body.slice(0, 160),
        data: { kind: 'customer', customerId: cust.id },
      });
    }
  }
  return n;
}

async function fetchAndFile(client, uid, ctx) {
  const m = await client.fetchOne(String(uid), { source: { maxLength: 400000 } }, { uid: true });
  if (!m?.source) return 0;
  return fileEmail(await (await loadParser())(m.source, { skipImageLinks: true, skipTextToHtml: true }), ctx);
}

/**
 * One pass over the company Gmail: new mail since last time, then customer
 * histories until [budgetMs] runs out (the next run carries on). [client]
 * stands in for Gmail in the smoke test.
 */
export async function syncEmail({ budgetMs = 230000, client: given = null, now = Date.now() } = {}) {
  const cfg = (await db.doc('private/email').get()).data();
  if (!cfg?.user || !cfg?.pass || (cfg.transport === 'json' && !given)) return { skipped: true };
  const started = Date.now();
  const org = await inboxOrg(cfg);
  if (!org) { logger.warn('emailSync: no company to file mail into; set private/email.org'); return { skipped: true }; }
  const customers = await customerAddresses(org);
  if (!customers.size) return { skipped: true };
  const me = new Set([cfg.user, cfg.from].filter(Boolean).map(addrOf));
  const ctx = { me, customers, blasts: await blastSubjects(org), now };
  const stateRef = db.doc('private/emailSync');
  const state = (await stateRef.get()).data() || {};
  const client = given || new (await loadImapFlow())({
    host: 'imap.gmail.com', port: 993, secure: true, logger: false,
    auth: { user: String(cfg.user).trim(), pass: String(cfg.pass).replace(/\s+/g, '') },
  });
  let filed = 0, histories = 0;
  await client.connect();
  try {
    const box = (await client.list()).find((b) => b.specialUse === '\\All')?.path || '[Gmail]/All Mail';
    const lock = await client.getMailboxLock(box, { readOnly: true });
    try {
      const validity = String(client.mailbox.uidValidity);
      const top = Number(client.mailbox.uidNext) - 1;
      // First run (or Gmail renumbered): start from now; histories cover the past.
      const last = state.uidValidity === validity ? Number(state.lastUid) || 0 : top;
      if (top > last) {
        const mine = [];
        for await (const m of client.fetch(`${last + 1}:*`, { uid: true, envelope: true }, { uid: true })) {
          if (m.uid <= last) continue;
          const e = m.envelope || {};
          const addrs = [...(e.from || []), ...(e.to || []), ...(e.cc || [])].map((x) => addrOf(x.address));
          if (addrs.some((a) => customers.has(a))) mine.push(m.uid);
        }
        for (const uid of mine) filed += await fetchAndFile(client, uid, { ...ctx, live: true });
      }
      await stateRef.set({ uidValidity: validity, lastUid: Math.max(top, last) }, { merge: true });

      // Histories: every email ever with each customer address, once.
      const done = state.history || {};
      for (const addr of customers.keys()) {
        if (Date.now() - started > budgetMs) break;
        const h = createHash('sha1').update(addr).digest('hex').slice(0, 16);
        if (done[h]) continue;
        const uids = (await client.search({ or: [{ from: addr }, { to: addr }, { cc: addr }] }, { uid: true })) || [];
        let all = true;
        for (const uid of uids) {
          if (Date.now() - started > budgetMs) {
            all = false;
            break;
          }
          filed += await fetchAndFile(client, uid, ctx);
        }
        if (!all) break;
        await stateRef.set({ history: { [h]: Date.now() } }, { merge: true });
        histories++;
      }
    } finally {
      lock.release();
    }
  } finally {
    await client.logout().catch(() => {});
  }
  return { filed, histories };
}

/**
 * The timeline's Sync button: pulls new email right away (instead of within 5
 * minutes) and, for a HighLevel customer, runs the HighLevel pull now.
 */
export const timelineSync = onCall({ timeoutSeconds: 540, memory: '512MiB' }, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64), cid = str(req.data?.customerId, 64);
  if (!org || !cid) throw new HttpsError('invalid-argument', 'Pick a customer.');
  await memberOf(org, uid);
  const out = { emails: 0, highLevel: false };
  try {
    const r = await syncEmail({ budgetMs: 60000 });
    out.emails = (r?.filed || 0) + (r?.histories || 0);
  } catch (e) {
    logger.warn('timelineSync email', { err: String(e.message || e) });
  }
  const c = (await db.doc(`orgs/${org}/customers/${cid}`).get()).data();
  const hl = (await hlStatus(org).get()).data() || {};
  if (c && isHighLevel(c) && hl.connected && !(hl.syncing && Date.now() - ms(hl.syncStartedAt) < 10 * 60 * 1000)) {
    try {
      await syncHighLevel(org);
      out.highLevel = true;
    } catch (e) {
      logger.warn('timelineSync highlevel', { org, err: String(e.message || e) });
    }
  }
  return out;
});

export const emailSync = onSchedule({ schedule: 'every 5 minutes', timeZone: TZ, timeoutSeconds: 300, memory: '512MiB' }, async () => {
  try {
    const r = await syncEmail();
    if (r.filed || r.histories) logger.info('emailSync', r);
  } catch (e) {
    logger.warn('emailSync failed', { err: String(e.message || e) });
  }
});

// ------------------------------------------------------------------ API and webhooks
//
// SETUP: built in, no outside account. Managers make keys and webhooks in
// the app (Business settings -> Connections & API). Reference for
// developers: hosting/api-docs.html. SERVICES.md#api-keys-and-webhooks.
//
// For outside tools: Zapier, Make, a marketing partner's own software. A
// manager or marketer creates an API key in the app (Business Settings >
// Connections); it is shown once and stored only as a SHA-256 hash:
//   apiKeys/{hash}               { org, keyId }        no client access
//   orgs/{org}/apiKeys/{keyId}   { name, prefix, ... } what the app lists
// A key works while the person who made it is still active as an owner,
// manager or marketer. Requests go to API_BASE with
// "Authorization: Bearer <key>". The docs are hosting/api-docs.html.
//
// Webhooks: orgs/{org}/webhooks/{id} { url, events, secret, on }. Each event
// is POSTed as JSON { id, event, createdAt, data } with the header
//   X-Porchlight-Signature: t=<unix seconds>,v1=<hex HMAC-SHA256 of "<t>.<body>">
// signed with the webhook's secret. One retry on a network error or 5xx.

const API_BASE = 'https://your-project-id.web.app/api/v1';
const HOOK_EVENTS_OUT = ['customer.created', 'customer.stage_changed', 'quote.approved', 'invoice.paid', 'subscriber.created', 'inventory.low'];
// 'backburner' (parked) sits after 'lost' so index comparisons never treat it as further along.
const STAGES = ['lead', 'contacted', 'appointment', 'quoted', 'sold', 'installed', 'lost', 'backburner'];
/** How far along, for "moved forward" checks: the Backburner counts as the start again. */
const stageRank = (s) => (s === 'backburner' ? 0 : Math.max(0, STAGES.indexOf(s || 'lead')));
const STAGE_LABEL = {
  lead: 'Lead', contacted: 'Contacted', appointment: 'Appointment', quoted: 'Quoted', sold: 'Sold', installed: 'Installed', lost: 'Lost',
  backburner: 'Backburner',
};
const CRM_ROLES = ['owner', 'manager', 'marketing'];

const iso = (t) => (ms(t) ? new Date(ms(t)).toISOString() : null);
const dollars = (c) => Math.round(Number(c) || 0) / 100;

function apiCustomer(c) {
  return {
    id: c.id, first: c.first || '', last: c.last || '', name: [c.first, c.last].filter(Boolean).join(' '),
    phone: c.phone || '', email: c.email || '', address: c.address || '', city: c.city || '',
    stage: c.stage, tags: c.tags || [], source: c.source || '', notes: c.notes || '',
    emailOk: c.emailOk !== false, smsOk: c.smsOk === true, nextStep: c.nextStep || '',
    followUpAt: iso(c.followUpAt), apptAt: iso(c.apptAt), lastContactAt: iso(c.lastContactAt),
    ownerName: c.ownerName || '', assignedName: c.assignedName || c.ownerName || '',
    createdAt: iso(c.createdAt), updatedAt: iso(c.updatedAt),
  };
}

function apiQuote(org, q) {
  const o = boughtOption(q);
  return {
    id: q.id, number: q.number || '', customerId: q.customerId || '', customerName: q.customerName || '',
    status: q.status || 'draft', total: o ? dollars(quoteTotals(q, o).total) : null,
    sentAt: iso(q.sentAt), approvedAt: iso(q.approvedAt), createdAt: iso(q.createdAt),
    link: q.token ? `https://your-project-id.web.app/q?o=${org}&id=${q.id}&t=${q.token}` : null,
  };
}

function apiInvoice(org, i) {
  return {
    id: i.id, number: i.number || '', customerId: i.customerId || '', customerName: i.customerName || '',
    status: i.status || 'draft', total: dollars(i.total), paid: dollars(i.paid),
    balance: dollars(Math.max(0, (Number(i.total) || 0) - (Number(i.paid) || 0))),
    dueAt: iso(i.dueAt), sentAt: iso(i.sentAt), paidAt: iso(i.paidAt), createdAt: iso(i.createdAt),
    link: i.token ? `https://your-project-id.web.app/i?o=${org}&id=${i.id}&t=${i.token}` : null,
  };
}

const keyHash = (key) => createHash('sha256').update(key).digest('hex');

/** The org and key behind a request, or null. */
async function apiAuth(req) {
  const h = String(req.get('authorization') || '');
  const key = h.match(/^Bearer\s+(\S+)$/i)?.[1] || String(req.get('x-api-key') || '')
    // HighLevel's webhook action is a URL and fields, so it carries the key in the URL.
    || (/\/highlevel\/?$/.test(req.path || '') ? String(req.query?.key || '') : '');
  if (!/^pl_[a-f0-9]{48}$/.test(key)) return null;
  const ix = (await db.doc(`apiKeys/${keyHash(key)}`).get()).data();
  if (!ix?.org || !ix.keyId) return null;
  const ref = db.doc(`orgs/${ix.org}/apiKeys/${ix.keyId}`);
  const k = (await ref.get()).data();
  if (!k) return null;
  // A key dies with its maker's access: removed, deactivated, or demoted.
  const m = (await db.doc(`orgs/${ix.org}/members/${k.createdBy}`).get()).data();
  if (!m || m.active !== true || !hasRole(m, ...CRM_ROLES)) return null;
  if (!ms(k.lastUsedAt) || Date.now() - ms(k.lastUsedAt) > 60_000) {
    ref.update({ lastUsedAt: FieldValue.serverTimestamp() }).catch(() => {});
  }
  return { org: ix.org, keyId: ix.keyId, name: k.name || 'API' };
}

class ApiError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

const str = (v, n) => String(v ?? '').trim().slice(0, n);

/** A PATCH body checked against what the customer rules allow. */
function customerPatch(body, c) {
  const u = {};
  for (const [f, n] of [['first', 80], ['last', 80], ['phone', 32], ['email', 160], ['address', 160], ['city', 80], ['nextStep', 200], ['notes', 10000]]) {
    if (body[f] !== undefined) u[f] = f === 'email' ? str(body[f], n).toLowerCase() : f === 'phone' ? fmtPhone(body[f]) : str(body[f], n);
  }
  if (body.stage !== undefined) {
    if (!STAGES.includes(body.stage)) throw new ApiError(400, `stage must be one of ${STAGES.join(', ')}`);
    u.stage = body.stage;
  }
  if (body.tags !== undefined || body.addTags !== undefined || body.removeTags !== undefined) {
    const list = (v) => (Array.isArray(v) ? v : v == null ? [] : [v]).map((t) => str(t, 40)).filter(Boolean);
    let tags = body.tags !== undefined ? list(body.tags) : [...(c.tags || [])];
    for (const t of list(body.addTags)) if (!tags.includes(t)) tags.push(t);
    const drop = new Set(list(body.removeTags).map((t) => t.toLowerCase()));
    tags = tags.filter((t) => !drop.has(t.toLowerCase()));
    if (tags.length > 20) throw new ApiError(400, 'at most 20 tags');
    u.tags = tags;
  }
  if (body.followUpAt !== undefined) {
    if (body.followUpAt === null) u.followUpAt = null;
    else {
      const t = Date.parse(body.followUpAt);
      if (Number.isNaN(t)) throw new ApiError(400, 'followUpAt must be an ISO date or null');
      u.followUpAt = Timestamp.fromMillis(t);
    }
  }
  if (body.emailOk !== undefined) {
    if (typeof body.emailOk !== 'boolean') throw new ApiError(400, 'emailOk must be true or false');
    u.emailOk = body.emailOk;
  }
  // Texts need the customer's own consent, so the API can only turn them off.
  if (body.smsOk !== undefined) {
    if (body.smsOk !== false) throw new ApiError(400, 'smsOk can only be set to false; texts need the customer\'s consent');
    u.smsOk = false;
  }
  return u;
}

/**
 * A new lead's fields, from our own names or the ones other tools send:
 * HighLevel's webhook action (first_name, last_name, contact_id, address1,
 * postal_code, tags as "a, b", its Custom Data under customData), Zapier,
 * Make. Custom Data the API has no field for goes into the notes, one
 * "Label: value" line each.
 */
function leadFields(body) {
  const cd = body.customData && typeof body.customData === 'object' && !Array.isArray(body.customData) ? body.customData : {};
  const all = { ...body, ...cd };
  const used = new Set();
  const pick = (...ks) => {
    for (const k of ks) {
      used.add(k);
      const v = all[k];
      if (v != null && v !== '' && typeof v !== 'object') return v;
    }
    return undefined;
  };
  const out = {
    externalId: pick('externalId', 'id', 'contact_id', 'contactId'),
    first: pick('first', 'first_name', 'firstName'),
    last: pick('last', 'last_name', 'lastName'),
    name: pick('name', 'full_name', 'fullName'),
    email: pick('email'),
    phone: pick('phone', 'phone_number', 'phoneNumber'),
    street: pick('street', 'address', 'address1'),
    city: pick('city'),
    state: pick('state'),
    zip: pick('zip', 'postal_code', 'postalCode'),
    interest: pick('interest'),
    source: pick('source', 'contact_source', 'contactSource'),
    utmSource: pick('utmSource', 'utm_source'),
    utmCampaign: pick('utmCampaign', 'utm_campaign'),
    fbclid: pick('fbclid'), fbc: pick('fbc'), fbp: pick('fbp'),
    gclid: pick('gclid', 'gbraid', 'wbraid'),
    consentText: pick('consentText'),
  };
  for (const k of ['message', 'notes', 'tags', 'smsConsent', 'customData']) used.add(k);
  out.smsConsent = all.smsConsent === true;
  const tags = Array.isArray(all.tags) ? all.tags : typeof all.tags === 'string' ? all.tags.split(',') : [];
  out.tags = tags.map((t) => str(t, 40)).filter(Boolean);
  const label = (k) => k.replace(/[_-]+/g, ' ').replace(/([a-z])([A-Z])/g, '$1 $2').replace(/^./, (c) => c.toUpperCase());
  const extras = Object.entries(cd)
    .filter(([k, v]) => !used.has(k) && v != null && typeof v !== 'object' && String(v).trim())
    .map(([k, v]) => `${label(k)}: ${str(v, 300)}`);
  out.message = [pick('message', 'notes'), ...extras].filter(Boolean).join('\n');
  return Object.fromEntries(Object.entries(out).filter(([, v]) => v !== undefined && v !== ''));
}

async function apiRoute(req, key) {
  const { org } = key;
  const parts = (req.path || '/').split('/').filter(Boolean);
  if (parts[0] === 'api') parts.shift();
  if (parts[0] !== 'v1') throw new ApiError(404, 'Not found. Paths start with /api/v1');
  const [, col, id, sub] = parts;
  const m = req.method;
  const body = req.body && typeof req.body === 'object' ? req.body : {};
  const customers = db.collection(`orgs/${org}/customers`);

  if (!col || col === 'me') {
    if (m !== 'GET') throw new ApiError(405, 'Use GET');
    const { company } = await companyInfo(org);
    return { org, company, key: key.name, stages: STAGES, events: HOOK_EVENTS_OUT };
  }

  if (col === 'customers' && !id) {
    if (m === 'GET') {
      const q = req.query || {};
      let ref = customers;
      if (q.stage) {
        if (!STAGES.includes(q.stage)) throw new ApiError(400, `stage must be one of ${STAGES.join(', ')}`);
        ref = ref.where('stage', '==', q.stage);
      } else if (q.email) ref = ref.where('email', '==', str(q.email, 160).toLowerCase());
      else if (q.updatedSince) {
        const t = Date.parse(q.updatedSince);
        if (Number.isNaN(t)) throw new ApiError(400, 'updatedSince must be an ISO date');
        ref = ref.where('updatedAt', '>=', Timestamp.fromMillis(t));
      }
      let rows = (await ref.get()).docs.map((d) => d.data());
      if (q.tag) rows = rows.filter((c) => (c.tags || []).some((t) => String(t).toLowerCase() === String(q.tag).toLowerCase()));
      if (q.phone) rows = rows.filter((c) => digits10(c.phone) === digits10(q.phone));
      if (q.updatedSince) rows = rows.filter((c) => ms(c.updatedAt) >= Date.parse(q.updatedSince));
      rows.sort((a, b) => ms(b.updatedAt) - ms(a.updatedAt));
      const limit = Math.min(200, Math.max(1, Number(q.limit) || 50));
      const start = Math.max(0, Number(q.cursor) || 0);
      const page = rows.slice(start, start + limit);
      return { data: page.map(apiCustomer), nextCursor: start + limit < rows.length ? String(start + limit) : null };
    }
    if (m === 'POST') {
      const b = leadFields(body);
      const extId = str(b.externalId, 60).replace(/[^\w-]/g, '');
      const lead = { ...b, id: extId || randomBytes(8).toString('hex') };
      if (!str(lead.name, 160) && !str(lead.first, 80) && !str(lead.email, 160) && !digits10(lead.phone)) {
        throw new ApiError(400, 'Give at least a name, email or phone');
      }
      if (lead.smsConsent === true && !str(lead.consentText, 600)) {
        throw new ApiError(400, 'smsConsent needs consentText: the exact consent words the customer agreed to');
      }
      const r = await intakeWebLead(org, lead, {
        prefix: 'a', by: 'api', name: key.name, where: key.name, tag: 'API', kind: 'lead',
      });
      return { status: r.created ? 201 : 200, body: { ...r, customer: apiCustomer((await customers.doc(r.id).get()).data()) } };
    }
    throw new ApiError(405, 'Use GET or POST');
  }

  if (col === 'customers' && id) {
    const ref = customers.doc(id);
    const snap = await ref.get();
    if (!snap.exists) throw new ApiError(404, 'No customer with that id');
    const c = snap.data();
    if (!sub) {
      if (m === 'GET') return apiCustomer(c);
      if (m === 'PATCH') {
        const u = customerPatch(body, c);
        if (!Object.keys(u).length) throw new ApiError(400, 'Nothing to change');
        await ref.update({ ...u, updatedBy: 'api', updatedAt: FieldValue.serverTimestamp() });
        if (u.stage && u.stage !== c.stage) {
          await ref.collection('activity').add({
            kind: 'stage', by: 'api', byName: key.name, at: FieldValue.serverTimestamp(),
            text: `${STAGE_LABEL[c.stage] || c.stage} → ${STAGE_LABEL[u.stage]}`,
          });
        }
        return apiCustomer((await ref.get()).data());
      }
      throw new ApiError(405, 'Use GET or PATCH');
    }
    if (sub === 'notes') {
      if (m !== 'POST') throw new ApiError(405, 'Use POST');
      const text = str(body.text, 2000);
      if (!text) throw new ApiError(400, 'text is required');
      const a = await ref.collection('activity').add({ kind: 'note', by: 'api', byName: key.name, at: FieldValue.serverTimestamp(), text });
      return { status: 201, body: { id: a.id } };
    }
    if (sub === 'activity') {
      if (m !== 'GET') throw new ApiError(405, 'Use GET');
      const acts = await ref.collection('activity').orderBy('at', 'desc').limit(100).get();
      return { data: acts.docs.map((d) => ({ id: d.id, kind: d.get('kind'), text: d.get('text'), byName: d.get('byName') || '', at: iso(d.get('at')) })) };
    }
    throw new ApiError(404, 'Not found');
  }

  if (col === 'highlevel' && !id) {
    if (m !== 'POST') throw new ApiError(405, 'Use POST');
    return { status: 200, body: await highLevelIn(org, body, req.query || {}) };
  }

  if (col === 'quotes' || col === 'invoices') {
    if (m !== 'GET') throw new ApiError(405, 'Use GET');
    const shape = col === 'quotes' ? apiQuote : apiInvoice;
    const ref = db.collection(`orgs/${org}/${col}`);
    if (id) {
      const d = await ref.doc(id).get();
      if (!d.exists) throw new ApiError(404, `No ${col.slice(0, -1)} with that id`);
      return shape(org, d.data());
    }
    const q = req.query || {};
    let rows = (await (q.customerId ? ref.where('customerId', '==', str(q.customerId, 64)) : ref).get()).docs.map((d) => d.data());
    if (q.status) rows = rows.filter((x) => x.status === q.status);
    rows.sort((a, b) => ms(b.createdAt) - ms(a.createdAt));
    const limit = Math.min(200, Math.max(1, Number(q.limit) || 50));
    const start = Math.max(0, Number(q.cursor) || 0);
    return {
      data: rows.slice(start, start + limit).map((x) => shape(org, x)),
      nextCursor: start + limit < rows.length ? String(start + limit) : null,
    };
  }

  if (col === 'subscribers' && !id) {
    if (m !== 'POST') throw new ApiError(405, 'Use POST');
    try {
      const r = await intakeSubscriber(org, { email: body.email, source: str(body.source, 60) || key.name, code: body.code });
      return { status: r.created ? 201 : 200, body: r };
    } catch (e) {
      if (String(e.message) === 'email missing') throw new ApiError(400, 'A valid email is required');
      throw e;
    }
  }

  throw new ApiError(404, 'Not found');
}

export const api = onRequest({ cors: false }, async (req, res) => {
  try {
    const key = await apiAuth(req);
    if (!key) return void res.status(401).json({ error: 'Missing or invalid API key. Send "Authorization: Bearer pl_..."' });
    const out = await apiRoute(req, key);
    if (out && typeof out.status === 'number' && 'body' in out) res.status(out.status).json(out.body);
    else res.json(out);
  } catch (e) {
    if (e instanceof ApiError) return void res.status(e.status).json({ error: e.message });
    logger.error('api failed', { path: req.path, err: String(e.message || e) });
    res.status(500).json({ error: 'Something went wrong on our side.' });
  }
});

// ---- webhooks out

function privateIp(ip) {
  if (net.isIPv4(ip)) {
    const [a, b] = ip.split('.').map(Number);
    return a === 0 || a === 10 || a === 127 || a >= 224 || (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31)
      || (a === 192 && b === 168) || (a === 100 && b >= 64 && b <= 127) || (a === 198 && (b === 18 || b === 19));
  }
  const v = ip.toLowerCase();
  if (v.startsWith('::ffff:')) return privateIp(v.slice(7));
  return v === '::' || v === '::1' || v.startsWith('fc') || v.startsWith('fd') || v.startsWith('fe8') || v.startsWith('fe9')
    || v.startsWith('fea') || v.startsWith('feb') || v.startsWith('ff');
}

/** Only public https addresses: never the server's own network. */
async function checkHookUrl(raw) {
  let u;
  try {
    u = new URL(String(raw || '').trim());
  } catch {
    throw new Error('That is not a web address.');
  }
  if (u.protocol !== 'https:') throw new Error('The address must start with https://');
  if (u.username || u.password) throw new Error('Leave the username and password out of the address.');
  const host = u.hostname.replace(/^\[|\]$/g, '');
  if (/^(localhost|metadata)$/i.test(host) || /\.(internal|local|localhost)$/i.test(host)) throw new Error('That address is not allowed.');
  const addrs = net.isIP(host) ? [{ address: host }] : await dnsLookup(host, { all: true }).catch(() => []);
  if (!addrs.length) throw new Error('That address does not exist.');
  if (addrs.some((a) => privateIp(a.address))) throw new Error('That address is not allowed.');
  return u.toString();
}

async function postHook(ref, h, body) {
  let status = 0, error = '';
  for (let attempt = 0; attempt < 2; attempt++) {
    status = 0;
    error = '';
    try {
      await checkHookUrl(h.url);
      const t = Math.floor(Date.now() / 1000);
      const sig = createHmac('sha256', h.secret).update(`${t}.${body}`).digest('hex');
      const r = await fetch(h.url, {
        method: 'POST', redirect: 'manual', body, signal: AbortSignal.timeout(10000),
        headers: { 'Content-Type': 'application/json', 'User-Agent': 'Porchlight-Webhooks/1', 'X-Porchlight-Signature': `t=${t},v1=${sig}` },
      });
      status = r.status;
      if (r.status >= 200 && r.status < 300) break;
      error = `HTTP ${r.status}`;
      if (r.status < 500) break;
    } catch (e) {
      error = String(e.message || e).slice(0, 200);
      if (/not allowed|must start|does not exist|not a web address/.test(error)) break;
    }
    if (attempt === 0) await new Promise((ok) => setTimeout(ok, 2000));
  }
  await ref.update({
    lastAt: FieldValue.serverTimestamp(), lastStatus: status, lastError: error,
    failures: error ? FieldValue.increment(1) : 0,
  }).catch(() => {});
  if (error) logger.warn('webhook failed', { hook: ref.path, status, error });
  return { status, error };
}

async function fireHooks(org, event, data) {
  const hooks = (await db.collection(`orgs/${org}/webhooks`).where('on', '==', true).get()).docs
    .filter((d) => (d.get('events') || []).includes(event));
  if (!hooks.length) return;
  const body = JSON.stringify({ id: `evt_${randomBytes(12).toString('hex')}`, event, createdAt: new Date().toISOString(), data });
  await Promise.all(hooks.map((d) => postHook(d.ref, d.data(), body)));
}

/**
 * Stamps when a customer's stage changed, whoever changed it (app, HighLevel,
 * a paid invoice, the API). The app sets stageAt itself; this fills it in for
 * every other writer. Sold and Installed customers leave the pipeline board
 * 2 months after (Customer.archived). Only stage changes re-fire the other
 * customer triggers, so this write sets nothing else off.
 */
export const stageStamp = onDocumentUpdated('orgs/{org}/customers/{id}', async (event) => {
  const before = event.data.before.data(), c = event.data.after.data();
  if (before.stage === c.stage) return;
  // Deposit paid (Sold): the sales rep does the install handoff, once.
  if (c.stage === 'sold') await handoffAsk(event.params.org, event.params.id, c).catch((e) => logger.error('handoff ask failed', String(e.message || e)));
  if (ms(c.stageAt) && ms(c.stageAt) !== ms(before.stageAt)) return;
  await event.data.after.ref.update({ stageAt: FieldValue.serverTimestamp() });
});

/** Tells the customer's rep (else the managers) to do the install handoff, unless it is done. */
async function handoffAsk(org, customerId, c) {
  if ((await db.doc(`orgs/${org}/handoffs/${customerId}`).get()).exists) return;
  await once(org, `handoffAsk_${customerId}`, async () => {
    const who = [c.first, c.last].filter(Boolean).join(' ') || c.address || 'A customer';
    const to = c.ownerId ? [c.ownerId] : await managerIds(org);
    await send(to, 'team', {
      title: `Install handoff: ${who}`,
      body: 'Deposit paid. Mark the edges to light and where the controller goes for the crew (or skip it).',
      data: { kind: 'customer', customerId },
    });
  });
}

export const hookCustomers = onDocumentWritten('orgs/{org}/customers/{id}', async (event) => {
  const before = event.data?.before?.data(), c = event.data?.after?.data();
  if (!c) return;
  if (!before) return fireHooks(event.params.org, 'customer.created', { customer: apiCustomer(c) });
  if (before.stage !== c.stage) {
    return fireHooks(event.params.org, 'customer.stage_changed', { customer: apiCustomer(c), from: before.stage, to: c.stage });
  }
});

export const hookQuotes = onDocumentUpdated('orgs/{org}/quotes/{id}', async (event) => {
  const before = event.data.before.data(), q = event.data.after.data();
  if (before.status === 'approved' || q.status !== 'approved') return;
  await fireHooks(event.params.org, 'quote.approved', { quote: apiQuote(event.params.org, q) });
});

export const hookInvoices = onDocumentUpdated('orgs/{org}/invoices/{id}', async (event) => {
  const before = event.data.before.data(), i = event.data.after.data();
  if (before.status === 'paid' || i.status !== 'paid') return;
  await fireHooks(event.params.org, 'invoice.paid', { invoice: apiInvoice(event.params.org, i) });
});

export const hookSubscribers = onDocumentCreated('orgs/{org}/subscribers/{id}', async (event) => {
  const s = event.data?.data();
  if (!s) return;
  await fireHooks(event.params.org, 'subscriber.created', {
    subscriber: { id: s.id, email: s.email, source: s.source || '', code: s.code || '', status: s.status, createdAt: new Date().toISOString() },
  });
});

// ---- the Connections screen's calls

async function crmMember(req) {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64);
  if (!org) throw new HttpsError('invalid-argument', 'org missing');
  const me = await memberOf(org, uid);
  if (!me.crm) throw new HttpsError('permission-denied', 'Only managers and marketing can manage connections.');
  return { uid, org, me };
}

export const manageApiKey = onCall(async (req) => {
  const { uid, org, me } = await crmMember(req);
  const { action } = req.data || {};
  if (action === 'create') {
    const name = str(req.data.name, 60);
    if (!name) throw new HttpsError('invalid-argument', 'Give the key a name, like "Zapier".');
    const n = (await db.collection(`orgs/${org}/apiKeys`).count().get()).data().count;
    if (n >= 20) throw new HttpsError('resource-exhausted', 'You have 20 keys. Delete one you no longer use first.');
    const key = `pl_${randomBytes(24).toString('hex')}`;
    const id = randomBytes(8).toString('hex');
    const hash = keyHash(key);
    const b = db.batch();
    b.set(db.doc(`apiKeys/${hash}`), { org, keyId: id, createdAt: FieldValue.serverTimestamp() });
    b.set(db.doc(`orgs/${org}/apiKeys/${id}`), {
      id, name, prefix: key.slice(0, 9), hash, createdBy: uid, createdByName: me.name || '',
      createdAt: FieldValue.serverTimestamp(), lastUsedAt: null,
    });
    await b.commit();
    return { id, key };
  }
  if (action === 'revoke') {
    const ref = db.doc(`orgs/${org}/apiKeys/${str(req.data.id, 40)}`);
    const k = (await ref.get()).data();
    if (!k) throw new HttpsError('not-found', 'That key is already gone.');
    const b = db.batch();
    if (k.hash) b.delete(db.doc(`apiKeys/${k.hash}`));
    b.delete(ref);
    await b.commit();
    return { ok: true };
  }
  throw new HttpsError('invalid-argument', 'Unknown action.');
});

export const manageWebhook = onCall(async (req) => {
  const { uid, org } = await crmMember(req);
  const { action } = req.data || {};
  const col = db.collection(`orgs/${org}/webhooks`);
  if (action === 'save') {
    const id = str(req.data.id, 40);
    let url;
    try {
      url = await checkHookUrl(req.data.url);
    } catch (e) {
      throw new HttpsError('invalid-argument', e.message);
    }
    const events = [...new Set(Array.isArray(req.data.events) ? req.data.events : [])].filter((e) => HOOK_EVENTS_OUT.includes(e));
    if (!events.length) throw new HttpsError('invalid-argument', 'Pick at least one event.');
    const on = req.data.on !== false;
    if (id) {
      const ref = col.doc(id);
      if (!(await ref.get()).exists) throw new HttpsError('not-found', 'That webhook is gone.');
      await ref.update({ url, events, on, updatedBy: uid, updatedAt: FieldValue.serverTimestamp() });
      return { id };
    }
    if ((await col.count().get()).data().count >= 10) throw new HttpsError('resource-exhausted', 'You have 10 webhooks. Delete one first.');
    const ref = col.doc();
    await ref.set({
      id: ref.id, url, events, on, secret: `whsec_${randomBytes(24).toString('hex')}`,
      createdBy: uid, createdAt: FieldValue.serverTimestamp(), updatedBy: uid, updatedAt: FieldValue.serverTimestamp(),
      lastAt: null, lastStatus: null, lastError: '', failures: 0,
    });
    return { id: ref.id };
  }
  const ref = col.doc(str(req.data.id, 40));
  const h = (await ref.get()).data();
  if (!h) throw new HttpsError('not-found', 'That webhook is gone.');
  if (action === 'delete') {
    await ref.delete();
    return { ok: true };
  }
  if (action === 'test') {
    const body = JSON.stringify({
      id: `evt_${randomBytes(12).toString('hex')}`, event: 'ping', createdAt: new Date().toISOString(),
      data: { message: 'Test from Porchlight. Your webhook is reachable.' },
    });
    return postHook(ref, h, body);
  }
  throw new HttpsError('invalid-argument', 'Unknown action.');
});

// ------------------------------------------------------------------ call outcomes
//
// A rep finishing a follow-up call picks what happened (app: call_outcome.dart).
// "No answer" runs here: the call goes on the timeline, the customer gets the
// noAnswer text from the company number (only if they agreed to texts, 8 AM
// to 8 PM, at most once a day), and a call back is set rule.hours later, or
// for 10 AM the next morning when that would land after 7 PM.

const localHour = (t) => Number(new Intl.DateTimeFormat('en-US', { timeZone: TZ, hour: 'numeric', hourCycle: 'h23' }).format(new Date(t)));

/** The instant [hour]:00 on local day [y, m, d] in TZ. */
function localAt([y, m, d], hour) {
  const want = Date.UTC(y, m - 1, d, hour);
  let t = want;
  for (let i = 0; i < 2; i++) {
    const p = Object.fromEntries(new Intl.DateTimeFormat('en-US', {
      timeZone: TZ, hourCycle: 'h23', year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric',
    }).formatToParts(new Date(t)).map((x) => [x.type, Number(x.value)]));
    t += want - Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute);
  }
  return t;
}

/** When to call back after a missed call at [now]: later today, else 10 AM tomorrow. Exported for tests. */
export function callBackAt(now, hours) {
  const q = 15 * 60 * 1000;
  const t = Math.ceil((now + hours * 3600 * 1000) / q) * q;
  const today = localYmd(now).join('-');
  const h = localHour(t);
  if (localYmd(t).join('-') === today && h >= 8 && h < 19) return t;
  if (localHour(now) < 8) return localAt(localYmd(now), 10);
  return localAt(localYmd(localAt(localYmd(now), 12) + DAY), 10);
}

function timeLabel(t, now) {
  const time = new Date(t).toLocaleTimeString('en-US', { timeZone: TZ, hour: 'numeric', minute: '2-digit' });
  if (localYmd(t).join('-') === localYmd(now).join('-')) return `today at ${time}`;
  if (localYmd(t).join('-') === localYmd(now + DAY).join('-')) return `tomorrow at ${time}`;
  return new Date(t).toLocaleString('en-US', { timeZone: TZ, weekday: 'short', hour: 'numeric', minute: '2-digit' });
}

export const noAnswer = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = String(req.data?.org || '').slice(0, 64), id = String(req.data?.customerId || '').slice(0, 64);
  if (!org || !id) throw new HttpsError('invalid-argument', 'Which customer?');
  const me = await memberOf(org, uid);
  const ref = db.doc(`orgs/${org}/customers/${id}`);
  const c = (await ref.get()).data();
  if (!c) throw new HttpsError('not-found', 'That customer is gone.');
  if (!me.sells && c.ownerId !== uid) throw new HttpsError('permission-denied', 'That is not your customer.');

  const s = (await db.doc(`orgs/${org}/automations/settings`).get()).data() || {};
  const rule = { ...AUTOMATION_DEFAULTS.noAnswer, ...(s.noAnswer || {}) };
  const now = Date.now();
  let texted = false, why = '';
  if (!rule.on) why = 'off';
  else if (isHighLevel(c)) why = 'highlevel';
  else if (c.smsOk !== true) why = 'no-consent';
  else if (!e164(c.phone)) why = 'no-phone';
  else if (!(await hasCheckboxConsent(org, e164(c.phone), id))) why = 'no-consent';
  else if (!inTextHours(now)) why = 'quiet-hours';
  else {
    const { company } = await companyInfo(org);
    const body = finishText(merge(rule.text, c, { company, first: firstName(c.first) || 'there', rep: firstName(me.name) || 'your rep' }), company);
    try {
      texted = await once(org, `noAnswer_${id}_${localYmd(now).join('-')}`,
        () => textOut(org, { customerId: id, phone: c.phone, body, by: uid, byName: me.name || '' }));
      if (!texted) why = 'already-today';
    } catch (e) {
      why = 'failed';
      logger.warn('noAnswer text failed', { org, id, err: String(e.message || e) });
    }
  }

  const at = callBackAt(now, Math.min(8, Math.max(1, Number(rule.hours) || 2)));
  const when = timeLabel(at, now);
  await ref.update({
    followUpAt: Timestamp.fromMillis(at),
    nextStep: `Call back: no answer at ${new Date(now).toLocaleTimeString('en-US', { timeZone: TZ, hour: 'numeric', minute: '2-digit' })}`,
    updatedBy: uid, updatedAt: FieldValue.serverTimestamp(),
  });
  await ref.collection('activity').add({
    kind: 'call', by: uid, byName: me.name || '', at: FieldValue.serverTimestamp(),
    text: `Called: no answer.${texted ? ' Texted that we missed them.' : ''} Call back ${when}.`,
  });
  return { texted, why, followUpAt: at, when };
});

/** Someone was handed a customer's follow-up: tell them. */
export const followUpAssigned = onDocumentUpdated('orgs/{org}/customers/{id}', async (event) => {
  const before = event.data.before.data(), c = event.data.after.data();
  const to = c?.assignedTo || '';
  if (!to || to === (before?.assignedTo || '') || to === c.updatedBy) return;
  const who = [c.first, c.last].filter(Boolean).join(' ') || c.address || 'A customer';
  const when = ms(c.followUpAt) ? new Date(ms(c.followUpAt)).toLocaleString('en-US', {
    timeZone: TZ, weekday: 'short', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit',
  }) : '';
  await send([to], 'reminders', {
    title: `Follow-up for you: ${who}`,
    body: [c.nextStep || 'Follow up', when].filter(Boolean).join(' · '),
    data: { kind: 'customer', customerId: event.params.id },
  });
});

// ------------------------------------------------------------------ HighLevel
//
// SETUP: only for companies that also use HighLevel. A Private Integration
// token (View Contacts, View Opportunities) and the location id, pasted in
// Business settings -> Connections & API -> Connect HighLevel. 15 minutes.
// Skip this section otherwise: nothing runs without the token.
// SERVICES.md#highlevel.
//
// HighLevel runs the pipeline and every message for its leads. Its workflow
// Webhook action POSTs here, like it does to any CRM:
//   https://your-project-id.web.app/api/v1/highlevel?key=pl_...
// with the contact's fields (first_name, last_name, email, phone, ... any
// Custom Data). A new contact becomes a customer tagged HighLevel (no
// Porchlight lead follow-ups; quotes and invoices still go: see
// isHighLevel). The same contact again (by contact_id, else email or phone)
// is updated, and a "stage" (or the opportunity's stage or status) moves them
// in the pipeline.
//
// Calls and texts happen in HighLevel, so Porchlight only hears of them when
// a workflow sends them: the same URL from a "Call Status" or message
// trigger, its kind read from the workflow's name ("Call made") or said
// with &activity=call (or text, email). That marks them contacted, logs it on
// their timeline and clears the "Call new lead" step. &direction=inbound (or
// a "Customer Replied" trigger) means they reached us.

const HL_VIA = { prefix: 'a', by: 'highlevel', name: 'HighLevel', where: 'HighLevel', tag: 'HighLevel', kind: 'lead', quiet: true };

/** A HighLevel stage name to ours, by its words. Null when it says nothing we know. Exported for tests. */
export function hlStage(v, status) {
  const s = String(v || '').trim().toLowerCase();
  if (s) {
    if (STAGES.includes(s)) return s;
    // Whole words: "Abandoned" has "done" in it.
    if (/lost|dead|abandon|not interested|disqualif|cancel|junk|spam/.test(s)) return 'lost';
    if (/\binstall|\bcomplete|\bfinished\b|\bdone\b/.test(s)) return 'installed';
    if (/sold|won|signed|closed|deposit|paid|contract/.test(s)) return 'sold';
    if (/quote|estimate|proposal|bid|pricing/.test(s)) return 'quoted';
    if (/appoint|book|schedul|meeting|consult|visit/.test(s)) return 'appointment';
    if (/\bnew\b/.test(s)) return 'lead';
    if (/contacted|reached|respond|replied|engag|spoke|talk|connected|nurtur|follow/.test(s)) return 'contacted';
    // HighLevel's Missed Call column is our Backburner (2026-11-17).
    if (/missed/.test(s)) return 'backburner';
    if (/lead|contact|call/.test(s)) return 'lead';
  }
  const st = String(status || '').trim().toLowerCase();
  if (st === 'won') return 'sold';
  if (st === 'lost' || st === 'abandoned') return 'lost';
  return null;
}

/** What a HighLevel workflow says just happened: call, text or email. Null when nothing. Exported for tests. */
export function hlActivity(v) {
  const s = String(v || '').trim().toLowerCase();
  if (!s) return null;
  if (/call|dial|phone|voicemail/.test(s)) return 'call';
  if (/e-?mail/.test(s)) return 'email';
  if (/text|sms|mms|message|repl|chat/.test(s)) return 'text';
  if (/contact|touch|reach|spoke|talk/.test(s)) return 'note';
  return null;
}

/**
 * A workflow's name to what happened, for webhooks that say nothing else:
 * "Outbound call", "Text sent", "Customer replied". Narrower than
 * hlActivity, so "New contact" or "Phone lead form" is not a contact.
 * Exported for tests.
 */
export function hlWorkflowActivity(name) {
  const s = String(name || '').toLowerCase();
  if (/\bcall(s|ed|ing)?\b/.test(s) && !/call ?back (form|request)/.test(s)) return 'call';
  if (/\b(texts?|texted|sms|replie[sd]|reply)\b/.test(s)) return 'text';
  if (/\bemail(s|ed)? (sent|out|replied)|\bemailed\b/.test(s)) return 'email';
  return null;
}

const HL_DONE = { call: 'Called', text: 'Texted', email: 'Emailed', note: 'Contacted' };
const HL_THEIRS = { call: 'They called', text: 'They texted', email: 'They emailed', note: 'They reached out' };

/**
 * A HighLevel contact that is not a lead, or '' when it may be one. HighLevel
 * makes a contact for every message and call, so: no real name (blank, a
 * phone number, an email or a social handle), a test, the "Call in from
 * website" placeholder, or our own office line. Exported for tests.
 */
export function hlNotALead({ first = '', last = '', name = '', phone = '' } = {}, office = OFFICE_FALLBACK) {
  const n = `${first} ${last}`.trim() || String(name || '').trim();
  if (phone && office && digits10(phone) === digits10(office)) return 'our own number';
  if (!/[a-z]{2}/i.test(n) || /[@_]|\.com\b/i.test(n)) return 'no name';
  if (/\btest\b|\bcall ?in\b|\bwebsite\b/i.test(n)) return 'not a lead';
  return '';
}

/** HighLevel contact ids someone removed here: never brought back in. */
async function hlIgnored(org) {
  return new Set((await db.collection(`orgs/${org}/hlIgnored`).get()).docs.map((d) => d.id));
}

async function highLevelIn(org, body, query = {}) {
  const cd = body.customData && typeof body.customData === 'object' ? body.customData : {};
  const raw = (k) => cd[k] ?? body[k] ?? (k === 'key' ? undefined : query[k]);
  const b = leadFields(body);
  const stage = hlStage(raw('stage') ?? raw('pipeline_stage') ?? raw('pipleline_stage') ?? raw('opportunity_stage'), raw('status'));
  const extId = str(b.externalId, 60).replace(/[^\w-]/g, '');
  const col = db.collection(`orgs/${org}/customers`);
  let ref = extId ? col.doc(`${HL_VIA.prefix}${extId}`) : null;
  let result;
  if (!ref || !(await ref.get()).exists) {
    if (!str(b.name, 160) && !str(b.first, 80) && !str(b.email, 160) && !digits10(b.phone)) {
      throw new ApiError(400, 'Send at least a name, email or phone');
    }
    const why = (extId && (await hlIgnored(org)).has(extId)) ? 'removed' : hlNotALead(b);
    if (why) {
      logger.info('highlevel skipped', { org, why });
      return { skipped: true, reason: why };
    }
    const r = await intakeWebLead(org, { ...b, id: extId || randomBytes(8).toString('hex') }, HL_VIA);
    ref = col.doc(r.id);
    result = r.created ? { id: r.id, created: true } : { id: r.id, updated: true };
  } else result = { id: ref.id, updated: true };

  // Bring the customer in line with HighLevel: tagged, details, stage.
  const c = (await ref.get()).data() || {};
  const u = {};
  const tags = [...new Set([...(c.tags || []), 'HighLevel', ...(b.tags || [])])].slice(0, 20);
  if (tags.length !== (c.tags || []).length) u.tags = tags;
  if (!result.created) {
    for (const [k, v] of [['first', str(b.first, 80)], ['last', str(b.last, 80)], ['email', str(b.email, 160).toLowerCase()],
      ['phone', b.phone ? fmtPhone(b.phone) : ''], ['address', str(b.street, 160)]]) {
      if (v && v !== c[k]) u[k] = v;
    }
    const lines = String(b.message || '').split('\n').filter((l) => l.trim() && !String(c.notes || '').includes(l.trim()));
    if (lines.length) u.notes = [c.notes, ...lines].filter(Boolean).join('\n').slice(0, 10000);
  }
  // Backburner is HighLevel's Missed Call, so HighLevel moves people in and out of it like any stage.
  if (stage && hlStageMove(c.stage, stage, true)) u.stage = stage;
  // Said outright (activity=call), else read from what HighLevel sends: the
  // message it carries, or the workflow's name ("Call made", "Text sent").
  const msg = body.message && typeof body.message === 'object' ? body.message : {};
  const wf = String(body.workflow?.name || '');
  const said = raw('activity') ?? msg.type ?? msg.messageType;
  const act = hlActivity(said) || hlWorkflowActivity(wf);
  const dir = String(raw('direction') || raw('call_direction') || msg.direction || '');
  const inbound = /^in/i.test(dir) || /repl|inbound|incoming/i.test(`${said || ''} ${wf}`);
  logger.info('highlevel in', { org, keys: Object.keys(body).slice(0, 40), workflow: wf, act: act || '', inbound });
  // Moved past Lead in HighLevel (to Appointment, Quoted, Sold, Installed):
  // someone talked to them there.
  const movedOn = !!u.stage && stageRank(u.stage) > stageRank(c.stage) && u.stage !== 'lost';
  if (act || movedOn) {
    u.lastContactAt = FieldValue.serverTimestamp();
    // We reached them: the new-lead call is done.
    if ((movedOn || !inbound) && /^Call (new |back: new)/.test(c.nextStep || '')) { u.nextStep = ''; u.followUpAt = null; }
  }
  if (u.stage === 'lost' && c.nextStep) { u.nextStep = ''; u.followUpAt = null; }
  if (Object.keys(u).length) {
    if (u.stage === 'installed') await hlNoReview(org, [ref.id]);
    await ref.update({ ...u, updatedBy: 'highlevel', updatedAt: FieldValue.serverTimestamp() });
    if (act) {
      // One line per kind every 15 minutes, so a texting back-and-forth is not a wall of entries.
      const recent = await ref.collection('activity').orderBy('at', 'desc').limit(5).get();
      const dup = recent.docs.some((d) => d.get('by') === 'highlevel' && d.get('kind') === act
        && Date.now() - ms(d.get('at')) < 15 * 60 * 1000);
      const note = str(raw('activity_note') ?? raw('call_status') ?? '', 300);
      if (!dup) {
        await ref.collection('activity').add({
          kind: act, by: 'highlevel', byName: 'HighLevel', at: FieldValue.serverTimestamp(),
          text: `${(inbound ? HL_THEIRS : HL_DONE)[act]} in HighLevel${note ? `: ${note}` : '.'}`,
        });
      }
    }
    if (u.stage) {
      await ref.collection('activity').add({
        kind: 'stage', by: 'highlevel', byName: 'HighLevel', at: FieldValue.serverTimestamp(),
        text: `${STAGE_LABEL[c.stage] || c.stage} → ${STAGE_LABEL[u.stage]} (in HighLevel)`,
      });
    }
  }
  return { ...result, stage: u.stage || c.stage, ...(act ? { contacted: act } : {}) };
}

// ------------------------------------------------------------------ HighLevel sync
//
// The webhook above only hears what a HighLevel workflow sends, so contacts
// that never ran one, and stages moved by hand there, never reach Porchlight.
// Every 15 minutes (and on "Sync now" in Connections) this reads every contact and
// opportunity from HighLevel's API and brings Porchlight in line. Nothing is
// written to HighLevel.
//   - A contact we lack becomes a customer (id a<contactId>, like the
//     webhook's). Only one under two days old gets an owner and a "Call new
//     lead" step; older ones come in unassigned, so the stale-lead reminder
//     does not fire for each.
//   - One we have (by id, hlId, email, then phone) gets hlId, HighLevel's tags,
//     blanks filled, and HighLevel's details where HighLevel changed them after
//     Porchlight last did. Pre-sale ones get the HighLevel tag, so the two
//     systems do not both text them (see isHighLevel).
//   - Its stage follows the contact's latest opportunity, backward too, so
//     the pipeline here matches HighLevel's exactly, unless someone moved
//     them here after HighLevel last did (stageAt): the newer move wins. Except once Sold or
//     Installed here (unless HighLevel set that stage itself): a sale made
//     here is never undone by a stale stage there.
//   - A contact with no opportunity is not on HighLevel's board, so it is not
//     brought in (after a day's grace), and one HighLevel brought in that is
//     still a Lead or Contacted goes to Lost.
//   - Nobody gets a review request because HighLevel marked them Installed;
//     only a stage set here sends one.
//
// The token (a Private Integration token with View Contacts and View
// Opportunities) and the location id are in private/highlevel/orgs/{org}, which
// no client reads; the app shows orgs/{org}/integrations/highlevel.

const HL_API = 'https://services.leadconnectorhq.com';
const hlSecret = (org) => db.doc(`private/highlevel/orgs/${org}`);
const hlStatus = (org) => db.doc(`orgs/${org}/integrations/highlevel`);
const hlMs = (v) => (typeof v === 'number' ? v : Date.parse(v || '') || 0);
const hlCap = (s) => String(s || '').replace(/\b\w/g, (ch) => ch.toUpperCase());

async function hlFetch(token, path, body) {
  for (let tries = 0; ; tries++) {
    const r = await fetch(`${HL_API}${path}`, {
      method: body ? 'POST' : 'GET',
      headers: {
        Authorization: `Bearer ${token}`, Version: '2021-07-28', Accept: 'application/json',
        ...(body ? { 'Content-Type': 'application/json' } : {}),
      },
      ...(body ? { body: JSON.stringify(body) } : {}),
    });
    if ((r.status === 429 || r.status >= 500) && tries < 4) {
      await new Promise((ok) => setTimeout(ok, 1500 * (tries + 1)));
      continue;
    }
    const j = await r.json().catch(() => ({}));
    if (r.status === 401 || r.status === 403) {
      throw new HttpsError('permission-denied', `HighLevel turned the token down (${r.status}). It needs View Contacts and View Opportunities, for this location.`);
    }
    if (!r.ok) throw new Error(`HighLevel ${r.status}: ${str(j.message || r.statusText, 200)}`);
    return j;
  }
}

/** Every contact, every opportunity, and each pipeline stage's name. */
async function hlPull(token, loc) {
  const contacts = [];
  for (let page = 1; page <= 200; page++) {
    const j = await hlFetch(token, '/contacts/search', { locationId: loc, page, pageLimit: 100 });
    const got = j.contacts || [];
    contacts.push(...got);
    if (got.length < 100 || (j.total && contacts.length >= j.total)) break;
  }
  const stages = {};
  const pipes = await hlFetch(token, `/opportunities/pipelines?locationId=${encodeURIComponent(loc)}`);
  for (const p of pipes.pipelines || []) for (const s of p.stages || []) stages[s.id] = s.name;
  const opps = [];
  for (let page = 1; page <= 200; page++) {
    const j = await hlFetch(token, `/opportunities/search?location_id=${encodeURIComponent(loc)}&status=all&limit=100&page=${page}`);
    const got = j.opportunities || [];
    opps.push(...got);
    if (got.length < 100 || (j.meta?.total && opps.length >= j.meta.total)) break;
  }
  return { contacts, stages, opps };
}

/** An opportunity's stage name and status to ours. Null when it says nothing we know. Exported for tests. */
export function hlOppStage(stageName, status) {
  const st = String(status || '').toLowerCase();
  if (st === 'lost' || st === 'abandoned') return 'lost';
  const s = hlStage(stageName);
  if (st === 'won') return s === 'installed' ? 'installed' : 'sold';
  return s;
}

/**
 * Where the sync moves a customer at `cur` when HighLevel says `next`; null to
 * stay. `hlOwned`: HighLevel set the stage here last, so it may move it back.
 * Exported for tests.
 */
export function hlStageMove(cur, next, hlNewer, hlOwned = false) {
  cur = cur || 'lead';
  if (!next || next === cur) return null;
  if (hlOwned) return next;
  // Sold or installed here: money changed hands, so a stale HighLevel stage
  // never undoes it. Sold may still go on to Installed.
  if (cur === 'sold') return next === 'installed' ? next : null;
  if (cur === 'installed') return null;
  // Before a sale HighLevel's pipeline is the one the team works, so the
  // board here matches it exactly, backward moves included.
  return next;
}

/** Marks the review request done for these customers, so a HighLevel stage never sends one. */
async function hlNoReview(org, ids) {
  await Promise.all(ids.flatMap((id) => [`reviewRequest_${id}`, `reviewText_${id}`].map((k) =>
    db.doc(`orgs/${org}/automationLog/${k}`).create({ at: FieldValue.serverTimestamp(), skipped: 'highlevel' }).catch(() => {}))));
}

/** Applies one pull to the org's customers. Exported for the smoke test. */
export async function hlApply(org, { contacts, stages, opps }, now = Date.now()) {
  const col = db.collection(`orgs/${org}/customers`);
  const byId = new Map(), byHl = new Map(), byEmail = new Map(), byPhone = new Map();
  for (const d of (await col.get()).docs) {
    const c = d.data();
    byId.set(d.id, d);
    if (c.hlId) byHl.set(c.hlId, d);
    const e = String(c.email || '').trim().toLowerCase();
    if (e.includes('@') && !byEmail.has(e)) byEmail.set(e, d);
    const p = digits10(c.phone);
    if (p.length === 10 && !byPhone.has(p)) byPhone.set(p, d);
  }
  // Each contact's most recently changed opportunity.
  const opp = new Map();
  for (const o of opps) {
    const cid = o.contactId || o.contact?.id;
    if (!cid) continue;
    const at = hlMs(o.lastStageChangeAt || o.lastStatusChangeAt || o.updatedAt || o.createdAt);
    const prev = opp.get(cid);
    if (!prev || at > prev.at) opp.set(cid, { at, stage: hlOppStage(stages[o.pipelineStageId], o.status) });
  }
  const o = (await db.doc(`orgs/${org}`).get()).data() || {};
  const owner = o.ownerUid || '';
  const ownerName = owner ? ((await db.doc(`orgs/${org}/members/${owner}`).get()).get('name') || '') : '';
  const ts = FieldValue.serverTimestamp();
  const out = { contacts: contacts.length, created: 0, updated: 0, stageMoves: 0, unchanged: 0, duplicates: 0, newLeads: 0 };
  const writes = [], noReview = [], seen = new Set(), madeKeys = new Set();
  const fresh = (at) => !!at && now - at < 2 * DAY;
  const ignored = await hlIgnored(org);
  out.skipped = 0;

  for (const h of contacts) {
    const hid = str(h.id, 60).replace(/[^\w-]/g, '');
    if (!hid) continue;
    const email = str(h.email, 160).toLowerCase();
    const phone = h.phone ? fmtPhone(h.phone) : '';
    const p10 = digits10(phone);
    const name = str(h.contactName || h.fullNameLowerCase, 160);
    const sp = name.lastIndexOf(' ');
    const first = str(h.firstName || h.firstNameRaw || hlCap(h.firstNameLowerCase) || (sp < 0 ? hlCap(name) : hlCap(name.slice(0, sp))), 80);
    const last = str(h.lastName || h.lastNameRaw || hlCap(h.lastNameLowerCase) || (sp < 0 ? '' : hlCap(name.slice(sp + 1))), 80);
    const street = str(h.address1 ?? h.address, 160);
    const city = [str(h.city, 60), [str(h.state, 20), str(h.postalCode, 12)].filter(Boolean).join(' ')].filter(Boolean).join(', ');
    const tags = (Array.isArray(h.tags) ? h.tags : []).map((t) => str(t, 40)).filter(Boolean);
    const op = opp.get(h.id);
    const added0 = hlMs(h.dateAdded);
    const d = byId.get(`a${hid}`) || byHl.get(hid)
      || (email.includes('@') ? byEmail.get(email) : null) || (p10.length === 10 ? byPhone.get(p10) : null) || null;

    if (!d) {
      if (!first && !last && !email.includes('@') && p10.length !== 10) continue;
      // Removed here, or not a lead at all: leave it in HighLevel.
      if (ignored.has(hid) || hlNotALead({ first, last, name, phone })) { out.skipped++; continue; }
      // Not on HighLevel's board (no opportunity): not a lead there, so not
      // one here. A day's grace, since a new contact gets its opportunity a
      // moment after it is made.
      if (!op && !fresh(added0)) { out.skipped++; continue; }
      // Two HighLevel contacts for one person: the first one wins.
      if ((email.includes('@') && madeKeys.has(email)) || (p10.length === 10 && madeKeys.has(p10))) { out.duplicates++; continue; }
      if (email.includes('@')) madeKeys.add(email);
      if (p10.length === 10) madeKeys.add(p10);
      const added = hlMs(h.dateAdded);
      const isNew = fresh(added);
      const stage = op?.stage || 'lead';
      const id = `a${hid}`;
      const call = isNew && stage === 'lead';
      writes.push([col.doc(id), {
        id, hlId: hid, first, last, phone, email, address: street, city,
        notes: h.source ? `Form: ${str(h.source, 80)}` : '', source: leadChannel({ source: h.source }, true), lat: null, lng: null, houseId: '', stage,
        tags: [...new Set([HL_VIA.tag, ...tags])].slice(0, 20),
        emailOk: true, smsOk: false, apptAt: null, lastContactAt: null,
        nextStep: '', followUpAt: null,
        ownerId: isNew ? owner : '', ownerName: isNew ? ownerName : '', updatedBy: 'highlevel', updatedAt: ts,
        createdAt: added ? Timestamp.fromMillis(added) : ts,
      }]);
      writes.push([col.doc(id).collection('activity').doc(), {
        kind: 'note', by: 'highlevel', byName: 'HighLevel', at: ts,
        text: `Came in from HighLevel (sync)${h.source ? `, ${str(h.source, 80)}` : ''}.`,
      }]);
      if (stage === 'installed') noReview.push(id);
      out.created++;
      if (call) out.newLeads++;
      continue;
    }

    if (seen.has(d.id)) { out.duplicates++; continue; }
    seen.add(d.id);
    const c = d.data();
    const hlNewer = hlMs(h.dateUpdated || h.updatedAt || h.dateAdded) > ms(c.updatedAt);
    const u = {};
    if (c.hlId !== hid) u.hlId = hid;
    for (const [k, v, same] of [
      ['first', first], ['last', last], ['address', street], ['city', city],
      ['email', email, (a) => String(a || '').toLowerCase() === email],
      ['phone', phone, (a) => digits10(a) === p10],
    ]) {
      if (v && !(same ? same(c[k]) : v === c[k]) && (!c[k] || hlNewer)) u[k] = v;
    }
    const want = [...(isHighLevel(c) || !['sold', 'installed'].includes(c.stage) ? [HL_VIA.tag] : []), ...tags];
    const have = [...(c.tags || [])];
    for (const t of want) if (!have.some((x) => String(x).toLowerCase() === t.toLowerCase())) have.push(t);
    if (have.length !== (c.tags || []).length) u.tags = have.slice(0, 20);
    const hlNewerStage = !!op && op.at > ms(c.updatedAt);
    let next = hlStageMove(c.stage, op?.stage, hlNewerStage);
    if (!next && op?.stage && op.stage !== (c.stage || 'lead')) {
      // Sold/Installed here and HighLevel disagrees: HighLevel may undo a
      // stage it set itself. Only read the timeline then.
      const recent = await d.ref.collection('activity').orderBy('at', 'desc').limit(30).get();
      const last = recent.docs.find((a) => a.get('kind') === 'stage');
      next = hlStageMove(c.stage, op.stage, hlNewerStage, last?.get('by') === 'highlevel');
    }
    // On no HighLevel board (no opportunity left): off this one too, before a
    // sale (to Lost, nothing deleted; an opportunity brings them back).
    if (!op && !['sold', 'installed', 'lost'].includes(c.stage || 'lead') && !fresh(added0)) next = 'lost';
    // HighLevel always wins before a sale (2026-11-12): a move made
    // here (dragged, a quote sent) goes back to HighLevel's stage on the next
    // pull. Sold and Installed still stick (hlStageMove).
    if (next) u.stage = next;
    if (next === 'lost' && c.nextStep) { u.nextStep = ''; u.followUpAt = null; }
    if (!Object.keys(u).length) { out.unchanged++; continue; }
    writes.push([d.ref, { ...u, updatedBy: 'highlevel', updatedAt: ts }, true]);
    out.updated++;
    if (u.stage) {
      out.stageMoves++;
      writes.push([d.ref.collection('activity').doc(), {
        kind: 'stage', by: 'highlevel', byName: 'HighLevel', at: ts,
        text: `${STAGE_LABEL[c.stage] || 'Lead'} → ${STAGE_LABEL[u.stage]} (in HighLevel)`,
      }]);
    }
    if ((u.stage || c.stage) === 'installed') noReview.push(d.id);
  }

  // Before the writes land, so neither the Installed trigger nor the hourly
  // run sends a review request the sync caused.
  await hlNoReview(org, noReview);
  const w = db.bulkWriter();
  for (const [ref, data, update] of writes) update ? w.update(ref, data) : w.set(ref, data);
  await w.close();

  // Leads here that HighLevel does not have, for the Connections screen.
  out.onlyHere = [...byId.values()].filter((d) => !seen.has(d.id)
    && ['lead', 'contacted', 'appointment', 'quoted'].includes(d.get('stage'))).length;
  if (out.newLeads) {
    const managers = (await db.collection(`orgs/${org}/members`).get()).docs
      .filter((m) => m.get('active') !== false && hasRole(m.data(), 'owner', 'manager', 'closer')).map((m) => m.id);
    await send(managers, 'appointments', {
      title: `${out.newLeads} new lead${out.newLeads === 1 ? '' : 's'} from HighLevel`,
      body: 'They were in HighLevel but had not reached Porchlight. Call them.',
      data: { kind: 'customers' },
    }).catch((e) => logger.warn('highlevel sync push failed', String(e)));
  }
  return out;
}

/** Pulls one org's HighLevel location and applies it, keeping the status the app shows. */
export async function syncHighLevel(org) {
  const cfg = (await hlSecret(org).get()).data();
  if (!cfg?.token || !cfg?.locationId) throw new HttpsError('failed-precondition', 'Connect HighLevel first.');
  await hlStatus(org).set({ syncing: true, syncStartedAt: FieldValue.serverTimestamp() }, { merge: true });
  try {
    const out = await hlApply(org, await hlPull(cfg.token, cfg.locationId));
    await hlStatus(org).set({ syncing: false, lastSyncAt: FieldValue.serverTimestamp(), lastResult: out, lastError: '' }, { merge: true });
    return out;
  } catch (e) {
    await hlStatus(org).set({ syncing: false, lastError: str(e.message || e, 300), lastErrorAt: FieldValue.serverTimestamp() }, { merge: true });
    throw e;
  }
}

export const highLevel = onCall({ timeoutSeconds: 540, memory: '512MiB' }, async (req) => {
  const { uid, org, me } = await crmMember(req);
  const { action } = req.data || {};
  try {
    if (action === 'connect') {
      const token = str(req.data.token, 400), loc = str(req.data.locationId, 80);
      if (!token || !loc) throw new HttpsError('invalid-argument', 'Paste the token and the location id.');
      if (!/^[\w-]+$/.test(loc)) throw new HttpsError('invalid-argument', 'That location id has characters HighLevel ids never do.');
      // Proves the token reads both before anything is saved.
      await hlFetch(token, '/contacts/search', { locationId: loc, page: 1, pageLimit: 1 });
      await hlFetch(token, `/opportunities/pipelines?locationId=${encodeURIComponent(loc)}`);
      await hlSecret(org).set({ token, locationId: loc, by: uid, at: FieldValue.serverTimestamp() });
      await hlStatus(org).set({
        connected: true, locationId: loc, connectedByName: me.name || '', connectedAt: FieldValue.serverTimestamp(), lastError: '',
      }, { merge: true });
      return { ok: true };
    }
    if (action === 'sync') {
      const s = (await hlStatus(org).get()).data() || {};
      if (s.syncing && Date.now() - ms(s.syncStartedAt) < 10 * 60 * 1000) {
        throw new HttpsError('already-exists', 'A sync is already running. Give it a few minutes.');
      }
      return await syncHighLevel(org);
    }
    if (action === 'disconnect') {
      await hlSecret(org).delete();
      await hlStatus(org).set({ connected: false, syncing: false }, { merge: true });
      return { ok: true };
    }
    throw new HttpsError('invalid-argument', 'Unknown action');
  } catch (e) {
    if (e instanceof HttpsError) throw e;
    logger.warn('highLevel failed', { org, action, err: String(e.message || e) });
    throw new HttpsError('unavailable', str(e.message || e, 300));
  }
});

// Named Nightly from when it ran once a night; renaming would delete and recreate it.
export const highLevelNightly = onSchedule({ schedule: 'every 15 minutes', timeZone: TZ, timeoutSeconds: 540, memory: '512MiB' }, async () => {
  for (const d of (await db.collection('private/highlevel/orgs').get()).docs) {
    try {
      logger.info('highLevel sync', { org: d.id, ...(await syncHighLevel(d.id)) });
    } catch (e) {
      logger.warn('highLevel sync failed', { org: d.id, err: String(e.message || e) });
    }
  }
});

/** Firestore batches top out at 500 writes. */
async function inBatches(items, fn, size = 400) {
  for (let i = 0; i < items.length; i += size) {
    const b = db.batch();
    for (const it of items.slice(i, i + size)) fn(b, it);
    await b.commit();
  }
}

// ------------------------------------------------- lighter old photos
//
// functions/shrink_old.js. The owner runs it once from Settings to make
// photos uploaded before the app shrank uploads as light as new ones.
// { org, next } → { checked, shrunk, before, after, next }; call again with next until null.

export const shrinkOldPhotos = onCall({ timeoutSeconds: 540, memory: '1GiB' }, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64);
  if (!org) throw new HttpsError('invalid-argument', 'org missing');
  const me = await memberOf(org, uid);
  if (me.role !== 'owner') throw new HttpsError('permission-denied', 'Only the owner can do this.');
  const { default: sharp } = await import('sharp');
  const { makeShrinkOld } = await import('./shrink_old.js');
  const r = await makeShrinkOld({ bucket: getStorage().bucket(), sharp, logger }).page(org, req.data?.next || null);
  logger.info('shrinkOldPhotos', org, r.folder, `${r.shrunk}/${r.checked}`, r.before - r.after);
  return r;
});
// ------------------------------------------------------------------ Calendar feed
//
// SETUP: none. Each person adds their own feed from the app (Calendar ->
// Google Calendar button). SERVICES.md#calendar-feed.
//
// Each person gets a private calendar link (iCal), made by calendarLink.
// Subscribed in Google Calendar ("From URL"), it puts their Porchlight
// appointments, installs and follow-ups on their phone and computer
// calendars. Read-only: changes are made in Porchlight. Google re-reads a
// subscribed link on its own schedule (every few hours), so a new booking can
// take that long to show there.
//   private/calFeeds/feeds/{token}        { org, uid, at }
//   private/calFeeds/users/{org}_{uid}    { token }   (to find or replace it)
// What a person sees: an owner or manager everything; a closer every
// appointment; everyone the appointments they set or close, the installs
// they are crew on, and the follow-ups assigned to them.

const icsEsc = (s) => String(s ?? '').replace(/\\/g, '\\\\').replace(/\r?\n/g, '\\n').replace(/([,;])/g, '\\$1');
const icsAt = (ms) => new Date(ms).toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, '');
/** Lines over 75 characters continue on the next line, indented by one space. */
const icsFold = (line) => {
  const out = [];
  for (let i = 0; i < line.length; i += 73) out.push((i ? ' ' : '') + line.slice(i, i + 73));
  return out.join('\r\n');
};

/** The calendar file for one person. Exported for the smoke test. */
export async function calendarFeedFor(org, uid, now = Date.now()) {
  const me = (await db.doc(`orgs/${org}/members/${uid}`).get()).data();
  if (!me || me.active === false) return null;
  const all = hasRole(me, 'owner', 'manager');
  const allAppts = all || hasRole(me, 'closer');
  const since = now - 60 * DAY;
  const fromDay = new Date(since).toISOString().slice(0, 10);
  const [o, ap, js, cs] = await Promise.all([
    db.doc(`orgs/${org}`).get(),
    db.collection(`orgs/${org}/appointments`).where('date', '>=', fromDay).get(),
    db.collection(`orgs/${org}/jobs`).where('startAt', '>=', Timestamp.fromMillis(since)).get(),
    db.collection(`orgs/${org}/customers`).where('followUpAt', '>=', Timestamp.fromMillis(now - 14 * DAY)).get(),
  ]);
  const app = `${PUBLIC_BASE}/app/`;
  const ev = [];
  const add = (id, start, end, summary, location, description) => {
    if (!start || !end) return;
    ev.push([
      'BEGIN:VEVENT', `UID:${id}@your-project-id`, `DTSTAMP:${icsAt(now)}`,
      `DTSTART:${icsAt(start)}`, `DTEND:${icsAt(end)}`,
      `SUMMARY:${icsEsc(summary)}`,
      ...(location ? [`LOCATION:${icsEsc(location)}`] : []),
      ...(description ? [`DESCRIPTION:${icsEsc(description)}`] : []),
      `URL:${app}`, 'END:VEVENT',
    ].map(icsFold).join('\r\n'));
  };

  for (const d of ap.docs) {
    const a = d.data();
    if (a.status === 'cancelled') continue;
    // Everyone sees every appointment (company calendar); phone and notes only
    // go to those who could already see them.
    const mine = allAppts || a.setterId === uid || a.closerId === uid;
    // The booking's details sit on the appointment itself (Appt.toJson).
    const det = { ...a, ...(a.details || {}) };
    const out = { sold: ' (sold)', noSale: ' (no sale)', noShow: ' (no show)' }[a.status] || '';
    add(`appt-${d.id}`, ms(a.startAt), ms(a.endAt) || ms(a.startAt) + 45 * 60000,
      `Appt: ${det.customer || 'Customer'}${out}`, det.address,
      [mine && det.phone && `Phone: ${det.phone}`, a.setterName && `Set by ${a.setterName}`,
        a.closerName ? `Closer: ${a.closerName}` : 'No closer yet',
        mine && det.deciders && `Decision makers there: ${det.deciders}`, mine && det.notes].filter(Boolean).join('\n'));
  }
  for (const d of js.docs) {
    const j = d.data();
    const onIt = all || allAppts || (j.crew || []).includes(uid);
    const start = ms(j.startAt);
    const what = j.kind === 'takedown' ? 'Take-down' : 'Install';
    add(`job-${d.id}`, start, jobEndMs(start, j.hours),
      `${j.status === 'done' ? 'Done: ' : ''}${what}: ${j.customerName || 'Customer'}`, j.address,
      [onIt && j.phone && `Phone: ${j.phone}`, (j.crewNames || []).length && `Crew: ${j.crewNames.join(', ')}`, onIt && j.notes].filter(Boolean).join('\n'));
  }
  for (const d of cs.docs) {
    const c = d.data();
    if (c.stage === 'lost' || !c.nextStep) continue;
    if ((c.assignedTo || c.ownerId) !== uid) continue;
    const at = ms(c.followUpAt);
    const name = [c.first, c.last].filter(Boolean).join(' ') || c.address || 'Customer';
    add(`fu-${d.id}-${at}`, at, at + 15 * 60000, `Follow up: ${name}: ${c.nextStep}`,
      [c.address, c.city].filter(Boolean).join(', '), c.phone ? `Phone: ${c.phone}` : '');
  }

  const name = `Porchlight${o.get('name') ? ` · ${o.get('name')}` : ''}`;
  return [
    'BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Porchlight//Calendar//EN', 'CALSCALE:GREGORIAN', 'METHOD:PUBLISH',
    icsFold(`X-WR-CALNAME:${icsEsc(name)}`), `X-WR-TIMEZONE:${TZ}`,
    'REFRESH-INTERVAL;VALUE=DURATION:PT1H', 'X-PUBLISHED-TTL:PT1H',
    ...ev, 'END:VCALENDAR', '',
  ].join('\r\n');
}

// ---------------------------------------------------------- company calendar
//
// orgs/{org}/calendar/{appt-<id>|job-<id>}: every appointment and job, for
// the whole team (Calendar tab, Company view). Only what you need to know
// what is going on: what, when, where, who. Phone numbers and notes stay on
// the appointment / job, whose rules limit who reads them. Kept in step by
// the triggers below; companyCalendar 'ensure' builds it the first time.

/** When a job ends: same day up to a full day (8 h); longer jobs run that many work days. Same as jobEnd in lib/crm/jobs.dart. */
function jobEndMs(start, hours) {
  const h = Math.max(0.25, Number(hours) || 4);
  if (h <= 8) return start + h * 3600000;
  return start + (Math.ceil(h / 8) - 1) * DAY + 8 * 3600000;
}

/** Bumped when entries change shape (2: multi-day jobs end on their last work day); 'ensure' rebuilds. */
const CAL_VERSION = 2;

/** The calendar entry for an appointment, or null to remove it. */
function calFromAppt(id, a) {
  if (!a || a.status === 'cancelled' || !ms(a.startAt)) return null;
  const det = { ...a, ...(a.details || {}) };
  return {
    kind: 'appointment', sourceId: id, customerId: a.customerId || '',
    start: a.startAt, end: a.endAt || Timestamp.fromMillis(ms(a.startAt) + 45 * 60000),
    title: det.customer || 'Customer', address: det.address || '', status: a.status || 'booked',
    people: [a.setterName && `Set by ${a.setterName}`, a.closerName ? `Closer: ${a.closerName}` : 'No closer yet'].filter(Boolean),
    updatedAt: FieldValue.serverTimestamp(),
  };
}

function calFromJob(id, j) {
  if (!j || !ms(j.startAt)) return null;
  return {
    kind: j.kind === 'takedown' ? 'takedown' : 'install', sourceId: id, customerId: j.customerId || '',
    start: j.startAt, end: Timestamp.fromMillis(jobEndMs(ms(j.startAt), j.hours)), hours: Number(j.hours) || 4,
    title: j.customerName || 'Customer', address: j.address || '', status: j.status === 'done' ? 'done' : 'scheduled',
    seasonal: j.seasonal === true,
    people: (j.crewNames || []).length ? [`Crew: ${j.crewNames.join(', ')}`] : ['No crew yet'],
    updatedAt: FieldValue.serverTimestamp(),
  };
}

async function calWrite(org, key, entry) {
  const ref = db.doc(`orgs/${org}/calendar/${key}`);
  if (entry) await ref.set(entry);
  else await ref.delete().catch(() => {});
}

export const calAppt = onDocumentWritten('orgs/{org}/appointments/{id}', async (event) => {
  const { org, id } = event.params;
  await calWrite(org, `appt-${id}`, calFromAppt(id, event.data?.after?.data()));
});

export const calJob = onDocumentWritten('orgs/{org}/jobs/{id}', async (event) => {
  const { org, id } = event.params;
  await calWrite(org, `job-${id}`, calFromJob(id, event.data?.after?.data()));
});

/** Rebuilds the company calendar from the last 60 days on. Exported for the smoke test. */
export async function rebuildCalendar(org, now = Date.now()) {
  const since = now - 60 * DAY;
  const [ap, js, old] = await Promise.all([
    db.collection(`orgs/${org}/appointments`).where('startAt', '>=', Timestamp.fromMillis(since)).get(),
    db.collection(`orgs/${org}/jobs`).where('startAt', '>=', Timestamp.fromMillis(since)).get(),
    db.collection(`orgs/${org}/calendar`).get(),
  ]);
  const want = new Map();
  for (const d of ap.docs) { const e = calFromAppt(d.id, d.data()); if (e) want.set(`appt-${d.id}`, e); }
  for (const d of js.docs) { const e = calFromJob(d.id, d.data()); if (e) want.set(`job-${d.id}`, e); }
  let batch = db.batch(), n = 0;
  const flush = async () => { if (n) await batch.commit(); batch = db.batch(); n = 0; };
  for (const d of old.docs) {
    if (d.id === '_meta' || want.has(d.id)) continue;
    if (ms(d.get('start')) >= since) { batch.delete(d.ref); if (++n >= 400) await flush(); }
  }
  for (const [k, e] of want) { batch.set(db.doc(`orgs/${org}/calendar/${k}`), e); if (++n >= 400) await flush(); }
  batch.set(db.doc(`orgs/${org}/calendar/_meta`), { builtAt: FieldValue.serverTimestamp(), count: want.size, version: CAL_VERSION });
  n++;
  await flush();
  return want.size;
}

/** op 'ensure': builds the company calendar if it never was. 'rebuild' (managers): again. */
export const companyCalendar = onCall({ timeoutSeconds: 120 }, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64);
  if (!org) throw new HttpsError('invalid-argument', 'org missing');
  const me = await memberOf(org, uid);
  const op = str(req.data?.op, 10);
  if (op === 'ensure') {
    if ((await db.doc(`orgs/${org}/calendar/_meta`).get()).get('version') === CAL_VERSION) return { built: false };
    return { built: true, count: await rebuildCalendar(org) };
  }
  if (op === 'rebuild') {
    if (!me.manages) throw new HttpsError('permission-denied', 'Managers rebuild the calendar.');
    return { built: true, count: await rebuildCalendar(org) };
  }
  throw new HttpsError('invalid-argument', 'Unknown op.');
});

/** GET /api/cal?t=token: the person's calendar file. */
export const calendarFeed = onRequest({ cors: false }, async (req, res) => {
  const t = String(req.query.t || '').replace(/\.ics$/, '');
  if (!/^[\w-]{20,64}$/.test(t)) return void res.status(404).send('Not found');
  const f = (await db.doc(`private/calFeeds/feeds/${t}`).get()).data();
  const body = f ? await calendarFeedFor(f.org, f.uid) : null;
  if (!body) return void res.status(404).send('Not found');
  res.set('Content-Type', 'text/calendar; charset=utf-8');
  res.set('Cache-Control', 'private, max-age=300');
  res.send(body);
});

/** The caller's calendar link: { action: 'get' } finds or makes it, 'reset' replaces it (the old link stops working). */
export const calendarLink = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64);
  if (!org) throw new HttpsError('invalid-argument', 'org missing');
  await memberOf(org, uid);
  const mine = db.doc(`private/calFeeds/users/${org}_${uid}`);
  const had = (await mine.get()).get('token');
  let token = had;
  if (!token || req.data?.action === 'reset') {
    if (had) await db.doc(`private/calFeeds/feeds/${had}`).delete();
    token = randomBytes(24).toString('base64url');
    await db.doc(`private/calFeeds/feeds/${token}`).set({ org, uid, at: FieldValue.serverTimestamp() });
    await mine.set({ token, at: FieldValue.serverTimestamp() });
  }
  return { url: `${PUBLIC_BASE}/api/cal?t=${token}` };
});


// ------------------------------------------------------------ Claude (MCP)
//
// Porchlight as a Claude connector: functions/mcp.js. Each person makes a
// private link (mcpLink) and adds it in Claude as a custom connector; every
// tool runs as them, with their role's view of the data.
//   private/mcpKeys/keys/{sha256(token)} { org, uid, at, lastUsedAt }
//   private/mcpKeys/users/{org}_{uid}    { hash }   (older ones: { token }, moved on first use)

const mcpServer = makeMcp({
  db, keyHash, FieldValue, Timestamp, hasRole, TZ, PUBLIC_BASE,
  bucket: () => getStorage().bucket(),
});

// Ask Claude: the chat bubble for managers on every screen (functions/assistant.js).
// Same tools as the connector; changes wait for the person to approve.
const assistantFns = makeAssistant({
  db, HttpsError, FieldValue, TZ, logger, mcp: mcpServer, bucket: () => getStorage().bucket(),
  claude: async () => new (await loadAnthropic())({ apiKey: ANTHROPIC_API_KEY.value(), timeout: 120_000, maxRetries: 1 }),
});

/** { op: 'ask', messages } → { reply, proposals, looked }; { op: 'apply', proposals } → { results }. */
export const askClaude = onCall({ secrets: [ANTHROPIC_API_KEY], timeoutSeconds: 300, memory: '512MiB' }, async (req) => {
  await billingFns.mustHost(str(req.data?.org, 64));
  return assistantFns.call(req);
});

/** POST /api/mcp/{token}: the MCP endpoint (Streamable HTTP, JSON replies). */
export const mcp = onRequest({ cors: false, timeoutSeconds: 60 }, async (req, res) => {
  try {
    await mcpServer.serve(req, res, logger);
  } catch (e) {
    logger.error('mcp failed', String(e?.message || e));
    if (!res.headersSent) res.status(500).json({ jsonrpc: '2.0', id: null, error: { code: -32603, message: 'Something went wrong on our side.' } });
  }
});

/**
 * The caller's Claude connector link. { action: 'get' } returns it if they
 * have one ({ url: null } if not), 'make' finds or makes it, 'reset'
 * replaces it (the old link stops working), 'off' deletes it.
 */
export const mcpLink = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const org = str(req.data?.org, 64);
  if (!org) throw new HttpsError('invalid-argument', 'org missing');
  await memberOf(org, uid);
  const action = str(req.data?.action, 10) || 'get';
  const mine = db.doc(`private/mcpKeys/users/${org}_${uid}`);
  const u = (await mine.get()).data() || {};
  // Links are kept only as a hash (like API keys), so a link is shown once,
  // when it is made. One made before that is moved over the first time it
  // is opened here, and shown that one last time.
  let hash = u.hash || '', legacy = '';
  if (!hash && u.token) {
    legacy = u.token;
    hash = keyHash(legacy);
    const old = db.doc(`private/mcpKeys/keys/${legacy}`);
    const k = (await old.get()).data();
    if (k) await db.doc(`private/mcpKeys/keys/${hash}`).set(k);
    await old.delete();
    await mine.set({ hash, at: u.at || FieldValue.serverTimestamp() });
  }
  const urlOf = (t) => `${PUBLIC_BASE}/api/mcp/${t}`;
  if (action === 'get') {
    if (!hash) return { url: null, linked: false };
    const k = (await db.doc(`private/mcpKeys/keys/${hash}`).get()).data() || {};
    return { url: legacy ? urlOf(legacy) : null, linked: true, lastUsedAt: ms(k.lastUsedAt) || null };
  }
  if (action === 'off' || action === 'reset') {
    if (hash) await db.doc(`private/mcpKeys/keys/${hash}`).delete();
    await mine.delete();
    if (action === 'off') return { url: null, linked: false };
  } else if (hash && action === 'make') {
    return { url: legacy ? urlOf(legacy) : null, linked: true };
  }
  const token = randomBytes(24).toString('base64url');
  const h = keyHash(token);
  await db.doc(`private/mcpKeys/keys/${h}`).set({ org, uid, at: FieldValue.serverTimestamp() });
  await mine.set({ hash: h, at: FieldValue.serverTimestamp() });
  return { url: urlOf(token), linked: true };
});


// ------------------------------------------------------------ Feedback
//
// Account > Send feedback: an idea or a problem, from anyone signed in, to
// the people who make Porchlight (not to their own company). Kept in
// feedback/{id} (server only) and emailed to the platform inbox
// (private/email.feedbackTo, else the sending account itself). At most 10
// a day per person.

const FEEDBACK_KINDS = { idea: 'Idea', problem: 'Problem', other: 'Other' };

export const feedback = onCall({ timeoutSeconds: 60 }, async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const d = req.data || {};
  const text = String(d.text || '').trim().slice(0, 4000);
  if (text.length < 3) throw new HttpsError('invalid-argument', 'Write a few words first.');
  const kind = FEEDBACK_KINDS[d.kind] ? d.kind : 'other';
  const org = String(d.org || '').slice(0, 64);
  let orgName = '';
  let role = '';
  if (org) {
    const me = await db.doc(`orgs/${org}/members/${uid}`).get();
    if (me.exists) {
      role = String(me.data().role || '');
      orgName = String((await db.doc(`orgs/${org}`).get()).data()?.name || '');
    }
  }
  // (One equality filter, counted here: no composite index needed.)
  const mine = await db.collection('feedback').where('uid', '==', uid).select('at').get();
  const dayAgo = Date.now() - 86400000;
  if (mine.docs.filter((x) => (x.get('at')?.toMillis?.() || 0) > dayAgo).length >= 10) throw new HttpsError('resource-exhausted', 'Thanks! That is plenty for today. Try again tomorrow.');
  const email = String(req.auth.token?.email || '').slice(0, 200);
  const row = {
    uid, email, kind, text,
    org: orgName ? org : '', orgName, role,
    app: String(d.app || '').slice(0, 40), platform: String(d.platform || '').slice(0, 40), page: String(d.page || '').slice(0, 80),
    status: 'new', at: FieldValue.serverTimestamp(),
  };
  const ref = await db.collection('feedback').add(row);
  // The email is best effort: the saved copy is the record.
  try {
    const cfg = (await db.doc('private/email').get()).data();
    if (cfg?.user && cfg?.pass) {
      const nodemailer = await loadMailer();
      const t = cfg.transport === 'json'
        ? nodemailer.createTransport({ jsonTransport: true })
        : nodemailer.createTransport({ service: 'gmail', auth: { user: String(cfg.user).trim(), pass: String(cfg.pass).replace(/\s+/g, '') } });
      await t.sendMail({
        from: cfg.from || cfg.user,
        to: cfg.feedbackTo || cfg.user,
        replyTo: email || undefined,
        subject: `Porchlight feedback (${FEEDBACK_KINDS[kind]}) from ${orgName || email || uid}`,
        text: `${text}\n\n-- \n${email || uid}${orgName ? ` · ${orgName} (${role})` : ''}\n${row.platform} ${row.app}${row.page ? ` · ${row.page}` : ''}\nfeedback/${ref.id}`,
      });
    }
  } catch (e) {
    logger.warn('feedback email', e?.message || e);
  }
  return { ok: true };
});

// ------------------------------------------------------------ Billing
//
// functions/billing.js: per-company unlocks (orgs/{org}/billing/plan, server
// writes only), who may use the platform's own Twilio/email/Stripe/Plaid/Claude
// accounts (plan.hosted), and the purchases that unlock sections. A
// self-hosted copy runs one company on its own accounts: everything is on.
const billingFns = { isHosted: async () => true, mustHost: async () => {}, mustUnlock: async () => {} };

const cloudPlanFns = { quoteOffer: async () => null, quoteApproved: async () => {}, invoiceOffer: async () => null, addToCardCheckout: async () => {}, stripeEvent: async () => false, afterCardPayment: async () => {} };
