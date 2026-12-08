// Emulator smoke test for "No answer" on a follow-up call: the missed-you
// text (Twilio faked) and the call back. Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-noanswer.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';

const sent = [];
const realFetch = globalThis.fetch;
globalThis.fetch = async (url, opts = {}) => {
  if (String(url).startsWith('https://api.twilio.com/') && String(url).endsWith('/Messages.json')) {
    const f = new URLSearchParams(opts.body);
    sent.push({ to: f.get('To'), body: f.get('Body') });
    return new Response(JSON.stringify({ sid: `SM${sent.length}` }), { status: 201 });
  }
  return realFetch(url, opts);
};

const { noAnswer, callBackAt, inTextHours } = await import('./index.js');
const db = getFirestore();
const org = 'o1';
const as = (uid, data) => ({ auth: { uid, token: {} }, data });
const now = Date.now();
const hours = inTextHours(now);

await db.doc('private/twilio').set({ sid: 'AC1', token: 't', from: '+15550100001' });
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss' });
await db.doc(`orgs/${org}/members/boss`).set({ role: 'owner', name: 'Sam Rivera', active: true });
await db.doc(`orgs/${org}/members/setter`).set({ role: 'setter', name: 'Sam', active: true });
const base = { stage: 'lead', ownerId: 'boss', ownerName: 'Sam Rivera', createdAt: Timestamp.now(), updatedAt: Timestamp.now() };
await db.doc(`orgs/${org}/customers/c1`).set({ ...base, id: 'c1', first: 'Amy', phone: '(801) 555-0101', smsOk: true, nextStep: 'Call new website lead' });
await db.doc(`orgs/${org}/customers/c2`).set({ ...base, id: 'c2', first: 'Bo', phone: '(801) 555-0102', smsOk: false });
// Website checkbox consent on file for Amy only (texts need it).
const consent = (id, phone) => db.doc(`orgs/${org}/smsConsent/${id}`).set({ customerId: id, phone, source: 'example.com', at: Timestamp.now(),
  text: 'Text me about my quote and appointments. I agree to automated customer care texts from Your Company about my quote, appointments, installation and service.' });
await consent('c1', '(801) 555-0101');

// Call-back times (Mountain): later today, or 10 AM tomorrow after 7 PM.
const mt = (t) => new Date(t).toLocaleString('en-US', { timeZone: 'America/Denver', hour: 'numeric', minute: '2-digit', day: 'numeric' });
assert.equal(mt(callBackAt(Date.parse('2030-06-03T16:05:00Z'), 2)), '3, 12:15 PM');
assert.equal(mt(callBackAt(Date.parse('2030-06-04T00:30:00Z'), 2)), '4, 10:00 AM', '6:30 PM call: tomorrow morning');
assert.equal(mt(callBackAt(Date.parse('2030-06-04T05:00:00Z'), 2)), '4, 10:00 AM', '11 PM call: tomorrow morning');

await assert.rejects(noAnswer.run(as('setter', { org, customerId: 'c1' })), /not your customer/);

let r = await noAnswer.run(as('boss', { org, customerId: 'c1' }));
assert.equal(r.texted, hours, `texted only in text hours (why: ${r.why})`);
if (hours) {
  assert.equal(sent.length, 1);
  assert.equal(sent[0].to, '+18015550101');
  assert.match(sent[0].body, /^Hi Amy, this is Sam with Your Company\. Sorry we missed you/);
  assert.match(sent[0].body, /Reply STOP to opt out\.$/);
} else assert.equal(r.why, 'quiet-hours');
let c = (await db.doc(`orgs/${org}/customers/c1`).get()).data();
assert.equal(c.followUpAt.toMillis(), r.followUpAt);
assert.ok(r.followUpAt > now);
assert.match(c.nextStep, /^Call back: no answer at /);
const acts = (await db.collection(`orgs/${org}/customers/c1/activity`).get()).docs.map((d) => d.data());
assert.ok(acts.some((a) => a.kind === 'call' && /^Called: no answer\./.test(a.text)));

// A second no answer the same day: a new call back, but no second text.
r = await noAnswer.run(as('boss', { org, customerId: 'c1' }));
assert.equal(r.texted, false);
if (hours) assert.equal(r.why, 'already-today');
assert.equal(sent.length, hours ? 1 : 0);

// No consent: never texted, still gets the call back.
r = await noAnswer.run(as('boss', { org, customerId: 'c2' }));
assert.equal(r.texted, false);
assert.equal(r.why, 'no-consent');
assert.ok((await db.doc(`orgs/${org}/customers/c2`).get()).get('followUpAt'));

// Turned off in Automations: no text.
await db.doc(`orgs/${org}/automations/settings`).set({ noAnswer: { on: false } });
await db.doc(`orgs/${org}/customers/c3`).set({ ...base, id: 'c3', first: 'Cy', phone: '(801) 555-0103', smsOk: true });
r = await noAnswer.run(as('boss', { org, customerId: 'c3' }));
assert.equal(r.why, 'off');

console.log(`No answer smoke test passed (${hours ? 'in' : 'outside'} text hours)`);
process.exit(0);
