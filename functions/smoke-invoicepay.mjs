// Emulator smoke test for payments recorded by hand (invoicePayment) and the
// hashed Claude connector links (mcpLink). Fake data only. Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-invoicepay.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { invoicePayment, mcpLink } = await import('./index.js');
const db = getFirestore();
const org = 'o1';

await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss' });
for (const [uid, role] of [['boss', 'owner'], ['mgr', 'manager'], ['cl', 'closer'], ['cl2', 'closer'], ['set', 'setter'], ['bk', 'bookkeeper']]) {
  await db.doc(`orgs/${org}/members/${uid}`).set({ role, name: uid, active: true });
}
const ref = db.doc(`orgs/${org}/invoices/i1`);
await ref.set({ id: 'i1', number: 'INV-1', customerId: 'c1', status: 'sent', total: 10000, paid: 0, payments: [] });

const pay = (uid, data) => invoicePayment.run({ auth: { uid, token: {} }, data: { org, id: 'i1', ...data } });
const rejects = async (p, re) => assert.rejects(p, (e) => re.test(e.message));

// Setters do not take money; amounts must be real.
await rejects(pay('set', { action: 'add', amount: 100, method: 'cash' }), /Only sales/);
await rejects(pay('cl', { action: 'add', amount: 0, method: 'cash' }), /amount/);

// A closer records cash: the server stamps who, holds it, keeps the audit.
let r = await pay('cl', { action: 'add', amount: 4000, method: 'cash', note: 'at the door' });
assert.equal(r.payments.length, 1);
let i = (await ref.get()).data();
assert.equal(i.paid, 4000);
assert.equal(i.status, 'sent');
assert.equal(i.payments[0].recordedBy, 'cl');
assert.equal(i.payments[0].held, true);
assert.equal(i.payments[0].by, 'cl');
let audit = (await db.collection(`orgs/${org}/payAudit`).get()).docs.map((d) => d.data());
assert.equal(audit.length, 1);
assert.equal(audit[0].action, 'add');
assert.equal(audit[0].by, 'cl');

// The rest by check: paid in full.
await pay('mgr', { action: 'add', amount: 6000, method: 'check' });
i = (await ref.get()).data();
assert.equal(i.paid, 10000);
assert.equal(i.status, 'paid');

// Another closer cannot take the first one's payment off; a stale request is refused.
const at = i.payments[0].at.toMillis();
await rejects(pay('cl2', { action: 'remove', index: 0, at, amount: 4000 }), /Only a manager or whoever/);
await rejects(pay('cl', { action: 'remove', index: 0, at: at - 5000, amount: 4000 }), /changed/);
// Whoever recorded it can; the invoice goes back to Sent.
await pay('cl', { action: 'remove', index: 0, at, amount: 4000 });
i = (await ref.get()).data();
assert.equal(i.paid, 6000);
assert.equal(i.status, 'sent');
assert.equal(i.paidAt, null);

// An online payment only comes off by a manager.
await ref.update({ payments: [...i.payments, { amount: 4000, method: 'card', note: 'Paid online (Stripe pi_1)', at: Timestamp.now() }], paid: 10000, status: 'paid' });
i = (await ref.get()).data();
const online = { action: 'remove', index: 1, at: i.payments[1].at.toMillis(), amount: 4000 };
await rejects(pay('bk', online), /Only a manager can take off an online/);
await pay('mgr', online);
audit = (await db.collection(`orgs/${org}/payAudit`).get()).docs.map((d) => d.data());
assert.equal(audit.length, 4);

// Void invoices take no payments.
await ref.update({ status: 'void' });
await rejects(pay('cl', { action: 'add', amount: 100, method: 'cash' }), /void/);

// ---- Claude connector links: stored only as a hash, shown once.
const link = (uid, action) => mcpLink.run({ auth: { uid, token: {} }, data: { org, action } });
const made = await link('mgr', 'make');
const token = made.url.split('/').pop();
assert.ok(token.length >= 20);
assert.equal((await db.doc(`private/mcpKeys/keys/${token}`).get()).exists, false);
const u = (await db.doc(`private/mcpKeys/users/${org}_mgr`).get()).data();
assert.ok(u.hash && !u.token);
assert.equal((await db.doc(`private/mcpKeys/keys/${u.hash}`).get()).exists, true);
const again = await link('mgr', 'get');
assert.equal(again.url, null);
assert.equal(again.linked, true);
// A link from before the change: moved to a hash, shown one last time.
await db.doc(`private/mcpKeys/users/${org}_cl`).set({ token: 'legacy_token_abcdefghijklmnop' });
await db.doc('private/mcpKeys/keys/legacy_token_abcdefghijklmnop').set({ org, uid: 'cl' });
const old = await link('cl', 'get');
assert.ok(old.url.endsWith('/legacy_token_abcdefghijklmnop'));
assert.equal((await db.doc('private/mcpKeys/keys/legacy_token_abcdefghijklmnop').get()).exists, false);
assert.equal((await link('cl', 'get')).url, null);
await link('cl', 'off');
assert.equal((await link('cl', 'get')).linked, false);

console.log('smoke-invoicepay: all good');
process.exit(0);
