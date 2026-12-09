// Emulator smoke test for the install-booked notice. Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-installbooked.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';
process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { sendInstallBooked, installNotice, nextAutomations, installBookedNotice, sendPendingNotices, ruleOf, followUpConfig, onOurWay } = await import('./index.js');
const db = getFirestore();
const org = 'ib';
await db.doc(`orgs/${org}`).set({ name: 'Your Company' });
await db.doc(`orgs/${org}/members/boss`).set({ name: 'Sam', role: 'owner', active: true });
await db.doc(`orgs/${org}/members/inst`).set({ name: 'Ian', role: 'installer', active: true });
await db.doc('private/email').set({ user: 'sales@x.com', pass: 'p', secret: 's', transport: 'json' });
await db.doc(`orgs/${org}/customers/c1`).set({ first: 'Ross', email: 'ross@x.com', stage: 'sold' });
const start = Timestamp.fromMillis(Date.now() + 3 * 86400000);
const job = { customerId: 'c1', customerName: 'Ross', kind: 'install', status: 'scheduled', startAt: start };
await db.doc(`orgs/${org}/jobs/j1`).set(job);
let r = await sendInstallBooked(org, 'j1', job);
assert.deepEqual(r.sent, ['email']);
r = await sendInstallBooked(org, 'j1', job);
assert.deepEqual(r.sent, [], 'once per date');
const moved = { ...job, startAt: Timestamp.fromMillis(start.toMillis() + 86400000) };
assert.deepEqual((await sendInstallBooked(org, 'j1', moved)).sent, ['email'], 'a new date sends again');
assert.deepEqual((await sendInstallBooked(org, 'j2', { ...job, kind: 'takedown' })).sent, [], 'not take-downs');
// Automatic: waits 5 minutes (pendingNotices), then sends the install as it is then.
const org2 = 'ib2';
await db.doc(`orgs/${org2}`).set({ name: 'Your Company' });
await db.doc(`orgs/${org2}/customers/c1`).set({ first: 'Ross', email: 'ross@x.com', stage: 'sold' });
const snap = (x) => ({ data: () => x });
const write = (id, before, after) => installBookedNotice.run({ params: { org: org2, id }, data: { before: before ? snap(before) : snap(undefined), after: after ? snap(after) : snap(undefined) } });
await db.doc(`orgs/${org2}/jobs/k1`).set(job);
await write('k1', null, job);
const pend = db.doc(`orgs/${org2}/pendingNotices/k1`);
let p = (await pend.get()).data();
assert.ok(p && p.sendAt.toMillis() > Date.now() + 4 * 60000, 'waits about 5 minutes');
await sendPendingNotices.run({});
assert.ok((await pend.get()).exists, 'not sent before the 5 minutes are up');
assert.equal((await db.collection(`orgs/${org2}/customers/c1/activity`).get()).size, 0);
// Fixed within the 5 minutes: the wait starts again, and the new date is what goes.
const fixed = { ...job, startAt: Timestamp.fromMillis(start.toMillis() + 2 * 86400000) };
await db.doc(`orgs/${org2}/jobs/k1`).set(fixed);
await write('k1', job, fixed);
await pend.update({ sendAt: Timestamp.fromMillis(Date.now() - 1000) });
await sendPendingNotices.run({});
assert.equal((await pend.get()).exists, false, 'sent and cleared');
const sentLog = (await db.collection(`orgs/${org2}/automationLog`).get()).docs.map((d) => d.id);
assert.ok(sentLog.includes(`installBooked_k1_${fixed.startAt.toMillis()}`), 'the corrected date went out');
assert.deepEqual((await db.doc(`orgs/${org2}/automationLog/installBooked_k1_${fixed.startAt.toMillis()}`).get()).get('channels'), ['email'], 'logged as Email');
// Deleted while waiting: nothing goes.
await db.doc(`orgs/${org2}/jobs/k2`).set(job);
await write('k2', null, job);
await write('k2', job, null);
assert.equal((await db.doc(`orgs/${org2}/pendingNotices/k2`).get()).exists, false);

// Email first: a saved 'both' still goes by email; texts are for the personal moments.
assert.equal(ruleOf({ installBooked: { channel: 'both' } }, 'installBooked').channel, 'email');
assert.equal(ruleOf({ balanceInvoice: { channel: 'text' } }, 'balanceInvoice').channel, 'email');
assert.equal(ruleOf({ binsOut: { channel: 'text' } }, 'binsOut').channel, 'text', 'bins out stays a text');
const fc = followUpConfig({ textingConnectedAt: new Date() });
assert.equal(fc.textsOn, true, 'the form text is on once texting is connected');
assert.deepEqual(fc.steps.filter((x) => x.channel === 'text').map((x) => x.day), [0], 'only the form text is a text');
// On our way: only someone on the job (or sales); only with text consent.
await db.doc(`orgs/${org}/jobs/w1`).set({ ...job, crew: ['inst'], phone: '801-555-0101' });
const oow = (uid, extra = {}) => onOurWay.run({ auth: { uid, token: {} }, data: { org, jobId: 'w1', minutes: 20, ...extra } });
await db.doc(`orgs/${org}/members/inst2`).set({ name: 'Ina', role: 'installer', active: true });
await assert.rejects(oow('inst2'), /not on that job/);
await assert.rejects(oow('inst', { minutes: 0 }), /how far out/);
// No text opt-in: emailed instead, as a range, with no exact time.
assert.equal((await oow('inst')).via, 'email');
const mailed = (await db.collection(`orgs/${org}/customers/c1/activity`).get()).docs.map((d) => d.get('text') || '').join(' ');
assert.match(mailed, /on the way/i, 'the on-our-way email is logged');

// By hand: sends again, logged on the timeline; installers cannot.
const call = (uid) => installNotice.run({ auth: { uid, token: {} }, data: { org, jobId: 'j1' } });
await assert.rejects(call('inst'), /Only closers and managers/);
assert.deepEqual((await call('boss')).sent, ['email']);
const acts = await db.collection(`orgs/${org}/customers/c1/activity`).get();
assert.ok(acts.docs.some((d) => /Install-date notice for .* sent by email/.test(d.get('text'))));
// Off: the automatic one stops, the button still works.
await db.doc(`orgs/${org}/automations/settings`).set({ installBooked: { on: false } });
assert.deepEqual((await sendInstallBooked(org, 'j3', job)).sent, []);
// Nothing to reach: a clear message.
await db.doc(`orgs/${org}/customers/c2`).set({ first: 'Zed', stage: 'sold' });
await db.doc(`orgs/${org}/jobs/j4`).set({ ...job, customerId: 'c2' });
await assert.rejects(installNotice.run({ auth: { uid: 'boss', token: {} }, data: { org, jobId: 'j4' } }), /no email and have not agreed to texts/);
// On our way with no phone and no email: a clear message.
await db.doc(`orgs/${org}/jobs/w2`).set({ ...job, customerId: 'c2', crew: ['inst'] });
await assert.rejects(onOurWay.run({ auth: { uid: 'inst', token: {} }, data: { org, jobId: 'w2', minutes: 20 } }), /no phone number or email/);
console.log('smoke-installbooked: all good');
process.exit(0);
