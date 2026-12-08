// Emulator smoke test for the public API, API keys and webhooks. Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-api.mjs"
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';

// Webhook receivers are faked: anything to the test IP is captured.
const HOOK = 'https://93.184.216.34/hook';
const posts = [];
let hookStatus = 200;
const realFetch = globalThis.fetch;
globalThis.fetch = async (url, opts = {}) => {
  if (String(url).startsWith('https://93.184.216.34/')) {
    posts.push({ url: String(url), headers: opts.headers, body: opts.body });
    return new Response('ok', { status: hookStatus });
  }
  return realFetch(url, opts);
};

const { api, manageApiKey, manageWebhook, hookCustomers, hookQuotes } = await import('./index.js');
const db = getFirestore();

function call(method, path, { key, body, query = {} } = {}) {
  return new Promise((resolve) => {
    let status = 200;
    const res = {
      set() { return res; }, on() { return res; }, setHeader() {}, getHeader() {},
      status(s) { status = s; return res; },
      json: (j) => resolve({ status, j }), end: () => resolve({ status, j: {} }),
    };
    const headers = key ? { authorization: `Bearer ${key}` } : {};
    api({ method, path, query, body, headers, get: (h) => headers[h.toLowerCase()], header: (h) => headers[h.toLowerCase()] }, res);
  });
}
const as = (uid, data) => ({ auth: { uid, token: {} }, data });

const org = 'o1';
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss', joinCode: 'ABCD', createdAt: Timestamp.now() });
const member = (role, name) => ({ role, name, active: true, joinedAt: Timestamp.now() });
await db.doc(`orgs/${org}/members/boss`).set(member('owner', 'Sam Rivera'));
await db.doc(`orgs/${org}/members/mkt`).set(member('marketing', 'Partner'));
await db.doc(`orgs/${org}/members/setter`).set(member('setter', 'Sam'));

// ---- keys
await assert.rejects(manageApiKey.run(as('setter', { org, action: 'create', name: 'x' })), /managers and marketing/);
await assert.rejects(manageApiKey.run(as('mkt', { org, action: 'create', name: '' })), /name/);
const { key, id: keyId } = await manageApiKey.run(as('mkt', { org, action: 'create', name: 'Zapier' }));
assert.match(key, /^pl_[a-f0-9]{48}$/);
const listed = (await db.doc(`orgs/${org}/apiKeys/${keyId}`).get()).data();
assert.equal(listed.name, 'Zapier');
assert.equal(listed.prefix, key.slice(0, 9));
assert.ok(!JSON.stringify(listed).includes(key), 'the key itself is never stored');

assert.equal((await call('GET', '/api/v1/me')).status, 401);
assert.equal((await call('GET', '/api/v1/me', { key: 'pl_' + '0'.repeat(48) })).status, 401);
let r = await call('GET', '/api/v1/me', { key });
assert.equal(r.status, 200);
assert.equal(r.j.org, org);
assert.equal(r.j.key, 'Zapier');

// ---- customers
r = await call('POST', '/api/v1/customers', { key, body: { first: 'Ada', last: 'Lovelace', email: 'Ada@X.com', phone: '8015550000', smsConsent: true } });
assert.equal(r.status, 400, 'consent needs its words');
r = await call('POST', '/api/v1/customers', { key, body: {} });
assert.equal(r.status, 400);
const lead = {
  externalId: 'fb-123', first: 'Ada', last: 'Lovelace', email: 'Ada@X.com', phone: '801-555-0000',
  address: '1 Main', city: 'Sandy', tags: ['Meta ads'], message: 'Roofline please', source: 'Meta lead form',
  smsConsent: true, consentText: 'I agree to get texts from Your Company. Reply STOP to opt out.',
};
r = await call('POST', '/api/v1/customers', { key, body: lead });
assert.equal(r.status, 201, JSON.stringify(r.j));
const cid = r.j.id;
assert.equal(cid, 'afb-123');
assert.equal(r.j.customer.email, 'ada@x.com');
assert.equal(r.j.customer.phone, '(801) 555-0000');
assert.deepEqual(r.j.customer.tags, ['API', 'Meta ads']);
assert.equal(r.j.customer.source, 'web', 'gets the new-lead follow-up');
assert.equal(r.j.customer.smsOk, true);
assert.equal((await db.doc(`orgs/${org}/smsConsent/${cid}`).get()).get('source'), 'Zapier');
r = await call('POST', '/api/v1/customers', { key, body: lead });
assert.equal(r.status, 200);
assert.equal(r.j.duplicate, true, 'a retry does not make a second customer');

r = await call('GET', '/api/v1/customers', { key, query: { stage: 'lead' } });
assert.equal(r.j.data.length, 1);
assert.equal(r.j.data[0].id, cid);
assert.equal((await call('GET', '/api/v1/customers', { key, query: { stage: 'nope' } })).status, 400);
r = await call('GET', '/api/v1/customers', { key, query: { tag: 'meta ads' } });
assert.equal(r.j.data.length, 1);
assert.equal((await call('GET', '/api/v1/customers/nope', { key })).status, 404);

r = await call('PATCH', `/api/v1/customers/${cid}`, { key, body: { stage: 'quoted', addTags: ['Hot'], removeTags: ['api'] } });
assert.equal(r.status, 200, JSON.stringify(r.j));
assert.equal(r.j.stage, 'quoted');
assert.deepEqual(r.j.tags, ['Meta ads', 'Hot']);
assert.equal((await call('PATCH', `/api/v1/customers/${cid}`, { key, body: { smsOk: true } })).status, 400);
assert.equal((await call('PATCH', `/api/v1/customers/${cid}`, { key, body: { stage: 'won' } })).status, 400);
assert.equal((await call('PATCH', `/api/v1/customers/${cid}`, { key, body: { smsOk: false } })).j.smsOk, false);
const c = (await db.doc(`orgs/${org}/customers/${cid}`).get()).data();
assert.equal(c.ownerId, 'boss', 'who brought them in is unchanged');
assert.equal(c.updatedBy, 'api');

r = await call('POST', `/api/v1/customers/${cid}/notes`, { key, body: { text: 'Called from the ad' } });
assert.equal(r.status, 201);
r = await call('GET', `/api/v1/customers/${cid}/activity`, { key });
const texts = r.j.data.map((a) => a.text);
assert.ok(texts.includes('Called from the ad'));
assert.ok(texts.includes('Lead → Quoted'));

// A HighLevel webhook action: its standard data plus Custom Data.
r = await call('POST', '/api/v1/customers', { key, body: {
  contact_id: 'ghl_Abc123', first_name: 'Nora', last_name: 'Banks', full_name: 'Nora Banks', email: 'NORA@x.com',
  phone: '+1 385-555-0199', address1: '9 Elm St', city: 'Provo', state: 'UT', postal_code: '84601',
  tags: 'facebook lead, hot', contact_source: 'Facebook Lead Form', location: { id: 'loc1', name: 'Kayden' },
  customData: { first_name: 'Nora', email: 'NORA@x.com', basement_condition: 'Unfinished', timeline: 'Next 3 months' },
} });
assert.equal(r.status, 201, JSON.stringify(r.j));
assert.equal(r.j.id, 'aghl_Abc123');
assert.equal(r.j.customer.first, 'Nora');
assert.equal(r.j.customer.last, 'Banks');
assert.equal(r.j.customer.email, 'nora@x.com');
assert.equal(r.j.customer.phone, '(385) 555-0199');
assert.equal(r.j.customer.city, 'Provo, UT 84601');
assert.deepEqual(r.j.customer.tags, ['API', 'facebook lead', 'hot']);
assert.match(r.j.customer.notes, /Basement condition: Unfinished/);
assert.match(r.j.customer.notes, /Timeline: Next 3 months/);
assert.match(r.j.customer.notes, /Form: Facebook Lead Form/);
assert.equal(r.j.customer.smsOk, false, 'no consent claimed for HighLevel leads');
assert.equal((await call('POST', '/api/v1/customers', { key, body: { contact_id: 'ghl_Abc123', first_name: 'Nora' } })).j.duplicate, true);

// ---- quotes, invoices, subscribers
await db.doc(`orgs/${org}/invoices/i1`).set({ id: 'i1', number: 'INV-1', customerId: cid, status: 'sent', total: 12345, paid: 2345, token: 't'.repeat(20), createdAt: Timestamp.now() });
r = await call('GET', '/api/v1/invoices', { key, query: { customerId: cid } });
assert.equal(r.j.data[0].balance, 100);
assert.equal(r.j.data[0].total, 123.45);
assert.equal((await call('GET', '/api/v1/quotes', { key })).j.data.length, 0);
r = await call('POST', '/api/v1/subscribers', { key, body: { email: 'new@x.com', code: 'AG100' } });
assert.equal(r.status, 201);
assert.equal((await call('POST', '/api/v1/subscribers', { key, body: { email: 'bad' } })).status, 400);
assert.equal((await call('DELETE', `/api/v1/customers/${cid}`, { key })).status, 405);
assert.equal((await call('GET', '/api/v2/customers', { key })).status, 404);

// ---- HighLevel: the workflow Webhook action, key in the URL, no headers.
{
  const { hlStage, hlActivity, hlWorkflowActivity, noAnswer, sendEmail } = await import('./index.js');
  assert.equal(hlStage('Closed Lost'), 'lost');
  assert.equal(hlStage('Closed Won'), 'sold');
  assert.equal(hlStage('Appointment Booked'), 'appointment');
  assert.equal(hlStage('Estimate Sent'), 'quoted');
  assert.equal(hlStage('New Lead'), 'lead');
  assert.equal(hlStage('', 'won'), 'sold');
  assert.equal(hlStage('Something else'), null);
  assert.equal(hlActivity('Outbound Call'), 'call');
  assert.equal(hlActivity('SMS'), 'text');
  assert.equal(hlActivity('email'), 'email');
  assert.equal(hlActivity('Customer Replied'), 'text');
  assert.equal(hlActivity(''), null);
  assert.equal(hlWorkflowActivity('Call made'), 'call');
  assert.equal(hlWorkflowActivity('Outbound Calls → Porchlight'), 'call');
  assert.equal(hlWorkflowActivity('Customer Replied'), 'text');
  assert.equal(hlWorkflowActivity('Text sent'), 'text');
  assert.equal(hlWorkflowActivity('New contact to Porchlight'), null);
  assert.equal(hlWorkflowActivity('Phone lead form'), null);
  assert.equal(hlWorkflowActivity('Stage changed'), null);

  const hl = (body, k = key) => call('POST', '/api/v1/highlevel', { query: { key: k }, body });
  assert.equal((await hl({ first_name: 'X' }, 'pl_' + '1'.repeat(48))).status, 401);
  assert.equal((await call('GET', '/api/v1/me', { query: { key } })).status, 401, 'URL key only works for the HighLevel webhook');

  let h = await hl({
    contact_id: 'hlC1', first_name: 'Hal', last_name: 'Level', email: 'hal@x.com', phone: '385-555-0144',
    customData: { first_name: 'Hal', last_name: 'Level', email: 'hal@x.com', phone: '385-555-0144', timeline: 'ASAP' },
  });
  assert.equal(h.status, 200, JSON.stringify(h.j));
  assert.equal(h.j.created, true);
  assert.equal(h.j.id, 'ahlC1');
  let hc = (await db.doc(`orgs/${org}/customers/ahlC1`).get()).data();
  assert.ok(hc.tags.includes('HighLevel'));
  assert.match(hc.notes, /Timeline: ASAP/);
  assert.equal(hc.stage, 'lead');

  // The pipeline moves in HighLevel; Porchlight follows. New details come along.
  h = await hl({ contact_id: 'hlC1', first_name: 'Hal', phone: '385-555-0145', customData: { stage: 'Appointment Booked', timeline: 'This week' } });
  assert.equal(h.j.updated, true);
  assert.equal(h.j.stage, 'appointment');
  hc = (await db.doc(`orgs/${org}/customers/ahlC1`).get()).data();
  assert.equal(hc.stage, 'appointment');
  assert.equal(hc.phone, '(385) 555-0145');
  assert.ok(hc.lastContactAt, 'past Lead in HighLevel means contacted');
  assert.equal(hc.nextStep, '');
  assert.match(hc.notes, /Timeline: This week/);
  const hacts = (await db.collection(`orgs/${org}/customers/ahlC1/activity`).get()).docs.map((d) => d.get('text'));
  assert.ok(hacts.includes('Lead → Appointment (in HighLevel)'));
  // A call made in HighLevel: contacted, on the timeline, off the new-lead call list.
  await hl({ contact_id: 'hlN', first_name: 'Nia', phone: '385-555-0150' });
  assert.equal((await db.doc(`orgs/${org}/customers/ahlN`).get()).get('nextStep'), '', 'HighLevel follows up its own leads');
  h = await call('POST', '/api/v1/highlevel', { query: { key, activity: 'call' }, body: { contact_id: 'hlN', first_name: 'Nia' } });
  assert.equal(h.j.contacted, 'call');
  let hn = (await db.doc(`orgs/${org}/customers/ahlN`).get()).data();
  assert.ok(hn.lastContactAt, 'marked contacted');
  assert.equal(hn.nextStep, '');
  assert.equal(hn.followUpAt, null);
  await call('POST', '/api/v1/highlevel', { query: { key, activity: 'call' }, body: { contact_id: 'hlN' } });
  await hl({ contact_id: 'hlN', workflow: { id: 'w1', name: 'Customer Replied' } });
  // The same URL from the new-lead workflow is not a contact.
  await hl({ contact_id: 'hlQ', first_name: 'Quinn', workflow: { id: 'w0', name: 'New lead to Porchlight' } });
  assert.equal((await db.doc(`orgs/${org}/customers/ahlQ`).get()).get('lastContactAt'), null);
  const nacts = (await db.collection(`orgs/${org}/customers/ahlN/activity`).get()).docs
    .map((d) => d.get('text')).filter((t) => /in HighLevel.$/.test(t)).sort();
  assert.deepEqual(nacts, ['Called in HighLevel.', 'They texted in HighLevel.'], 'a repeat call within 15 minutes is one line');

  h = await hl({ contact_id: 'hlC1', pipleline_stage: 'Closed Won' });
  assert.equal(h.j.stage, 'sold');
  assert.equal((await db.collection(`orgs/${org}/customers`).where('email', '==', 'hal@x.com').get()).size, 1);

  // Someone already in Porchlight, matched by email, becomes a HighLevel lead.
  await db.doc(`orgs/${org}/customers/door1`).set({
    id: 'door1', first: 'Dee', email: 'dee@x.com', stage: 'quoted', tags: ['HOA'], ownerId: 'boss', source: 'door',
    createdAt: Timestamp.now(), updatedAt: Timestamp.now(), smsOk: true, phone: '(801) 555-0177',
  });
  h = await hl({ contact_id: 'hlD', first_name: 'Dee', email: 'DEE@x.com' });
  assert.equal(h.j.id, 'door1');
  assert.deepEqual((await db.doc(`orgs/${org}/customers/door1`).get()).get('tags'), ['HOA', 'HighLevel']);

  // HighLevel sends their lead texts (no-answer here). Quotes, invoices and
  // what a rep sends by hand still go from Porchlight: no HighLevel refusal
  // (in the emulator the email then stops at email-not-set-up).
  const r1 = await noAnswer.run(as('boss', { org, customerId: 'door1' }));
  assert.equal(r1.texted, false);
  assert.equal(r1.why, 'highlevel');
  const byHand = await sendEmail.run(as('boss', { org, customerId: 'door1', subject: 'Hi', body: 'Hello' }))
    .then(() => '', (e) => String(e.message));
  assert.doesNotMatch(byHand, /HighLevel/);
}

// ---- a key dies with its maker's access, and when revoked
await db.doc(`orgs/${org}/members/mkt`).update({ role: 'setter' });
assert.equal((await call('GET', '/api/v1/me', { key })).status, 401);
await db.doc(`orgs/${org}/members/mkt`).update({ role: 'marketing' });
assert.equal((await call('GET', '/api/v1/me', { key })).status, 200);
await manageApiKey.run(as('boss', { org, action: 'revoke', id: keyId }));
assert.equal((await call('GET', '/api/v1/me', { key })).status, 401);

// ---- webhooks
await assert.rejects(manageWebhook.run(as('mkt', { org, action: 'save', url: 'http://93.184.216.34/x', events: ['customer.created'] })), /https/);
await assert.rejects(manageWebhook.run(as('mkt', { org, action: 'save', url: 'https://127.0.0.1/x', events: ['customer.created'] })), /not allowed/);
await assert.rejects(manageWebhook.run(as('mkt', { org, action: 'save', url: 'https://10.0.0.5/x', events: ['customer.created'] })), /not allowed/);
await assert.rejects(manageWebhook.run(as('mkt', { org, action: 'save', url: 'https://localhost/x', events: ['customer.created'] })), /not allowed/);
await assert.rejects(manageWebhook.run(as('mkt', { org, action: 'save', url: HOOK, events: ['nope'] })), /event/);
await assert.rejects(manageWebhook.run(as('setter', { org, action: 'save', url: HOOK, events: ['customer.created'] })), /managers and marketing/);
const { id: hookId } = await manageWebhook.run(as('mkt', { org, action: 'save', url: HOOK, events: ['customer.created', 'quote.approved'] }));
const hook = (await db.doc(`orgs/${org}/webhooks/${hookId}`).get()).data();
assert.match(hook.secret, /^whsec_/);

let t = await manageWebhook.run(as('mkt', { org, action: 'test', id: hookId }));
assert.equal(t.status, 200);
const verify = (p) => {
  const [, ts, sig] = p.headers['X-Porchlight-Signature'].match(/^t=(\d+),v1=([a-f0-9]{64})$/);
  assert.equal(sig, createHmac('sha256', hook.secret).update(`${ts}.${p.body}`).digest('hex'), 'signature checks out');
  return JSON.parse(p.body);
};
assert.equal(verify(posts.at(-1)).event, 'ping');

// A new customer fires customer.created; a stage change does not (not subscribed).
const after = (d) => ({ data: () => d });
await hookCustomers.run({ params: { org, id: cid }, data: { before: after(undefined), after: after(c) } });
let ev = verify(posts.at(-1));
assert.equal(ev.event, 'customer.created');
assert.equal(ev.data.customer.id, cid);
assert.equal(ev.data.customer.portalToken, undefined, 'no private fields');
const n = posts.length;
await hookCustomers.run({ params: { org, id: cid }, data: { before: after(c), after: after({ ...c, stage: 'sold' }) } });
assert.equal(posts.length, n);
await hookQuotes.run({ params: { org, id: 'q1' }, data: {
  before: after({ id: 'q1', status: 'sent' }), after: after({ id: 'q1', number: 'Q-1', customerId: cid, status: 'approved', token: 't'.repeat(20) }),
} });
ev = verify(posts.at(-1));
assert.equal(ev.event, 'quote.approved');
assert.match(ev.data.quote.link, /\/q\?o=o1&id=q1&t=/);

// A failing receiver is retried once, then recorded.
hookStatus = 503;
const before = posts.length;
t = await manageWebhook.run(as('mkt', { org, action: 'test', id: hookId }));
assert.equal(t.status, 503);
assert.equal(posts.length - before, 2, 'one retry');
const h2 = (await db.doc(`orgs/${org}/webhooks/${hookId}`).get()).data();
assert.equal(h2.lastError, 'HTTP 503');
assert.equal(h2.failures, 1);
hookStatus = 200;

// Turned off: nothing goes.
await manageWebhook.run(as('mkt', { org, action: 'save', id: hookId, url: HOOK, events: ['customer.created'], on: false }));
const m = posts.length;
await hookCustomers.run({ params: { org, id: 'x' }, data: { before: after(undefined), after: after({ ...c, id: 'x' }) } });
assert.equal(posts.length, m);
await manageWebhook.run(as('mkt', { org, action: 'delete', id: hookId }));
assert.equal((await db.collection(`orgs/${org}/webhooks`).get()).size, 0);

console.log('API smoke test passed');
process.exit(0);
