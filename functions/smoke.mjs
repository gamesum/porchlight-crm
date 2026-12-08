// Emulator smoke test for the notification functions. Not deployed.
// Run from functions/:
//   firebase emulators:exec --only firestore,functions,auth,storage --project demo-porchlight "node smoke.mjs"
import assert from 'node:assert/strict';
import { initializeApp } from 'firebase-admin/app';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

initializeApp({ projectId: 'demo-porchlight' });
const db = getFirestore();
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const inbox = async (uid) => (await db.collection(`users/${uid}/inbox`).get()).docs.map((d) => d.data());

const org = 'o1';
await db.doc(`orgs/${org}`).set({ name: 'Co', ownerUid: 'boss', joinCode: 'ABCD', createdAt: Timestamp.now() });
for (const [uid, role] of [['boss', 'owner'], ['setter', 'setter'], ['closer', 'closer']]) {
  await db.doc(`orgs/${org}/members/${uid}`).set({ role, name: uid, active: true, joinedAt: Timestamp.now() });
}
await wait(4000);
await db.doc('users/setter').set({ notify: { schedule: false } });

// Publishing a day tells setters and closers, not the manager who did it.
await db.doc(`orgs/${org}/days/2099-01-02`).set({
  date: '2099-01-02', start: 600, last: 690, step: 45, seats: 2, closed: [], published: true, updatedBy: 'boss',
});
const start = new Date('2099-01-02T17:00:00Z');
await db.doc(`orgs/${org}/appointments/A`).set({
  date: '2099-01-02', slot: 600, seat: 0, startAt: Timestamp.fromDate(start),
  endAt: Timestamp.fromMillis(start.getTime() + 2700000), label: 'Fri, Jan 2 at 10:00 AM',
  setterId: 'setter', setterName: 'Sam', closerId: '', closerName: '', customer: 'Pat', address: '1 Main',
  status: 'booked', updatedBy: 'setter',
});
await wait(5000);
await db.doc(`orgs/${org}/appointments/A`).update({ closerId: 'closer', closerName: 'Cy', updatedBy: 'boss' });
await wait(4000);
await db.doc(`orgs/${org}/appointments/A`).update({ status: 'sold', updatedBy: 'closer' });
await wait(4000);
await db.doc(`orgs/${org}/members/setter`).update({ role: 'closer' });
await wait(5000);

const boss = await inbox('boss'), setter = await inbox('setter'), closer = await inbox('closer');
const titles = (l) => l.map((i) => i.title).sort();
console.log('boss  ', titles(boss));
console.log('setter', titles(setter));
console.log('closer', titles(closer));

assert.ok(boss.some((i) => i.title === 'New appointment'), 'manager hears about the booking');
assert.ok(!boss.some((i) => i.title.startsWith('New times')), 'publisher is not told about their own day');
assert.ok(setter.some((i) => i.title.startsWith('New times')), 'setter inbox gets new times even with the push off');
assert.ok(!setter.some((i) => i.title === 'New appointment'), 'setter is not told about their own booking');
assert.ok(closer.some((i) => i.title === 'New appointment'), 'closer hears about the booking');
assert.ok(closer.some((i) => i.title.startsWith('You are closing')), 'closer hears they were assigned');
assert.ok(setter.some((i) => i.title === 'Sold!'), 'setter hears it sold');
assert.ok(setter.some((i) => i.title === 'You are now a Closer'), 'role change reaches the member');
assert.equal(setter.find((i) => i.title === 'Sold!').data.apptId, 'A', 'tap routes to the appointment');
console.log('SMOKE OK');
