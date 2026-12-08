// Emulator smoke test: team emails are for managers only.
//   firebase emulators:exec --only firestore,auth --project demo-porchlight "node smoke-teamemails.mjs"
import assert from 'node:assert/strict';
import { getFirestore } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const fns = await import('./index.js');
const db = getFirestore();
const org = 'te';
const call = (uid) => fns.teamEmails.run({ auth: { uid, token: {} }, data: { org } });

await db.doc(`orgs/${org}/members/boss`).set({ name: 'Boss', role: 'owner', active: true });
await db.doc(`orgs/${org}/members/mgr`).set({ name: 'Mia', role: 'setter', roles: ['manager'], active: true });
await db.doc(`orgs/${org}/members/rep`).set({ name: 'Rex', role: 'setter', active: true });
await db.doc(`orgs/${org}/members/mkt`).set({ name: 'Max', role: 'marketing', active: true });
await db.doc('users/boss').set({ email: 'boss@x.com' });
await db.doc('users/rep').set({ email: 'rex@x.com' });

const r = await call('boss');
assert.equal(r.emails.boss, 'boss@x.com');
assert.equal(r.emails.rep, 'rex@x.com');
assert.equal(r.emails.mkt, undefined, 'no email on file: left out');
assert.equal((await call('mgr')).emails.rep, 'rex@x.com', 'a manager (extra role) sees them');
await assert.rejects(call('rep'), /Only managers/);
await assert.rejects(call('mkt'), /Only managers/, 'marketing runs the CRM, not the team');
await assert.rejects(call('stranger'), /Not on this team/);

console.log('team emails smoke: ok');
process.exit(0);
