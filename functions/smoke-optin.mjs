// Emulator smoke test for text opt-in on our own pages (quote, agreement, /t)
// and the arrival wording. Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-optin.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { textFilter, textOffer, optInTexts, textOptInUrl, textOptIn, isCheckboxConsent, etaRange, fmtWindow, WEB_CONSENT_PREFIX } = await import('./index.js');
const db = getFirestore();
const org = 'oi';
await db.doc(`orgs/${org}`).set({ name: 'Your Company' });
await db.doc('private/email').set({ secret: 'test-secret-123' }, { merge: true });
const reason = async (p) => { try { return await p; } catch (e) { return e.message; } };

// A HighLevel lead: a phone, never ticked the website box. No text.
await db.doc(`orgs/${org}/customers/h`).set({ first: 'Hal', phone: '8015550101', email: 'hal@x.com', smsOk: false, stage: 'sold' });
assert.equal(await reason(textFilter(org, '+18015550101', 'Hi', 'h', {})), 'no-web-consent');
const offer = await textOffer(org, 'h');
assert.equal(offer.phone, '(•••) •••-0101');
assert.ok(offer.words.startsWith(WEB_CONSENT_PREFIX));
// Ticks it on the quote page: recorded word for word, texts on.
assert.equal(await optInTexts(org, 'h', 'quote-page', 'Hal Smith'), true);
const rec = (await db.doc(`orgs/${org}/smsConsent/h`).get()).data();
assert.ok(isCheckboxConsent(rec));
assert.equal(rec.source, 'quote-page');
assert.equal((await db.doc(`orgs/${org}/customers/h`).get()).get('smsOk'), true);
assert.match(await textFilter(org, '+18015550101', 'Hi', 'h', {}), /^Hi/);
assert.equal(await textOffer(org, 'h'), null, 'no box once they agreed');
// An unknown source never counts.
await assert.rejects(optInTexts(org, 'h', 'door'));
assert.equal(isCheckboxConsent({ ...rec, source: 'door' }), false);

// STOP: no box offered, and an opt-in record does not beat STOP.
await db.doc(`orgs/${org}/customers/s`).set({ first: 'Sue', phone: '8015550102', smsOk: false });
await db.doc(`orgs/${org}/smsOptOuts/+18015550102`).set({ phone: '+18015550102' });
assert.equal(await textOffer(org, 's'), null);
// No phone: nothing.
await db.doc(`orgs/${org}/customers/n`).set({ first: 'Ned', email: 'n@x.com' });
assert.equal(await textOffer(org, 'n'), null);
assert.equal(await optInTexts(org, 'n', 'text-optin-page'), false);

// /t page: link only for someone who can opt in; GET agrees to nothing; POST needs the box.
await db.doc(`orgs/${org}/customers/t`).set({ first: 'Tia', phone: '8015550103', email: 't@x.com', smsOk: false });
const url = await textOptInUrl(org, 't');
assert.match(url, /\/t\?o=oi&c=t&s=/);
assert.equal(await textOptInUrl(org, 'h'), '', 'already in: no link');
const s = new URL(url).searchParams.get('s');
const call = (method, q, body) => new Promise((ok) => {
  const res = { headers: {}, set() { return res; }, status(c) { res.code = c; return res; }, send(h) { ok({ code: res.code, html: h }); } };
  textOptIn({ method, query: q, body: body || {} }, res);
});
let r = await call('GET', { o: org, c: 't', s });
assert.match(r.html, /type="checkbox" name="agree"/);
assert.doesNotMatch(r.html, /checked/);
assert.equal((await db.doc(`orgs/${org}/smsConsent/t`).get()).exists, false, 'opening the link agrees to nothing');
r = await call('GET', { o: org, c: 't', s: 'x'.repeat(22) });
assert.match(r.html, /Link not valid/);
r = await call('GET', { o: org, c: 'h', s }); // another customer's signature
assert.match(r.html, /Link not valid/);
r = await call('POST', {}, { o: org, c: 't', s });
assert.match(r.html, /Nothing changed/);
assert.equal((await db.doc(`orgs/${org}/smsConsent/t`).get()).exists, false);
r = await call('POST', {}, { o: org, c: 't', s, agree: 'yes' });
assert.match(r.html, /Text updates are on/);
assert.equal((await db.doc(`orgs/${org}/smsConsent/t`).get()).get('source'), 'text-optin-page');

// Wording: windows and ranges, never a time to the minute.
assert.equal(etaRange(20), '20 to 30 minutes');
assert.equal(etaRange(45), '45 minutes to an hour');
assert.equal(etaRange(120), 'about 2 hours');
assert.equal(fmtWindow(new Date(Date.UTC(2026, 11, 9, 21, 10))), 'between 2 and 2:30 PM');
assert.equal(fmtWindow(new Date(Date.UTC(2026, 11, 9, 18, 45))), 'between 11:30 AM and 12 PM');
console.log('smoke-optin: all passed');
process.exit(0);
