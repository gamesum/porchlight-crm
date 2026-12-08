// Emulator smoke test for the new lead follow-up, two-way texts and the
// missed-call text. Twilio is faked (fetch is stubbed), mail goes nowhere
// (private/email.transport = 'json').
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-followup.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
process.env.PORCHLIGHT_TEST_OPEN = '1'; // texts go out whatever the clock says

// Fake Twilio: every text lands in `sent`; anything else passes through.
const sent = [];
const realFetch = globalThis.fetch;
globalThis.fetch = async (url, opts = {}) => {
  if (String(url).startsWith('https://api.twilio.com/') && String(url).endsWith('/Messages.json')) {
    const f = new URLSearchParams(opts.body);
    if (f.get('To') === '+18015559999') {
      return new Response(JSON.stringify({ code: 21610, message: 'unsubscribed' }), { status: 400 });
    }
    sent.push({ to: f.get('To'), body: f.get('Body') });
    return new Response(JSON.stringify({ sid: `SM${sent.length}` }), { status: 201 });
  }
  // Setting up texting: the account check, the number lookup and its update.
  const u = String(url);
  if (u.startsWith('https://api.twilio.com/')) {
    const okAuth = opts.headers?.Authorization === `Basic ${Buffer.from(`AC${'1'.repeat(32)}:${'a'.repeat(32)}`).toString('base64')}`;
    if (!okAuth) return new Response('{}', { status: 401 });
    if (u.includes('IncomingPhoneNumbers.json?')) return new Response(JSON.stringify({ incoming_phone_numbers: [{ sid: 'PN1' }] }));
    twilioPosts.push(u);
    return new Response('{}');
  }
  return realFetch(url, opts);
};
const twilioPosts = [];

const fns = await import('./index.js');
const db = getFirestore();
const org = 'o1';
const TOKEN = 'twiliotoken';
const DAY = 86400000;
// 10 AM Mountain on a fixed day, so texting hours are certain.
const T0 = Date.parse('2030-06-03T16:00:00Z');

await db.doc('private/webLeads').set({ key: 'k'.repeat(32), org });
await db.doc('private/email').set({ user: 'sales@x.com', pass: 'p', secret: 'sekrit', transport: 'json' });
await db.doc('private/twilio').set({ sid: 'AC1', token: TOKEN, from: '+15550100001' });
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss' });
await db.doc(`orgs/${org}/members/boss`).set({ role: 'owner', name: 'Sam', active: true });
await db.doc(`orgs/${org}/members/setter`).set({ role: 'setter', name: 'Sam', active: true });
// Calls ring the office phone (Business settings → Address & links).
await db.doc(`orgs/${org}/automations/settings`).set({ postalAddress: 'PO Box 1, Sandy, UT 84092', officePhone: '(555) 010-0000' });
const log = async () => (await db.collection(`orgs/${org}/automationLog`).get()).docs.map((d) => d.id);
const cust = async (id) => (await db.doc(`orgs/${org}/customers/${id}`).get()).data();
// The website checkbox, word for word (example.com quote forms).
const CHECKBOX = 'Text me about my quote and appointments. I agree to automated customer care texts from Your Company about my quote, appointments, installation and service.';
const consent = (id, phone) => db.doc(`orgs/${org}/smsConsent/${id}`).set({ customerId: id, text: CHECKBOX, phone, source: 'example.com', formId: id, at: Timestamp.now() });

// Only a website checkbox record counts: wording, time, number, source.
const rec = { text: CHECKBOX, phone: '(801) 555-0101', source: 'example.com', at: Timestamp.now() };
assert.equal(fns.isCheckboxConsent(rec), true);
assert.equal(fns.isCheckboxConsent({ ...rec, text: 'By submitting, you agree Your Company may call or text you...' }), false);
assert.equal(fns.isCheckboxConsent({ ...rec, source: 'Zapier' }), false);
assert.equal(fns.isCheckboxConsent({ ...rec, at: null }), false);
assert.equal(fns.isCheckboxConsent({ ...rec, phone: '' }), false);

// Defaults: texts start off (not approved yet), so a new lead gets the email only.
assert.equal(fns.followUpConfig({}).textsOn, false);
assert.equal(fns.followUpConfig({ leadTexts: { on: true } }).textsOn, true);
await fns.intakeWebLead(org, {
  id: 'a1', name: 'Amy Lee', email: 'amy@x.com', phone: '801-555-0101', source: 'landing',
  smsConsent: true, consentText: CHECKBOX, submittedAt: Date.now(),
});
let ids = await log();
assert.ok(ids.includes('leadEmail0_wa1'), JSON.stringify(ids));
assert.ok(!ids.some((k) => k.startsWith('leadText0')));
assert.equal(sent.length, 0);

// Texts on. Steps run from when the lead came in; pin that to T0 - 1 day.
await db.doc(`orgs/${org}/automations/settings`).set({ leadFollowUp: { on: true, textsOn: true, steps: fns.DEFAULT_FOLLOW_UP } }, { merge: true });
await db.doc(`orgs/${org}/customers/wa1`).update({ createdAt: Timestamp.fromMillis(T0 - DAY) });
let done = await fns.runAutomations(org, T0);
// Day 0 text (late but within two days) and the day 1 step, an email since
// marketing texts stopped; the day 0 email already went.
assert.deepEqual(done.filter((k) => k.endsWith('_wa1')).sort(), ['leadText0_wa1', 'leadText1_wa1']);
assert.equal(sent.length, 1);
assert.match(sent[0].body, /^Hi Amy, this is Your Company/);
assert.match(sent[0].body, /Reply STOP to opt out\.$/);
// One text; the emails are in the Inbox too, as emails.
const msgs = (await db.collection(`orgs/${org}/messages`).get()).docs.map((d) => d.data());
assert.equal(msgs.filter((m) => m.channel !== 'email').length, 1);
assert.ok(msgs.some((m) => m.channel === 'email' && m.customerId));
// Running again sends nothing twice.
assert.equal((await fns.runAutomations(org, T0)).filter((k) => k.endsWith('_wa1')).length, 0);

// No text consent: emails only. A door-knock lead: nothing at all.
await fns.intakeWebLead(org, { id: 'b1', name: 'Bo', email: 'bo@x.com', phone: '801-555-0102', source: 'contact' });
await db.doc(`orgs/${org}/customers/wb1`).update({ createdAt: Timestamp.fromMillis(T0 - DAY) });
await db.doc(`orgs/${org}/customers/door1`).set({ first: 'Cy', phone: '801-555-0103', email: 'cy@x.com', stage: 'lead', source: 'door', createdAt: Timestamp.fromMillis(T0 - DAY) });
done = await fns.runAutomations(org, T0);
assert.ok(!done.includes('leadText0_wb1'), 'the only text step'); // later leadText ids are emails now
assert.ok(!done.some((k) => k.endsWith('_door1')));

// A reply comes in: saved, the follow-up stops, the managers hear about it.
const url = 'https://us-central1-your-project-id.cloudfunctions.net/twilioInbound';
function post(fn, name, body, sign = true) {
  return new Promise((resolve) => {
    let status = 200;
    const sig = sign ? fns.twilioSignature(TOKEN, `https://us-central1-your-project-id.cloudfunctions.net/${name}`, body) : 'bad';
    const headers = { 'x-twilio-signature': sig, host: 'example.run.app' };
    const res = {
      set() { return res; }, on() { return res; }, setHeader() {}, getHeader() {},
      status(s) { status = s; return res; }, type() { return res; },
      send: (b) => resolve({ status, body: b }), end: () => resolve({ status, body: '' }), json: (j) => resolve({ status, body: j }),
    };
    fn({ method: 'POST', body, query: {}, originalUrl: '/', headers, get: (h) => headers[h.toLowerCase()], header: (h) => headers[h.toLowerCase()] }, res);
  });
}
assert.ok(url);
assert.equal((await post(fns.twilioInbound, 'twilioInbound', { From: '+18015550101', Body: 'Hi' }, false)).status, 403);
let r = await post(fns.twilioInbound, 'twilioInbound', { From: '+18015550101', Body: 'Tomorrow at 5 works!', MessageSid: 'SMin1' });
assert.equal(r.status, 200);
assert.match(r.body, /<Response><\/Response>/);
const inbound = (await db.collection(`orgs/${org}/messages`).where('dir', '==', 'in').get()).docs.map((d) => d.data());
assert.equal(inbound.length, 1);
assert.equal(inbound[0].customerId, 'wa1');
assert.equal(inbound[0].read, false);
assert.equal((await db.doc(`orgs/${org}/followUps/wa1`).get()).get('reason'), 'replied');
assert.ok((await db.collection('users/boss/inbox').get()).docs.some((d) => /Text from Amy Lee/.test(d.get('title'))));
// Day 3 would be due, but she replied: nothing more.
assert.equal((await fns.runAutomations(org, T0 + 2 * DAY)).filter((k) => k.endsWith('_wa1')).length, 0);

// STOP turns texts off; START turns them back on.
await post(fns.twilioInbound, 'twilioInbound', { From: '+18015550101', Body: 'STOP' });
assert.equal((await cust('wa1')).smsOk, false);
await post(fns.twilioInbound, 'twilioInbound', { From: '+18015550101', Body: 'start' });
assert.equal((await cust('wa1')).smsOk, true);

// A rep replies from the app; a setter cannot.
const call = (fn, uid, data) => fn.run({ auth: { uid, token: {} }, data });
assert.deepEqual(await call(fns.replyText, 'boss', { org, phone: '(801) 555-0101', body: 'See you then!' }), { sent: true });
assert.equal(sent.at(-1).body, 'See you then!');
await assert.rejects(call(fns.replyText, 'setter', { org, phone: '8015550101', body: 'x' }), /Only closers and managers/);
// A door-knock customer has no website checkbox consent: no company text.
const nDoor = sent.length;
await assert.rejects(call(fns.replyText, 'boss', { org, phone: '801-555-0103', body: 'hi' }), /No website text consent/);
assert.equal(sent.length, nDoor);
// Twilio says they opted out: smsOk goes off and the rep is told.
await consent('opt', '(801) 555-9999');
await db.doc(`orgs/${org}/customers/opt`).set({ first: 'Dee', phone: '801-555-9999', stage: 'lead', source: 'web', createdAt: Timestamp.now() });
await assert.rejects(call(fns.replyText, 'boss', { org, phone: '8015559999', body: 'hi' }), /opted out/);
assert.equal((await cust('opt')).smsOk, false);

// A missed call from a number with no website consent: no text, call them back.
const before = sent.length;
r = await post(fns.twilioVoice, 'twilioVoice', { From: '+18015550177' });
assert.match(r.body, /<Dial timeout="20" action="[^"]*twilioVoiceDone"[^>]*>\+15550100000<\/Dial>/);
r = await post(fns.twilioVoiceDone, 'twilioVoiceDone', { From: '+18015550177', DialCallStatus: 'no-answer', CallSid: 'CA0' });
assert.match(r.body, /Sorry we missed you/);
assert.equal(sent.length, before);
// With a website consent on file: the missed-call text, once per call.
await consent('caller', '+18015550177');
await post(fns.twilioVoiceDone, 'twilioVoiceDone', { From: '+18015550177', DialCallStatus: 'no-answer', CallSid: 'CA1' });
await post(fns.twilioVoiceDone, 'twilioVoiceDone', { From: '+18015550177', DialCallStatus: 'no-answer', CallSid: 'CA1' });
assert.equal(sent.length, before + 1);
assert.match(sent.at(-1).body, /^Hi, this is Your Company\. Sorry we missed your call!.*Reply STOP to opt out\.$/);
// Answered: no text.
await post(fns.twilioVoiceDone, 'twilioVoiceDone', { From: '+18015550177', DialCallStatus: 'completed', CallSid: 'CA2' });
assert.equal(sent.length, before + 1);

// finishText adds the name and STOP only when they are missing.
assert.equal(fns.finishText('Hi from Your Company. Reply STOP to end.', 'Your Company'), 'Hi from Your Company. Reply STOP to end.');
assert.equal(fns.finishText('See you soon', 'Your Company'), 'Your Company: See you soon Reply STOP to opt out.');

// Review request: on by default, an email once Installed (never a text).
await db.doc(`orgs/${org}/automations/settings`).set({ reviewUrl: 'https://g.page/r/x/review' }, { merge: true });
await db.doc(`orgs/${org}/customers/rv1`).set({ id: 'rv1', first: 'Ray', phone: '801-555-0141', email: 'ray@x.com', smsOk: true, stage: 'installed', updatedAt: Timestamp.fromMillis(T0) });
await consent('rv1', '801-555-0141');
await db.doc(`orgs/${org}/smsConsent/rv1`).update({ marketing: true }); // review requests are marketing
// Texts on but no website consent (added in the app): the email instead.
await db.doc(`orgs/${org}/customers/rv3`).set({ id: 'rv3', first: 'Rob', phone: '801-555-0143', email: 'rob@x.com', smsOk: true, stage: 'installed', updatedAt: Timestamp.fromMillis(T0) });
await db.doc(`orgs/${org}/customers/rv2`).set({ id: 'rv2', first: 'Rita', phone: '801-555-0142', email: 'rita@x.com', stage: 'installed', updatedAt: Timestamp.fromMillis(T0) });
const nSent = sent.length;
done = await fns.runAutomations(org, T0 + 60000);
// Marketing opt-in or not: review requests are email only, never texted.
assert.ok(done.includes('reviewRequest_rv1') && !done.includes('reviewText_rv1'), JSON.stringify(done));
assert.ok(done.includes('reviewRequest_rv2') && !done.includes('reviewText_rv2'), JSON.stringify(done));
assert.ok(done.includes('reviewRequest_rv3') && !done.includes('reviewText_rv3'), JSON.stringify(done));
assert.equal(sent.length, nSent, 'no review texts');

// Texting set up from the app: bad details refused; good ones saved and connected.
const tw = { org, sid: `AC${'1'.repeat(32)}`, token: 'a'.repeat(32), from: '(555) 010-0001' };
await assert.rejects(call(fns.saveTwilio, 'setter', tw), /Only a manager/);
await assert.rejects(call(fns.saveTwilio, 'boss', { ...tw, sid: 'nope' }), /starts with AC/);
await assert.rejects(call(fns.saveTwilio, 'boss', { ...tw, token: 'b'.repeat(32) }), /did not accept/);
assert.deepEqual(await call(fns.saveTwilio, 'boss', tw), { number: '+15550100001', connected: true });
const savedTw = (await db.doc('private/twilio').get()).data();
assert.equal(savedTw.sid, tw.sid);
assert.equal(savedTw.from, '+15550100001');
assert.ok(twilioPosts.some((x) => x.endsWith('/IncomingPhoneNumbers/PN1.json')));
assert.equal((await db.doc(`orgs/${org}/automations/settings`).get()).get('textingNumber'), '+15550100001');

console.log('smoke-followup: all passed');
process.exit(0);
