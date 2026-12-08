// Emulator smoke test for the company calendar. Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-companycal.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';
process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { rebuildCalendar, companyCalendar } = await import('./index.js');
const db = getFirestore();
const org = 'cc';
const H = 3600000, t0 = Date.now() + 24 * H;
await db.doc(`orgs/${org}/members/inst`).set({ name: 'Ian', role: 'installer', active: true });
await db.doc(`orgs/${org}/appointments/a1`).set({ startAt: Timestamp.fromMillis(t0), endAt: Timestamp.fromMillis(t0 + H), customer: 'Ross Oliver', address: '44 Oak Ln', phone: '8015550100', notes: 'secret', status: 'booked', setterName: 'Sam', closerName: '' });
await db.doc(`orgs/${org}/appointments/a2`).set({ startAt: Timestamp.fromMillis(t0), endAt: Timestamp.fromMillis(t0 + H), customer: 'Gone', status: 'cancelled' });
await db.doc(`orgs/${org}/jobs/j1`).set({ startAt: Timestamp.fromMillis(t0 + 48 * H), hours: 5, customerName: 'Pat Lee', address: '9 Elm', phone: '1', kind: 'install', status: 'scheduled', crewNames: ['Ian'] });
await db.doc(`orgs/${org}/calendar/appt-stale`).set({ start: Timestamp.fromMillis(t0), title: 'old' });
// Anyone on the team can make sure it exists; the first call builds it.
const call = (uid, data) => companyCalendar.run({ auth: { uid, token: {} }, data: { org, ...data } });
assert.deepEqual((await call('inst', { op: 'ensure' })).count, 2);
assert.equal((await call('inst', { op: 'ensure' })).built, false, 'only once');
await assert.rejects(call('inst', { op: 'rebuild' }), /Managers/);
const a = (await db.doc(`orgs/${org}/calendar/appt-a1`).get()).data();
assert.equal(a.kind, 'appointment');
assert.equal(a.title, 'Ross Oliver');
assert.ok(!('phone' in a) && !('notes' in a), 'no private details');
assert.deepEqual(a.people, ['Set by Sam', 'No closer yet']);
assert.ok(!(await db.doc(`orgs/${org}/calendar/appt-a2`).get()).exists, 'cancelled: not shown');
assert.ok(!(await db.doc(`orgs/${org}/calendar/appt-stale`).get()).exists, 'stale removed');
const j = (await db.doc(`orgs/${org}/calendar/job-j1`).get()).data();
assert.equal(j.kind, 'install');
assert.equal(j.end.toMillis() - j.start.toMillis(), 5 * H);
assert.deepEqual(j.people, ['Crew: Ian']);
assert.equal(await rebuildCalendar(org), 2);
console.log('smoke-companycal: all good');
process.exit(0);
