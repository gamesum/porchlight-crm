// Emulator smoke test for the calendar feed (Google Calendar "From URL").
// Run from functions/:
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-calendar.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { calendarFeedFor } = await import('./index.js');
const db = getFirestore();

const org = 'o1';
const now = Date.now();
const at = (h) => Timestamp.fromMillis(now + h * 3600000);
const day = (h) => new Date(now + h * 3600000).toISOString().slice(0, 10);
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss' });
await db.doc(`orgs/${org}/members/boss`).set({ name: 'Sam', role: 'owner', active: true });
await db.doc(`orgs/${org}/members/setter`).set({ name: 'Sam', role: 'setter', active: true });
await db.doc(`orgs/${org}/members/inst`).set({ name: 'Ian', role: 'installer', active: true });
await db.doc(`orgs/${org}/members/gone`).set({ name: 'Gone', role: 'setter', active: false });
await db.doc(`orgs/${org}/appointments/a1`).set({
  date: day(24), startAt: at(24), endAt: at(24.75), status: 'booked', setterId: 'setter', setterName: 'Sam', closerId: '', closerName: '',
  customer: 'Pat Jones', phone: '(801) 555-0101', address: '1 Main St, Springfield', notes: 'Two-story, side gate; dog', deciders: 'yes',
});
await db.doc(`orgs/${org}/appointments/a2`).set({
  date: day(48), startAt: at(48), endAt: at(48.75), status: 'cancelled', setterId: 'setter', customer: 'Cancelled Carl',
});
await db.doc(`orgs/${org}/appointments/a3`).set({
  date: day(30), startAt: at(30), endAt: at(30.75), status: 'booked', setterId: 'other', customer: 'Someone Else',
});
await db.doc(`orgs/${org}/jobs/j1`).set({ customerName: 'Pat Jones', startAt: at(72), hours: 3, crew: ['inst'], crewNames: ['Ian'], status: 'scheduled', kind: 'install', address: '1 Main St' });
await db.doc(`orgs/${org}/customers/c1`).set({ first: 'Lee', last: 'Ray', stage: 'quoted', nextStep: 'Call about the quote', followUpAt: at(5), ownerId: 'setter', assignedTo: '' });
await db.doc(`orgs/${org}/customers/c2`).set({ first: 'Lost', stage: 'lost', nextStep: 'x', followUpAt: at(5), ownerId: 'setter' });

const boss = await calendarFeedFor(org, 'boss', now);
assert.ok(boss.startsWith('BEGIN:VCALENDAR\r\n'));
assert.ok(boss.includes('X-WR-CALNAME:Porchlight · Your Company'));
assert.ok(boss.includes('SUMMARY:Appt: Pat Jones'));
assert.ok(boss.includes('SUMMARY:Appt: Someone Else'), 'the owner sees every appointment');
assert.ok(!boss.includes('Cancelled Carl'), 'cancelled ones are left off');
assert.ok(boss.includes('SUMMARY:Install: Pat Jones'));
assert.ok(boss.includes('Two-story\\, side gate\\; dog'), 'commas and semicolons escaped');
assert.ok(!boss.includes('Follow up: Lee'), "someone else's follow-up");
for (const line of boss.split('\r\n')) assert.ok(line.length <= 75, `folded: ${line}`);

const setter = await calendarFeedFor(org, 'setter', now);
assert.ok(setter.includes('Appt: Pat Jones'));
// The whole company's schedule for everyone; others' phone numbers stay private.
assert.ok(setter.includes('Someone Else'), 'a setter sees every appointment');
assert.ok(setter.includes('Install: Pat Jones'), 'and the installs');
assert.ok(setter.includes('SUMMARY:Follow up: Lee Ray: Call about the quote'));
assert.ok(!setter.includes('Follow up: Lost'));

const inst = await calendarFeedFor(org, 'inst', now);
assert.ok(inst.includes('Install: Pat Jones') && inst.includes('Appt:'), 'installers see appointments too');
assert.ok(!inst.includes('Phone: '), 'but no customer phone numbers on appointments they are not on');
assert.equal(await calendarFeedFor(org, 'gone', now), null, 'nobody off the team');
console.log('calendar smoke: ok');
process.exit(0);
