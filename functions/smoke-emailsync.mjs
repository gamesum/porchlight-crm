// Emulator smoke test for the email Inbox: Porchlight's own sends, the
// Gmail history with each customer, and new replies. Gmail is a fake IMAP
// client; email sends are the json transport. Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-emailsync.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const fns = await import('./index.js');
const { syncEmail, stripQuoted, emailDocId } = fns;
const db = getFirestore();
const org = 'o1';

await db.doc('private/email').set({ user: 'sales@example.com', pass: 'p', secret: 'sekrit', transport: 'json', org });
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss' });
await db.doc(`orgs/${org}/members/boss`).set({ role: 'owner', name: 'Sam Rivera', active: true });
await db.doc(`orgs/${org}/settings/sales`).set({});
const base = { stage: 'quoted', ownerId: 'boss', createdAt: Timestamp.now(), updatedAt: Timestamp.now() };
await db.doc(`orgs/${org}/customers/c1`).set({ ...base, id: 'c1', first: 'Amy', last: 'Lee', email: 'Amy@X.com' });
await db.doc(`orgs/${org}/customers/c2`).set({ ...base, id: 'c2', first: 'Bo' });
await db.doc(`orgs/${org}/campaigns/k1`).set({ subject: 'Holiday sale, {first}!', status: 'sent' });

assert.equal(emailDocId('<Abc@Mail.com>', 'c1'), emailDocId('abc@mail.com', 'c1'));
assert.equal(stripQuoted('Sounds good!\n\nOn Tue, Nov 4, 2025 at 9:00 AM Sam <s@x.com> wrote:\n> old stuff'), 'Sounds good!');
assert.equal(stripQuoted('Yes\n-----Original Message-----\nFrom: x'), 'Yes');

// ---- Porchlight's own email lands in the Inbox under its Message-ID.
assert.deepEqual(await fns.sendEmail.run({ auth: { uid: 'boss', token: {} }, data: { org, customerId: 'c1', subject: 'Your quote', body: 'Here it is.' } }), { sent: true, queued: false });
const inbox = async () => (await db.collection(`orgs/${org}/messages`).get()).docs.map((d) => ({ id: d.id, ...d.data() }));
let all = await inbox();
assert.equal(all.length, 1);
assert.match(all[0].id, /^em_[0-9a-f]{40}_c1$/);

// ---- A fake Gmail "All Mail".
const raw = ({ from, to, subject, date, id, body, headers = '' }) => Buffer.from(
  `From: ${from}\r\nTo: ${to}\r\nSubject: ${subject}\r\nDate: ${date}\r\nMessage-ID: <${id}>\r\n${headers}` +
  `MIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n${body}\r\n`);
const mail = [
  { uid: 1, from: 'Amy Lee <amy@x.com>', to: 'sales@example.com', subject: 'Question about lights', date: 'Tue, 04 Nov 2025 10:00:00 -0700', id: 'm1@x.com',
    body: 'Do you do white lights too?\r\n\r\nOn Mon, Nov 3, 2025 at 9:00 AM Sales <sales@example.com> wrote:\r\n> Hi Amy' },
  { uid: 2, from: 'Sales <sales@example.com>', to: 'amy@x.com', subject: 'Re: Question about lights', date: 'Tue, 04 Nov 2025 11:00:00 -0700', id: 'm2@example.com',
    body: 'We sure do! Warm white or cool white.' },
  { uid: 3, from: 'Stranger <who@y.com>', to: 'sales@example.com', subject: 'SEO services', date: 'Tue, 04 Nov 2025 12:00:00 -0700', id: 'm3@y.com', body: 'Buy now' },
  { uid: 4, from: 'sales@example.com', to: 'amy@x.com', subject: 'Big news', date: 'Wed, 05 Nov 2025 12:00:00 -0700', id: 'm4@example.com', body: 'Blast', headers: 'X-Porchlight-Blast: 1\r\n' },
  { uid: 5, from: 'sales@example.com', to: 'amy@x.com', subject: 'Holiday sale, Amy!', date: 'Wed, 05 Nov 2025 12:00:00 -0700', id: 'm5@example.com', body: 'Sale', headers: 'List-Unsubscribe: <https://x/u>\r\n' },
];
const addrs = (s) => [...String(s).matchAll(/[\w.+-]+@[\w.-]+/g)].map((m) => m[0].toLowerCase());
const gmail = {
  mailbox: null,
  async connect() {},
  async logout() {},
  async list() { return [{ path: 'INBOX' }, { path: '[Gmail]/All Mail', specialUse: '\\All' }]; },
  async getMailboxLock() {
    this.mailbox = { uidValidity: 77n, uidNext: Math.max(...mail.map((m) => m.uid)) + 1 };
    return { release() {} };
  },
  async *fetch(range) {
    const from = Number(range.split(':')[0]);
    for (const m of mail.filter((x) => x.uid >= from)) {
      yield { uid: m.uid, envelope: { from: addrs(m.from).map((address) => ({ address })), to: addrs(m.to).map((address) => ({ address })), cc: [] } };
    }
  },
  async fetchOne(uid) {
    const m = mail.find((x) => x.uid === Number(uid));
    return { uid: m.uid, source: raw(m) };
  },
  async search(q) {
    const want = q.or.map((x) => Object.values(x)[0]);
    return mail.filter((m) => [...addrs(m.from), ...addrs(m.to)].some((a) => want.includes(a))).map((m) => m.uid);
  },
};

// First run: nothing "new" (Gmail is read from now on), and Amy's whole history.
let r = await syncEmail({ client: gmail });
assert.deepEqual(r, { filed: 2, histories: 1 });
all = await inbox();
assert.equal(all.length, 3);
const q1 = all.find((m) => m.subject === 'Question about lights');
assert.equal(q1.dir, 'in');
assert.equal(q1.body, 'Do you do white lights too?');
assert.equal(q1.read, true, 'history is not unread');
assert.equal(q1.email, 'amy@x.com');
assert.equal(all.find((m) => m.subject === 'Re: Question about lights').dir, 'out');
assert.ok(!all.some((m) => /SEO|Big news|Holiday/.test(m.subject)), 'strangers and blasts stay out');

// Again: nothing twice, history not pulled again.
r = await syncEmail({ client: gmail });
assert.deepEqual(r, { filed: 0, histories: 0 });

// A new reply arrives: unread, on the timeline and follow-ups, and the team hears.
mail.push({ uid: 6, from: 'amy@x.com', to: 'sales@example.com', subject: 'Re: Your quote', date: new Date().toUTCString(), id: 'm6@x.com',
  body: 'Lets do it!\r\n\r\nOn Fri, Sales wrote:\r\n> Here it is.' });
r = await syncEmail({ client: gmail });
assert.equal(r.filed, 1);
const reply = (await inbox()).find((m) => m.subject === 'Re: Your quote');
assert.equal(reply.read, false);
assert.equal(reply.body, 'Lets do it!');
const c1 = (await db.doc(`orgs/${org}/customers/c1`).get()).data();
assert.equal(c1.nextStep, 'Reply to their email');
const acts = (await db.collection(`orgs/${org}/customers/c1/activity`).get()).docs.map((d) => d.get('text'));
assert.ok(acts.includes('Emailed us: Re: Your quote'));
const note = (await db.collection('users/boss/inbox').get()).docs.map((d) => d.get('title'));
assert.ok(note.includes('Email from Amy Lee'));

// Blasts from Porchlight never reach the Inbox.
await db.doc(`orgs/${org}/automations/settings`).set({ postalAddress: '1 Main St, Sandy UT' });
await db.doc(`orgs/${org}/customers/c1`).update({ stage: 'sold' });
await db.doc(`orgs/${org}/campaigns/k2`).set({ subject: 'Hi {first}', body: 'Sale!', audience: { stages: ['sold'] }, status: 'draft' });
const before = (await inbox()).length;
await fns.sendCampaign.run({ auth: { uid: 'boss', token: {} }, data: { org, campaignId: 'k2' } });
assert.equal((await inbox()).length, before);

console.log('email sync smoke: ok');
process.exit(0);
