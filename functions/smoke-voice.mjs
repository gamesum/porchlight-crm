// Emulator smoke test for calling from the browser: the access token, the
// number guard, the outgoing call TwiML and the call log. Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-voice.mjs"
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const fns = await import('./index.js');
const { voiceJwt, callable, twilioCall, twilioCallDone, twilioSignature } = fns;
const db = getFirestore();
const org = 'vo';
const TOKEN = 'f'.repeat(32);
await db.doc(`orgs/${org}`).set({ name: 'Your Company' });
await db.doc(`orgs/${org}/members/rep`).set({ name: 'Rita Rep', role: 'closer', active: true });
await db.doc(`orgs/${org}/members/gone`).set({ name: 'Old', role: 'closer', active: false });
await db.doc(`orgs/${org}/customers/c1`).set({ first: 'Jo', last: 'Jensen', phone: '(801) 555-0199', stage: 'quoted', createdAt: Timestamp.now() });
await db.doc('private/twilio').set({ sid: 'AC1', token: TOKEN, from: '+15550100001', org });
// Calls ring the office phone (Business settings → Address & links).
await db.doc(`orgs/${org}/automations/settings`).set({ officePhone: '(555) 010-0000' }, { merge: true });

// The token: three parts, signed with the key secret, outgoing-only grant.
const jwt = voiceJwt({ accountSid: 'AC1', keySid: 'SK1', keySecret: 'sec', appSid: 'AP1', identity: 'rep', now: 1_700_000_000_000 });
const [h, b, s] = jwt.split('.');
assert.equal(s, createHmac('sha256', 'sec').update(`${h}.${b}`).digest('base64url'));
const body = JSON.parse(Buffer.from(b, 'base64url').toString());
assert.equal(JSON.parse(Buffer.from(h, 'base64url').toString()).cty, 'twilio-fpa;v=1');
assert.deepEqual(body.grants, { identity: 'rep', voice: { outgoing: { application_sid: 'AP1' } } });
assert.equal(body.exp - body.iat, 3600);

// Only US/Canada numbers, never premium-rate.
assert.equal(callable('(801) 555-0199'), '+18015550199');
assert.equal(callable('+1 900 555 1212'), '');
assert.equal(callable('+44 20 7946 0958'), '');
assert.equal(callable('555-0199'), '');

function post(fn, name, data, query = {}, sign = true) {
  return new Promise((resolve) => {
    let status = 200;
    const qs = Object.keys(query).length ? `?${new URLSearchParams(query)}` : '';
    const sig = sign ? twilioSignature(TOKEN, `https://us-central1-your-project-id.cloudfunctions.net/${name}${qs}`, data) : 'bad';
    const headers = { 'x-twilio-signature': sig, host: 'example.run.app' };
    const res = {
      set() { return res; }, on() { return res; }, setHeader() {}, getHeader() {},
      status(x) { status = x; return res; }, type() { return res; },
      send: (x) => resolve({ status, body: x }), end: () => resolve({ status, body: '' }), json: (x) => resolve({ status, body: x }),
    };
    fn({ method: 'POST', body: data, query, originalUrl: `/${qs}`, headers, get: (k) => headers[k.toLowerCase()], header: (k) => headers[k.toLowerCase()] }, res);
  });
}

// The call: company caller ID, the customer's number, the log URL.
assert.equal((await post(twilioCall, 'twilioCall', { From: 'client:rep', To: '8015550199', AccountSid: 'AC1' }, {}, false)).status, 403);
let r = await post(twilioCall, 'twilioCall', { From: 'client:rep', To: '8015550199', AccountSid: 'AC1' });
assert.match(r.body, /<Dial callerId="\+15550100001"/);
assert.match(r.body, /<Number>\+18015550199<\/Number>/);
// Not a teammate, someone deactivated, abroad or premium, another account: refused.
for (const bad of [
  { From: 'client:nobody', To: '8015550199', AccountSid: 'AC1' },
  { From: 'client:gone', To: '8015550199', AccountSid: 'AC1' },
  { From: 'client:rep', To: '+442079460958', AccountSid: 'AC1' },
  { From: 'client:rep', To: '9005551212', AccountSid: 'AC1' },
  { From: 'client:rep', To: '8015550199', AccountSid: 'AC2' },
]) {
  r = await post(twilioCall, 'twilioCall', bad);
  assert.doesNotMatch(r.body, /<Dial/, JSON.stringify(bad));
}

// The log on the customer.
await post(twilioCallDone, 'twilioCallDone', { DialCallStatus: 'completed', DialCallDuration: '185' }, { u: 'rep', to: '+18015550199' });
await post(twilioCallDone, 'twilioCallDone', { DialCallStatus: 'no-answer', DialCallDuration: '0' }, { u: 'rep', to: '+18015550199' });
const acts = (await db.collection(`orgs/${org}/customers/c1/activity`).get()).docs.map((d) => d.data());
assert.ok(acts.some((a) => a.kind === 'call' && a.byName === 'Rita Rep' && a.text === 'Called from the company line: talked 3 min.'));
assert.ok(acts.some((a) => a.text === 'Called from the company line: no answer.'));
assert.ok((await db.doc(`orgs/${org}/customers/c1`).get()).get('lastContactAt'));

// Calls in the Inbox (messages, channel 'call'): out, in answered, in missed.
await post(twilioCallDone, 'twilioCallDone', { CallSid: 'CAout1', DialCallStatus: 'completed', DialCallDuration: '40' }, { u: 'rep', to: '+18015550123' });
const outCall = (await db.doc(`orgs/${org}/messages/call_CAout1`).get()).data();
assert.equal(outCall.channel, 'call');
assert.equal(outCall.dir, 'out');
assert.equal(outCall.status, 'answered');
assert.equal(outCall.byName, 'Rita Rep');
assert.equal(outCall.customerId, ''); // not a customer: still in the call history
assert.ok(outCall.at);
r = await post(fns.twilioVoice, 'twilioVoice', { From: '+18015550199', CallSid: 'CAin1' });
assert.match(r.body, /<Dial timeout="20"/);
assert.equal((await db.doc(`orgs/${org}/messages/call_CAin1`).get()).get('status'), 'ringing');
r = await post(fns.twilioVoiceDone, 'twilioVoiceDone', { From: '+18015550199', CallSid: 'CAin1', DialCallStatus: 'completed', DialCallDuration: '75' });
assert.match(r.body, /<Hangup\/>/);
const inCall = (await db.doc(`orgs/${org}/messages/call_CAin1`).get()).data();
assert.equal(inCall.status, 'answered');
assert.equal(inCall.secs, 75);
assert.equal(inCall.customerId, 'c1');
assert.equal(inCall.read, true);
await post(fns.twilioVoice, 'twilioVoice', { From: '+18015550199', CallSid: 'CAin2' });
r = await post(fns.twilioVoiceDone, 'twilioVoiceDone', { From: '+18015550199', CallSid: 'CAin2', DialCallStatus: 'no-answer' });
assert.match(r.body, /Sorry we missed you/);
const missed = (await db.doc(`orgs/${org}/messages/call_CAin2`).get()).data();
assert.equal(missed.status, 'missed');
assert.equal(missed.read, false);
assert.equal(missed.body, 'Missed call');
const c1 = (await db.doc(`orgs/${org}/customers/c1`).get()).data();
assert.equal(c1.nextStep, 'Call them back');
const acts2 = (await db.collection(`orgs/${org}/customers/c1/activity`).get()).docs.map((d) => d.data().text);
assert.ok(acts2.includes('Called the company line: talked 1 min.'));
assert.ok(acts2.includes('Called the company line: missed.'));

// The opt-out line comes off cleanly; everything else stays.
assert.equal(fns.dropStopLine('Your Company: See you at 3. Reply STOP to opt out.'), 'Your Company: See you at 3.');
assert.equal(fns.dropStopLine('Please stop by the shop.'), 'Please stop by the shop.');

// Cash on hand: only payouts not yet in the bank count as on the way.
const way = fns.onTheWay([
  { id: 'a', status: 'paid', amount: 500, currency: 'usd' },
  { id: 'b', status: 'in_transit', amount: 300, currency: 'usd' },
  { id: 'c', status: 'pending', amount: 200, currency: 'usd' },
  { id: 'd', status: 'failed', amount: 900, currency: 'usd' },
  { id: 'e', status: 'canceled', amount: 900, currency: 'usd' },
]);
assert.deepEqual(way.map((p) => p.id), ['b', 'c']);

// Job man-hours: finished shifts only, 12 h cap, people counted once.
const T = (h) => Timestamp.fromMillis(Date.UTC(2026, 10, 18, h));
assert.deepEqual(fns.manHours([
  { repId: 'a', start: T(8), end: T(12) },
  { repId: 'b', start: T(8), end: T(12) },
  { repId: 'a', start: T(13), end: T(15) },
  { repId: 'c', start: T(8), end: null },
  { repId: 'd', start: T(0), end: Timestamp.fromMillis(Date.UTC(2026, 10, 19, 6)) },
]), { minutes: (4 + 4 + 2 + 12) * 60, people: 3, shifts: 4 });
// A long day a manager saved (editedBy) counts in full.
assert.deepEqual(fns.manHours([
  { repId: 'a', start: T(6), end: T(20), editedBy: 'boss' },
  { repId: 'b', start: T(6), end: T(20) },
]), { minutes: (14 + 12) * 60, people: 2, shifts: 2 });

console.log('voice smoke: ok');
process.exit(0);
