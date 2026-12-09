// Storage rules for receipts: who can open a receipt someone uploaded.
// Run from this folder:  npm test   (needs Java 11+; starts the firestore + storage emulators)
import { readFileSync } from 'node:fs';
import { after, before, describe, test } from 'node:test';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';
import { doc, setDoc, Timestamp } from 'firebase/firestore';
import { deleteObject, getBytes, listAll, ref, uploadBytes } from 'firebase/storage';

const ORG = 'org1';
let env;

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-porchlight',
    firestore: { rules: readFileSync('../firestore.rules', 'utf8'), host: (process.env.FIRESTORE_EMULATOR_HOST || '127.0.0.1:8080').split(':')[0], port: Number((process.env.FIRESTORE_EMULATOR_HOST || '127.0.0.1:8080').split(':')[1]) },
    storage: { rules: readFileSync('../storage.rules', 'utf8'), host: (process.env.FIREBASE_STORAGE_EMULATOR_HOST || '127.0.0.1:9199').split(':')[0], port: Number((process.env.FIREBASE_STORAGE_EMULATOR_HOST || '127.0.0.1:9199').split(':')[1]) },
  });
  await env.withSecurityRulesDisabled(async (ctx) => {
    const f = ctx.firestore();
    await setDoc(doc(f, `orgs/${ORG}`), { name: 'Co', ownerUid: 'boss', joinCode: 'ABCD', createdAt: Timestamp.now() });
    const m = (role) => ({ role, roles: [], name: role, active: true, joinedAt: Timestamp.now() });
    for (const [uid, role] of [['boss', 'owner'], ['mgr', 'manager'], ['bk', 'bookkeeper'], ['inst', 'installer'], ['inst2', 'installer'], ['closer', 'closer']]) {
      await setDoc(doc(f, `orgs/${ORG}/members/${uid}`), m(role));
    }
  });
});
after(async () => env.cleanup());

const st = (uid) => env.authenticatedContext(uid).storage();
const path = `orgs/${ORG}/receipts/inst/hd.jpg`;
const jpg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);

describe('receipts', () => {
  test('the person uploads to their own folder only', async () => {
    await assertSucceeds(uploadBytes(ref(st('inst'), path), jpg, { contentType: 'image/jpeg' }));
    await assertFails(uploadBytes(ref(st('inst2'), path.replace('/inst/', '/inst/x')), jpg, { contentType: 'image/jpeg' }));
    await assertFails(uploadBytes(ref(st('inst2'), `orgs/${ORG}/receipts/inst/other.jpg`), jpg, { contentType: 'image/jpeg' }));
  });

  test('the person, the owner, managers and the bookkeeper open it; other crew cannot', async () => {
    for (const uid of ['inst', 'boss', 'mgr', 'bk']) await assertSucceeds(getBytes(ref(st(uid), path)));
    await assertFails(getBytes(ref(st('inst2'), path)));
  });
});

describe('customer and quote photos', () => {
  const pic = (uid, by) => ({ contentType: 'image/jpeg', customMetadata: by === undefined ? undefined : { by } });
  test('uploads name only the uploader; others cannot remove them; sales can', async () => {
    const p = (n) => `orgs/${ORG}/customerPhotos/c1/${n}.jpg`;
    await assertFails(uploadBytes(ref(st('inst'), p('a')), jpg, pic('inst', 'someoneElse')));
    await assertSucceeds(uploadBytes(ref(st('inst'), p('a')), jpg, pic('inst', 'inst')));
    await assertSucceeds(uploadBytes(ref(st('inst'), p('old')), jpg, pic('inst')));
    await assertFails(uploadBytes(ref(st('inst'), p('svg')), jpg, { contentType: 'image/svg+xml', customMetadata: { by: 'inst' } }));
    await assertSucceeds(getBytes(ref(st('inst2'), p('a'))));
    await assertFails(uploadBytes(ref(st('inst2'), p('a')), jpg, pic('inst2', 'inst2')));
    await assertFails(listAll(ref(st('inst2'), `orgs/${ORG}/customerPhotos/c1`)));
    await assertSucceeds(listAll(ref(st('closer'), `orgs/${ORG}/customerPhotos/c1`)));
    await assertFails(deleteObject(ref(st('inst2'), p('a'))));
    await assertFails(deleteObject(ref(st('inst'), p('old'))));
    await assertSucceeds(deleteObject(ref(st('inst'), p('a'))));
    await assertSucceeds(deleteObject(ref(st('closer'), p('old'))));
  });
  test('door photos: added by anyone on the team, never overwritten by them', async () => {
    const p = `orgs/${ORG}/houses/h1/door.jpg`;
    await assertSucceeds(uploadBytes(ref(st('inst'), p), jpg, pic('inst', 'inst')));
    await assertFails(uploadBytes(ref(st('inst2'), p), jpg, pic('inst2', 'inst2')));
    await assertSucceeds(uploadBytes(ref(st('mgr'), p), jpg, pic('mgr', 'mgr')));
  });
});
