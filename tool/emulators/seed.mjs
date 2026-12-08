// Fills the LOCAL Firebase emulators with a made-up company and crew, so the
// crew levels (Trainee / Installer / Team Lead) can be walked without
// touching live data. See README.md in this folder.
//
//   node tool/emulators/seed.mjs            (emulators must be running)
//
// Everything here is fake. The emulator hosts are set below before the admin
// SDK loads, so this script cannot reach the live project.
import { createRequire } from 'node:module';
import { deflateSync } from 'node:zlib';
import { PASSWORD } from './password.mjs';

process.env.FIRESTORE_EMULATOR_HOST = '127.0.0.1:8080';
process.env.FIREBASE_AUTH_EMULATOR_HOST = '127.0.0.1:9099';
process.env.GCLOUD_PROJECT = 'your-project-id';

const require = createRequire(new URL('../../functions/package.json', import.meta.url));
const admin = require('firebase-admin');
const { Timestamp } = require('firebase-admin/firestore');

// Refuse to run unless the emulators answer: a typo must never seed production.
for (const [name, host] of [['Firestore', process.env.FIRESTORE_EMULATOR_HOST], ['Auth', process.env.FIREBASE_AUTH_EMULATOR_HOST]]) {
  try {
    await fetch(`http://${host}/`);
  } catch {
    console.error(`The ${name} emulator is not running on ${host}. Start it first (README.md).`);
    process.exit(1);
  }
}

admin.initializeApp({ projectId: 'your-project-id' });
const db = admin.firestore();
const auth = admin.auth();

const ORG = 'demo-org';
const PEOPLE = [
  { uid: 'boss', first: 'Morgan', last: 'Manager', role: 'manager', roles: ['installer'], level: null },
  { uid: 'lead', first: 'Austin', last: 'Lead', role: 'installer', roles: [], level: 'lead' },
  { uid: 'inst', first: 'Jacob', last: 'Installer', role: 'installer', roles: [], level: 'installer' },
  { uid: 'trainee', first: 'Emma', last: 'Trainee', role: 'installer', roles: [], level: 'trainee' },
];
const email = (p) => `${p.uid}@porchlight.test`;
const name = (p) => `${p.first} ${p.last}`;
const P = (path) => `orgs/${ORG}/${path}`;
const now = Date.now();
const ago = (min) => Timestamp.fromMillis(now - min * 60000);
const at = (days, hour) => {
  const d = new Date(now);
  d.setDate(d.getDate() + days);
  d.setHours(hour, 0, 0, 0);
  return Timestamp.fromDate(d);
};

// A plain picture of a house front (PNG), so the crew plan has a photo to mark up.
function housePng(w = 480, h = 360) {
  const row = w * 3 + 1, raw = Buffer.alloc(row * h);
  const put = (x, y, r, g, b) => { const i = y * row + 1 + x * 3; raw[i] = r; raw[i + 1] = g; raw[i + 2] = b; };
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      let c = y < h * 0.72 ? [191, 219, 247] : [134, 170, 120];
      const roofTop = h * 0.2, eave = h * 0.42, half = w * 0.36, mid = w / 2;
      if (y >= roofTop && y < eave && Math.abs(x - mid) < half * ((y - roofTop) / (eave - roofTop)) + 12) c = [92, 84, 80];
      if (y >= eave && y < h * 0.72 && Math.abs(x - mid) < half) c = [226, 214, 196];
      if (y >= h * 0.5 && y < h * 0.72 && Math.abs(x - mid) < 22) c = [120, 78, 52];
      if (y >= h * 0.48 && y < h * 0.6 && (Math.abs(x - mid + 90) < 28 || Math.abs(x - mid - 90) < 28)) c = [250, 250, 240];
      put(x, y, ...c);
    }
  }
  const crcTable = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc = (buf) => { let c = 0xffffffff; for (const b of buf) c = crcTable[(c ^ b) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (type, data) => {
    const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
    const td = Buffer.concat([Buffer.from(type), data]);
    const c = Buffer.alloc(4); c.writeUInt32BE(crc(td));
    return Buffer.concat([len, td, c]);
  };
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 2;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ihdr), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}

async function wipe() {
  await fetch(`http://${process.env.FIRESTORE_EMULATOR_HOST}/emulator/v1/projects/your-project-id/databases/(default)/documents`, { method: 'DELETE' });
  await fetch(`http://${process.env.FIREBASE_AUTH_EMULATOR_HOST}/emulator/v1/projects/your-project-id/accounts`, { method: 'DELETE' });
}

const job = (id, over) => ({
  id, customerId: 'c1', customerName: 'Johnson', quoteId: '', address: '1 Example St, Springfield', phone: '8015550100',
  notes: 'Dog in the back yard: keep the gate shut.', startAt: at(0, 8), hours: 6, status: 'scheduled', doneAt: null,
  startedAt: null, startedBy: '', kind: 'install', seasonal: false, season: 0, stop: 0, lat: 40.3916, lng: -111.8508,
  crew: ['lead', 'inst', 'trainee'], crewNames: ['Austin Lead', 'Jacob Installer', 'Emma Trainee'], leadId: 'lead', leadName: 'Austin Lead',
  updatedBy: 'boss', updatedAt: Timestamp.now(), createdAt: Timestamp.now(), ...over,
});

async function seed() {
  await wipe();
  for (const p of PEOPLE) {
    await auth.createUser({ uid: p.uid, email: email(p), password: PASSWORD, emailVerified: true, displayName: name(p) });
    await db.doc(`users/${p.uid}`).set({
      orgId: ORG, displayName: name(p), first: p.first, last: p.last, email: email(p), phone: '8015550101',
      termsVersion: '2026-10-08', updatedAt: Timestamp.now(),
    });
    await db.doc(P(`members/${p.uid}`)).set({ role: p.role, roles: p.roles, name: name(p), active: true, joinedAt: Timestamp.now() });
    if (p.level) await db.doc(P(`crewLevels/${p.uid}`)).set({ uid: p.uid, level: p.level, updatedBy: 'boss', updatedAt: Timestamp.now() });
  }
  await db.doc(`orgs/${ORG}`).set({ name: 'Example Lighting (test)', ownerUid: 'boss', joinCode: 'TEST', createdAt: Timestamp.now() });
  // Every paid section is open for the test company (billing/plan, see lib/billing.dart).
  await db.doc(P('billing/plan')).set({ all: true, hosted: true });

  const customers = [
    ['c1', 'Pat', 'Johnson', '1 Example St'], ['c2', 'Sam', 'Rivera', '22 Sample Ave'],
    ['c3', 'Lee', 'Nguyen', '303 Demo Dr'], ['c4', 'Kit', 'Oliver', '44 Mock Ln'],
  ];
  for (const [id, first, last, address] of customers) {
    await db.doc(P(`customers/${id}`)).set({
      id, first, last, phone: '8015550100', email: '', address, city: 'Springfield', notes: '', source: 'door', stage: 'sold',
      ownerId: 'boss', tags: [], lat: 40.3916, lng: -111.8508, createdAt: Timestamp.now(), updatedAt: Timestamp.now(), updatedBy: 'boss',
    });
  }
  await db.doc(P('handoffs/c1')).set({
    status: 'done', runs: [], controller: null, controllerNote: 'Garage, by the panel.', feet: 142, skipReason: '',
    notes: 'Front and both sides, no back. Customer wants warm white as the default.', by: 'boss', byName: 'Morgan Manager', at: Timestamp.now(),
  });
  await db.doc(P('customers/c1/photos/p1')).set({
    url: `data:image/png;base64,${housePng().toString('base64')}`, path: '', note: 'Front of the house', by: 'boss', byName: 'Morgan Manager', at: Timestamp.now(),
  });

  // Today: a full crew with Austin as lead (the main job to walk).
  await db.doc(P('jobs/j-today')).set(job('j-today'));
  // Tomorrow: nobody picked as lead.
  await db.doc(P('jobs/j-nolead')).set(job('j-nolead', {
    customerId: 'c2', customerName: 'Rivera', address: '22 Sample Ave, Springfield', startAt: at(1, 9), hours: 4, notes: '',
    crew: ['inst', 'trainee'], crewNames: ['Jacob Installer', 'Emma Trainee'], leadId: '', leadName: '',
  }));
  // Later this week: Jacob (an Installer, not a Team Lead) leads with the trainee.
  await db.doc(P('jobs/j-jacob')).set(job('j-jacob', {
    customerId: 'c3', customerName: 'Nguyen', address: '303 Demo Dr, Springfield', startAt: at(2, 8), hours: 5, notes: '',
    crew: ['inst', 'trainee'], crewNames: ['Jacob Installer', 'Emma Trainee'], leadId: 'inst', leadName: 'Jacob Installer',
  }));
  // A take-down Austin leads.
  await db.doc(P('jobs/j-down')).set(job('j-down', {
    customerId: 'c4', customerName: 'Oliver', address: '44 Mock Ln, Springfield', startAt: at(3, 10), hours: 2, kind: 'takedown', notes: '',
    crew: ['lead', 'inst'], crewNames: ['Austin Lead', 'Jacob Installer'],
  }));

  // On the clock on today's job.
  for (const [uid, min] of [['lead', 245], ['inst', 237], ['trainee', 215]]) {
    const start = ago(min);
    await db.doc(P(`sessions/${uid}_${start.toMillis()}`)).set({ repId: uid, start, end: null, doors: 0, jobId: 'j-today', jobName: 'Johnson' });
  }
  // One ladder task already signed, so "My ladder" is not empty.
  await db.doc(P('ladder/trainee')).set({
    uid: 'trainee', tasks: { trainee_1_safety_and_ladders: { by: 'boss', byName: 'Morgan Manager', at: ago(60 * 24 * 9) } },
    updatedBy: 'boss', updatedAt: Timestamp.now(),
  });
  await extras();
  console.log('Seeded the emulators. Sign in as one of:');
  for (const p of PEOPLE) console.log(`  ${email(p).padEnd(28)} ${p.level ?? 'manager'}`);
  console.log('The password is PASSWORD in tool/emulators/password.mjs.');
}

// Something waiting in the manager's Crew review: one time flag and one
// proposed ladder sign-off, both from Austin on the take-down he leads.
async function extras() {
  const start = ago(60 * 26);
  const sid = `inst_${start.toMillis()}`;
  await db.doc(P(`sessions/${sid}`)).set({ repId: 'inst', start, end: ago(60 * 24), doors: 0, jobId: 'j-down', jobName: 'Oliver' });
  await db.doc(P('shiftFlags/f1')).set({
    sessionId: sid, jobId: 'j-down', jobName: 'Oliver', repId: 'inst', repName: 'Jacob Installer',
    shift: 'Clocked in two hours on a one-hour visit', note: 'We left at 3. He forgot to clock out until 4.',
    status: 'open', by: 'lead', byName: 'Austin Lead', at: ago(60 * 23),
  });
  await db.doc(P('ladderProposals/p1')).set({
    uid: 'trainee', name: 'Emma Trainee', taskId: 'trainee_1_loading_out', taskLabel: 'Loading out: Loads the truck from the tool checklist.',
    jobId: 'j-down', jobName: 'Oliver', note: 'Loaded the whole truck from the list without help.',
    by: 'lead', byName: 'Austin Lead', at: ago(60 * 22), status: 'open',
  });
}

if (process.argv.includes('--extras-only')) {
  await extras();
  process.exit(0);
}
await seed();
process.exit(0);
