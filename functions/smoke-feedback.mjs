// Emulator smoke test for Account > Send feedback.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-feedback.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { feedback } = await import('./index.js');
const db = getFirestore();

await db.doc('orgs/acme').set({ name: 'Acme Gutters', ownerUid: 'boss', createdAt: Timestamp.now() });
await db.doc('orgs/acme/members/boss').set({ name: 'Boss', role: 'owner', active: true });
await db.doc('private/email').set({ user: 'platform@example.com', pass: 'x', transport: 'json' }, { merge: true });

const as = (uid, data, email = `${uid}@example.com`) => ({ auth: { uid, token: { email } }, data });
const fail = async (p, code) => {
  try { await p; } catch (e) { assert.equal(e.code, code, e.message); return; }
  assert.fail(`expected ${code}`);
};

await fail(feedback.run({ data: { text: 'hello there' } }), 'unauthenticated');
await fail(feedback.run(as('boss', { text: ' ' })), 'invalid-argument');

assert.deepEqual(await feedback.run(as('boss', { org: 'acme', kind: 'idea', text: 'Dark mode please', app: '1.0.36', platform: 'web' })), { ok: true });
let rows = (await db.collection('feedback').where('uid', '==', 'boss').get()).docs.map((d) => d.data());
assert.equal(rows.length, 1);
assert.equal(rows[0].orgName, 'Acme Gutters');
assert.equal(rows[0].role, 'owner');
assert.equal(rows[0].kind, 'idea');

// Someone naming a company they are not in: saved without it.
await feedback.run(as('stranger', { org: 'acme', kind: 'weird', text: 'Hi from outside' }));
rows = (await db.collection('feedback').where('uid', '==', 'stranger').get()).docs.map((d) => d.data());
assert.equal(rows[0].org, '');
assert.equal(rows[0].orgName, '');
assert.equal(rows[0].kind, 'other');

// Ten a day each.
for (let i = 0; i < 9; i++) await feedback.run(as('boss', { text: `note ${i}` }));
await fail(feedback.run(as('boss', { text: 'one too many' })), 'resource-exhausted');

console.log('feedback smoke: OK');
process.exit(0);
