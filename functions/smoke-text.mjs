// Emulator check for sendText permissions and the not-set-up signal.
//   firebase emulators:exec --only firestore,functions,auth --project demo-porchlight "node smoke-text.mjs"
import assert from 'node:assert/strict';
import { initializeApp } from 'firebase-admin/app';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

initializeApp({ projectId: 'demo-porchlight' });
const db = getFirestore();
const P = 'demo-porchlight';
const AUTH = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';

async function user(email) {
  const r = await fetch(`${AUTH}/accounts:signUp?key=x`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email, password: 'secret123', returnSecureToken: true }),
  }).then((x) => x.json());
  return { uid: r.localId, token: r.idToken };
}
async function call(u, data) {
  const r = await fetch(`http://127.0.0.1:5001/${P}/us-central1/sendText`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${u.token}` },
    body: JSON.stringify({ data }),
  }).then((x) => x.json());
  return r.error ? { err: r.error.status, msg: r.error.message } : r.result;
}

const setter = await user('s@x.com'), closer = await user('c@x.com'), other = await user('o@x.com');
const org = 'o1';
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'x', joinCode: 'ABCD', createdAt: Timestamp.now() });
for (const [u, role] of [[setter, 'setter'], [closer, 'closer']]) {
  await db.doc(`orgs/${org}/members/${u.uid}`).set({ role, name: `${role} Person`, active: true, joinedAt: Timestamp.now() });
}
await db.doc(`orgs/${org}/appointments/A`).set({
  date: '2099-01-02', slot: 600, seat: 0, startAt: Timestamp.fromDate(new Date('2099-01-02T17:00:00Z')),
  endAt: Timestamp.fromDate(new Date('2099-01-02T17:45:00Z')), setterId: setter.uid, setterName: 's',
  closerId: closer.uid, closerName: 'c', customer: 'Pat Doe', phone: '(801) 555-0134', status: 'booked',
});

let r = await call(setter, { org, kind: 'confirm', apptId: 'A' });
console.log('setter confirm, no twilio:', r);
assert.equal(r.msg, 'texting-not-set-up');

r = await call(setter, { org, kind: 'onMyWay', apptId: 'A' });
console.log('setter on-my-way:', r);
assert.equal(r.err, 'PERMISSION_DENIED');

r = await call(closer, { org, kind: 'onMyWay', apptId: 'A' });
assert.equal(r.msg, 'texting-not-set-up');

r = await call(other, { org, kind: 'confirm', apptId: 'A' });
console.log('stranger:', r);
assert.equal(r.err, 'PERMISSION_DENIED');

// With (fake) credentials but no website checkbox consent (a door booking):
// the same not-set-up signal, so the app opens the rep's own texting app.
await db.doc('private/twilio').set({ sid: 'ACfake', token: 'nope', from: '+15005550006' });
r = await call(closer, { org, kind: 'onMyWay', apptId: 'A' });
console.log('door booking, no web consent:', r);
assert.equal(r.msg, 'texting-not-set-up');
// The old "By submitting" line is not checkbox consent either.
await db.doc(`orgs/${org}/smsConsent/old`).set({ text: 'By submitting, you agree Your Company may call or text you...', phone: '(801) 555-0134', source: 'example.com', at: Timestamp.now() });
r = await call(closer, { org, kind: 'onMyWay', apptId: 'A' });
assert.equal(r.msg, 'texting-not-set-up');

// With a website checkbox consent the request reaches Twilio, which refuses the fake creds.
await db.doc(`orgs/${org}/smsConsent/web`).set({
  text: 'Text me about my quote and appointments. I agree to automated customer care texts from Your Company about my quote, appointments, installation and service.',
  phone: '(801) 555-0134', source: 'example.com', at: Timestamp.now(),
});
r = await call(closer, { org, kind: 'onMyWay', apptId: 'A' });
console.log('fake twilio creds:', r);
assert.equal(r.err, 'INTERNAL');
console.log('TEXT SMOKE OK');
