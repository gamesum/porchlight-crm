// Emulator smoke test: Claude's timesheet and customer-stage tools, and that
// in the Ask Claude bubble they only ever come back as proposals.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-claude-perms.mjs"
import assert from 'node:assert/strict';
import { FieldValue, getFirestore, Timestamp } from 'firebase-admin/firestore';
import { HttpsError } from 'firebase-functions/v2/https';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { makeMcp } = await import('./mcp.js');
const { makeAssistant } = await import('./assistant.js');
await import('./index.js'); // initializes the admin app
const db = getFirestore();
const hasRole = (m, ...r) => r.includes(m.role) || (m.roles || []).some((x) => r.includes(x));
const mcp = makeMcp({ db, FieldValue, Timestamp, hasRole, TZ: 'America/Denver' });
const org = 'cp';
await db.doc(`orgs/${org}`).set({ name: 'Your Company', ownerUid: 'boss' });
await db.doc(`orgs/${org}/members/boss`).set({ name: 'Sam Rivera', role: 'owner', active: true });
await db.doc(`orgs/${org}/members/inst`).set({ name: 'Austin Lee', role: 'installer', active: true });
await db.doc(`orgs/${org}/members/clo`).set({ name: 'Cody Closer', role: 'closer', active: true });
const boss = await mcp.whoFor(org, 'boss');
const inst = await mcp.whoFor(org, 'inst');
const clo = await mcp.whoFor(org, 'clo');
const tool = (n) => mcp.tools.find((t) => t.name === n);
const run = (me, n, a) => tool(n).run(me, a);
const err = async (p) => { try { await p; return 'none'; } catch (e) { return e.message; } };

// A finished shift yesterday 8:00-17:00 local, and one still open.
const day = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Denver' }).format(new Date(Date.now() - 86400000));
const at = (hm) => { const [h, m] = hm.split(':').map(Number); const base = new Date(`${day}T00:00:00-07:00`).getTime(); return base + (h * 60 + m) * 60000; };
const s1 = `inst_${at('08:00')}`;
await db.doc(`orgs/${org}/sessions/${s1}`).set({ repId: 'inst', start: Timestamp.fromMillis(at('08:00')), end: Timestamp.fromMillis(at('17:00')), doors: 0, jobId: 'j1', jobName: 'Pat Jones' });
const open = `inst_${Date.now() - 3600000}`;
await db.doc(`orgs/${org}/sessions/${open}`).set({ repId: 'inst', start: Timestamp.fromMillis(Date.now() - 3600000), end: null, doors: 0 });

// get_timesheets shows shift ids.
const ts = await run(boss, 'get_timesheets', { period: 'custom', from: day, to: day });
assert.ok(ts.people[0].shifts.some((x) => x.id === s1));

// Only managers.
assert.match(await err(run(inst, 'edit_shift', { shift_id: s1, clock_out: '16:00' })), /Only managers/);
assert.match(await err(run(clo, 'add_break', { shift_id: s1, start: '12:00', minutes: 30 })), /Only managers/);
assert.match(await err(run(inst, 'add_shift', { person: 'Austin', clock_in: `${day} 08:00`, clock_out: '09:00' })), /Only managers/);

// Break: 12:00 for 30 min -> 8:00-12:00 and 12:30-17:00, 8.5 paid hours, same job.
const b = await run(boss, 'add_break', { shift_id: s1, start: '12:00', minutes: 30 });
assert.equal(b.paidHours, 8.5);
const first = (await db.doc(`orgs/${org}/sessions/${s1}`).get()).data();
assert.equal(first.end.toMillis(), at('12:00'));
assert.equal(first.editedBy, 'boss');
const second = (await db.doc(`orgs/${org}/sessions/inst_${at('12:30')}`).get()).data();
assert.equal(second.start.toMillis(), at('12:30'));
assert.equal(second.end.toMillis(), at('17:00'));
assert.equal(second.jobId, 'j1');
assert.equal(second.editedBy, 'boss');
// Outside the shift, too long, open shift: refused.
assert.match(await err(run(boss, 'add_break', { shift_id: s1, start: '13:00', minutes: 30 })), /inside the shift/);
assert.match(await err(run(boss, 'add_break', { shift_id: s1, start: '9:00', minutes: 500 })), /1 to 240/);
assert.match(await err(run(boss, 'add_break', { shift_id: open, start: '9:00', minutes: 30 })), /still on the clock/);

// Edit: clock-out 4:45 pm on the second part; a future clock-out and a backwards one are refused.
const e = await run(boss, 'edit_shift', { shift_id: `inst_${at('12:30')}`, clock_out: '4:45 pm' });
assert.equal((await db.doc(`orgs/${org}/sessions/inst_${at('12:30')}`).get()).get('end').toMillis(), at('16:45'));
assert.equal(e.hours, 4.25);
assert.match(await err(run(boss, 'edit_shift', { shift_id: s1, clock_out: '07:00' })), /next day|after the clock-in|over 24/);
assert.match(await err(run(boss, 'edit_shift', { shift_id: open, clock_out: '2099-01-01 10:00' })), /future/);
assert.match(await err(run(boss, 'edit_shift', { shift_id: s1, clock_out: 'noonish' })), /not a time/);
// Closes the open shift.
const closed = await run(boss, 'edit_shift', { shift_id: open, clock_out: new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Denver', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(new Date(Date.now() - 60000)).replace(',', '') });
assert.notEqual(closed.clockOut, 'still on the clock');

// Missed shift; no duplicates; remove.
const add = await run(boss, 'add_shift', { person: 'Austin', clock_in: `${day} 18:00`, clock_out: '19:30' });
assert.equal(add.hours, 1.5);
assert.match(await err(run(boss, 'add_shift', { person: 'Austin', clock_in: `${day} 18:00`, clock_out: '19:30' })), /already have a shift/);
assert.match(await err(run(boss, 'add_shift', { person: 'Austin', clock_in: '18:00', clock_out: '19:30' })), /needs the date/);
await run(boss, 'remove_shift', { shift_id: `inst_${at('18:00')}` });
assert.equal((await db.doc(`orgs/${org}/sessions/inst_${at('18:00')}`).get()).exists, false);

// Customer stage.
await db.doc(`orgs/${org}/customers/c1`).set({ first: 'Pat', last: 'Jones', stage: 'quoted', ownerId: 'boss' });
const st = await run(boss, 'set_customer_stage', { customer_id: 'c1', stage: 'lost' });
assert.equal(st.stage, 'Lost');
assert.equal((await db.doc(`orgs/${org}/customers/c1`).get()).get('stage'), 'lost');
await run(clo, 'set_customer_stage', { customer_id: 'c1', archived: true });
assert.equal((await db.doc(`orgs/${org}/customers/c1`).get()).get('archived'), true);
assert.match(await err(run(inst, 'set_customer_stage', { customer_id: 'c1', stage: 'sold' })), /No customer/);
const acts = (await db.collection(`orgs/${org}/customers/c1/activity`).get()).docs.map((d) => d.get('text'));
assert.ok(acts.some((t) => /Quoted → Lost \(via Claude\)/.test(t)));

// In the bubble: Claude asks for a break; it is a proposal, nothing changes until approved.
const s3 = `inst_${at('06:00') - 86400000}`;
await db.doc(`orgs/${org}/sessions/${s3}`).set({ repId: 'inst', start: Timestamp.fromMillis(at('06:00') - 86400000), end: Timestamp.fromMillis(at('14:00') - 86400000), doors: 0 });
let turn = 0;
const claude = async () => ({ beta: { messages: { create: async () => (turn++ === 0
  ? { stop_reason: 'tool_use', content: [{ type: 'tool_use', id: 't1', name: 'add_break', input: { shift_id: s3, start: '10:00', minutes: 30 } }] }
  : { stop_reason: 'end_turn', content: [{ type: 'text', text: 'Proposed a 30 minute break.' }] }) } } });
const asst = makeAssistant({ db, HttpsError, FieldValue, mcp, claude, logger: { error() {}, warn() {} } });
const r = await asst.call({ auth: { uid: 'boss' }, data: { org, op: 'ask', messages: [{ role: 'user', text: 'Austin took a 30 min lunch at 10 two days ago' }] } });
assert.equal(r.proposals.length, 1);
assert.match(r.proposals[0].label, /30 min unpaid break out of Austin Lee's shift/);
assert.equal((await db.doc(`orgs/${org}/sessions/${s3}`).get()).get('end').toMillis(), at('14:00') - 86400000, 'not done before approval');
const ap = await asst.call({ auth: { uid: 'boss' }, data: { org, op: 'apply', proposals: r.proposals } });
assert.equal(ap.done, 1, JSON.stringify(ap));
assert.equal((await db.doc(`orgs/${org}/sessions/${s3}`).get()).get('end').toMillis(), at('10:00') - 86400000);
// Approving twice does nothing more.
const again = await asst.call({ auth: { uid: 'boss' }, data: { org, op: 'apply', proposals: r.proposals } });
assert.equal(again.results[0].already, true);
console.log('smoke-claude-perms: all passed');
process.exit(0);
