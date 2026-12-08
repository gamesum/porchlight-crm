// Emulator smoke test for the customer-facing quote/invoice pages. Not deployed.
// Run from functions/:
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-quote.mjs"
// Calls the request handlers directly, so only the Firestore emulator runs.
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { publicQuote, publicInvoice, cancelByDate } = await import('./index.js');
const db = getFirestore();

/** Just enough of Express for the handlers. */
async function call(fn, { method = 'GET', query = {}, body } = {}) {
  return new Promise((resolve) => {
    let status = 200;
    const res = {
      set() { return res; },
      on() { return res; },
      setHeader() {}, getHeader() {},
      status(s) { status = s; return res; },
      json(j) { resolve({ status, json: async () => j }); },
      end() { resolve({ status, json: async () => ({}) }); },
    };
    fn({ method, query, body, headers: {}, header: () => undefined, get: () => undefined }, res);
  });
}
const qs = (s) => Object.fromEntries(new URLSearchParams(s));
const fetch = async (url, init = {}) => {
  const u = new URL(url, 'http://x');
  const fn = u.pathname.endsWith('invoice') ? publicInvoice : publicQuote;
  return call(fn, { method: init.method || 'GET', query: qs(u.search), body: init.body && JSON.parse(init.body) });
};
const base = '';
const org = 'o1', token = 'abcdefghijklmnopqrstuvwx';

await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss', joinCode: 'ABCD', createdAt: Timestamp.now() });
await db.doc(`orgs/${org}/customers/c1`).set({ id: 'c1', first: 'Pat', stage: 'quoted', ownerId: 'setter' });
await db.doc(`orgs/${org}/quotes/q1`).set({
  id: 'q1', number: 'Q-1', customerId: 'c1', customerName: 'Pat Lee', ownerId: 'closer', token, status: 'sent',
  taxPct: 0, depositPct: 50, chosen: -1, message: 'Thanks!',
  options: [
    { name: 'Front', discount: 0, lines: [{ name: 'Lights', unit: 'ft', qty: 100, rate: 2500 }] },
    { name: 'Whole house', discount: 10000, lines: [{ name: 'Lights', unit: 'ft', qty: 220, rate: 2500 }] },
  ],
});
await db.doc(`orgs/${org}/invoices/i1`).set({
  id: 'i1', number: 'INV-1', customerId: 'c1', token, status: 'sent', total: 125000, paid: 25000,
  lines: [{ name: 'Deposit', unit: 'flat', qty: 1, rate: 125000 }], payments: [{ amount: 25000, method: 'card' }],
});

const q = `o=${org}&id=q1&t=${token}`;
let r = await fetch(`${base}/api/quote?o=${org}&id=q1&t=wrongwrongwrongwrong`);
assert.equal(r.status, 404, 'bad token is refused');

r = await fetch(`${base}/api/quote?${q}`);
let j = await r.json();
assert.equal(r.status, 200);
assert.equal(j.options[1].total, 540000);
assert.equal(j.options[1].deposit, 270000);
assert.equal(j.token, undefined, 'token never goes back out');
assert.equal(j.ownerId, undefined);

r = await fetch(`${base}/api/quote`, { method: 'POST', headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ o: org, id: 'q1', t: token, option: 1, name: 'Pat Lee' }) });
j = await r.json();
assert.equal(r.status, 200, JSON.stringify(j));
assert.equal(j.status, 'approved');
assert.match(j.depositLink, /\/i\?o=o1&id=dep-q1&t=/, 'approval returns the deposit pay link');
const dep = (await db.doc(`orgs/${org}/invoices/dep-q1`).get()).data();
assert.equal(dep.status, 'sent');
assert.equal(dep.total, j.options[j.chosen].deposit);
assert.equal(dep.lines[0].rate, dep.total);
assert.equal(j.chosen, 1);
const cust = (await db.doc(`orgs/${org}/customers/c1`).get()).data();
assert.equal(cust.stage, 'sold');
const acts = (await db.collection(`orgs/${org}/customers/c1/activity`).get()).docs.map((d) => d.data().text);
assert.ok(acts.some((t) => /Approved quote Q-1 online: Whole house, \$5,400.00/.test(t)), acts.join(' | '));
// Opening the sent quote told the closer once, before the approval.
assert.ok(acts.includes('Opened quote Q-1'));
const inbox = (await db.collection('users/closer/inbox').get()).docs.map((d) => d.data().title).sort();
assert.deepEqual(inbox, ['Quote approved', 'Quote opened']);
assert.ok((await db.doc(`orgs/${org}/quotes/q1`).get()).get('views') >= 1);

r = await fetch(`${base}/api/quote`, { method: 'POST', headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ o: org, id: 'q1', t: token, option: 0, name: 'Pat Lee' }) });
assert.equal(r.status, 409, 'cannot approve twice');

r = await fetch(`${base}/api/invoice?o=${org}&id=i1&t=${token}`);
j = await r.json();
assert.equal(j.balance, 100000);
assert.equal(j.token, undefined);

// Add-ons: ticked ones join the chosen option, after its discount, before tax.
await db.doc(`orgs/${org}/quotes/q2`).set({
  id: 'q2', number: 'Q-2', customerId: 'c1', customerName: 'Pat Lee', ownerId: 'closer', token, status: 'sent',
  taxPct: 10, depositPct: 50, chosen: -1,
  options: [{
    name: 'Front', discount: 5000, lines: [{ name: 'Lights', unit: 'ft', qty: 100, rate: 2700 }],
    photos: ['https://firebasestorage.googleapis.com/v0/b/your-project-id.firebasestorage.app/o/orgs%2Fo1%2FquotePhotos%2Fa.jpg?alt=media&token=x',
      'https://evil.example.com/tracker.png'],
  }],
  addons: [
    { name: 'Tree', unit: 'each', qty: 1, rate: 30000 },
    { name: 'Warranty', unit: 'flat', qty: 1, rate: 20000 },
  ],
});
const q2 = { o: org, id: 'q2', t: token };
r = await fetch(`${base}/api/quote?${new URLSearchParams(q2)}`);
j = await r.json();
assert.equal(j.addons.length, 2);
assert.equal(j.addons[0].total, 30000);
assert.deepEqual(j.picked, []);
assert.equal(j.options[0].photos.length, 1, 'only photos from our bucket go out');
assert.equal(j.options[0].total, Math.round((270000 - 5000) * 1.1), 'no add-ons until picked');

r = await fetch(`${base}/api/quote`, { method: 'POST', headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ ...q2, option: 0, addons: [5], name: 'Pat Lee' }) });
assert.equal(r.status, 400, 'unknown add-on refused');

r = await fetch(`${base}/api/quote`, { method: 'POST', headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ ...q2, option: 0, addons: [1], name: 'Pat Lee' }) });
j = await r.json();
assert.equal(r.status, 200, JSON.stringify(j));
assert.deepEqual(j.picked, [1]);
const want = Math.round((270000 - 5000 + 20000) * 1.1);
assert.equal(j.options[0].total, want);
assert.equal(j.options[0].deposit, Math.round(want / 2));
assert.deepEqual((await db.doc(`orgs/${org}/quotes/q2`).get()).get('picked'), [1]);
const acts2 = (await db.collection(`orgs/${org}/customers/c1/activity`).get()).docs.map((d) => d.data().text);
assert.ok(acts2.some((t) => t.includes('Front + Warranty')), acts2.join(' | '));
// Right to cancel: 3 business days, skipping Sundays and federal holidays (Utah dates).
const noonMT = (y, m, d) => Date.UTC(y, m - 1, d, 18);
assert.equal(cancelByDate(noonMT(2026, 10, 9)).label, 'Wednesday, October 14, 2026', 'Sun + Columbus Day skipped');
assert.equal(cancelByDate(noonMT(2026, 12, 23)).label, 'Monday, December 28, 2026', 'Christmas + Sunday skipped');
assert.equal(cancelByDate(noonMT(2026, 6, 1)).label, 'Thursday, June 4, 2026');
assert.equal(cancelByDate(Date.UTC(2026, 5, 2, 5)).label, 'Thursday, June 4, 2026', '11pm Mon in Utah is still Monday');
assert.ok(j.cancelBy, 'approved quote carries its cancel-by date');
console.log('quote smoke: ok');
// A list quote: the customer keeps any options, and they become one purchase.
// A flat $500 deposit beats the percent.
await db.doc(`orgs/${org}/quotes/q9`).set({
  id: 'q9', number: 'Q-9', customerId: 'c1', customerName: 'Pat Lee', ownerId: 'closer', token, status: 'sent',
  taxPct: 10, depositPct: 50, depositAmount: 50000, chosen: -1, mode: 'list', kept: [],
  options: [
    { name: 'Front', discount: 1000, lines: [{ name: 'Lights', unit: 'ft', qty: 100, rate: 2500 }] },
    { name: 'Garage', discount: 0, lines: [{ name: 'Lights', unit: 'ft', qty: 40, rate: 2500 }] },
    { name: 'Back', discount: 0, lines: [{ name: 'Lights', unit: 'ft', qty: 60, rate: 2500 }] },
  ],
});
let lr = await call(publicQuote, { query: { o: org, id: 'q9', t: token } });
let lj = await lr.json();
assert.equal(lj.mode, 'list');
assert.equal(lj.depositAmount, 50000);
assert.equal(lj.options[0].deposit, 50000, 'flat deposit');
// Nothing kept: refused. An option not on the quote: refused.
assert.equal((await call(publicQuote, { method: 'POST', body: { o: org, id: 'q9', t: token, keep: [], name: 'Pat Lee' } })).status, 400);
assert.equal((await call(publicQuote, { method: 'POST', body: { o: org, id: 'q9', t: token, keep: [0, 7], name: 'Pat Lee' } })).status, 400);
lr = await call(publicQuote, { method: 'POST', body: { o: org, id: 'q9', t: token, keep: [2, 0], name: 'Pat Lee' } });
assert.equal(lr.status, 200);
const saved = (await db.doc(`orgs/${org}/quotes/q9`).get()).data();
assert.deepEqual(saved.kept, [0, 2]);
assert.equal(saved.chosen, 0);
// Front 2500 - 10 + Back 1500 = 3990, +10% tax = 4389.00; deposit the flat 500.
const dep2 = (await db.doc(`orgs/${org}/invoices/dep-q9`).get()).data();
assert.ok(dep2, "deposit invoice made");
assert.equal(dep2.total, 50000);
assert.equal(dep2.title, 'Deposit · Front + Back');
const keptActs = (await db.collection(`orgs/${org}/customers/c1/activity`).get()).docs.map((d) => d.get('text'));
assert.ok(keptActs.some((t) => t.includes('Approved quote Q-9 online: Front + Back, $4,389.00')), JSON.stringify(keptActs));
console.log('list quote smoke: ok');


// More than six options (one per side of the house, controller, tree...), and
// a discount on the whole quote: 10% off every option, then $50 off the kept
// options together. Same numbers as test/quote_math_test.dart.
await db.doc(`orgs/${org}/quotes/q10`).set({
  id: 'q10', number: 'Q-10', customerId: 'c1', customerName: 'Pat Lee', ownerId: 'closer', token, status: 'sent',
  taxPct: 0, depositPct: 50, chosen: -1, mode: 'list', kept: [],
  discountPct: 10, discountAmount: 5000, discountLabel: 'Fall promo',
  options: [
    { name: 'Front', discount: 0, lines: [{ name: 'Lights', unit: 'flat', qty: 1, rate: 100000 }] },
    { name: 'Back', discount: 10000, lines: [{ name: 'Lights', unit: 'flat', qty: 1, rate: 50000 }] },
    ...['Left', 'Right', 'Garage', 'Controller', 'Tree', 'Porch'].map((name) => (
      { name, discount: 0, lines: [{ name, unit: 'flat', qty: 1, rate: 1000 }] })),
  ],
});
lr = await call(publicQuote, { query: { o: org, id: 'q10', t: token } });
lj = await lr.json();
assert.equal(lj.options.length, 8);
assert.equal(lj.discountLabel, 'Fall promo');
// Each card: the percent only. Front 1000 - 10% = 900; Back 500 - 100 - 40 = 360.
assert.equal(lj.options[0].total, 90000);
assert.equal(lj.options[1].total, 36000);
assert.equal(lj.options[1].own, 10000);
lr = await call(publicQuote, { method: 'POST', body: { o: org, id: 'q10', t: token, keep: [0, 1], name: 'Pat Lee' } });
assert.equal(lr.status, 200);
// Together: 1500 - 100 = 1400, - 10% = 1260, - 50 = 1210; deposit half.
const dep3 = (await db.doc(`orgs/${org}/invoices/dep-q10`).get()).data();
assert.equal(dep3.total, 60500);
const acts3 = (await db.collection(`orgs/${org}/customers/c1/activity`).get()).docs.map((d) => d.get('text'));
assert.ok(acts3.some((t) => t.includes('Approved quote Q-10 online: Front + Back, $1,210.00')), JSON.stringify(acts3));
console.log('quote discount smoke: ok');
