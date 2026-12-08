// Emulator smoke test for website leads. Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-weblead.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { webLead, metaUserData } = await import('./index.js');
const db = getFirestore();

function call(body, key) {
  return new Promise((resolve) => {
    let status = 200;
    const res = {
      set() { return res; }, on() { return res; }, setHeader() {}, getHeader() {},
      status(s) { status = s; return res; },
      json: (j) => resolve({ status, j }), end: () => resolve({ status, j: {} }),
    };
    const headers = { 'x-lead-key': key };
    webLead({ method: 'POST', body, headers, get: (h) => headers[h.toLowerCase()], header: (h) => headers[h.toLowerCase()] }, res);
  });
}

const org = 'o1';
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss', joinCode: 'ABCD', createdAt: Timestamp.now() });
await db.doc(`orgs/${org}/members/boss`).set({ role: 'owner', name: 'Sam Rivera', active: true });
await db.doc('private/webLeads').set({ key: 'k'.repeat(32), org });

const lead = { id: 'abc123', name: 'Jane Q Public', phone: '801.555.1212', email: 'Jane@X.com', street: '1 Main St', city: 'Sandy', state: 'UT', zip: '84092', source: 'landing', utmSource: 'facebook', fbclid: 'IwAR1abc', fbp: 'fb.1.1700000000000.123', submittedAt: 1760000000000 };
assert.equal((await call(lead, 'wrong')).status, 403);
assert.equal((await call(lead, '')).status, 403);

let r = await call(lead, 'k'.repeat(32));
assert.equal(r.status, 200);
assert.deepEqual(r.j, { id: 'wabc123', created: true });
const c = (await db.doc(`orgs/${org}/customers/wabc123`).get()).data();
assert.equal(c.first, 'Jane Q');
assert.equal(c.last, 'Public');
assert.equal(c.phone, '(801) 555-1212');
assert.equal(c.email, 'jane@x.com');
assert.equal(c.city, 'Sandy, UT 84092');
assert.equal(c.source, 'meta', 'a Facebook click (fbclid) counts as a Meta lead');
assert.equal(c.ownerId, 'boss');
assert.equal(c.ownerName, 'Sam Rivera');
assert.equal(c.smsOk, false, 'no text consent from a web form');
assert.ok(c.followUpAt, 'shows up in follow-ups due');
assert.match(c.notes, /Ad: facebook/);

// The same submission again (retry) does nothing.
assert.deepEqual((await call(lead, 'k'.repeat(32))).j, { id: 'wabc123', duplicate: true });

// Same person, new form, by phone: noted on the existing customer.
r = await call({ id: 'zzz', name: 'Jane', phone: '+1 (801) 555-1212', source: 'contact' }, 'k'.repeat(32));
assert.deepEqual(r.j, { id: 'wabc123', existing: true });
assert.equal((await db.collection(`orgs/${org}/customers`).get()).size, 1);
const acts = (await db.collection(`orgs/${org}/customers/wabc123/activity`).get()).docs.map((d) => d.get('text'));
assert.equal(acts.length, 2);
assert.equal((await db.collection('users/boss/inbox').get()).size, 1, 'one push for the new lead');
// The ad click is kept for the Conversions API, server-only; a later organic
// form does not wipe it.
const click = (await db.doc(`orgs/${org}/adClicks/wabc123`).get()).data();
assert.equal(click.fbc, 'fb.1.1760000000000.IwAR1abc', 'fbc built from fbclid');
assert.equal(click.fbp, 'fb.1.1700000000000.123');
assert.equal(click.utmSource, 'facebook');

// Hashed the way Meta wants: lowercase, digits with country code, no spaces.
const { createHash } = await import('node:crypto');
const sha = (v) => createHash('sha256').update(v).digest('hex');
const u = metaUserData(c, click, 'wabc123');
assert.deepEqual(u.em, [sha('jane@x.com')]);
assert.equal(u.ph, undefined, 'texting numbers are never sent to Meta');
assert.deepEqual(u.fn, [sha('janeq')]);
assert.deepEqual(u.ln, [sha('public')]);
assert.deepEqual(u.ct, [sha('sandy')]);
assert.deepEqual(u.st, [sha('ut')]);
assert.deepEqual(u.zp, [sha('84092')]);
assert.equal(u.fbc, 'fb.1.1760000000000.IwAR1abc');
assert.ok(!JSON.stringify(u).includes('jane@x.com'), 'no plain email leaves');

// A form with the text consent line: smsOk on, consent kept server side.
// Lead texts are off by default, so nothing is sent here.
r = await call({ id: 'c1', name: 'Sam Lee', phone: '801-555-0000', source: 'landing page', smsConsent: true,
  consentText: 'Text me about my quote and appointments. I agree to automated customer care texts from Your Company about my quote, appointments, installation and service.', submittedAt: 1760000000000 }, 'k'.repeat(32));
assert.deepEqual(r.j, { id: 'wc1', created: true });
assert.equal((await db.doc(`orgs/${org}/customers/wc1`).get()).get('smsOk'), true);
const consent = (await db.doc(`orgs/${org}/smsConsent/wc1`).get()).data();
assert.match(consent.text, /^Text me about my quote and appointments\./);
assert.equal(consent.at.toMillis(), 1760000000000);
// (The day 0 email may be logged: emails don't need text consent.)
assert.equal((await db.collection(`orgs/${org}/automationLog`).get()).docs.filter((d) => d.id.startsWith('leadText')).length, 0, 'no text while lead texts are off');
console.log('weblead smoke: ok');
process.exit(0);
