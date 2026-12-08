// Emulator smoke test for customer email, blasts, unsubscribe and automations.
// Nothing is really sent (private/email.transport = 'json'). Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-email.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const fns = await import('./index.js');
const db = getFirestore();
const org = 'o1';
const call = (fn, uid, data) => fn.run({ auth: { uid, token: { email: `${uid}@x.com` } }, data });
const acts = async (cid) => (await db.collection(`orgs/${org}/customers/${cid}/activity`).get()).docs.map((d) => d.data().text);

function http(fn, query) {
  return new Promise((resolve) => {
    let status = 200;
    const res = { set() { return res; }, on() { return res; }, setHeader() {}, getHeader() {},
      status(s) { status = s; return res; }, send(b) { resolve({ status, body: b }); } };
    fn({ method: 'GET', query, body: {}, headers: {}, header: () => undefined, get: () => undefined }, res);
  });
}

await db.doc('private/email').set({ user: 'sales@x.com', pass: 'p', secret: 'sekrit', transport: 'json' });
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss' });
for (const [uid, role] of [['boss', 'owner'], ['setter', 'setter'], ['closer', 'closer']]) {
  await db.doc(`orgs/${org}/members/${uid}`).set({ role, name: uid, active: true });
}
const old = Timestamp.fromMillis(Date.now() - 10 * 86400000);
const cust = (over) => ({ first: 'Pat', email: 'pat@x.com', stage: 'sold', ownerId: 'setter', emailOk: true, tags: [], createdAt: old, ...over });
await db.doc(`orgs/${org}/customers/c1`).set(cust({}));
await db.doc(`orgs/${org}/customers/c2`).set(cust({ first: 'Lee', email: 'lee@x.com', emailOk: false }));
await db.doc(`orgs/${org}/customers/c3`).set(cust({ first: 'Kim', email: 'kim@x.com', stage: 'lead', lastContactAt: old }));
await db.doc(`orgs/${org}/customers/c4`).set(cust({ first: 'Sam', email: 'sam@x.com', ownerId: 'other' }));
await db.doc(`orgs/${org}/customers/c5`).set(cust({ first: 'Ali', email: '', stage: 'appointment', lastContactAt: old }));

// One email from the app.
await assert.rejects(call(fns.sendEmail, 'setter', { org, customerId: 'c4', subject: 'Hi', body: 'x' }), /not your customer/);
assert.deepEqual(await call(fns.sendEmail, 'setter', { org, customerId: 'c1', subject: 'Hi', body: 'Hello' }), { sent: true, queued: false });
assert.deepEqual(await acts('c1'), ['Emailed: Hi']);
// It is in the Inbox too, with what was said.
const inbox = async () => (await db.collection(`orgs/${org}/messages`).get()).docs.map((d) => d.data());
let ib = await inbox();
assert.equal(ib.length, 1);
assert.equal(ib[0].channel, 'email');
assert.equal(ib[0].customerId, 'c1');
assert.equal(ib[0].subject, 'Hi');
assert.equal(ib[0].body, 'Hello');
assert.equal(ib[0].dir, 'out');

// A blast to Sold customers skips the unsubscribed one, and cannot go twice.
await db.doc(`orgs/${org}/campaigns/k1`).set({ subject: 'Hi {first}', body: 'Holiday sale, {first}!', audience: { stages: ['sold'] }, status: 'draft' });
await assert.rejects(call(fns.sendCampaign, 'closer', { org, campaignId: 'k1' }), /Only a manager/);
// CAN-SPAM: no mailing address, no blast (and the draft is not burned).
await assert.rejects(call(fns.sendCampaign, 'boss', { org, campaignId: 'k1' }), /postal-address-missing/);
assert.equal((await db.doc(`orgs/${org}/campaigns/k1`).get()).get('status'), 'draft');
await db.doc(`orgs/${org}/automations/settings`).set({ postalAddress: 'PO Box 1, Sandy, UT 84092' });
assert.deepEqual(await call(fns.sendCampaign, 'boss', { org, campaignId: 'k1' }), { sent: 2, failed: 0 });
assert.equal((await inbox()).length, 1, 'blasts stay out of the Inbox');
assert.ok((await acts('c1')).includes('Emailed: Hi Pat'));
assert.deepEqual(await acts('c2'), []);
await assert.rejects(call(fns.sendCampaign, 'boss', { org, campaignId: 'k1' }), /already sent/);

// Unsubscribe: a forged signature does nothing, the real one turns email off.
let r = await http(fns.unsubscribe, { o: org, c: 'c1', s: 'forgedforgedforgedforg' });
assert.match(r.body, /not valid/);
const { createHmac } = await import('node:crypto');
const sig = createHmac('sha256', 'sekrit').update(`${org}/c1`).digest('base64url').slice(0, 22);
r = await http(fns.unsubscribe, { o: org, c: 'c1', s: sig });
assert.match(r.body, /unsubscribed/);
assert.equal((await db.doc(`orgs/${org}/customers/c1`).get()).get('emailOk'), false);

// Automations: quote follow-up after 3 days, invoice reminder, stale lead nudge. Once each.
await db.doc(`orgs/${org}/automations/settings`).set({
  quoteFollowUp: { on: true, days: 3 }, invoiceReminder: { on: true, days: 1 }, staleLead: { on: true, days: 5 },
  postalAddress: 'PO Box 1, Sandy, UT 84092',
});
await db.doc(`orgs/${org}/quotes/q1`).set({ customerId: 'c3', status: 'sent', sentAt: old, token: 'tok', number: 'Q-1', ownerName: 'Closer' });
await db.doc(`orgs/${org}/invoices/i1`).set({ customerId: 'c4', status: 'sent', dueAt: old, total: 50000, paid: 10000, token: 'tok', number: 'INV-1' });
// Reminded by hand already: no automatic one.
await db.doc(`orgs/${org}/invoices/i2`).set({ customerId: 'c4', status: 'sent', dueAt: old, remindedAt: old, total: 50000, paid: 0, token: 'tok', number: 'INV-2' });
// A HighLevel lead gone quiet: HighLevel follows up, so no nudge here.
await db.doc(`orgs/${org}/customers/hl1`).set(cust({ first: 'Hal', email: '', stage: 'lead', lastContactAt: old, tags: ['HighLevel'] }));
await fns.automations.run({});
await fns.automations.run({});
assert.deepEqual(await acts('c3'), ['Emailed: Any questions about your quote?']);
assert.deepEqual((await acts('c4')).filter((t) => t.includes('Reminder')), ['Emailed: Reminder: invoice INV-1 from Your Company']);
const nudges = (await db.collection('users/setter/inbox').get()).docs.map((d) => d.data().title);
assert.deepEqual(nudges, ['Follow up']);
// Every approval emails the Notice of Cancellation, once.
await db.doc(`orgs/${org}/customers/c6`).set(cust({ first: 'Jo', email: 'jo@x.com' }));
const q6 = { customerId: 'c6', status: 'approved', chosen: 0, number: 'Q-6', token: 'tok', taxPct: 0, depositPct: 50,
  signedName: 'Jo Doe', approvedAt: Timestamp.now(), options: [{ name: 'Front', lines: [{ name: 'L', unit: 'flat', qty: 1, rate: 100000 }] }] };
const ev = { params: { org, id: 'q6' }, data: { before: { data: () => ({ ...q6, status: 'sent' }) }, after: { data: () => q6 } } };
await fns.quoteApproved.run(ev);
await fns.quoteApproved.run(ev);
assert.deepEqual((await acts('c6')).sort(),
  ['Deposit invoice for $500.00 sent with the approval', 'Emailed: Your Your Company order']);
// The approval also made the deposit invoice once, for half of $1,000.
const dep = (await db.doc(`orgs/${org}/invoices/dep-q6`).get()).data();
assert.equal(dep.total, 50000);
assert.equal(dep.status, 'sent');
console.log('email smoke: ok');
