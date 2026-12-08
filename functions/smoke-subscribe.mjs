// Emulator smoke test for the mailing list: website signups, the welcome
// email, linking to customers, blasts to the list, and unsubscribe across
// both lists. Nothing is really sent (private/email.transport = 'json').
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-subscribe.mjs"
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const fns = await import('./index.js');
const db = getFirestore();
const org = 'o1';
const KEY = 'k'.repeat(32);
const call = (fn, uid, data) => fn.run({ auth: { uid, token: { email: `${uid}@x.com` } }, data });

function post(fn, body, key) {
  return new Promise((resolve) => {
    let status = 200;
    const res = {
      set() { return res; }, on() { return res; }, setHeader() {}, getHeader() {},
      status(s) { status = s; return res; },
      json: (j) => resolve({ status, j }), end: () => resolve({ status, j: {} }), send: (b) => resolve({ status, body: b }),
    };
    const headers = { 'x-lead-key': key };
    fn({ method: 'POST', body, query: {}, headers, get: (h) => headers[h.toLowerCase()], header: (h) => headers[h.toLowerCase()] }, res);
  });
}
const get = (fn, query) => new Promise((resolve) => {
  let status = 200;
  const res = { set() { return res; }, on() { return res; }, setHeader() {}, getHeader() {},
    status(s) { status = s; return res; }, send(b) { resolve({ status, body: b }); } };
  fn({ method: 'GET', query, body: {}, headers: {}, header: () => undefined, get: () => undefined }, res);
});
const subs = async () => (await db.collection(`orgs/${org}/subscribers`).get()).docs.map((d) => d.data());

await db.doc('private/webLeads').set({ key: KEY, org });
await db.doc('private/email').set({ user: 'sales@x.com', pass: 'p', secret: 'sekrit', transport: 'json' });
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss' });
await db.doc(`orgs/${org}/members/boss`).set({ role: 'owner', name: 'Sam', active: true });

// Wrong key: nothing.
assert.equal((await post(fns.webSubscribe, { email: 'a@x.com' }, 'nope')).status, 403);
assert.equal((await post(fns.webSubscribe, { email: 'not an email' }, KEY)).status, 400);

// No mailing address yet: the signup is kept, the welcome waits.
let r = await post(fns.webSubscribe, { email: ' Amy@X.com ', source: 'homepage', code: 'ag100' }, KEY);
assert.equal(r.j.created, true);
let [amy] = await subs();
assert.equal(amy.email, 'amy@x.com');
assert.equal(amy.code, 'AG100');
assert.equal(amy.status, 'subscribed');
assert.equal(amy.welcomeSentAt, null);
assert.match(amy.id, /^sub_[0-9a-f]{24}$/);

// The hourly run sends it once the address is set, and only once.
await db.doc(`orgs/${org}/automations/settings`).set({ postalAddress: 'PO Box 1, Sandy, UT 84092' });
const done = await fns.runAutomations(org);
assert.ok(done.includes(`subscriberWelcome_${amy.id}`), JSON.stringify(done));
[amy] = await subs();
assert.ok(amy.welcomeSentAt);
assert.equal(amy.emails, 1);
assert.ok(!(await fns.runAutomations(org)).some((k) => k.startsWith('subscriberWelcome')));

// Same address again: still one subscriber.
r = await post(fns.webSubscribe, { email: 'amy@x.com', source: 'visualizer' }, KEY);
assert.equal(r.j.existing, true);
assert.equal((await subs()).length, 1);

// A new signup with the address set gets its welcome right away.
r = await post(fns.webSubscribe, { email: 'bo@x.com', source: 'homepage', code: 'AG100' }, KEY);
const bo = (await subs()).find((x) => x.email === 'bo@x.com');
assert.ok(bo.welcomeSentAt);

// Amy asks for a quote: her customer record and subscriber link up, and the
// customer gets a note. Not in the pipeline before that.
assert.equal((await db.collection(`orgs/${org}/customers`).get()).size, 0);
await fns.intakeWebLead(org, { id: 'q1', name: 'Amy Lee', email: 'AMY@x.com', phone: '8015551212', source: 'landing' });
[amy] = (await subs()).filter((x) => x.email === 'amy@x.com');
assert.equal(amy.customerId, 'wq1');
const notes = (await db.collection(`orgs/${org}/customers/wq1/activity`).get()).docs.map((d) => d.get('text'));
assert.ok(notes.some((t) => /On the mailing list since .* \(offer code AG100\)/.test(t)), JSON.stringify(notes));

// A blast to customers + list: Amy once (as the customer), Bo once.
await db.doc(`orgs/${org}/campaigns/k1`).set({ subject: 'Sale', body: 'Hi {first}', audience: { list: 'both' }, status: 'draft' });
assert.deepEqual(await call(fns.sendCampaign, 'boss', { org, campaignId: 'k1' }), { sent: 2, failed: 0 });
// List only: both subscribers.
await db.doc(`orgs/${org}/campaigns/k2`).set({ subject: 'Sale', body: 'Hi {first}', audience: { list: 'subscribers' }, status: 'draft' });
assert.deepEqual(await call(fns.sendCampaign, 'boss', { org, campaignId: 'k2' }), { sent: 2, failed: 0 });
// Old campaigns (no list) still mean customers only.
await db.doc(`orgs/${org}/campaigns/k3`).set({ subject: 'Sale', body: 'Hi', audience: { stages: [] }, status: 'draft' });
assert.deepEqual(await call(fns.sendCampaign, 'boss', { org, campaignId: 'k3' }), { sent: 1, failed: 0 });

// Bo unsubscribes from a list email.
const sig = (c) => createHmac('sha256', 'sekrit').update(`${org}/${c}`).digest('base64url').slice(0, 22);
r = await get(fns.unsubscribe, { o: org, c: bo.id, s: sig(bo.id) });
assert.match(r.body, /unsubscribed/);
assert.equal((await subs()).find((x) => x.email === 'bo@x.com').status, 'unsubscribed');
// Amy unsubscribes from a customer email: her subscriber goes too.
r = await get(fns.unsubscribe, { o: org, c: 'wq1', s: sig('wq1') });
assert.equal((await subs()).find((x) => x.email === 'amy@x.com').status, 'unsubscribed');
// Nobody left to email on either list.
await db.doc(`orgs/${org}/campaigns/k4`).set({ subject: 'Sale', body: 'Hi', audience: { list: 'both' }, status: 'draft' });
assert.deepEqual(await call(fns.sendCampaign, 'boss', { org, campaignId: 'k4' }), { sent: 0, failed: 0 });

// Signing up again re-subscribes (they asked), on both lists.
await post(fns.webSubscribe, { email: 'amy@x.com', source: 'homepage' }, KEY);
assert.equal((await subs()).find((x) => x.email === 'amy@x.com').status, 'subscribed');
assert.equal((await db.doc(`orgs/${org}/customers/wq1`).get()).get('emailOk'), true);

console.log('smoke-subscribe: all passed');
process.exit(0);
