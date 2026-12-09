// Firestore rules tests for the calendar, accounts and notifications.
// Run from this folder:  npm test   (needs Java 11+ on PATH for the emulator)
import { readFileSync } from 'node:fs';
import { after, before, beforeEach, describe, test } from 'node:test';
import {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} from '@firebase/rules-unit-testing';
import {
  addDoc,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  collection,
  query,
  where,
  serverTimestamp,
  setDoc,
  Timestamp,
  updateDoc,
  writeBatch,
} from 'firebase/firestore';

const ORG = 'org1';
const DATE = '2030-06-01';
let env;

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-porchlight',
    firestore: { rules: readFileSync('../firestore.rules', 'utf8'), host: (process.env.FIRESTORE_EMULATOR_HOST || '127.0.0.1:8080').split(':')[0], port: Number((process.env.FIRESTORE_EMULATOR_HOST || '127.0.0.1:8080').split(':')[1]) },
  });
});
after(async () => env.cleanup());

const db = (uid) => env.authenticatedContext(uid, { email: `${uid}@x.com`, email_verified: true }).firestore();
// Signed up with an address nobody has confirmed.
const dbUnverified = (uid, email) => env.authenticatedContext(uid, { email, email_verified: false }).firestore();

const day = (over = {}) => ({
  date: DATE,
  start: 600,
  last: 1140,
  step: 45,
  seats: 1,
  closed: [645],
  published: true,
  publishedAt: null,
  updatedBy: 'boss',
  updatedAt: serverTimestamp(),
  ...over,
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const f = ctx.firestore();
    await setDoc(doc(f, `orgs/${ORG}`), {
      name: 'Co', ownerUid: 'boss', joinCode: 'ABCD', createdAt: Timestamp.now(),
    });
    const m = (role, active = true) => ({ role, name: role, active, joinedAt: Timestamp.now() });
    await setDoc(doc(f, `orgs/${ORG}/billing/plan`), { all: true });
    await setDoc(doc(f, `orgs/${ORG}/members/boss`), m('owner'));
    await setDoc(doc(f, `orgs/${ORG}/members/setter`), m('setter'));
    await setDoc(doc(f, `orgs/${ORG}/members/setter2`), m('setter'));
    await setDoc(doc(f, `orgs/${ORG}/members/closer`), m('closer'));
    await setDoc(doc(f, `orgs/${ORG}/members/mkt`), m('marketing'));
    await setDoc(doc(f, `orgs/${ORG}/days/${DATE}`), { ...day(), updatedAt: Timestamp.now() });
    await setDoc(doc(f, `orgs/${ORG}/days/2030-06-02`), {
      ...day({ date: '2030-06-02', published: false }), updatedAt: Timestamp.now(),
    });
  });
});

/** The app's booking write: slot lock + appointment in one batch. */
function book(f, uid, { slot = 600, seat = 0, date = DATE, id = `a_${uid}_${slot}_${seat}` } = {}) {
  const b = writeBatch(f);
  b.set(doc(f, `orgs/${ORG}/slots/${date}_${slot}_${seat}`), {
    date, slot, seat, setterId: uid, setterName: uid, apptId: id, createdAt: serverTimestamp(),
  });
  const start = new Date(2030, 5, 1, Math.floor(slot / 60), slot % 60);
  b.set(doc(f, `orgs/${ORG}/appointments/${id}`), {
    date, slot, seat,
    startAt: Timestamp.fromDate(start),
    endAt: Timestamp.fromDate(new Date(start.getTime() + 45 * 60000)),
    label: 'Sat', setterId: uid, setterName: uid, closerId: '', closerName: '',
    houseId: 'h1', customer: 'Pat', phone: '801', address: '1 Main', notes: '', deciders: '',
    lat: 40.7, lng: -111.9, status: 'booked',
    createdAt: serverTimestamp(), updatedAt: serverTimestamp(), updatedBy: uid,
  });
  return b.commit();
}

describe('days', () => {
  test('a setter reads a published day but not a draft', async () => {
    await assertSucceeds(getDoc(doc(db('setter'), `orgs/${ORG}/days/${DATE}`)));
    await assertFails(getDoc(doc(db('setter'), `orgs/${ORG}/days/2030-06-02`)));
  });
  test('a setter query must ask for published days only', async () => {
    const c = collection(db('setter'), `orgs/${ORG}/days`);
    await assertFails(getDocs(query(c, where('date', '>=', '2030-01-01'))));
    await assertSucceeds(getDocs(query(c, where('published', '==', true), where('date', '>=', '2030-01-01'))));
  });
  test('the manager reads drafts and writes days; a setter cannot', async () => {
    await assertSucceeds(getDoc(doc(db('boss'), `orgs/${ORG}/days/2030-06-02`)));
    await assertSucceeds(setDoc(doc(db('boss'), `orgs/${ORG}/days/2030-06-03`), day({ date: '2030-06-03' })));
    await assertFails(setDoc(doc(db('setter'), `orgs/${ORG}/days/2030-06-04`),
      day({ date: '2030-06-04', updatedBy: 'setter' })));
  });
  test('bad hours are refused', async () => {
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/days/2030-06-05`),
      day({ date: '2030-06-05', last: 500 })));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/days/2030-06-05`),
      day({ date: '2030-06-06' })));
  });
});

describe('booking', () => {
  test('a setter books an open block', async () => {
    await assertSucceeds(book(db('setter'), 'setter'));
  });
  test('the same seat cannot be booked twice', async () => {
    await assertSucceeds(book(db('setter'), 'setter'));
    await assertFails(book(db('setter2'), 'setter2'));
  });
  test('no seat beyond capacity, no closed block, no off-grid time', async () => {
    await assertFails(book(db('setter'), 'setter', { seat: 1 }));
    await assertFails(book(db('setter'), 'setter', { slot: 645 }));
    await assertFails(book(db('setter'), 'setter', { slot: 610 }));
    await assertFails(book(db('setter'), 'setter', { slot: 1185 }));
  });
  test('a draft day cannot be booked', async () => {
    await assertFails(book(db('setter'), 'setter', { date: '2030-06-02' }));
  });
  test('an appointment cannot be created without its slot', async () => {
    const f = db('setter');
    const b = writeBatch(f);
    b.set(doc(f, `orgs/${ORG}/appointments/lonely`), {
      date: DATE, slot: 690, seat: 0, startAt: Timestamp.now(),
      endAt: Timestamp.fromMillis(Date.now() + 1000), setterId: 'setter', setterName: 's',
      closerId: '', closerName: '', status: 'booked',
      createdAt: serverTimestamp(), updatedAt: serverTimestamp(), updatedBy: 'setter',
    });
    await assertFails(b.commit());
  });
  test('you cannot book under someone else\'s name', async () => {
    await assertFails(book(db('setter'), 'setter2'));
  });
});

describe('appointments', () => {
  beforeEach(async () => { await book(db('setter'), 'setter', { id: 'A' }); });

  test('only the booker, closers and managers read it', async () => {
    await assertSucceeds(getDoc(doc(db('setter'), `orgs/${ORG}/appointments/A`)));
    await assertSucceeds(getDoc(doc(db('closer'), `orgs/${ORG}/appointments/A`)));
    await assertSucceeds(getDoc(doc(db('boss'), `orgs/${ORG}/appointments/A`)));
    await assertFails(getDoc(doc(db('setter2'), `orgs/${ORG}/appointments/A`)));
  });
  test('a setter lists only their own', async () => {
    const c = collection(db('setter'), `orgs/${ORG}/appointments`);
    await assertFails(getDocs(query(c, where('date', '>=', '2030-01-01'))));
    await assertSucceeds(getDocs(query(c, where('setterId', '==', 'setter'), where('date', '>=', '2030-01-01'))));
  });
  test('the booker cancels and frees the seat', async () => {
    const f = db('setter');
    const b = writeBatch(f);
    b.update(doc(f, `orgs/${ORG}/appointments/A`), {
      status: 'cancelled', updatedAt: serverTimestamp(), updatedBy: 'setter',
    });
    b.delete(doc(f, `orgs/${ORG}/slots/${DATE}_600_0`));
    await assertSucceeds(b.commit());
  });
  test('the booker cannot mark it sold or move it', async () => {
    const r = doc(db('setter'), `orgs/${ORG}/appointments/A`);
    await assertFails(updateDoc(r, { status: 'sold', updatedAt: serverTimestamp(), updatedBy: 'setter' }));
    await assertFails(updateDoc(r, { slot: 690, updatedAt: serverTimestamp(), updatedBy: 'setter' }));
  });
  test('a closer takes it, records an outcome, and cannot cancel', async () => {
    const r = doc(db('closer'), `orgs/${ORG}/appointments/A`);
    const stamp = { updatedAt: serverTimestamp(), updatedBy: 'closer' };
    await assertFails(updateDoc(r, { status: 'sold', ...stamp })); // not theirs yet
    await assertSucceeds(updateDoc(r, { closerId: 'closer', closerName: 'c', ...stamp }));
    await assertSucceeds(updateDoc(r, { status: 'sold', ...stamp }));
    await assertFails(updateDoc(r, { status: 'cancelled', ...stamp }));
  });
  test('a closer cannot assign someone else', async () => {
    const r = doc(db('closer'), `orgs/${ORG}/appointments/A`);
    await assertFails(updateDoc(r, {
      closerId: 'setter2', closerName: 'x', updatedAt: serverTimestamp(), updatedBy: 'closer',
    }));
  });
  test('another setter cannot touch the slot lock', async () => {
    await assertFails(deleteDoc(doc(db('setter2'), `orgs/${ORG}/slots/${DATE}_600_0`)));
  });
});

describe('starting a company', () => {
  const newOrg = (uid) => ({ name: 'New Co', ownerUid: uid, joinCode: 'WXYZ', createdAt: serverTimestamp() });
  test('nobody can claim the install for a company they do not own', async () => {
    const f = db('stranger');
    const b = writeBatch(f);
    b.set(doc(f, 'instance/lock'), { orgId: ORG });
    await assertFails(b.commit());
    await assertFails(getDoc(doc(db('boss'), 'instance/lock')));
  });
  test('the first company claims the install with the same write', async () => {
    const f = db('stranger');
    const b = writeBatch(f);
    b.set(doc(f, 'orgs/neworg'), newOrg('stranger'));
    b.set(doc(f, 'instance/lock'), { orgId: 'neworg' });
    await assertSucceeds(b.commit());
    await assertFails(setDoc(doc(f, 'instance/lock'), { orgId: 'other' }));
    await assertFails(setDoc(doc(db('stranger2'), 'orgs/second'), newOrg('stranger2')));
    const g = db('stranger2'), b2 = writeBatch(g); b2.set(doc(g, 'orgs/second'), newOrg('stranger2')); b2.set(doc(g, 'instance/lock'), { orgId: 'second' }); await assertFails(b2.commit());
  });
});

describe('accounts', () => {
  test('a member renames themselves and sets a photo, but cannot promote themselves', async () => {
    const r = doc(db('setter'), `orgs/${ORG}/members/setter`);
    await assertSucceeds(updateDoc(r, { name: 'New Name', photoUrl: 'https://x/y.jpg' }));
    await assertFails(updateDoc(r, { role: 'manager' }));
    await assertFails(updateDoc(r, { name: 'x', active: true, role: 'closer' }));
  });
  test('a member can leave; the owner cannot while the org exists', async () => {
    await assertSucceeds(deleteDoc(doc(db('setter'), `orgs/${ORG}/members/setter`)));
    await assertFails(deleteDoc(doc(db('boss'), `orgs/${ORG}/members/boss`)));
  });
  test('only the owner sets the company name and logo', async () => {
    await assertSucceeds(updateDoc(doc(db('boss'), `orgs/${ORG}`), { name: 'Your Company', logoUrl: 'https://x/logo.png' }));
    await assertFails(updateDoc(doc(db('closer'), `orgs/${ORG}`), { logoUrl: 'https://x/other.png' }));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}`), { logoUrl: 'x'.repeat(1100) }));
    await assertSucceeds(updateDoc(doc(db('boss'), `orgs/${ORG}`),
      { brandPrimary: '#0F0F11', brandSecondary: '#F4EEDF', brandAccent: '#D4A43A' }));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}`), { brandAccent: 'red' }));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}`), { brandPrimary: '#0F0F11;}body{x' }));
  });
  test('the owner closes the org, then leaves', async () => {
    await assertFails(deleteDoc(doc(db('setter'), `orgs/${ORG}`)));
    await assertSucceeds(deleteDoc(doc(db('boss'), `orgs/${ORG}`)));
    await assertSucceeds(deleteDoc(doc(db('boss'), `orgs/${ORG}/members/boss`)));
  });
  test('profile with terms, photo and notification settings', async () => {
    const r = doc(db('setter'), 'users/setter');
    await assertSucceeds(setDoc(r, {
      first: 'A', last: 'B', termsVersion: '2026-09-25', termsAt: serverTimestamp(),
      photoUrl: 'https://x', notify: { schedule: false, team: true }, updatedAt: serverTimestamp(),
    }));
    await assertFails(setDoc(r, { notify: { spam: true }, updatedAt: serverTimestamp() }, { merge: true }));
    await assertFails(getDoc(doc(db('setter2'), 'users/setter')));
    await assertSucceeds(deleteDoc(r));
  });
  test('push tokens and inbox are private; inbox only marks read', async () => {
    await env.withSecurityRulesDisabled((ctx) =>
      setDoc(doc(ctx.firestore(), 'users/setter/inbox/i1'), { title: 't', body: 'b', read: false }));
    const mine = db('setter');
    await assertSucceeds(setDoc(doc(mine, 'users/setter/tokens/tok'), { platform: 'android', updatedAt: serverTimestamp() }));
    await assertFails(setDoc(doc(db('setter2'), 'users/setter/tokens/tok2'), { platform: 'android', updatedAt: serverTimestamp() }));
    await assertSucceeds(updateDoc(doc(mine, 'users/setter/inbox/i1'), { read: true }));
    await assertFails(updateDoc(doc(mine, 'users/setter/inbox/i1'), { title: 'spoof' }));
    await assertFails(setDoc(doc(mine, 'users/setter/inbox/i2'), { title: 'x' }));
    await assertFails(getDoc(doc(db('setter2'), 'users/setter/inbox/i1')));
  });
  test('config is readable by anyone and writable by no one', async () => {
    await assertSucceeds(getDoc(doc(env.unauthenticatedContext().firestore(), 'config/app')));
    await assertFails(setDoc(doc(db('boss'), 'config/app'), { minBuild: 99 }));
  });
});

describe('customers', () => {
  const cust = (uid, over = {}) => ({
    id: 'c1', first: 'Pat', last: 'Lee', phone: '801', email: 'pat@x.com', stage: 'lead',
    source: 'door', tags: ['HOA'], emailOk: true, smsOk: true, apptAt: null, lastContactAt: null,
    ownerId: uid, ownerName: uid, houseId: 'c1', lat: 40.7, lng: -111.9,
    updatedBy: uid, updatedAt: serverTimestamp(), createdAt: serverTimestamp(), ...over,
  });
  const ref = (uid, id = 'c1') => doc(db(uid), `orgs/${ORG}/customers/${id}`);

  test('a setter files a customer under their own name only', async () => {
    await assertFails(setDoc(ref('setter'), cust('setter2')));
    await assertFails(setDoc(ref('setter'), cust('setter', { stage: 'bogus' })));
    await assertFails(setDoc(ref('setter', 'c2'), cust('setter')));
    await assertSucceeds(setDoc(ref('setter'), cust('setter')));
  });

  test('owner, closer and manager read; another setter does not', async () => {
    await assertSucceeds(setDoc(ref('setter'), cust('setter')));
    await assertSucceeds(getDoc(ref('setter')));
    await assertSucceeds(getDoc(ref('closer')));
    await assertSucceeds(getDoc(ref('boss')));
    await assertFails(getDoc(ref('setter2')));
    await assertSucceeds(getDocs(query(collection(db('setter'), `orgs/${ORG}/customers`), where('ownerId', '==', 'setter'))));
    await assertFails(getDocs(collection(db('setter'), `orgs/${ORG}/customers`)));
    await assertSucceeds(getDocs(collection(db('closer'), `orgs/${ORG}/customers`)));
  });

  test('closer moves the stage; nobody changes who brought them in', async () => {
    await assertSucceeds(setDoc(ref('setter'), cust('setter')));
    await assertSucceeds(updateDoc(ref('closer'), { stage: 'sold', updatedBy: 'closer', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(ref('closer'), { ownerId: 'closer', updatedBy: 'closer', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(ref('setter2'), { stage: 'lost', updatedBy: 'setter2', updatedAt: serverTimestamp() }));
  });

  test('only a manager marks a qualified lead, in their own name; marketing cannot', async () => {
    await assertSucceeds(setDoc(ref('setter'), cust('setter')));
    const q = (uid, over = {}) => ({
      qualified: true, qualifiedAt: serverTimestamp(), qualifiedBy: uid, qualifiedByName: uid,
      updatedBy: uid, updatedAt: serverTimestamp(), ...over,
    });
    // Born qualified, or ticked by marketing, a closer or the setter: refused.
    await assertFails(setDoc(ref('setter', 'c3'), cust('setter', { id: 'c3', qualified: true })));
    await assertFails(updateDoc(ref('mkt'), q('mkt')));
    await assertFails(updateDoc(ref('closer'), q('closer')));
    await assertFails(updateDoc(ref('setter'), q('setter')));
    // A manager, in someone else's name or backdated: refused.
    await assertFails(updateDoc(ref('boss'), q('boss', { qualifiedBy: 'mkt' })));
    await assertFails(updateDoc(ref('boss'), q('boss', { qualifiedAt: Timestamp.fromMillis(Date.now() - 864e5) })));
    await assertSucceeds(updateDoc(ref('boss'), q('boss')));
    // The amount: only a manager, a whole number in range.
    await assertSucceeds(updateDoc(ref('boss'), { qualifiedAmount: 200, updatedBy: 'boss', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(ref('mkt'), { qualifiedAmount: 500, updatedBy: 'mkt', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(ref('closer'), { qualifiedAmount: 500, updatedBy: 'closer', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(ref('boss'), { qualifiedAmount: -5, updatedBy: 'boss', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(ref('boss'), { qualifiedAmount: '147', updatedBy: 'boss', updatedAt: serverTimestamp() }));
    await assertFails(setDoc(ref('setter', 'c4'), cust('setter', { id: 'c4', qualifiedAmount: 147 })));
    // Other edits still work and leave it alone; nobody else clears it.
    await assertSucceeds(updateDoc(ref('closer'), { stage: 'contacted', updatedBy: 'closer', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(ref('mkt'), { qualified: false, qualifiedAt: null, qualifiedBy: '', updatedBy: 'mkt', updatedAt: serverTimestamp() }));
    await assertSucceeds(updateDoc(ref('boss'), { qualified: false, qualifiedAt: null, qualifiedBy: '', qualifiedByName: '', updatedBy: 'boss', updatedAt: serverTimestamp() }));
  });

  test('a customer can be archived and brought back by whoever works them', async () => {
    await assertSucceeds(setDoc(ref('setter'), cust('setter')));
    await assertSucceeds(updateDoc(ref('setter'), { archived: true, updatedBy: 'setter', updatedAt: serverTimestamp() }));
    await assertSucceeds(updateDoc(ref('setter'), { archived: false, updatedBy: 'setter', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(ref('setter'), { archived: 'yes', updatedBy: 'setter', updatedAt: serverTimestamp() }));
  });

  test('timeline is append-only; only a manager deletes', async () => {
    await assertSucceeds(setDoc(ref('setter'), cust('setter')));
    const act = (uid) => doc(db(uid), `orgs/${ORG}/customers/c1/activity/a1`);
    const body = (uid) => ({ kind: 'note', text: 'hi', by: uid, byName: uid, at: serverTimestamp() });
    await assertFails(setDoc(act('setter'), body('closer')));
    await assertFails(setDoc(act('setter2'), body('setter2')));
    await assertSucceeds(setDoc(act('setter'), body('setter')));
    await assertFails(updateDoc(act('setter'), { text: 'edited' }));
    await assertSucceeds(getDoc(act('closer')));
    await assertFails(getDoc(act('setter2')));
    await assertFails(deleteDoc(ref('closer')));
    await assertSucceeds(deleteDoc(act('boss')));
    await assertSucceeds(deleteDoc(ref('boss')));
  });
});

describe('HighLevel customers', () => {
  test('can be moved and edited (they carry hlId) and put on the Backburner', async () => {
    const o = (path) => `orgs/${ORG}/${path}`;
    await env.withSecurityRulesDisabled((ctx) => setDoc(doc(ctx.firestore(), o('customers/ahP')), {
      id: 'ahP', hlId: 'hP', stage: 'lead', ownerId: 'setter', updatedBy: 'highlevel', updatedAt: Timestamp.now(), createdAt: Timestamp.now(),
    }));
    const f = db('mkt');
    await assertSucceeds(updateDoc(doc(f, o('customers/ahP')), { stage: 'quoted', stageAt: Timestamp.now(), updatedBy: 'mkt', updatedAt: serverTimestamp() }));
    await assertSucceeds(updateDoc(doc(f, o('customers/ahP')), { stage: 'backburner', updatedBy: 'mkt', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(f, o('customers/ahP')), { stage: 'nowhere', updatedBy: 'mkt', updatedAt: serverTimestamp() }));
  });

  test('an older synced lead with no owner (ownerId empty) can still be saved and marked qualified', async () => {
    const o = (path) => `orgs/${ORG}/${path}`;
    await env.withSecurityRulesDisabled((ctx) => setDoc(doc(ctx.firestore(), o('customers/aOld')), {
      id: 'aOld', hlId: 'Old', stage: 'lead', ownerId: '', ownerName: '', lat: null, lng: null,
      updatedBy: 'highlevel', updatedAt: Timestamp.now(), createdAt: Timestamp.now(),
    }));
    await assertSucceeds(updateDoc(doc(db('closer'), o('customers/aOld')), { stage: 'quoted', updatedBy: 'closer', updatedAt: serverTimestamp() }));
    await assertSucceeds(updateDoc(doc(db('boss'), o('customers/aOld')), {
      qualified: true, qualifiedAt: serverTimestamp(), qualifiedBy: 'boss', qualifiedByName: 'Boss', qualifiedAmount: 147,
      updatedBy: 'boss', updatedAt: serverTimestamp(),
    }));
    // Nobody can claim it, and nobody can make a new one with no owner.
    await assertFails(updateDoc(doc(db('closer'), o('customers/aOld')), { ownerId: 'closer', updatedBy: 'closer', updatedAt: serverTimestamp() }));
    await assertFails(setDoc(doc(db('setter'), o('customers/noOwner')), {
      id: 'noOwner', stage: 'lead', ownerId: '', updatedBy: 'setter', updatedAt: serverTimestamp(), createdAt: serverTimestamp(),
    }));
  });

  test('a Meta or Google ad lead takes an address (source meta/google)', async () => {
    const o = (path) => `orgs/${ORG}/${path}`;
    for (const source of ['meta', 'google']) {
      await env.withSecurityRulesDisabled((ctx) => setDoc(doc(ctx.firestore(), o(`customers/ad-${source}`)), {
        id: `ad-${source}`, hlId: `h-${source}`, source, stage: 'lead', ownerId: 'setter', updatedBy: 'highlevel',
        updatedAt: Timestamp.now(), createdAt: Timestamp.now(),
      }));
      await assertSucceeds(updateDoc(doc(db('mkt'), o(`customers/ad-${source}`)),
        { address: '44 Oak Ln', city: 'Shelbyville, UT', updatedBy: 'mkt', updatedAt: serverTimestamp() }));
    }
    await assertFails(updateDoc(doc(db('mkt'), o('customers/ad-meta')), { source: 'tiktok', updatedBy: 'mkt', updatedAt: serverTimestamp() }));
  });
});

describe('marketing role', () => {
  const at = { updatedAt: serverTimestamp() };
  const o = (path) => `orgs/${ORG}/${path}`;
  test('runs the CRM like a manager', async () => {
    const f = db('mkt');
    await env.withSecurityRulesDisabled((ctx) => setDoc(doc(ctx.firestore(), o('customers/c1')), {
      id: 'c1', stage: 'lead', ownerId: 'setter', updatedBy: 'setter', updatedAt: Timestamp.now(), createdAt: Timestamp.now(),
    }));
    await assertSucceeds(getDocs(collection(f, o('customers'))));
    await assertSucceeds(updateDoc(doc(f, o('customers/c1')), { stage: 'quoted', updatedBy: 'mkt', ...at }));
    await assertSucceeds(setDoc(doc(f, o('automations/settings')), { reviewUrl: 'https://g.page/x' }));
    await assertSucceeds(getDoc(doc(f, o('automations/settings'))));
    await assertSucceeds(getDocs(collection(f, o('campaigns'))));
    await assertSucceeds(getDocs(collection(f, o('subscribers'))));
    await assertSucceeds(getDocs(collection(f, o('quotes'))));
    await assertSucceeds(getDocs(collection(f, o('messages'))));
    await assertSucceeds(setDoc(doc(f, o('settings/sales')), { cardFeePct: 3, ...at }));
    await assertSucceeds(getDocs(collection(f, o('appointments'))));
    await assertSucceeds(deleteDoc(doc(f, o('customers/c1'))));
  });
  test('cannot manage people, hours or the company', async () => {
    const f = db('mkt');
    await assertFails(updateDoc(doc(f, o('members/setter')), { role: 'closer' }));
    await assertFails(updateDoc(doc(f, o('members/mkt')), { role: 'manager' }));
    await assertFails(setDoc(doc(f, 'invites/new@x.com'),
      { orgId: ORG, role: 'setter', name: 'n', createdBy: 'mkt', createdAt: serverTimestamp() }));
    await assertFails(setDoc(doc(f, o('days/2030-06-03')), day({ date: '2030-06-03', updatedBy: 'mkt' })));
    await assertFails(getDoc(doc(f, o('days/2030-06-02'))));
    await assertFails(updateDoc(doc(f, `orgs/${ORG}`), { name: 'Mine' }));
  });
  test('API keys and webhooks: CRM roles read, only functions write', async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), o('apiKeys/k1')), { id: 'k1', name: 'Zapier' });
      await setDoc(doc(ctx.firestore(), o('webhooks/h1')), { id: 'h1', url: 'https://x.com', on: true });
    });
    await assertSucceeds(getDocs(collection(db('mkt'), o('apiKeys'))));
    await assertSucceeds(getDocs(collection(db('boss'), o('webhooks'))));
    await assertFails(getDocs(collection(db('closer'), o('apiKeys'))));
    await assertFails(getDoc(doc(db('setter'), o('webhooks/h1'))));
    await assertFails(setDoc(doc(db('mkt'), o('apiKeys/k2')), { id: 'k2', name: 'mine' }));
    await assertFails(updateDoc(doc(db('boss'), o('webhooks/h1')), { url: 'https://evil.com' }));
    await assertFails(getDoc(doc(db('boss'), 'apiKeys/somehash')));
  });
  test('a manager can hand out the role', async () => {
    await assertSucceeds(updateDoc(doc(db('boss'), o('members/closer')), { role: 'marketing' }));
    await assertSucceeds(setDoc(doc(db('boss'), 'invites/partner@x.com'),
      { orgId: ORG, role: 'marketing', name: 'Partner', createdBy: 'boss', createdAt: serverTimestamp() }));
  });
});

describe('booking from a customer, and assigned follow-ups', () => {
  const o = (path) => `orgs/${ORG}/${path}`;
  const anyTime = (uid) => {
    const start = new Date(2030, 5, 9, 17, 0);
    return {
      date: '2030-06-09', slot: 1020, seat: 0, startAt: Timestamp.fromDate(start),
      endAt: Timestamp.fromDate(new Date(start.getTime() + 3600000)), label: 'Sun',
      setterId: uid, setterName: uid, closerId: '', closerName: '', customerId: 'c1', customer: 'Pat',
      status: 'booked', createdAt: serverTimestamp(), updatedAt: serverTimestamp(), updatedBy: uid,
    };
  };
  test('anyone booking can pick a custom time (not passed, as themselves); open blocks still work', async () => {
    await assertSucceeds(setDoc(doc(db('boss'), o('appointments/x1')), anyTime('boss')));
    await assertSucceeds(setDoc(doc(db('mkt'), o('appointments/x2')), anyTime('mkt')));
    await assertSucceeds(setDoc(doc(db('setter'), o('appointments/x3')), anyTime('setter')));
    await assertSucceeds(setDoc(doc(db('closer'), o('appointments/x4')), anyTime('closer')));
    // Not in someone else's name, and not in the past.
    await assertFails(setDoc(doc(db('setter'), o('appointments/x5')), anyTime('closer')));
    const past = { ...anyTime('setter'), startAt: Timestamp.fromDate(new Date(2020, 0, 1, 9)) };
    await assertFails(setDoc(doc(db('setter'), o('appointments/x6')), past));
    await assertSucceeds(book(db('setter'), 'setter'));
  });
  test('the person a follow-up is assigned to can see and work that customer', async () => {
    const base = {
      id: 'c1', stage: 'lead', ownerId: 'setter', ownerName: 'setter', updatedBy: 'setter',
      updatedAt: Timestamp.now(), createdAt: Timestamp.now(),
    };
    await env.withSecurityRulesDisabled((ctx) => setDoc(doc(ctx.firestore(), o('customers/c1')), base));
    await assertFails(getDoc(doc(db('setter2'), o('customers/c1'))));
    await assertSucceeds(updateDoc(doc(db('boss'), o('customers/c1')), {
      assignedTo: 'setter2', assignedName: 'Sue', nextStep: 'Call', updatedBy: 'boss', updatedAt: serverTimestamp(),
    }));
    const f = db('setter2');
    await assertSucceeds(getDoc(doc(f, o('customers/c1'))));
    await assertSucceeds(getDocs(query(collection(f, o('customers')), where('assignedTo', '==', 'setter2'))));
    await assertSucceeds(updateDoc(doc(f, o('customers/c1')), { nextStep: 'Called', updatedBy: 'setter2', updatedAt: serverTimestamp() }));
    await assertSucceeds(setDoc(doc(f, o('customers/c1/activity/a1')),
      { kind: 'call', text: 'No answer', by: 'setter2', byName: 'Sue', at: serverTimestamp() }));
    await assertFails(getDocs(collection(f, o('customers'))));
    await assertFails(updateDoc(doc(f, o('customers/c1')), { ownerId: 'setter2', updatedBy: 'setter2', updatedAt: serverTimestamp() }));
  });
});

describe('quotes, invoices, price list', () => {
  const stamp = (uid) => ({ updatedBy: uid, updatedAt: serverTimestamp(), createdAt: serverTimestamp() });
  const quote = (uid, over = {}) => ({
    id: 'q1', number: 'Q-1', customerId: 'c1', customerName: 'Pat', ownerId: uid, ownerName: uid,
    token: 'abcdefghijklmnopqrstuvwx', message: '', status: 'draft', chosen: -1, signedName: '',
    options: [{ name: 'Front', note: '', discount: 0, lines: [{ name: 'Lights', unit: 'ft', qty: 100, rate: 2500 }] }],
    taxPct: 0, depositPct: 50, sentAt: null, approvedAt: null, validUntil: null, ...stamp(uid), ...over,
  });
  const inv = (uid, over = {}) => ({
    id: 'i1', number: 'INV-1', customerId: 'c1', ownerId: uid, token: 'abcdefghijklmnopqrstuvwx',
    status: 'draft', lines: [], payments: [], total: 125000, paid: 0, ...stamp(uid), ...over,
  });

  test('closers and managers quote; setters see no prices', async () => {
    const q = (uid) => doc(db(uid), `orgs/${ORG}/quotes/q1`);
    await assertFails(setDoc(q('setter'), quote('setter')));
    await assertFails(setDoc(q('closer'), quote('boss')));
    await assertSucceeds(setDoc(q('closer'), quote('closer')));
    await assertFails(getDoc(q('setter')));
    await assertSucceeds(getDoc(q('boss')));
    await assertSucceeds(updateDoc(q('boss'), { status: 'sent', updatedBy: 'boss', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(q('boss'), { token: 'zzzzzzzzzzzzzzzzzzzzzzzz', updatedBy: 'boss', updatedAt: serverTimestamp() }));
    await assertSucceeds(deleteDoc(q('closer')));
  });

  test('quotes: up to 20 options and a whole-quote discount', async () => {
    const make = (id, over) => setDoc(doc(db('closer'), `orgs/${ORG}/quotes/${id}`), quote('closer', { id, ...over }));
    const opt = (name) => ({ name, note: '', discount: 0, lines: [] });
    const many = (n) => Array.from({ length: n }, (_, i) => opt(`Side ${i + 1}`));
    await assertSucceeds(make('q20', { options: many(20), kept: [0, 1, 2, 3, 4, 5, 6, 7] }));
    await assertFails(make('q21', { options: many(21) }));
    await assertSucceeds(make('qd1', { discountPct: 12.5, discountAmount: 50000, discountLabel: 'Fall promo' }));
    await assertFails(make('qd2', { discountPct: 101 }));
    await assertFails(make('qd3', { discountAmount: -1 }));
  });

  test('quotes: the home picture is one of our own Storage links', async () => {
    const make = (id, over) => setDoc(doc(db('closer'), `orgs/${ORG}/quotes/${id}`), quote('closer', { id, ...over }));
    await assertSucceeds(make('qc1', { coverUrl: 'https://firebasestorage.googleapis.com/v0/b/your-project-id.firebasestorage.app/o/orgs%2Fx%2Fquotes%2Fa.jpg?alt=media&token=t' }));
    await assertFails(make('qc2', { coverUrl: 'https://evil.example.com/a.jpg' }));
    await assertFails(make('qc3', { coverUrl: 42 }));
  });

  test('quotes: track color fields', async () => {
    const make = (id, over) => setDoc(doc(db('closer'), `orgs/${ORG}/quotes/${id}`), quote('closer', { id, ...over }));
    await assertSucceeds(make('qt1', { trackColor: 'Track Black', trackItemId: 'blk', trackSkipped: false }));
    await assertSucceeds(make('qt2', { trackColor: '', trackItemId: '', trackSkipped: true }));
    await assertFails(make('qt3', { trackColor: 'x'.repeat(61) }));
    await assertFails(make('qt4', { trackSkipped: 'yes' }));
    await assertFails(make('qt5', { trackItemId: 7 }));
  });

  test('invoices: sellers only, manager deletes', async () => {
    const r = (uid) => doc(db(uid), `orgs/${ORG}/invoices/i1`);
    await assertFails(setDoc(r('setter'), inv('setter')));
    await assertSucceeds(setDoc(r('closer'), inv('closer')));
    await assertFails(setDoc(r('closer'), inv('closer', { status: 'bogus' })));
    await assertFails(deleteDoc(r('closer')));
    await assertSucceeds(deleteDoc(r('boss')));
  });

  test('price list: managers write, closers read, setters nothing', async () => {
    const p = (uid) => doc(db(uid), `orgs/${ORG}/priceBook/p1`);
    const body = { id: 'p1', name: 'Permanent lights', description: '', unit: 'ft', rate: 2500, ...stamp('boss') };
    await assertFails(setDoc(p('closer'), { ...body, ...stamp('closer') }));
    await assertSucceeds(setDoc(p('boss'), body));
    await assertSucceeds(getDoc(p('closer')));
    await assertFails(getDoc(p('setter')));
  });
});

describe('email blasts and automations', () => {
  const draft = { id: 'k1', subject: 'Holiday lights', body: 'Hi {first}', audience: { stages: ['sold'] }, status: 'draft',
    createdBy: 'boss', updatedAt: serverTimestamp(), createdAt: serverTimestamp() };
  test('managers only, and only while it is a draft', async () => {
    const r = (uid) => doc(db(uid), `orgs/${ORG}/campaigns/k1`);
    await assertFails(setDoc(r('closer'), draft));
    await assertFails(setDoc(r('boss'), { ...draft, status: 'sent' }));
    await assertSucceeds(setDoc(r('boss'), draft));
    await env.withSecurityRulesDisabled((ctx) => updateDoc(doc(ctx.firestore(), `orgs/${ORG}/campaigns/k1`), { status: 'sent' }));
    await assertFails(updateDoc(r('boss'), { status: 'draft', subject: 'x' }));
    await assertFails(getDoc(r('closer')));
  });
  test('automation settings are the manager\'s', async () => {
    await assertSucceeds(setDoc(doc(db('boss'), `orgs/${ORG}/automations/settings`), { quoteFollowUp: { on: true, days: 3 } }));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/automations/other`), {}));
    await assertFails(setDoc(doc(db('closer'), `orgs/${ORG}/automations/settings`), {}));
    await assertFails(getDoc(doc(db('setter'), 'private/email')));
  });
  test('the mailing list is the manager\'s, and an address never changes', async () => {
    const id = 'sub_abcdefghij0123';
    const r = (uid) => doc(db(uid), `orgs/${ORG}/subscribers/${id}`);
    const sub = { id, email: 'amy@x.com', source: 'by hand', code: '', status: 'subscribed', customerId: '', note: '',
      emails: 0, addedBy: 'boss', createdAt: serverTimestamp(), updatedAt: serverTimestamp() };
    await assertFails(setDoc(r('closer'), sub));
    await assertFails(setDoc(r('boss'), { ...sub, email: 'nope' }));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/subscribers/bad-id`), { ...sub, id: 'bad-id' }));
    await assertSucceeds(setDoc(r('boss'), sub));
    await assertSucceeds(updateDoc(r('boss'), { status: 'unsubscribed', unsubscribedAt: serverTimestamp(), updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(r('boss'), { email: 'other@x.com' }));
    await assertFails(updateDoc(r('boss'), { status: 'maybe' }));
    await assertFails(getDoc(r('closer')));
    await assertFails(getDoc(r('setter')));
    await assertSucceeds(deleteDoc(r('boss')));
  });
  test('texts: closers and managers read and mark read, nobody writes one', async () => {
    await env.withSecurityRulesDisabled((ctx) => setDoc(doc(ctx.firestore(), `orgs/${ORG}/messages/m1`),
      { phone: '+18015550101', customerId: 'c1', dir: 'in', body: 'hi', read: false, at: Timestamp.now() }));
    const r = (uid) => doc(db(uid), `orgs/${ORG}/messages/m1`);
    await assertSucceeds(getDoc(r('closer')));
    await assertFails(getDoc(r('setter')));
    await assertSucceeds(updateDoc(r('closer'), { read: true }));
    await assertFails(updateDoc(r('closer'), { body: 'edited' }));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/messages/m2`), { phone: '+1', dir: 'out', body: 'x' }));
  });
  test('a lead\'s follow-up: sellers pause and resume it', async () => {
    const r = (uid) => doc(db(uid), `orgs/${ORG}/followUps/c1`);
    const v = (uid, paused) => ({ paused, stoppedAt: null, reason: paused ? 'paused' : '', by: uid, updatedAt: serverTimestamp() });
    await assertFails(setDoc(r('setter'), v('setter', true)));
    await assertFails(setDoc(r('closer'), v('boss', true)));
    await assertSucceeds(setDoc(r('closer'), v('closer', true)));
    await assertSucceeds(setDoc(r('boss'), v('boss', false)));
    await assertFails(setDoc(r('boss'), { ...v('boss', false), stoppedAt: Timestamp.now() }));
    await assertSucceeds(getDoc(r('setter')));
  });
});

describe('jobs (installs)', () => {
  const job = (over = {}) => ({
    id: 'j1', customerId: 'c1', customerName: 'Pat', address: '1 Main', startAt: Timestamp.fromDate(new Date(2030, 5, 1, 9)),
    hours: 4, crew: ['setter'], crewNames: ['setter'], status: 'scheduled', notes: '',
    updatedBy: 'closer', updatedAt: serverTimestamp(), createdAt: serverTimestamp(), ...over,
  });
  const seed = () => env.withSecurityRulesDisabled((ctx) =>
    setDoc(doc(ctx.firestore(), `orgs/${ORG}/jobs/j1`), { ...job(), updatedAt: Timestamp.now(), createdAt: Timestamp.now() }));

  test('a closer schedules an install; a setter cannot', async () => {
    await assertSucceeds(setDoc(doc(db('closer'), `orgs/${ORG}/jobs/j1`), job()));
    await assertFails(setDoc(doc(db('setter'), `orgs/${ORG}/jobs/j2`), job({ id: 'j2', updatedBy: 'setter' })));
  });

  test('crew read their job and mark it done; others on the team cannot see it', async () => {
    await seed();
    await assertSucceeds(getDoc(doc(db('setter'), `orgs/${ORG}/jobs/j1`)));
    await assertFails(getDoc(doc(db('setter2'), `orgs/${ORG}/jobs/j1`)));
    await assertSucceeds(getDocs(query(collection(db('setter'), `orgs/${ORG}/jobs`), where('crew', 'array-contains', 'setter'))));
    await assertSucceeds(updateDoc(doc(db('setter'), `orgs/${ORG}/jobs/j1`), {
      status: 'done', doneAt: serverTimestamp(), updatedBy: 'setter', updatedAt: serverTimestamp(),
    }));
  });


  test('crew cannot move the job or add themselves to others', async () => {
    await seed();
    await assertFails(updateDoc(doc(db('setter'), `orgs/${ORG}/jobs/j1`), {
      startAt: Timestamp.fromDate(new Date(2031, 0, 1)), updatedBy: 'setter', updatedAt: serverTimestamp(),
    }));
    await assertFails(updateDoc(doc(db('setter2'), `orgs/${ORG}/jobs/j1`), {
      status: 'done', updatedBy: 'setter2', updatedAt: serverTimestamp(),
    }));
  });
});

describe('quote templates and sales settings', () => {
  const stamp = (uid) => ({ updatedBy: uid, updatedAt: serverTimestamp(), createdAt: serverTimestamp() });
  test('sellers save templates; setters cannot', async () => {
    const t = (uid) => doc(db(uid), `orgs/${ORG}/quoteTemplates/t1`);
    const body = (uid) => ({ id: 't1', name: 'Front package', message: '', options: [], addons: [], ...stamp(uid) });
    await assertFails(setDoc(t('setter'), body('setter')));
    await assertSucceeds(setDoc(t('closer'), body('closer')));
    await assertFails(getDoc(t('setter')));
    await assertSucceeds(deleteDoc(t('closer')));
  });
  test('card fee is capped at 3% and only managers set it', async () => {
    const r = (uid) => doc(db(uid), `orgs/${ORG}/settings/sales`);
    await assertFails(setDoc(r('closer'), { cardFeePct: 3 }));
    await assertFails(setDoc(r('boss'), { cardFeePct: 4 }));
    await assertSucceeds(setDoc(r('boss'), { cardFeePct: 3, invoiceDueDays: 7 }));
    await assertSucceeds(getDoc(r('closer')));
    await assertFails(getDoc(r('setter')));
  });
});

describe('seasonal lights', () => {
  const member = (over = {}) => ({
    id: 'c1', customerId: 'c1', name: 'Pat', address: '1 Main', phone: '', notes: 'Bins by the side gate',
    lat: 40.5, lng: -111.9, price: 45000, hours: 2, takedownHours: 1.5, active: true, since: 2030,
    updatedBy: 'closer', updatedAt: serverTimestamp(), createdAt: serverTimestamp(), ...over,
  });


  test('a seasonal entry is for its own customer, with a sane price and no extra fields', async () => {
    await assertFails(setDoc(doc(db('closer'), `orgs/${ORG}/seasonal/c1`), member({ customerId: 'c9' })));
    await assertFails(setDoc(doc(db('closer'), `orgs/${ORG}/seasonal/c1`), member({ price: -5 })));
    await assertFails(setDoc(doc(db('closer'), `orgs/${ORG}/seasonal/c1`), member({ price: 12.5 })));
    await assertFails(setDoc(doc(db('closer'), `orgs/${ORG}/seasonal/c1`), member({ owner: 'me' })));
  });

  test('take-downs and routed stops are jobs', async () => {
    const job = {
      id: 'j1', customerId: 'c1', customerName: 'Pat', startAt: Timestamp.fromDate(new Date(2031, 0, 6, 9)),
      hours: 1.5, crew: ['setter'], crewNames: ['setter'], status: 'scheduled', kind: 'takedown', seasonal: true,
      season: 2030, stop: 3, lat: 40.5, lng: -111.9, updatedBy: 'closer', updatedAt: serverTimestamp(), createdAt: serverTimestamp(),
    };
    await assertSucceeds(setDoc(doc(db('closer'), `orgs/${ORG}/jobs/j1`), job));
    await assertFails(setDoc(doc(db('closer'), `orgs/${ORG}/jobs/j2`), { ...job, id: 'j2', kind: 'party' }));
  });


  test('a price list item can be marked seasonal', async () => {
    const p = { id: 'p1', name: 'C9 lights', description: '', unit: 'ft', rate: 500, seasonal: true,
      updatedBy: 'boss', updatedAt: serverTimestamp(), createdAt: serverTimestamp() };
    await assertSucceeds(setDoc(doc(db('boss'), `orgs/${ORG}/priceBook/p1`), p));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/priceBook/p2`), { ...p, id: 'p2', seasonal: 'yes' }));
  });

  test('a price list item keeps its dragged place', async () => {
    const p = { id: 'p3', name: 'Controller', description: '', unit: 'each', rate: 30000, order: 2,
      updatedBy: 'boss', updatedAt: serverTimestamp(), createdAt: serverTimestamp() };
    await assertSucceeds(setDoc(doc(db('boss'), `orgs/${ORG}/priceBook/p3`), p));
    await assertSucceeds(updateDoc(doc(db('boss'), `orgs/${ORG}/priceBook/p3`), { order: 0, updatedBy: 'boss', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}/priceBook/p3`), { order: -1, updatedBy: 'boss', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}/priceBook/p3`), { order: 'first', updatedBy: 'boss', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(db('closer'), `orgs/${ORG}/priceBook/p3`), { order: 1, updatedBy: 'closer', updatedAt: serverTimestamp() }));
  });
});

describe('books', () => {
  beforeEach(async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      const f = ctx.firestore();
      await setDoc(doc(f, `orgs/${ORG}/members/mgr`), { role: 'manager', name: 'mgr', active: true, joinedAt: Timestamp.now() });
      await setDoc(doc(f, `orgs/${ORG}/members/oldboss`), { role: 'owner', name: 'x', active: false, joinedAt: Timestamp.now() });
      const t = (over) => ({ accountId: 'a1', amount: -500, description: 'x', status: 'approved', personal: false, ...over });
      await setDoc(doc(f, `orgs/${ORG}/txns/ad`), t({ category: 'advertising-promotion', marketing: true }));
      await setDoc(doc(f, `orgs/${ORG}/txns/fuel`), t({ category: 'vehicle-fuel', marketing: false }));
      await setDoc(doc(f, `orgs/${ORG}/finAccounts/a1`), { name: 'Checking', kind: 'bank' });
      await setDoc(doc(f, `orgs/${ORG}/finCategories/vehicle-fuel`), { name: 'Vehicle - Fuel', group: 'expense', marketing: false });
      await setDoc(doc(f, `orgs/${ORG}/finAudit/e1`), { op: 'import' });
      await setDoc(doc(f, `orgs/${ORG}/recurring/r1`), { merchant: 'adobe' });
      await setDoc(doc(f, `orgs/${ORG}/reimbursements/rb1`), { uid: 'closer', amount: 100, status: 'submitted' });
      await setDoc(doc(f, `orgs/${ORG}/bankLinks/item1`), { institution: 'Bank', status: 'ok' });
      await setDoc(doc(f, 'private/plaid/items/item1'), { accessToken: 'secret' });
    });
  });




  test('nobody writes the books from the app, not even the owner', async () => {
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}/txns/fuel`), { category: 'meals' }));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/txns/new`), { amount: 1 }));
    await assertFails(deleteDoc(doc(db('boss'), `orgs/${ORG}/finAudit/e1`)));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/finAccounts/a2`), { name: 'x' }));
    await assertFails(setDoc(doc(db('closer'), `orgs/${ORG}/reimbursements/rb2`), { uid: 'closer', amount: 100, status: 'paid' }));
    await assertFails(updateDoc(doc(db('closer'), `orgs/${ORG}/reimbursements/rb1`), { status: 'paid' }));
  });

});

describe('payment tracking', () => {
  beforeEach(async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      const f = ctx.firestore();
      await setDoc(doc(f, `orgs/${ORG}/stripePayments/pi_1`), { id: 'pi_1', invoiceId: 'i1', status: 'processing', amount: 104380 });
      await setDoc(doc(f, `orgs/${ORG}/paymentAlerts/double-i1`), { id: 'double-i1', kind: 'double', title: 't', body: 'b', resolved: false });
    });
  });

  test('sellers read payments; only the server writes them', async () => {
    await assertSucceeds(getDoc(doc(db('closer'), `orgs/${ORG}/stripePayments/pi_1`)));
    await assertFails(getDoc(doc(db('setter'), `orgs/${ORG}/stripePayments/pi_1`)));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/stripePayments/pi_2`), { id: 'pi_2', status: 'succeeded' }));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}/stripePayments/pi_1`), { status: 'succeeded' }));
  });

  test('a manager marks an alert handled, and nothing else', async () => {
    await assertFails(getDoc(doc(db('closer'), `orgs/${ORG}/paymentAlerts/double-i1`)));
    await assertSucceeds(getDoc(doc(db('boss'), `orgs/${ORG}/paymentAlerts/double-i1`)));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}/paymentAlerts/double-i1`), { body: 'changed' }));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}/paymentAlerts/double-i1`), { resolved: true, resolvedBy: 'someone', resolvedAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(db('closer'), `orgs/${ORG}/paymentAlerts/double-i1`), { resolved: true, resolvedBy: 'closer', resolvedAt: serverTimestamp() }));
    await assertSucceeds(updateDoc(doc(db('boss'), `orgs/${ORG}/paymentAlerts/double-i1`), { resolved: true, resolvedBy: 'boss', resolvedAt: serverTimestamp() }));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/paymentAlerts/new`), { id: 'new', resolved: false }));
  });
});

describe('installer and bookkeeper', () => {
  beforeEach(async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      const f = ctx.firestore();
      const m = (role) => ({ role, name: role, active: true, joinedAt: Timestamp.now() });
      await setDoc(doc(f, `orgs/${ORG}/members/inst`), m('installer'));
      await setDoc(doc(f, `orgs/${ORG}/members/inst2`), m('installer'));
      await setDoc(doc(f, `orgs/${ORG}/members/bk`), m('bookkeeper'));
      await setDoc(doc(f, `orgs/${ORG}/txns/t1`), { accountId: 'a1', amount: -500, status: 'approved', marketing: false });
      await setDoc(doc(f, `orgs/${ORG}/reimbursements/rb1`), { uid: 'closer', amount: 100, status: 'submitted' });
      await setDoc(doc(f, `orgs/${ORG}/bankLinks/item1`), { institution: 'Bank', status: 'ok' });
      await setDoc(doc(f, 'private/plaid/items/item1'), { accessToken: 'secret' });
      await setDoc(doc(f, `orgs/${ORG}/invoices/i1`), { id: 'i1', ownerId: 'closer', status: 'sent', total: 100, paid: 0 });
      await setDoc(doc(f, `orgs/${ORG}/customers/c1`), { id: 'c1', ownerId: 'closer', name: 'Pat' });
      await setDoc(doc(f, `orgs/${ORG}/jobs/j1`), { id: 'j1', customerId: 'c1', crew: ['inst'], status: 'scheduled' });
      const shift = (repId) => ({ repId, start: Timestamp.now(), end: null, doors: 0 });
      await setDoc(doc(f, `orgs/${ORG}/sessions/s_setter`), shift('setter'));
      await setDoc(doc(f, `orgs/${ORG}/sessions/s_inst`), shift('inst'));
    });
  });

  test('installers see and add photos for customers on their jobs, only while on the crew', async () => {
    const photo = (by) => ({ url: 'https://firebasestorage.googleapis.com/x.jpg', path: 'p', note: '', by, byName: by, at: serverTimestamp() });
    const photos = (uid) => collection(db(uid), `orgs/${ORG}/customers/c1/photos`);
    const access = (uid, extra = {}) => ({ customerId: 'c1', uid, jobId: 'j1', ...extra });
    // Not yet pointed at a job: no.
    await assertFails(getDocs(photos('inst')));
    // A pointer to a job they are not on, or for another customer: refused.
    await assertFails(setDoc(doc(db('setter'), `orgs/${ORG}/crewAccess/c1_setter`), access('setter')));
    await assertFails(setDoc(doc(db('inst'), `orgs/${ORG}/crewAccess/c2_inst`), access('inst', { customerId: 'c2' })));
    await assertSucceeds(setDoc(doc(db('inst'), `orgs/${ORG}/crewAccess/c1_inst`), access('inst')));
    await assertSucceeds(getDocs(photos('inst')));
    await assertSucceeds(addDoc(photos('inst'), photo('inst')));
    // Filed on the job as before, during or after; nothing else.
    await assertSucceeds(addDoc(photos('inst'), { ...photo('inst'), jobId: 'j1', stage: 'before' }));
    await assertSucceeds(addDoc(photos('inst'), { ...photo('inst'), jobId: 'j1', stage: 'after' }));
    await assertFails(addDoc(photos('inst'), { ...photo('inst'), jobId: 'j1', stage: 'whenever' }));
    await assertFails(getDoc(doc(db('inst'), `orgs/${ORG}/customers/c1`)), 'still not the customer record');
    // Taken off the crew: access is gone at once.
    await env.withSecurityRulesDisabled((ctx) => updateDoc(doc(ctx.firestore(), `orgs/${ORG}/jobs/j1`), { crew: ['inst2'] }));
    await assertFails(getDocs(photos('inst')));
    await env.withSecurityRulesDisabled((ctx) => updateDoc(doc(ctx.firestore(), `orgs/${ORG}/jobs/j1`), { crew: ['inst'] }));
  });

  test('install handoff: the rep writes it; the crew on the job reads it; nobody else', async () => {
    const h = (by, extra = {}) => ({
      status: 'done', runs: [{ points: [] }], controller: null, controllerNote: 'Garage', notes: 'Front only', feet: 120,
      skipReason: '', by, byName: by, at: serverTimestamp(), ...extra,
    });
    const ref = (uid) => doc(db(uid), `orgs/${ORG}/handoffs/c1`);
    await assertSucceeds(setDoc(ref('closer'), h('closer')));
    await assertFails(setDoc(ref('closer'), h('boss')), 'as themselves');
    await assertFails(setDoc(ref('closer'), h('closer', { status: 'maybe' })));
    await assertFails(setDoc(ref('inst'), h('inst')), 'installers read, never write');
    await assertSucceeds(setDoc(doc(db('inst'), `orgs/${ORG}/crewAccess/c1_inst`), { customerId: 'c1', uid: 'inst', jobId: 'j1' }));
    await assertSucceeds(getDoc(ref('inst')));
    await assertFails(getDoc(ref('setter')));
  });

  test('clocking into a job: the shift carries it; jobHours is server-written, read by payroll', async () => {
    const ref = doc(db('inst'), `orgs/${ORG}/sessions/inst_job`);
    await assertSucceeds(setDoc(ref, { repId: 'inst', start: serverTimestamp(), end: null, doors: 0, jobId: 'j1', jobName: 'Pat install' }));
    await assertFails(setDoc(doc(db('inst'), `orgs/${ORG}/sessions/inst_job2`),
      { repId: 'inst', start: serverTimestamp(), end: null, doors: 0, jobId: 'x'.repeat(65) }));
    await env.withSecurityRulesDisabled((ctx) => setDoc(doc(ctx.firestore(), `orgs/${ORG}/jobHours/j1`), { minutes: 600, people: 2 }));
    await assertSucceeds(getDoc(doc(db('bk'), `orgs/${ORG}/jobHours/j1`)));
    await assertSucceeds(getDoc(doc(db('boss'), `orgs/${ORG}/jobHours/j1`)));
    await assertFails(getDoc(doc(db('inst'), `orgs/${ORG}/jobHours/j1`)));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/jobHours/j1`), { minutes: 1 }));
  });

  test('a manager can hand out both roles', async () => {
    await assertSucceeds(setDoc(doc(db('boss'), `invites/new@x.com`), {
      orgId: ORG, role: 'installer', name: 'New', createdBy: 'boss', createdAt: serverTimestamp(),
    }));
    await assertSucceeds(setDoc(doc(db('boss'), `invites/new2@x.com`), {
      orgId: ORG, role: 'bookkeeper', name: 'New', createdBy: 'boss', createdAt: serverTimestamp(),
    }));
    await assertSucceeds(updateDoc(doc(db('boss'), `orgs/${ORG}/members/setter2`), { role: 'installer' }));
  });


  test('the bookkeeper reads invoices and every timesheet, writes neither', async () => {
    await assertSucceeds(getDoc(doc(db('bk'), `orgs/${ORG}/invoices/i1`)));
    await assertFails(updateDoc(doc(db('bk'), `orgs/${ORG}/invoices/i1`), { paid: 100 }));
    await assertSucceeds(getDocs(collection(db('bk'), `orgs/${ORG}/sessions`)));
    await assertFails(updateDoc(doc(db('bk'), `orgs/${ORG}/sessions/s_setter`), { end: serverTimestamp() }));
    await assertFails(getDoc(doc(db('bk'), `orgs/${ORG}/customers/c1`)));
    await assertFails(getDoc(doc(db('bk'), `orgs/${ORG}/jobs/j1`)));
  });

  test('the bookkeeper reads where online payments stand (a clearing one is not overdue), writes none', async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), `orgs/${ORG}/stripePayments/pi_bk`), { id: 'pi_bk', invoiceId: 'i1', status: 'processing', amount: 5000 });
    });
    await assertSucceeds(getDoc(doc(db('bk'), `orgs/${ORG}/stripePayments/pi_bk`)));
    await assertSucceeds(getDocs(collection(db('bk'), `orgs/${ORG}/stripePayments`)));
    await assertFails(updateDoc(doc(db('bk'), `orgs/${ORG}/stripePayments/pi_bk`), { status: 'succeeded' }));
    await assertFails(getDoc(doc(db('inst'), `orgs/${ORG}/stripePayments/pi_bk`)));
  });

  test('an installer sees their own jobs and shifts, not money or customers', async () => {
    await assertSucceeds(getDoc(doc(db('inst'), `orgs/${ORG}/jobs/j1`)));
    await assertFails(getDoc(doc(db('inst2'), `orgs/${ORG}/jobs/j1`)));
    await assertSucceeds(getDocs(query(collection(db('inst'), `orgs/${ORG}/jobs`), where('crew', 'array-contains', 'inst'))));
    await assertSucceeds(getDoc(doc(db('inst'), `orgs/${ORG}/sessions/s_inst`)));
    await assertFails(getDoc(doc(db('inst'), `orgs/${ORG}/sessions/s_setter`)));
    await assertFails(getDoc(doc(db('inst'), `orgs/${ORG}/invoices/i1`)));
    await assertFails(getDoc(doc(db('inst'), `orgs/${ORG}/customers/c1`)));
  });



  test('Analytics assumptions: managers only, known fields', async () => {
    const ref = (who) => doc(db(who), `orgs/${ORG}/analyticsSettings/main`);
    await assertSucceeds(setDoc(ref('boss'), { trackPerFt: 3.21, laborRate: 20.36, facebookStart: null, updatedBy: 'boss', updatedAt: serverTimestamp() }));
    await assertSucceeds(getDoc(ref('boss')));
    await assertFails(getDoc(ref('mkt')));
    await assertFails(setDoc(ref('mkt'), { trackPerFt: 1, updatedBy: 'mkt', updatedAt: serverTimestamp() }));
    await assertFails(setDoc(ref('boss'), { trackPerFt: 1, note: 'x', updatedBy: 'boss', updatedAt: serverTimestamp() }));
    await assertFails(setDoc(ref('boss'), { trackPerFt: 1, updatedBy: 'mkt', updatedAt: serverTimestamp() }));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/analyticsSettings/other`), { trackPerFt: 1, updatedBy: 'boss', updatedAt: serverTimestamp() }));
  });


  test('an installer clocks in and out on their own timesheet', async () => {
    const ref = doc(db('inst2'), `orgs/${ORG}/sessions/inst2_1`);
    await assertSucceeds(setDoc(ref, { repId: 'inst2', start: Timestamp.now(), end: null, doors: 0 }));
    await assertSucceeds(updateDoc(ref, { end: Timestamp.now() }));
    await assertFails(setDoc(doc(db('inst2'), `orgs/${ORG}/sessions/x`), { repId: 'inst', start: Timestamp.now(), end: null, doors: 0 }));
  });

  test('timesheet fixes: a rep only clocks out earlier, a manager can change anything', async () => {
    const day = 864e5;
    const old = Timestamp.fromMillis(Date.now() - 2 * day), oldEnd = Timestamp.fromMillis(Date.now() - 2 * day + 8 * 36e5);
    // A rep cannot back-fill a shift, move its start, or pass as a manager edit.
    await assertFails(setDoc(doc(db('inst'), `orgs/${ORG}/sessions/inst_old`), { repId: 'inst', start: old, end: oldEnd, doors: 0 }));
    await assertFails(updateDoc(doc(db('inst'), `orgs/${ORG}/sessions/s_inst`), { start: old }));
    await assertFails(updateDoc(doc(db('inst'), `orgs/${ORG}/sessions/s_inst`), { end: Timestamp.now(), editedBy: 'inst' }));
    await assertSucceeds(updateDoc(doc(db('inst'), `orgs/${ORG}/sessions/s_inst`), { end: Timestamp.now() }));
    // A manager adds a missed shift and corrects one, with their name on it.
    const add = { repId: 'inst', start: old, end: oldEnd, doors: 0, editedAt: serverTimestamp() };
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/sessions/inst_m`), add));
    await assertSucceeds(setDoc(doc(db('boss'), `orgs/${ORG}/sessions/inst_m`), { ...add, editedBy: 'boss' }));
    await assertSucceeds(updateDoc(doc(db('boss'), `orgs/${ORG}/sessions/s_setter`), { start: old, end: oldEnd, editedBy: 'boss' }));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}/sessions/s_setter`), { repId: 'inst', editedBy: 'boss' }));
    // The bookkeeper reads hours but does not change them.
    await assertFails(setDoc(doc(db('bk'), `orgs/${ORG}/sessions/inst_b`), { ...add, editedBy: 'bk' }));
  });
});

describe('more than one role', () => {
  beforeEach(async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      const f = ctx.firestore();
      await setDoc(doc(f, `orgs/${ORG}/members/combo`), { role: 'setter', roles: ['bookkeeper'], name: 'c', active: true, joinedAt: Timestamp.now() });
      await setDoc(doc(f, `orgs/${ORG}/txns/t1`), { accountId: 'a1', amount: -500, status: 'approved', marketing: false });
    });
  });


  test('a manager gives extra roles; never owner, and nobody gives themselves one', async () => {
    await assertSucceeds(updateDoc(doc(db('boss'), `orgs/${ORG}/members/setter`), { roles: ['installer', 'closer'] }));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}/members/setter2`), { roles: ['owner'] }));
    await assertFails(updateDoc(doc(db('setter2'), `orgs/${ORG}/members/setter2`), { roles: ['manager'] }));
    await assertFails(updateDoc(doc(db('combo'), `orgs/${ORG}/members/combo`), { roles: ['bookkeeper', 'manager'] }));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}/members/boss`), { roles: ['installer'] }));
  });

  test('joining with a code or an invite cannot bring extra roles', async () => {
    await assertFails(setDoc(doc(db('newbie'), `orgs/${ORG}/members/newbie`), {
      role: 'setter', roles: ['manager'], name: 'n', active: true, joinedAt: serverTimestamp(), viaCode: 'ABCD',
    }));
  });
});

describe('team screen: invites sent, removing people', () => {
  beforeEach(async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      const f = ctx.firestore();
      await setDoc(doc(f, 'invites/pat@x.com'), { orgId: ORG, role: 'installer', name: 'Pat', createdBy: 'boss', createdAt: Timestamp.now() });
      await setDoc(doc(f, 'invites/other@x.com'), { orgId: 'org2', role: 'setter', name: 'O', createdBy: 'x', createdAt: Timestamp.now() });
    });
  });

  test('a manager lists their own company\'s invites; nobody else can', async () => {
    await assertSucceeds(getDocs(query(collection(db('boss'), 'invites'), where('orgId', '==', ORG))));
    await assertFails(getDocs(query(collection(db('setter'), 'invites'), where('orgId', '==', ORG))));
    await assertFails(getDocs(collection(db('boss'), 'invites')));
    await assertFails(getDocs(query(collection(db('boss'), 'invites'), where('orgId', '==', 'org2'))));
  });

  test('a manager cancels an invite and removes a teammate, never the owner', async () => {
    await assertFails(deleteDoc(doc(db('setter'), 'invites/pat@x.com')));
    await assertSucceeds(deleteDoc(doc(db('boss'), 'invites/pat@x.com')));
    await assertFails(deleteDoc(doc(db('setter'), `orgs/${ORG}/members/setter2`)));
    await assertSucceeds(deleteDoc(doc(db('boss'), `orgs/${ORG}/members/setter2`)));
    await assertFails(deleteDoc(doc(db('boss'), `orgs/${ORG}/members/boss`)));
  });
});


describe('message wording on the timeline', () => {
  test('a text or email entry keeps what was sent; nothing else rides along', async () => {
    await env.withSecurityRulesDisabled(async (ctx) =>
      setDoc(doc(ctx.firestore(), `orgs/${ORG}/customers/c2`), { first: 'Pat', ownerId: 'setter', stage: 'lead' }));
    const act = (id) => doc(db('setter'), `orgs/${ORG}/customers/c2/activity/${id}`);
    const base = { kind: 'text', text: 'Confirm text sent', by: 'setter', byName: 'setter', at: serverTimestamp() };
    await assertSucceeds(setDoc(act('t1'), { ...base, body: 'Hi Pat, you are all set for Tue at 6 PM.' }));
    await assertFails(setDoc(act('t2'), { ...base, body: 'x'.repeat(8001) }));
    await assertFails(setDoc(act('t3'), { ...base, body: 5 }));
    await assertFails(setDoc(act('t4'), { ...base, extra: 'no' }));
  });
});

describe('team chat', () => {
  const chatRef = (uid, id = 'ch1') => doc(db(uid), `orgs/${ORG}/chats/${id}`);
  const postRef = (uid, chat = 'ch1', id = 'p1') => doc(db(uid), `orgs/${ORG}/chats/${chat}/posts/${id}`);
  const chat = (uid, over = {}) => ({
    name: 'Crew', about: '', everyone: false, members: [uid, 'closer'], createdBy: uid, createdAt: serverTimestamp(), ...over,
  });
  const post = (uid, over = {}) => ({
    uid, name: uid, text: 'Meeting at 8', tag: 'meeting', files: [], pinned: false, at: serverTimestamp(), ...over,
  });

  test('anyone on the team starts a chat; only as themselves and in it', async () => {
    await assertSucceeds(setDoc(chatRef('setter'), chat('setter')));
    await assertFails(setDoc(chatRef('setter', 'ch2'), chat('setter', { createdBy: 'closer' })));
    await assertFails(setDoc(chatRef('setter', 'ch3'), chat('setter', { members: ['closer'] })));
    await assertFails(setDoc(chatRef('setter', 'ch4'), chat('setter', { lastAt: serverTimestamp() })));
    await assertFails(setDoc(chatRef('stranger', 'ch5'), chat('stranger')));
  });

  test('only members read a picked chat and its messages; everyone reads a team chat', async () => {
    await assertSucceeds(setDoc(chatRef('setter'), chat('setter')));
    await assertSucceeds(setDoc(postRef('setter'), post('setter')));
    await assertSucceeds(getDoc(chatRef('closer')));
    await assertSucceeds(getDoc(postRef('closer')));
    await assertFails(getDoc(chatRef('setter2')));
    await assertFails(getDoc(postRef('setter2')));
    await assertFails(setDoc(postRef('setter2', 'ch1', 'p2'), post('setter2')));
    await assertSucceeds(setDoc(chatRef('setter', 'all'), chat('setter', { everyone: true, members: ['setter'] })));
    await assertSucceeds(getDoc(chatRef('setter2', 'all')));
    await assertSucceeds(setDoc(postRef('setter2', 'all', 'p3'), post('setter2')));
    await assertSucceeds(getDocs(query(collection(db('setter2'), `orgs/${ORG}/chats`), where('everyone', '==', true))));
    await assertSucceeds(getDocs(query(collection(db('closer'), `orgs/${ORG}/chats`), where('members', 'array-contains', 'closer'))));
    await assertFails(getDocs(collection(db('setter2'), `orgs/${ORG}/chats`)));
  });

  test('messages are posted as yourself, with a known tag, and only pinning changes after', async () => {
    await assertSucceeds(setDoc(chatRef('setter'), chat('setter')));
    await assertFails(setDoc(postRef('closer', 'ch1', 'x1'), post('setter')));
    await assertFails(setDoc(postRef('closer', 'ch1', 'x2'), post('closer', { tag: 'party' })));
    await assertFails(setDoc(postRef('closer', 'ch1', 'x3'), post('closer', { text: '', files: [] })));
    await assertFails(setDoc(postRef('closer', 'ch1', 'x4'), post('closer', { pinned: true })));
    await assertSucceeds(setDoc(postRef('closer', 'ch1', 'p1'), post('closer')));
    await assertSucceeds(updateDoc(postRef('closer'), { pinned: true }));
    await assertFails(updateDoc(postRef('closer'), { text: 'edited' }));
    await assertSucceeds(updateDoc(postRef('setter'), { pinned: false })); // the chat's starter
  });

  test('the author, the starter or a manager deletes a message; others cannot', async () => {
    await assertSucceeds(setDoc(chatRef('setter'), chat('setter', { members: ['setter', 'closer', 'setter2'] })));
    await assertSucceeds(setDoc(postRef('closer'), post('closer')));
    await assertFails(deleteDoc(postRef('setter2')));
    await assertSucceeds(deleteDoc(postRef('setter')));
    await assertSucceeds(setDoc(postRef('closer', 'ch1', 'p2'), post('closer')));
    await assertSucceeds(deleteDoc(postRef('boss', 'ch1', 'p2')));
  });

  test('a member leaves only themselves; only the starter or a manager renames or deletes', async () => {
    await assertSucceeds(setDoc(chatRef('setter'), chat('setter', { members: ['setter', 'closer', 'setter2'] })));
    await assertFails(updateDoc(chatRef('closer'), { members: ['closer'] }));
    await assertFails(updateDoc(chatRef('closer'), { name: 'Mine now' }));
    await assertSucceeds(updateDoc(chatRef('closer'), { members: ['setter', 'setter2'] }));
    await assertSucceeds(updateDoc(chatRef('setter'), { name: 'Crew 2', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(chatRef('setter'), { lastText: 'fake' }));
    await assertFails(deleteDoc(chatRef('setter2')));
    await assertSucceeds(deleteDoc(chatRef('boss')));
  });

  test('reports: anyone files one as themselves; only managers read and close them', async () => {
    const rep = (uid, id = 'r1') => doc(db(uid), `orgs/${ORG}/chatReports/${id}`);
    const body = (uid) => ({
      chatId: 'ch1', chatName: 'Crew', postId: 'p1', postUid: 'closer', postName: 'closer', text: 'mean',
      urls: [], reason: 'Harassment or bullying', by: uid, byName: uid, status: 'open', at: serverTimestamp(),
    });
    await assertFails(setDoc(rep('setter'), body('closer')));
    await assertFails(setDoc(rep('setter'), { ...body('setter'), status: 'removed' }));
    await assertSucceeds(setDoc(rep('setter'), body('setter')));
    await assertFails(getDoc(rep('setter')));
    await assertFails(getDoc(rep('closer')));
    await assertSucceeds(getDoc(rep('boss')));
    await assertFails(updateDoc(rep('boss'), { status: 'removed', decidedBy: 'setter' }));
    await assertSucceeds(updateDoc(rep('boss'), { status: 'removed', decidedBy: 'boss', decidedAt: serverTimestamp() }));
  });

  test('blocks and chat state are private to each person', async () => {
    const blk = (uid, who) => doc(db(uid), `users/${uid}/blocks/${who}`);
    await assertSucceeds(setDoc(blk('setter', 'closer'), { name: 'closer', at: serverTimestamp() }));
    await assertFails(setDoc(blk('setter', 'setter'), { name: 'me', at: serverTimestamp() }));
    await assertFails(getDoc(doc(db('closer'), 'users/setter/blocks/closer')));
    await assertSucceeds(setDoc(doc(db('setter'), 'users/setter/chatState/ch1'), { readAt: serverTimestamp(), muted: true }));
    await assertFails(setDoc(doc(db('setter'), 'users/setter/chatState/ch2'), { readAt: serverTimestamp(), other: 1 }));
    await assertFails(getDoc(doc(db('closer'), 'users/setter/chatState/ch1')));
  });
});

describe('security fixes 2026-11-26', () => {
  const stamp = (uid) => ({ updatedBy: uid, updatedAt: serverTimestamp(), createdAt: serverTimestamp() });
  const upd = (uid) => ({ updatedBy: uid, updatedAt: serverTimestamp() });
  const inv = (uid, over = {}) => ({
    id: 'i1', number: 'INV-1', customerId: 'c1', ownerId: uid, token: 'abcdefghijklmnopqrstuvwx',
    status: 'sent', lines: [], payments: [], total: 1000, paid: 0, ...stamp(uid), ...over,
  });
  beforeEach(async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      const f = ctx.firestore();
      await setDoc(doc(f, `orgs/${ORG}/members/mgr`), { role: 'manager', name: 'mgr', active: true, joinedAt: Timestamp.now() });
      await setDoc(doc(f, `orgs/${ORG}/invoices/i2`), {
        ...inv('closer', { id: 'i2' }), updatedAt: Timestamp.now(), createdAt: Timestamp.now(),
      });
      await setDoc(doc(f, 'invites/victim@x.com'), { orgId: ORG, role: 'manager', name: 'V', createdBy: 'boss', createdAt: Timestamp.now() });
    });
  });

  test('payments and paid are server-only on an invoice', async () => {
    const r = doc(db('closer'), `orgs/${ORG}/invoices/i2`);
    const pay = [{ amount: 1000, method: 'cash', note: '', at: Timestamp.now() }];
    await assertFails(updateDoc(r, { payments: pay, paid: 1000, status: 'paid', ...upd('closer') }));
    await assertFails(updateDoc(r, { paid: 1000, ...upd('closer') }));
    await assertFails(updateDoc(r, { status: 'paid', ...upd('closer') }));
    // An ordinary edit is still fine.
    await assertSucceeds(updateDoc(r, { title: 'Deposit', ...upd('closer') }));
    // A new invoice starts unpaid.
    const n = doc(db('closer'), `orgs/${ORG}/invoices/i3`);
    await assertFails(setDoc(n, inv('closer', { id: 'i3', payments: pay, paid: 1000, status: 'paid' })));
    await assertFails(setDoc(n, inv('closer', { id: 'i3', paid: 1000 })));
    await assertSucceeds(setDoc(n, inv('closer', { id: 'i3' })));
    // Paid in full by the server, an edit may keep it Paid.
    await env.withSecurityRulesDisabled((ctx) => updateDoc(doc(ctx.firestore(), `orgs/${ORG}/invoices/i2`), { payments: pay, paid: 1000, status: 'paid' }));
    await assertSucceeds(updateDoc(r, { title: 'Paid job', ...upd('closer') }));
    // The audit trail: read by the people who run the money, written by nobody.
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/payAudit/a1`), { amount: 1 }));
    await assertSucceeds(getDocs(collection(db('boss'), `orgs/${ORG}/payAudit`)));
    await assertFails(getDocs(collection(db('closer'), `orgs/${ORG}/payAudit`)));
  });

  test('only the owner hands out the bookkeeper role', async () => {
    const invite = (role) => ({ orgId: ORG, role, name: 'N', createdBy: 'mgr', createdAt: serverTimestamp() });
    await assertFails(setDoc(doc(db('mgr'), 'invites/me2@x.com'), invite('bookkeeper')));
    await assertSucceeds(setDoc(doc(db('mgr'), 'invites/me3@x.com'), invite('closer')));
    await assertFails(updateDoc(doc(db('mgr'), `orgs/${ORG}/members/setter2`), { role: 'bookkeeper' }));
    await assertFails(updateDoc(doc(db('mgr'), `orgs/${ORG}/members/setter2`), { roles: ['bookkeeper'] }));
    await assertFails(setDoc(doc(db('mgr'), `orgs/${ORG}/members/newbie`),
      { role: 'setter', roles: ['bookkeeper'], name: 'N', active: true, joinedAt: serverTimestamp() }));
    await assertSucceeds(updateDoc(doc(db('mgr'), `orgs/${ORG}/members/setter2`), { role: 'installer' }));
    await assertSucceeds(updateDoc(doc(db('boss'), `orgs/${ORG}/members/setter2`), { roles: ['bookkeeper'] }));
    // A manager may still edit someone who already keeps the books.
    await assertSucceeds(updateDoc(doc(db('mgr'), `orgs/${ORG}/members/setter2`), { name: 'Renamed' }));
  });

  test('an invite is claimed only with a verified email', async () => {
    const row = { role: 'manager', name: 'V', active: true, joinedAt: serverTimestamp() };
    await assertFails(getDoc(doc(dbUnverified('imposter', 'victim@x.com'), 'invites/victim@x.com')));
    await assertFails(setDoc(doc(dbUnverified('imposter', 'victim@x.com'), `orgs/${ORG}/members/imposter`), row));
    const v = env.authenticatedContext('victim', { email: 'victim@x.com', email_verified: true }).firestore();
    await assertSucceeds(getDoc(doc(v, 'invites/victim@x.com')));
    await assertSucceeds(setDoc(doc(v, `orgs/${ORG}/members/victim`), row));
  });
});

describe('billing: paid sections', () => {
  test('members read the plan; nobody writes it', async () => {
    await assertSucceeds(getDoc(doc(db('setter'), `orgs/${ORG}/billing/plan`)));
    await assertFails(setDoc(doc(db('boss'), `orgs/${ORG}/billing/plan`), { all: true }));
    await assertFails(updateDoc(doc(db('boss'), `orgs/${ORG}/billing/plan`), { hosted: true }));
  });

});
