// Loads the copy made by pull-live.mjs into the LOCAL emulators (wiping them
// first) and makes an emulator-only sign-in for each person on the team.
//
//   node tool/emulators/load-live.mjs [folder]      (emulators must be running;
//                                                    stop the Functions emulator first,
//                                                    or its triggers fire on every document)
//
// The emulator hosts are set below before the admin SDK loads, so this script
// cannot reach the live project.
import { createRequire } from 'node:module';
import { createReadStream, readFileSync } from 'node:fs';
import { createInterface } from 'node:readline';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { PASSWORD } from './password.mjs';

process.env.FIRESTORE_EMULATOR_HOST = '127.0.0.1:8080';
process.env.FIREBASE_AUTH_EMULATOR_HOST = '127.0.0.1:9099';
process.env.GCLOUD_PROJECT = 'your-project-id';
for (const [name, host] of [['Firestore', process.env.FIRESTORE_EMULATOR_HOST], ['Auth', process.env.FIREBASE_AUTH_EMULATOR_HOST]]) {
  try {
    await fetch(`http://${host}/`);
  } catch {
    console.error(`The ${name} emulator is not running on ${host}. Start it first (README.md).`);
    process.exit(1);
  }
}
try {
  await fetch('http://127.0.0.1:5001/');
  console.error('The Functions emulator is running (port 5001). Stop it first: its triggers would fire on every document loaded.');
  process.exit(1);
} catch { /* good: not running */ }

const here = dirname(fileURLToPath(import.meta.url));
const dir = resolve(process.argv[2] || resolve(here, '../../../live-copy'));
const require = createRequire(new URL('../../functions/package.json', import.meta.url));
const admin = require('firebase-admin');
const { Timestamp, GeoPoint } = require('firebase-admin/firestore');
admin.initializeApp({ projectId: 'your-project-id' });
const db = admin.firestore();
const auth = admin.auth();

const DOCS = 'projects/your-project-id/databases/(default)/documents/';
/** A Firestore REST value as the admin SDK wants it. */
function val(v) {
  if ('stringValue' in v) return v.stringValue;
  if ('integerValue' in v) return Number(v.integerValue);
  if ('doubleValue' in v) return Number(v.doubleValue);
  if ('booleanValue' in v) return v.booleanValue;
  if ('nullValue' in v) return null;
  if ('timestampValue' in v) return Timestamp.fromDate(new Date(v.timestampValue));
  if ('mapValue' in v) return obj(v.mapValue.fields);
  if ('arrayValue' in v) return (v.arrayValue.values || []).map(val);
  if ('geoPointValue' in v) return new GeoPoint(v.geoPointValue.latitude || 0, v.geoPointValue.longitude || 0);
  if ('referenceValue' in v) return db.doc(v.referenceValue.split('/documents/')[1] || v.referenceValue.replace(DOCS, ''));
  if ('bytesValue' in v) return Buffer.from(v.bytesValue, 'base64');
  return null;
}
const obj = (fields) => Object.fromEntries(Object.entries(fields || {}).map(([k, v]) => [k, val(v)]));

await fetch(`http://${process.env.FIRESTORE_EMULATOR_HOST}/emulator/v1/projects/your-project-id/databases/(default)/documents`, { method: 'DELETE' });
await fetch(`http://${process.env.FIREBASE_AUTH_EMULATOR_HOST}/emulator/v1/projects/your-project-id/accounts`, { method: 'DELETE' });

let n = 0, batch = db.batch(), inBatch = 0;
for await (const line of createInterface({ input: createReadStream(resolve(dir, 'firestore.jsonl')) })) {
  if (!line.trim()) continue;
  const { path, fields } = JSON.parse(line);
  batch.set(db.doc(path), obj(fields));
  n++;
  if (++inBatch >= 300) { await batch.commit(); batch = db.batch(); inBatch = 0; process.stdout.write(`\r${n} documents...`); }
}
if (inBatch) await batch.commit();

// A sign-in for each person, with their real uid so their jobs and hours line up.
const { people } = JSON.parse(readFileSync(resolve(dir, 'people.json'), 'utf8'));
const used = new Set();
// The local sign-ins start past the "we updated our terms" screen: whatever
// version the app asks for today (lib/legal.dart) is marked as agreed here,
// in the emulator only.
const terms = /const termsVersion = '([^']+)'/.exec(readFileSync(resolve(here, '../../lib/legal.dart'), 'utf8'))?.[1];
console.log(`\rLoaded ${n} documents into the emulators. Sign in as one of (password: PASSWORD in tool/emulators/password.mjs):`);
for (const p of people.filter((x) => x.active).sort((a, b) => a.name.localeCompare(b.name))) {
  let slug = (p.name || p.uid).toLowerCase().replace(/[^a-z0-9]+/g, '.').replace(/^\.|\.$/g, '') || p.uid.slice(0, 6).toLowerCase();
  while (used.has(slug)) slug += '2';
  used.add(slug);
  const email = `${slug}@porchlight.test`;
  await auth.createUser({ uid: p.uid, email, password: PASSWORD, emailVerified: true, displayName: p.name });
  if (terms) await db.doc(`users/${p.uid}`).set({ termsVersion: terms }, { merge: true });
  console.log(`  ${email.padEnd(34)} ${p.role}`);
}
process.exit(0);
