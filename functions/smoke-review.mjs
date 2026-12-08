// Emulator smoke test for review links (/r) and quote/invoice previews. Nothing
// is really sent (private/email.transport = 'json'). Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-review.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { publicQuote, publicInvoice, publicReview, reviewLink, paidReview } = await import('./index.js');
const db = getFirestore();
const org = 'o1';
const GOOGLE = 'https://g.page/r/abc/review';

const http = (fn) => (method, body, query = {}) => new Promise((resolve) => {
  let status = 200;
  const res = { set() { return res; }, on() { return res; }, setHeader() {}, getHeader() {}, status(s) { status = s; return res; }, json: (out) => resolve({ status, out }), end: () => resolve({ status, out: {} }) };
  fn({ method, body, query, headers: {}, header: () => '', get: () => '', ip: '1.2.3.4' }, res);
});
const quoteHttp = http(publicQuote), invoiceHttp = http(publicInvoice), reviewHttp = http(publicReview);

await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss' });
await db.doc(`orgs/${org}/members/boss`).set({ name: 'Sam Rivera', role: 'owner', active: true });
await db.doc(`orgs/${org}/members/setter`).set({ name: 'Sam', role: 'setter', active: true });
await db.doc('private/email').set({ user: 'sales@x.com', pass: 'p', secret: 'sekrit', transport: 'json' });
await db.doc(`orgs/${org}/customers/c1`).set({ id: 'c1', first: 'Pat', last: 'Lee', email: 'pat@example.com', phone: '', stage: 'sold', ownerId: 'boss' });
await db.doc(`orgs/${org}/quotes/q1`).set({
  id: 'q1', number: 'Q-1', customerId: 'c1', customerName: 'Pat Lee', status: 'sent', token: 'x'.repeat(24), ownerId: 'boss',
  options: [{ name: 'Front', lines: [{ name: 'Track', unit: 'ft', qty: 10, rate: 2000 }] }],
});

// ---- Preview: the team looking is not the customer's open.
const qk = { o: org, id: 'q1', t: 'x'.repeat(24) };
assert.equal((await quoteHttp('GET', null, { ...qk, preview: '1' })).status, 200);
let qd = (await db.doc(`orgs/${org}/quotes/q1`).get()).data();
assert.equal(qd.views || 0, 0, 'preview: no view');
assert.equal(qd.viewedAt ?? null, null);
assert.ok(!(await db.doc(`orgs/${org}/customers/c1/activity/viewed-quote-q1`).get()).exists, 'preview: no timeline entry');
await quoteHttp('GET', null, qk);
qd = (await db.doc(`orgs/${org}/quotes/q1`).get()).data();
assert.equal(qd.views, 1, 'the real open counts');
assert.ok((await db.doc(`orgs/${org}/customers/c1/activity/viewed-quote-q1`).get()).exists);

// ---- No Google link yet: the manual send says so.
const call = (uid, data) => reviewLink.run({ auth: { uid, token: {} }, data: { org, ...data } });
await assert.rejects(call('boss', { op: 'link', customerId: 'c1' }), /Google review link first/);
await db.doc(`orgs/${org}/automations/settings`).set({ reviewUrl: GOOGLE, postalAddress: '100 Main St, Springfield, IL 62701', reviewRequest: { on: true, channel: 'email' } }, { merge: true });
await assert.rejects(call('setter', { op: 'link', customerId: 'c1' }), /Only closers and managers/);

// ---- The link: made once, the same every time.
const l1 = (await call('boss', { op: 'link', customerId: 'c1' })).link;
const l2 = (await call('boss', { op: 'link', customerId: 'c1' })).link;
assert.equal(l1, l2);
assert.match(l1, /\/r\?o=o1&id=c1&t=[0-9a-f]{32}$/);
const t = new URL(l1).searchParams.get('t');
assert.ok((await db.doc(`orgs/${org}/automationLog/reviewRequest_c1`).get()).exists, 'copying it stops the automation');

// ---- The rating page.
const rk = { o: org, id: 'c1', t };
assert.equal((await reviewHttp('GET', null, { ...rk, t: 'f'.repeat(32) })).status, 404);
const g = await reviewHttp('GET', null, rk);
assert.equal(g.status, 200);
assert.equal(g.out.first, 'Pat');
assert.equal(g.out.google, true);
assert.equal(g.out.rating, 0);
assert.equal((await reviewHttp('POST', { ...rk, rating: 0 })).status, 400);
assert.equal((await reviewHttp('POST', { ...rk, rating: 6 })).status, 400);

// 3 stars: kept, with their words; no Google.
let p = await reviewHttp('POST', { ...rk, rating: 3, feedback: '  One run was crooked.  ' });
assert.equal(p.status, 200);
assert.equal(p.out.go, '');
let rv = (await db.doc(`orgs/${org}/reviews/c1`).get()).data();
assert.equal(rv.rating, 3);
assert.equal(rv.feedback, 'One run was crooked.');
let note = (await db.doc(`orgs/${org}/customers/c1/activity/review-rating`).get()).data();
assert.match(note.text, /Rated us 3 stars: "One run was crooked."/);

// 5 stars: on to Google, feedback dropped.
p = await reviewHttp('POST', { ...rk, rating: 5, feedback: 'ignored' });
assert.equal(p.out.go, GOOGLE);
rv = (await db.doc(`orgs/${org}/reviews/c1`).get()).data();
assert.equal(rv.rating, 5);
assert.equal(rv.feedback, '');
assert.ok(rv.sentToGoogleAt);
note = (await db.doc(`orgs/${org}/customers/c1/activity/review-rating`).get()).data();
assert.match(note.text, /5 stars and was sent to Google/);

// ---- Manual send by email (text needs consent).
await db.doc(`orgs/${org}/customers/c2`).set({ id: 'c2', first: 'Jo', email: 'jo@example.com', phone: '8015550100', stage: 'installed', ownerId: 'boss' });
await assert.rejects(call('boss', { op: 'send', how: 'text', customerId: 'c2' }), /agreed to texts|8 AM|email only/);
const sent = await call('boss', { op: 'send', how: 'email', customerId: 'c2' });
assert.equal(sent.sent, 'email');
assert.ok((await db.doc(`orgs/${org}/automationLog/reviewRequest_c2`).get()).get('manual'), 'manual send stops the automation');

// ---- Paid in full: the automation sends the rating link, once; not for deposits.
await db.doc(`orgs/${org}/customers/c3`).set({ id: 'c3', first: 'Al', email: 'al@example.com', stage: 'sold', ownerId: 'boss' });
const ev = (id, before, after) => ({ params: { org, id }, data: { before: { data: () => before }, after: { data: () => after } } });
await paidReview.run(ev('dep-q9', { status: 'sent' }, { status: 'paid', customerId: 'c3', title: 'Deposit' }));
assert.ok(!(await db.doc(`orgs/${org}/automationLog/reviewRequest_c3`).get()).exists, 'deposit: no review request');
await paidReview.run(ev('inv3', { status: 'sent' }, { status: 'paid', customerId: 'c3', title: 'Final payment' }));
assert.ok((await db.doc(`orgs/${org}/automationLog/reviewRequest_c3`).get()).exists, 'paid in full: review request sent');
assert.ok((await db.doc(`orgs/${org}/reviews/c3`).get()).get('token'), 'with a rating link');

// ---- Invoice page: paid in full shows the stars; a deposit does not; preview is not an open.
await db.doc(`orgs/${org}/invoices/inv3`).set({
  id: 'inv3', number: 'I-3', customerId: 'c3', status: 'paid', title: 'Final payment', total: 50000, paid: 50000, token: 'z'.repeat(24),
  payments: [{ amount: 50000, method: 'card', at: Timestamp.now() }], lines: [{ name: 'Track', unit: 'ft', qty: 25, rate: 2000 }],
});
let iv = await invoiceHttp('GET', null, { o: org, id: 'inv3', t: 'z'.repeat(24) });
assert.equal(iv.status, 200, JSON.stringify(iv.out));
assert.match(iv.out.review.link, /^\/r\?o=o1&id=c3&t=/);
assert.equal(iv.out.review.rated, 0);
await db.doc(`orgs/${org}/invoices/dep-q9`).set({
  id: 'dep-q9', number: 'I-4', customerId: 'c3', status: 'paid', title: 'Deposit', total: 50000, paid: 50000, token: 'w'.repeat(24),
  payments: [{ amount: 50000, method: 'card', at: Timestamp.now() }], lines: [],
});
iv = await invoiceHttp('GET', null, { o: org, id: 'dep-q9', t: 'w'.repeat(24) });
assert.equal(iv.out.review, null, 'deposit: no stars');
await db.doc(`orgs/${org}/invoices/inv5`).set({
  id: 'inv5', number: 'I-5', customerId: 'c3', status: 'sent', total: 50000, paid: 0, token: 'v'.repeat(24), lines: [],
});
await invoiceHttp('GET', null, { o: org, id: 'inv5', t: 'v'.repeat(24), preview: '1' });
assert.equal((await db.doc(`orgs/${org}/invoices/inv5`).get()).get('views') || 0, 0, 'invoice preview: no view');
await invoiceHttp('GET', null, { o: org, id: 'inv5', t: 'v'.repeat(24) });
assert.equal((await db.doc(`orgs/${org}/invoices/inv5`).get()).get('views'), 1);

console.log('smoke-review: all good');
process.exit(0);
