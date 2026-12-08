// Emulator smoke test for card payments (Stripe). Not deployed. No Stripe calls.
// Run from functions/:
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-pay.mjs"
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { publicInvoice, payInvoice, stripeWebhook, stripeSignatureOk } = await import('./index.js');
const db = getFirestore();

async function call(fn, { method = 'GET', query = {}, body, headers = {}, rawBody } = {}) {
  return new Promise((resolve) => {
    let status = 200;
    const done = (j) => resolve({ status, j });
    const res = {
      set() { return res; },
      on() { return res; },
      setHeader() {}, getHeader() {},
      status(s) { status = s; return res; },
      json: done,
      send: (t) => done({ text: t }),
      end: () => done({}),
    };
    const get = (h) => headers[h.toLowerCase()];
    fn({ method, query, body, headers, rawBody, header: get, get }, res);
  });
}

const org = 'o1', token = 'abcdefghijklmnopqrstuvwx', whsec = 'whsec_test_123';
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss', joinCode: 'ABCD', createdAt: Timestamp.now() });
await db.doc(`orgs/${org}/customers/c1`).set({ id: 'c1', first: 'Pat', email: 'pat@example.com', stage: 'sold', ownerId: 'closer' });
await db.doc(`orgs/${org}/invoices/i1`).set({
  id: 'i1', number: 'INV-1', customerId: 'c1', customerName: 'Pat Lee', ownerId: 'closer', token, status: 'sent',
  lines: [{ name: 'Deposit', qty: 1, rate: 100000, unit: 'each' }], discount: 0, taxPct: 0,
  payments: [], total: 100000, paid: 0,
});
const q = { o: org, id: 'i1', t: token };

// Without keys: no pay button, and starting a payment says so.
await db.doc('private/stripe').delete();
let r = await call(publicInvoice, { query: q });
assert.equal(r.status, 200);
assert.equal(r.j.canPay, false);
r = await call(payInvoice, { method: 'POST', body: q });
assert.equal(r.status, 503);
r = await call(payInvoice, { method: 'POST', body: { ...q, t: 'wrong-token-wrong-token' } });
assert.equal(r.status, 404);

// With keys the page offers card payment.
await db.doc('private/stripe').set({ secret: 'sk_test_x', webhookSecret: whsec });
r = await call(publicInvoice, { query: q });
assert.equal(r.j.canPay, true);

// Signature check.
const sign = (raw, t = Math.floor(Date.now() / 1000), secret = whsec) =>
  `t=${t},v1=${createHmac('sha256', secret).update(`${t}.${raw}`).digest('hex')}`;
assert.equal(stripeSignatureOk('{}', sign('{}'), whsec), true);
assert.equal(stripeSignatureOk('{}', sign('{}', undefined, 'whsec_other'), whsec), false);
assert.equal(stripeSignatureOk('{}', sign('{}', Math.floor(Date.now() / 1000) - 600), whsec), false);
assert.equal(stripeSignatureOk('{"a":1}', sign('{}'), whsec), false);

const event = (id, amount, fee = 0) => JSON.stringify({
  type: 'checkout.session.completed',
  data: { object: { id, payment_status: 'paid', amount_total: amount + fee, payment_intent: 'pi_' + id,
    metadata: { org, invoiceId: 'i1', fee: String(fee) } } },
});
const hook = (raw, sig = sign(raw)) =>
  call(stripeWebhook, { method: 'POST', rawBody: Buffer.from(raw), headers: { 'stripe-signature': sig } });

// Forged event is refused and changes nothing.
r = await hook(event('cs_fake', 100000), 't=1,v1=00');
assert.equal(r.status, 400);

// Part payment, then the same event again (Stripe retries), then the rest.
r = await hook(event('cs_1', 40000));
assert.equal(r.j.recorded, true);
assert.equal(r.j.done, false);
r = await hook(event('cs_1', 40000));
assert.equal(r.j.duplicate, true);
let inv = (await db.doc(`orgs/${org}/invoices/i1`).get()).data();
assert.equal(inv.paid, 40000);
assert.equal(inv.payments.length, 1);
assert.equal(inv.payments[0].method, 'card');
assert.equal(inv.status, 'sent');

// A 3% card fee is charged on top and never counts toward the invoice.
await db.doc(`orgs/${org}/settings/sales`).set({ cardFeePct: 3 });
r = await call(publicInvoice, { query: q });
assert.equal(r.j.cardFeePct, 3);
r = await hook(event('cs_2', 60000, 1800));
assert.equal(r.j.done, true);
inv = (await db.doc(`orgs/${org}/invoices/i1`).get()).data();
assert.equal(inv.paid, 100000);
assert.match(inv.payments[1].note, /card fee \$18\.00/);
assert.equal(inv.status, 'paid');
assert.ok(inv.paidAt);

// Paid in full: no button, and no new payment can start.
r = await call(publicInvoice, { query: q });
assert.equal(r.j.canPay, false);
assert.equal(r.j.balance, 0);
r = await call(payInvoice, { method: 'POST', body: q });
assert.equal(r.status, 409);

// Opening the link while it was due counted as views; the first one went on the timeline.
assert.ok(inv.views >= 2);
assert.ok(inv.viewedAt);
const acts = await db.collection(`orgs/${org}/customers/c1/activity`).get();
assert.equal(acts.size, 3);
assert.ok(acts.docs.some((d) => d.get('text') === 'Opened invoice INV-1'));

// Checkout methods, with Stripe faked: card shows the dashboard's methods
// (financing included) minus bank; an account that refuses that gets cards only.
const asked = [];
let refuse = false;
const realFetch = globalThis.fetch;
globalThis.fetch = async (url, opts = {}) => {
  if (!String(url).startsWith('https://api.stripe.com/v1/checkout/sessions')) return realFetch(url, opts);
  const f = new URLSearchParams(opts.body);
  asked.push(f);
  if (refuse && f.has('excluded_payment_method_types[0]')) {
    return new Response(JSON.stringify({ error: { message: 'Received unknown parameter: excluded_payment_method_types' } }), { status: 400 });
  }
  return new Response(JSON.stringify({ url: 'https://checkout.stripe.com/x' }), { status: 200 });
};
await db.doc(`orgs/${org}/invoices/i2`).set({ id: 'i2', number: 'INV-2', customerId: 'c1', token, status: 'sent', total: 50000, paid: 0, payments: [] });
const q2 = { o: org, id: 'i2', t: token };
r = await call(payInvoice, { method: 'POST', body: { ...q2, method: 'card' } });
assert.equal(r.j.url, 'https://checkout.stripe.com/x');
assert.equal(asked.at(-1).get('excluded_payment_method_types[0]'), 'us_bank_account');
assert.ok(![...asked.at(-1).keys()].some((k) => k.startsWith('payment_method_types')));
r = await call(payInvoice, { method: 'POST', body: { ...q2, method: 'bank' } });
assert.equal(asked.at(-1).get('payment_method_types[0]'), 'us_bank_account');
refuse = true;
r = await call(payInvoice, { method: 'POST', body: { ...q2, method: 'card' } });
assert.equal(r.j.url, 'https://checkout.stripe.com/x');
assert.equal(asked.at(-1).get('payment_method_types[0]'), 'card');
globalThis.fetch = realFetch;

// ---- Bank payments clearing, double payments, refunds, disputes, pay in full.
const intents = {};
const sessions = [];
globalThis.fetch = async (url, opts = {}) => {
  const u = String(url);
  if (u.startsWith('https://api.stripe.com/v1/payment_intents/')) {
    return new Response(JSON.stringify(intents[u.split('/').pop()] || {}), { status: 200 });
  }
  if (u.startsWith('https://api.stripe.com/v1/checkout/sessions')) {
    if (opts.method === 'POST' && !u.endsWith('/expire')) sessions.push(new URLSearchParams(opts.body));
    return new Response(JSON.stringify({ id: 'cs_new_' + sessions.length, url: 'https://checkout.stripe.com/y' }), { status: 200 });
  }
  return realFetch(url, opts);
};
const ev = (type, object) => JSON.stringify({ type, data: { object } });
const bankSession = (id, invoiceId, amount, status = 'unpaid', extra = {}) => ({
  id, payment_status: status, amount_total: amount, payment_intent: 'pi_' + id, created: Math.floor(Date.now() / 1000),
  metadata: { org, invoiceId, number: 'INV-3', fee: '0', method: 'bank', ...extra },
});
await db.doc(`orgs/${org}/invoices/i3`).set({
  id: 'i3', number: 'INV-3', customerId: 'c1', customerName: 'Brandon H', ownerId: 'closer', token, status: 'sent',
  lines: [{ name: 'Deposit', qty: 1, rate: 104380, unit: 'flat' }], discount: 0, taxPct: 0, payments: [], total: 104380, paid: 0,
});
const q3 = { o: org, id: 'i3', t: token };

// A bank payment submitted: shows as clearing right away, and blocks paying again.
r = await hook(ev('checkout.session.completed', bankSession('cs_b1', 'i3', 104380)));
assert.equal(r.j.processing, true);
let sp = (await db.doc(`orgs/${org}/stripePayments/pi_cs_b1`).get()).data();
assert.equal(sp.status, 'processing');
assert.equal(sp.amount, 104380);
assert.equal(sp.customerName, 'Brandon H');
r = await call(publicInvoice, { query: q3 });
assert.equal(r.j.balance, 104380);
assert.equal(r.j.due, 0);
assert.equal(r.j.pending.length, 1);
assert.equal(r.j.canPay, false);
r = await call(payInvoice, { method: 'POST', body: { ...q3, method: 'bank' } });
assert.equal(r.status, 409);
assert.match(r.j.error, /already processing/);

// A second one anyway (an older open tab): flagged as a double payment.
r = await hook(ev('checkout.session.completed', bankSession('cs_b2', 'i3', 104380)));
let alert = (await db.doc(`orgs/${org}/paymentAlerts/double-i3`).get()).data();
assert.equal(alert.kind, 'double');
assert.equal(alert.resolved, false);
assert.match(alert.body, /2 bank payments clearing/);

// The first clears: recorded once, tracked as paid; a late "processing" never moves it back.
r = await hook(ev('checkout.session.async_payment_succeeded', bankSession('cs_b1', 'i3', 104380, 'paid')));
assert.equal(r.j.recorded, true);
inv = (await db.doc(`orgs/${org}/invoices/i3`).get()).data();
assert.equal(inv.status, 'paid');
assert.equal(inv.payments[0].method, 'bank');
r = await hook(ev('checkout.session.completed', bankSession('cs_b1', 'i3', 104380)));
sp = (await db.doc(`orgs/${org}/stripePayments/pi_cs_b1`).get()).data();
assert.equal(sp.status, 'succeeded');
assert.deepEqual(sp.events.map((e) => e.status), ['processing', 'succeeded']);

// The second fails at the bank.
r = await hook(ev('checkout.session.async_payment_failed', bankSession('cs_b2', 'i3', 104380)));
sp = (await db.doc(`orgs/${org}/stripePayments/pi_cs_b2`).get()).data();
assert.equal(sp.status, 'failed');

// Refunded in Stripe: comes off the invoice once, and the invoice is open again.
intents.pi_cs_b1 = { id: 'pi_cs_b1', amount_received: 104380, metadata: { org, invoiceId: 'i3', number: 'INV-3', fee: '0', method: 'bank' } };
r = await hook(ev('charge.refunded', { id: 'ch_1', payment_intent: 'pi_cs_b1', amount_refunded: 4380 }));
assert.equal(r.j.refunded, 4380);
r = await hook(ev('charge.refunded', { id: 'ch_1', payment_intent: 'pi_cs_b1', amount_refunded: 4380 }));
assert.equal(r.j.unchanged, true);
inv = (await db.doc(`orgs/${org}/invoices/i3`).get()).data();
assert.equal(inv.paid, 100000);
assert.equal(inv.payments.at(-1).amount, -4380);
assert.equal(inv.status, 'sent');
sp = (await db.doc(`orgs/${org}/stripePayments/pi_cs_b1`).get()).data();
assert.equal(sp.status, 'partially_refunded');
assert.equal(sp.refunded, 4380);

// Disputed: an alert for the managers.
r = await hook(ev('charge.dispute.created', { id: 'dp_1', payment_intent: 'pi_cs_b1', amount: 100000, reason: 'fraudulent' }));
assert.equal(r.j.disputed, true);
alert = (await db.doc(`orgs/${org}/paymentAlerts/dispute-dp_1`).get()).data();
assert.equal(alert.kind, 'dispute');
sp = (await db.doc(`orgs/${org}/stripePayments/pi_cs_b1`).get()).data();
assert.equal(sp.status, 'disputed');

// Pay in full on a deposit invoice: $1,000 job, 50% deposit.
await db.doc(`orgs/${org}/quotes/q1`).set({
  id: 'q1', number: 'Q-1', customerId: 'c1', status: 'approved', chosen: 0, depositPct: 50, taxPct: 0,
  options: [{ name: 'Front', lines: [{ name: 'Roofline', qty: 100, rate: 1000, unit: 'ft' }] }],
});
await db.doc(`orgs/${org}/invoices/dep-q1`).set({
  id: 'dep-q1', number: 'INV-4', customerId: 'c1', customerName: 'Pat Lee', quoteId: 'q1', ownerId: 'closer', token, status: 'sent',
  lines: [{ name: 'Deposit (50%) · Front', qty: 1, rate: 50000, unit: 'flat' }], discount: 0, taxPct: 0, payments: [], total: 50000, paid: 0,
});
const q4 = { o: org, id: 'dep-q1', t: token };
await db.doc(`orgs/${org}/settings/sales`).set({ cardFeePct: 0 });
r = await call(publicInvoice, { query: q4 });
assert.equal(r.j.due, 50000);
assert.equal(r.j.fullAmount, 100000);
r = await call(payInvoice, { method: 'POST', body: { ...q4, method: 'card', full: true } });
assert.equal(r.j.url, 'https://checkout.stripe.com/y');
let f = sessions.at(-1);
assert.equal(f.get('line_items[0][price_data][unit_amount]'), '100000');
assert.equal(f.get('metadata[full]'), '1');
assert.equal(f.get('metadata[rest]'), '50000');
// Just the deposit still works.
r = await call(payInvoice, { method: 'POST', body: { ...q4, method: 'card' } });
assert.equal(sessions.at(-1).get('line_items[0][price_data][unit_amount]'), '50000');
assert.ok(!sessions.at(-1).has('metadata[full]'));

// A bank deposit started: the agreement goes out now, not when it clears days later,
// and the invoice page links to it so the customer signs right after paying.
await db.doc('private/email').set({ user: 'sales@x.com', pass: 'p', secret: 'sekrit', transport: 'json' });
r = await call(publicInvoice, { query: q4 });
assert.equal(r.j.agreement, null);
assert.equal(r.j.hasQuote, true);
r = await hook(ev('checkout.session.completed', bankSession('cs_dep', 'dep-q1', 50000)));
assert.equal(r.j.processing, true);
r = await call(publicInvoice, { query: q4 });
assert.equal(r.j.due, 0, 'nothing more to pay while it clears');
r = await hook(ev('checkout.session.completed', {
  id: 'cs_full', payment_status: 'paid', amount_total: 100000, payment_intent: 'pi_full',
  metadata: { org, invoiceId: 'dep-q1', number: 'INV-4', fee: '0', method: 'card', full: '1', rest: '50000' },
}));
assert.equal(r.j.done, true);
inv = (await db.doc(`orgs/${org}/invoices/dep-q1`).get()).data();
assert.equal(inv.total, 100000);
assert.equal(inv.paid, 100000);
assert.equal(inv.status, 'paid');
assert.equal(inv.lines.length, 2);
assert.equal(inv.lines[1].rate, 50000);
r = await call(publicInvoice, { query: q4 });
assert.equal(r.j.fullAmount, 0);
assert.equal(r.j.canPay, false);

// Once a balance invoice exists, the deposit invoice no longer offers the whole job.
await db.doc(`orgs/${org}/quotes/q2`).set({ ...(await db.doc(`orgs/${org}/quotes/q1`).get()).data(), id: 'q2' });
await db.doc(`orgs/${org}/invoices/dep-q2`).set({ ...(await db.doc(`orgs/${org}/invoices/dep-q1`).get()).data(),
  id: 'dep-q2', quoteId: 'q2', lines: [{ name: 'Deposit', qty: 1, rate: 50000, unit: 'flat' }], total: 50000, paid: 0, payments: [], status: 'sent' });
await db.doc(`orgs/${org}/invoices/bal-q2`).set({ id: 'bal-q2', quoteId: 'q2', status: 'sent', total: 50000, paid: 0 });
r = await call(publicInvoice, { query: { ...q4, id: 'dep-q2' } });
assert.equal(r.j.fullAmount, 0);
assert.equal(r.j.due, 50000);

// The Stripe check: a card payment whose webhook never came, and a bank one
// clearing we never heard about, on a fresh invoice.
await db.doc(`orgs/${org}/invoices/i5`).set({
  id: 'i5', number: 'INV-5', customerId: 'c1', customerName: 'Pat Lee', ownerId: 'closer', token, status: 'sent',
  lines: [{ name: 'Job', qty: 1, rate: 30000, unit: 'flat' }], discount: 0, taxPct: 0, payments: [], total: 30000, paid: 0,
});
const meta5 = { org, invoiceId: 'i5', number: 'INV-5', fee: '0' };
const list = [
  { id: 'cs_m1', payment_status: 'paid', amount_total: 10000, created: 1, metadata: { ...meta5, method: 'card' },
    payment_intent: { id: 'pi_m1', status: 'succeeded', latest_charge: { amount_refunded: 0 } } },
  { id: 'cs_m2', payment_status: 'unpaid', amount_total: 20000, created: 2, metadata: { ...meta5, method: 'bank' },
    payment_intent: { id: 'pi_m2', status: 'processing' } },
  { id: 'cs_open', payment_status: 'unpaid', amount_total: 5000, metadata: meta5, payment_intent: null },
  { id: 'cs_other', payment_status: 'paid', amount_total: 5000, metadata: { ...meta5, org: 'someone-else' }, payment_intent: { id: 'pi_x', status: 'succeeded' } },
];
const inner = globalThis.fetch;
globalThis.fetch = async (url, opts = {}) => {
  if (String(url).startsWith('https://api.stripe.com/v1/checkout/sessions?')) {
    return new Response(JSON.stringify({ data: list, has_more: false }), { status: 200 });
  }
  if (String(url).startsWith('https://api.stripe.com/v1/webhook_endpoints')) return new Response('{}', { status: 200 });
  return inner(url, opts);
};
const { reconcileStripe } = await import('./index.js');
let rc = await reconcileStripe(org);
assert.equal(rc.checked, 2);
assert.equal(rc.recorded, 1);
inv = (await db.doc(`orgs/${org}/invoices/i5`).get()).data();
assert.equal(inv.paid, 10000);
assert.ok((await db.doc(`orgs/${org}/paymentAlerts/missed-cs_m1`).get()).exists);
assert.equal((await db.doc(`orgs/${org}/stripePayments/pi_m2`).get()).get('status'), 'processing');
assert.equal((await db.doc(`orgs/${org}/stripePayments/pi_m1`).get()).get('status'), 'succeeded');
// Running again changes nothing.
rc = await reconcileStripe(org);
assert.equal(rc.recorded, 0);
assert.equal(rc.updated, 0);
inv = (await db.doc(`orgs/${org}/invoices/i5`).get()).data();
assert.equal(inv.payments.length, 1);
globalThis.fetch = realFetch;

// ---- Card fee waived for one customer: a fee already paid comes off the final invoice.
{
  const { cardFeeWaiver, applyFeeCredit } = await import('./index.js');
  await db.doc(`orgs/${org}/settings/sales`).set({ cardFeePct: 3 });
  await db.doc(`orgs/${org}/members/boss`).set({ name: 'Boss', role: 'owner', active: true });
  await db.doc(`orgs/${org}/members/closer`).set({ name: 'Cal', role: 'closer', active: true });
  await db.doc(`orgs/${org}/customers/c9`).set({ id: 'c9', first: 'Wade', stage: 'sold', ownerId: 'closer' });
  // The deposit, paid by card with a $30 fee on top.
  await db.doc(`orgs/${org}/invoices/i9`).set({
    id: 'i9', number: 'INV-9', customerId: 'c9', customerName: 'Wade', ownerId: 'closer', token, status: 'paid',
    total: 100000, paid: 100000, payments: [{ amount: 100000, method: 'card' }], createdAt: Timestamp.fromMillis(1),
  });
  await db.doc(`orgs/${org}/stripePayments/pi_dep`).set({
    id: 'pi_dep', invoiceId: 'i9', status: 'succeeded', method: 'card', amount: 100000, fee: 3000, customerId: 'c9',
  });
  const calls = [];
  globalThis.fetch = async (url, opts = {}) => {
    const u = String(url);
    calls.push({ u, f: new URLSearchParams(opts.body || '') });
    if (u.startsWith('https://api.stripe.com/v1/checkout/sessions')) {
      return new Response(JSON.stringify({ id: 'cs_w', url: 'https://checkout.stripe.com/w' }), { status: 200 });
    }
    return new Response('{}', { status: 200 });
  };
  const waive = (uid, w) => cardFeeWaiver.run({ auth: { uid, token: {} }, data: { org, customerId: 'c9', waive: w } });

  // A closer cannot waive.
  await assert.rejects(waive('closer', true), /managers and owners/);

  // Waived before the final invoice exists: nothing refunded, $30 waits.
  let w = await waive('boss', true);
  assert.deepEqual([w.credited, w.applied, w.pending], [3000, 0, 3000]);
  assert.ok(!calls.some((c) => c.u.includes('/refunds')));
  assert.equal((await db.doc(`orgs/${org}/stripePayments/pi_dep`).get()).get('feeCredited'), true);
  // Waiving again credits nothing twice.
  w = await waive('boss', true);
  assert.deepEqual([w.credited, w.pending], [0, 3000]);

  // The final 50% is sent: the $30 comes off it as a payment (the trigger's work).
  await db.doc(`orgs/${org}/invoices/i10`).set({
    id: 'i10', number: 'INV-10', customerId: 'c9', customerName: 'Wade', ownerId: 'closer', token, status: 'sent',
    total: 100000, paid: 0, payments: [], createdAt: Timestamp.fromMillis(2),
  });
  assert.equal(await applyFeeCredit(org, 'c9'), 3000);
  let i10 = (await db.doc(`orgs/${org}/invoices/i10`).get()).data();
  assert.equal(i10.paid, 3000);
  assert.equal(i10.payments[0].method, 'other');
  assert.match(i10.payments[0].note, /Card fee credit/);
  assert.equal(i10.status, 'sent');
  assert.equal(await applyFeeCredit(org, 'c9'), 0);
  const wd = (await db.doc(`orgs/${org}/feeWaivers/c9`).get()).data();
  assert.deepEqual([wd.creditPending, wd.creditApplied], [0, 3000]);

  // The page and checkout: $970 due, card at the plain price.
  const q10 = { o: org, id: 'i10', t: token };
  r = await call(publicInvoice, { query: q10 });
  assert.equal(r.j.cardFeePct, 0);
  calls.length = 0;
  r = await call(payInvoice, { method: 'POST', body: { ...q10, method: 'card' } });
  const made = calls.find((c) => c.u.endsWith('/checkout/sessions') && c.f.has('line_items[0][price_data][unit_amount]'));
  assert.equal(made.f.get('line_items[0][price_data][unit_amount]'), '97000');
  assert.equal(made.f.get('metadata[fee]'), '0');
  assert.ok(!made.f.has('line_items[1][price_data][unit_amount]'));

  // Turned back on: the fee is charged again; credit already used stays.
  await waive('boss', false);
  r = await call(publicInvoice, { query: q10 });
  assert.equal(r.j.cardFeePct, 3);
  i10 = (await db.doc(`orgs/${org}/invoices/i10`).get()).data();
  assert.equal(i10.paid, 3000);
  const acts = (await db.collection(`orgs/${org}/customers/c9/activity`).get()).docs.map((d) => d.get('text'));
  assert.ok(acts.some((t) => /Card fee waived by Boss\. \$30\.00 in card fees already paid is credited/.test(t)));
  assert.ok(acts.some((t) => /\$30\.00 they already paid in card fees came off INV-10/.test(t)));
  assert.ok(acts.some((t) => /turned back on by Boss/.test(t)));
  globalThis.fetch = realFetch;
}

console.log('pay smoke: ok');
process.exit(0);
