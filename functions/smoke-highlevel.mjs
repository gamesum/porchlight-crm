// Emulator smoke test for the HighLevel sync. Not deployed. No HighLevel calls.
// Run from functions/:
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-highlevel.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { hlOppStage, hlStageMove, syncHighLevel, hlNotALead } = await import('./index.js');
const db = getFirestore();

// Pure parts.
assert.equal(hlOppStage('Appointment Booked', 'open'), 'appointment');
assert.equal(hlOppStage('Quote Sent', 'won'), 'sold');
assert.equal(hlOppStage('Install Complete', 'won'), 'installed');
assert.equal(hlOppStage('Quote Sent', 'abandoned'), 'lost');
assert.equal(hlStageMove('lead', 'quoted', false), 'quoted');
assert.equal(hlStageMove('sold', 'quoted', true), null, 'never backward');
assert.equal(hlStageMove('quoted', 'lost', false), 'lost', 'before a sale HighLevel is the board');
assert.equal(hlStageMove('quoted', 'appointment', false), 'appointment', 'backward too, to match HighLevel');
assert.equal(hlStageMove('quoted', 'lead', false), 'lead');
assert.equal(hlStageMove('sold', 'installed', false), 'installed');
assert.equal(hlStageMove('installed', 'sold', false), null);
assert.equal(hlStageMove('quoted', 'lost', true), 'lost');
assert.equal(hlStageMove('sold', 'lost', true), null, 'a sale is not lost by a stale stage');
assert.equal(hlStageMove('lost', 'appointment', true), 'appointment');
assert.equal(hlOppStage('Abandoned', 'open'), 'lost', '"Abandoned" is not "done"');
assert.equal(hlOppStage('Closed Job', 'open'), 'sold');
assert.equal(hlOppStage('Contacted', 'open'), 'contacted');
assert.equal(hlOppStage('Missed Call', 'open'), 'backburner', 'Missed Call shows as Backburner');
assert.equal(hlStageMove('backburner', 'contacted', true), 'contacted', 'out of Missed Call in HighLevel: out of Backburner here');
for (const junk of [{ first: 'sam_the_handle' }, { first: '(833) 555-0180' }, { first: 'Jane_Doe_2000@Example.Com' }, { first: '' },
  { first: 'Call In From Website', last: 'Website' }, { first: 'Test' }, { first: 'Pat', phone: '555-010-0000' }]) {
  assert.ok(hlNotALead(junk, '(555) 010-0000'), `not a lead: ${JSON.stringify(junk)}`);
}
for (const real of [{ first: 'Cj' }, { first: 'Brandon' }, { first: 'Pinto', last: 'Michael' }, { first: 'Testa', last: 'Rossi' }]) {
  assert.equal(hlNotALead(real), '', `a lead: ${JSON.stringify(real)}`);
}
assert.equal(hlOppStage('New Contact', 'open'), 'lead');
assert.equal(hlOppStage('Job Done', 'open'), 'installed');
assert.equal(hlStageMove('installed', 'lost', false, true), 'lost', 'HighLevel undoes its own stage');

const org = 'o1';
const old = Timestamp.fromMillis(Date.now() - 90 * 864e5);
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss' });
await db.doc(`orgs/${org}/members/boss`).set({ name: 'Sam', role: 'owner', active: true });
// Matched by email: a Porchlight web lead HighLevel has quoted.
await db.doc(`orgs/${org}/customers/w1`).set({ id: 'w1', first: 'Pat', email: 'PAT@example.com', phone: '', stage: 'lead', tags: [], updatedAt: old });
// Matched by phone: sold here, HighLevel still says Lead.
await db.doc(`orgs/${org}/customers/w2`).set({ id: 'w2', first: 'Sam', phone: '(801) 555-0102', stage: 'sold', tags: ['VIP'], updatedAt: Timestamp.now() });
// Already installed here; the sync touches it and must not cause a review request.
await db.doc(`orgs/${org}/customers/w3`).set({ id: 'w3', first: 'Lee', email: 'lee@example.com', stage: 'installed', tags: [], updatedAt: old });
// Put in Installed by HighLevel (the old "Abandoned" bug); HighLevel says Abandoned.
await db.doc(`orgs/${org}/customers/ahH`).set({ id: 'ahH', hlId: 'hH', first: 'Ash', stage: 'installed', nextStep: 'Call new lead', tags: ['HighLevel'], updatedAt: Timestamp.now() });
await db.collection(`orgs/${org}/customers/ahH/activity`).add({ kind: 'stage', by: 'highlevel', at: old, text: 'Lead → Installed (in HighLevel)' });
// Installed by the team here; a stale HighLevel stage must not move it.
await db.doc(`orgs/${org}/customers/w5`).set({ id: 'w5', first: 'Jo', email: 'jo@example.com', stage: 'installed', tags: [], updatedAt: Timestamp.now() });
await db.collection(`orgs/${org}/customers/w5/activity`).add({ kind: 'stage', by: 'boss', at: old, text: 'Sold → Installed' });
// Brought in by HighLevel, then taken off its board (no opportunity now).
await db.doc(`orgs/${org}/customers/ahK`).set({ id: 'ahK', hlId: 'hK', first: 'Miles', stage: 'lead', tags: ['HighLevel'], updatedAt: old });
// Quoted here, HighLevel says Appointment Booked: HighLevel wins.
await db.doc(`orgs/${org}/customers/ahL`).set({ id: 'ahL', hlId: 'hL', first: 'Derrick', stage: 'quoted', tags: ['HighLevel'], updatedAt: Timestamp.now() });
// Dragged to Quoted here after HighLevel last moved them: stays.
await db.doc(`orgs/${org}/customers/ahM`).set({ id: 'ahM', hlId: 'hM', first: 'Pete', stage: 'quoted', tags: ['HighLevel'], stageAt: Timestamp.now(), updatedAt: Timestamp.now() });
// Only in Porchlight.
await db.doc(`orgs/${org}/customers/w4`).set({ id: 'w4', first: 'Kim', stage: 'quoted', tags: [] });
await db.doc(`orgs/${org}/hlIgnored/hZ`).set({ name: 'Nora Banks' });

const iso = (daysAgo) => new Date(Date.now() - daysAgo * 864e5).toISOString();
const contacts = [
  { id: 'hX', firstName: 'sam_the_handle', dateAdded: iso(0.1) }, // an Instagram message, not a lead
  { id: 'hY', phone: '+18335550180', firstName: '(833) 555-0180', dateAdded: iso(0.1) }, // no name
  { id: 'hZ', firstName: 'Nora', lastName: 'Banks', email: 'nora@example.com', dateAdded: iso(0.1) }, // removed here before
  { id: 'hA', firstName: 'Pat', lastName: 'Jones', email: 'pat@example.com', address1: '1 Main', city: 'Springfield', state: 'UT', postalCode: '84043', tags: ['facebook'], dateAdded: iso(30), dateUpdated: iso(1) },
  { id: 'hB', firstNameLowerCase: 'sam', lastNameLowerCase: 'lee', phone: '+18015550102', dateAdded: iso(40), dateUpdated: iso(40) },
  { id: 'hC', firstName: 'Lee', email: 'lee@example.com', dateAdded: iso(200), dateUpdated: iso(1) },
  { id: 'hD', firstName: 'Old', lastName: 'Lead', email: 'old@example.com', source: 'Google ad', dateAdded: iso(60), dateUpdated: iso(60) },
  { id: 'hE', firstName: 'New', lastName: 'Lead', phone: '8015550199', dateAdded: iso(0.2), dateUpdated: iso(0.2) },
  { id: 'hF', firstName: 'Done', email: 'done@example.com', dateAdded: iso(300), dateUpdated: iso(100) },
  { id: 'hG', firstName: 'Old', lastName: 'Lead', email: 'old@example.com', dateAdded: iso(10) }, // a HighLevel duplicate
  { id: 'hH', firstName: 'Ash', dateAdded: iso(20), dateUpdated: iso(20) },
  { id: 'hJ', firstName: 'Jo', email: 'jo@example.com', dateAdded: iso(20), dateUpdated: iso(20) },
  { id: 'hK', firstName: 'Miles', dateAdded: iso(4), dateUpdated: iso(4) },
  { id: 'hL', firstName: 'Derrick', dateAdded: iso(9), dateUpdated: iso(9) },
  { id: 'hM', firstName: 'Pete', dateAdded: iso(9), dateUpdated: iso(9) },
];
const pipelines = [{ id: 'p', stages: [{ id: 's1', name: 'New Lead' }, { id: 's2', name: 'Quote Sent' }, { id: 's3', name: 'Installed' }, { id: 's4', name: 'Abandoned' }, { id: 's5', name: 'Appointment Booked' }] }];
const opps = [
  { id: 'o1', contactId: 'hA', pipelineStageId: 's1', status: 'open', updatedAt: iso(20) },
  { id: 'o2', contactId: 'hA', pipelineStageId: 's2', status: 'open', updatedAt: iso(2) }, // latest wins
  { id: 'o3', contactId: 'hB', pipelineStageId: 's1', status: 'open', updatedAt: iso(30) },
  { id: 'o4', contactId: 'hF', pipelineStageId: 's3', status: 'won', updatedAt: iso(100) },
  { id: 'o5', contactId: 'hH', pipelineStageId: 's4', status: 'open', updatedAt: iso(30) },
  { id: 'o6', contactId: 'hJ', pipelineStageId: 's4', status: 'open', updatedAt: iso(30) },
  { id: 'o7', contactId: 'hL', pipelineStageId: 's5', status: 'open', updatedAt: iso(1) },
  { id: 'o8', contactId: 'hM', pipelineStageId: 's1', status: 'open', updatedAt: iso(1) },
];

const calls = [];
const realFetch = globalThis.fetch;
globalThis.fetch = async (url, opts = {}) => {
  if (!String(url).startsWith('https://services.leadconnectorhq.com')) return realFetch(url, opts);
  calls.push({ url: String(url), opts });
  assert.equal(opts.headers.Authorization, 'Bearer pit-test');
  const json = (j) => new Response(JSON.stringify(j), { status: 200, headers: { 'Content-Type': 'application/json' } });
  if (url.includes('/contacts/search')) {
    const { page, pageLimit } = JSON.parse(opts.body);
    return json({ contacts: contacts.slice((page - 1) * pageLimit, page * pageLimit), total: contacts.length });
  }
  if (url.includes('/opportunities/pipelines')) return json({ pipelines });
  if (url.includes('/opportunities/search')) return json({ opportunities: opps, meta: { total: opps.length } });
  return new Response('{}', { status: 404 });
};

const get = async (id) => (await db.doc(`orgs/${org}/customers/${id}`).get()).data();
await assert.rejects(syncHighLevel(org), /Connect HighLevel first/);
await db.doc(`private/highlevel/orgs/${org}`).set({ token: 'pit-test', locationId: 'loc1' });
const r = await syncHighLevel(org);
console.log(r);
assert.equal(r.contacts, 15);
assert.notEqual((await get('ahM')).stage, 'quoted', 'HighLevel always wins before a sale: a move made here goes back');
assert.equal(r.skipped, 5, 'a handle, a phone number for a name, one removed here, two not on the board');
assert.equal((await get('ahK')).stage, 'lost', "off HighLevel's board, off this one");
assert.equal((await get('ahL')).stage, 'appointment', 'matches HighLevel, even backward');
assert.ok(!(await db.doc(`orgs/${org}/customers/ahX`).get()).exists);
assert.ok(!(await db.doc(`orgs/${org}/customers/ahZ`).get()).exists);
const ash = await get('ahH');
assert.equal(ash.stage, 'lost', 'HighLevel fixes the stage it set');
assert.equal(ash.nextStep, '');
assert.equal((await get('w5')).stage, 'installed', 'a stage the team set stays');
assert.equal(r.created, 2, "New Lead (a day's grace) and Done; Old Lead has no opportunity");
assert.equal(r.duplicates, 0);
assert.equal(r.newLeads, 1);
assert.equal(r.onlyHere, 1, 'Kim');

let c = await get('w1');
assert.equal(c.hlId, 'hA');
assert.equal(c.stage, 'quoted', 'moved forward to HighLevel\'s stage');
assert.equal(c.last, 'Jones', 'blank filled');
assert.equal(c.city, 'Springfield, UT 84043');
assert.ok(c.tags.includes('HighLevel') && c.tags.includes('facebook'));
c = await get('w2');
assert.equal(c.stage, 'sold', 'not moved back');
assert.equal(c.last, 'Lee', 'name from lowercase fields');
assert.deepEqual(c.tags, ['VIP'], 'sold customers are not tagged HighLevel');
c = await get('w3');
assert.equal(c.hlId, 'hC');
assert.ok((await db.doc(`orgs/${org}/automationLog/reviewRequest_w3`).get()).exists, 'no review request from the sync');
assert.ok(!(await get('ahD')), 'no opportunity in HighLevel: not brought in');
c = await get('ahE');
assert.equal(c.ownerId, 'boss');
assert.equal(c.nextStep, '', 'HighLevel follows up its own leads');
assert.equal(c.phone, '(801) 555-0199');
c = await get('ahF');
assert.equal(c.stage, 'installed');
assert.ok((await db.doc(`orgs/${org}/automationLog/reviewRequest_ahF`).get()).exists);
assert.ok(!(await db.doc(`orgs/${org}/customers/ahG`).get()).exists);
const st = (await db.doc(`orgs/${org}/integrations/highlevel`).get()).data();
assert.equal(st.syncing, false);
assert.equal(st.lastResult.created, 2);

// Again: nothing changes.
const r2 = await syncHighLevel(org);
assert.equal(r2.created, 0);
assert.equal(r2.updated, 0, JSON.stringify(r2));
assert.equal(r2.stageMoves, 0);

globalThis.fetch = realFetch;
console.log('highlevel smoke: ok');
process.exit(0);
