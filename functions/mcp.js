// Porchlight for Claude: a remote MCP server (Streamable HTTP, stateless).
//
// Each person makes a private connector link in the app (Account > Connect
// Claude), the same way as their Google Calendar link:
//   private/mcpKeys/keys/{sha256(token)} { org, uid, at, lastUsedAt }
//   private/mcpKeys/users/{org}_{uid}   { token }   (to find or replace it)
// They paste https://your-project-id.web.app/api/mcp/{token} into Claude
// (Settings > Connectors > Add custom connector). Every tool runs as that
// person and sees only what they could see in the app: an installer their
// own installs and their own hours, a closer every appointment and customer,
// a manager everything.
//
// Mostly read-only. The writes (inventory moves, draft quotes) go through
// the same checks as the app: inventory moves through functions/inventory.js,
// and a quote is only ever a draft that a person reviews and sends. Claude
// asks before it runs a tool that changes something (destructiveHint).

import { createHash, randomBytes } from 'node:crypto';
import { dayStart } from './shared.js';

export const MCP_PROTOCOLS = ['2025-06-18', '2025-03-26', '2024-11-05'];
const DAY = 24 * 3600 * 1000;

/** A JSON-RPC error a tool raises for the caller to read. */
class ToolError extends Error {}

export function makeMcp({ db, keyHash = (k) => createHash('sha256').update(k).digest('hex'), FieldValue, Timestamp, hasRole, inventoryCall, bucket = null, TZ = 'America/Denver', PUBLIC_BASE = '' }) {
  const str = (v, n = 200) => String(v ?? '').trim().slice(0, n);
  const ms = (t) => (t?.toMillis ? t.toMillis() : (typeof t === 'number' ? t : 0));
  const norm = (s) => String(s || '').toLowerCase().replace(/\s+/g, ' ').trim();
  const cents = (c) => `$${((Number(c) || 0) / 100).toFixed(2).replace(/\B(?=(\d{3})+(?!\d))/g, ',')}`;
  const when = (t) => (t ? new Intl.DateTimeFormat('en-US', {
    timeZone: TZ, weekday: 'short', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit',
  }).format(new Date(t)) : '');
  /** 'YYYY-MM-DD' in the company's time zone. */
  const localDay = (t) => new Intl.DateTimeFormat('en-CA', { timeZone: TZ, year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date(t));
  const addDays = (day, n) => {
    const [y, m, d] = day.split('-').map(Number);
    return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10);
  };
  const isDay = (s) => /^\d{4}-\d{2}-\d{2}$/.test(s);
  const nameOf = (c) => [c.first, c.last].filter(Boolean).join(' ') || c.address || 'Customer';
  const col = (org, name) => db.collection(`orgs/${org}/${name}`);
  const ID = /^(?!__.*__$)[A-Za-z0-9_-]{1,64}$/;
  const STAGE_LABEL = { lead: 'Lead', contacted: 'Contacted', appointment: 'Appointment', quoted: 'Quoted', sold: 'Sold', installed: 'Installed', lost: 'Lost', backburner: 'Backburner' };

  // ------------------------------------------------------------ who's asking

  async function whoFor(org, uid) {
    const m = (await db.doc(`orgs/${org}/members/${uid}`).get()).data();
    if (!m || m.active !== true) return null;
    const manages = hasRole(m, 'manager', 'owner');
    const crm = manages || hasRole(m, 'marketing');
    const sells = crm || hasRole(m, 'closer');
    const books = hasRole(m, 'bookkeeper');
    return { org, uid, name: m.name || '', roles: [m.role, ...(m.roles || [])].filter(Boolean), manages, crm, sells, books, seesCost: manages || books };
  }

  // ------------------------------------------------------------- the tools

  const RO = { readOnlyHint: true, openWorldHint: false };
  const WRITE = { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false };

  const tools = [
    {
      name: 'whoami',
      title: 'Who am I',
      description: 'The Porchlight account this connector acts as: name, roles, company, and today\'s date in the company time zone. Call first if unsure what the person can see.',
      inputSchema: { type: 'object', properties: {} },
      annotations: RO,
      run: async (me) => {
        const o = (await db.doc(`orgs/${me.org}`).get()).data() || {};
        return { name: me.name, roles: me.roles, company: o.name || '', today: localDay(Date.now()), timeZone: TZ,
          canSee: {
            allAppointmentsAndCustomers: me.sells, quotesAndPipeline: me.sells, everyonesTimesheets: me.manages || me.books,
            inventoryCosts: me.seesCost,
          } };
      },
    },
    {
      name: 'get_schedule',
      title: 'Schedule',
      description: 'Appointments and installs (and take-downs) in a date range, soonest first, with address, phone, who is on it and status. '
        + 'Use for "what is my next appointment", "address of the next install", "what is on tomorrow". '
        + 'Installers see installs they are crew on; setters the appointments they set; closers and managers everything.',
      inputSchema: {
        type: 'object',
        properties: {
          from: { type: 'string', description: 'First day, YYYY-MM-DD. Default today.' },
          days: { type: 'integer', minimum: 1, maximum: 62, description: 'How many days. Default 7.' },
          kind: { type: 'string', enum: ['all', 'appointments', 'installs'], description: 'Default all.' },
          mine_only: { type: 'boolean', description: 'Only things this person is on (set, closing, or crew). Default false.' },
          include_done: { type: 'boolean', description: 'Include finished installs and cancelled/closed appointments. Default false.' },
        },
      },
      annotations: RO,
      run: async (me, a) => {
        const from = isDay(str(a.from, 10)) ? str(a.from, 10) : localDay(Date.now());
        const days = Math.min(62, Math.max(1, Number(a.days) || 7));
        const to = addDays(from, days);
        const startMs = dayStart(from, TZ).getTime(), endMs = dayStart(to, TZ).getTime();
        const kind = a.kind || 'all';
        const mine = a.mine_only === true;
        const out = [];
        if (kind !== 'installs') {
          const ap = await col(me.org, 'appointments').where('date', '>=', from).where('date', '<', to).get();
          for (const d of ap.docs) {
            const x = d.data();
            const onIt = x.setterId === me.uid || x.closerId === me.uid;
            if (!(me.sells || onIt) || (mine && !onIt)) continue;
            if (!a.include_done && ['cancelled', 'sold', 'noSale', 'noShow'].includes(x.status)) continue;
            const det = { ...x, ...(x.details || {}) };
            out.push({ at: ms(x.startAt), item: {
              type: 'appointment', id: d.id, when: when(ms(x.startAt)), customer: det.customer || '', address: det.address || '',
              phone: det.phone || '', status: x.status || 'booked', setBy: x.setterName || '', closer: x.closerName || '(no closer yet)',
              decisionMakers: det.deciders || '', notes: det.notes || '', customerId: x.customerId || det.customerId || '',
            } });
          }
        }
        if (kind !== 'appointments') {
          const js = await col(me.org, 'jobs').where('startAt', '>=', Timestamp.fromMillis(startMs)).where('startAt', '<', Timestamp.fromMillis(endMs)).get();
          for (const d of js.docs) {
            const j = d.data();
            const onIt = (j.crew || []).includes(me.uid);
            if (!(me.sells || onIt) || (mine && !onIt)) continue;
            if (!a.include_done && j.status === 'done') continue;
            out.push({ at: ms(j.startAt), item: {
              type: j.kind === 'takedown' ? 'take-down' : 'install', id: d.id, when: when(ms(j.startAt)), hours: Number(j.hours) || null,
              customer: j.customerName || '', address: j.address || '', phone: j.phone || '', status: j.status || 'scheduled',
              crew: j.crewNames || [], notes: j.notes || '', customerId: j.customerId || '',
            } });
          }
        }
        out.sort((x, y) => x.at - y.at);
        return { from, to: addDays(to, -1), count: out.length, events: out.map((e) => e.item) };
      },
    },
    {
      name: 'search_customers',
      title: 'Find customers',
      description: 'Search customers and leads by name, address, phone or email, optionally by pipeline stage. Returns ids for get_customer.',
      inputSchema: {
        type: 'object',
        properties: {
          query: { type: 'string', description: 'Words to match. Leave empty to list by stage.' },
          stage: { type: 'string', enum: ['lead', 'contacted', 'appointment', 'quoted', 'sold', 'installed', 'lost', 'backburner'] },
          limit: { type: 'integer', minimum: 1, maximum: 50, description: 'Default 15.' },
        },
      },
      annotations: RO,
      run: async (me, a) => {
        let q = col(me.org, 'customers');
        if (a.stage) q = q.where('stage', '==', a.stage);
        const snap = await q.get();
        const words = norm(a.query).split(' ').filter(Boolean);
        const digits = String(a.query || '').replace(/\D/g, '');
        const hits = [];
        for (const d of snap.docs) {
          const c = d.data();
          if (!me.sells && c.ownerId !== me.uid && c.assignedTo !== me.uid) continue;
          const hay = norm([c.first, c.last, c.address, c.city, c.email, c.phone].join(' '));
          const phoneHit = digits.length >= 4 && String(c.phone || '').replace(/\D/g, '').includes(digits);
          if (words.length && !phoneHit && !words.every((w) => hay.includes(w))) continue;
          hits.push({ c, id: d.id });
        }
        hits.sort((x, y) => ms(y.c.updatedAt) - ms(x.c.updatedAt));
        const limit = Math.min(50, Number(a.limit) || 15);
        return {
          matches: hits.length,
          customers: hits.slice(0, limit).map(({ c, id }) => ({
            id, name: nameOf(c), stage: c.stage || 'lead', address: [c.address, c.city].filter(Boolean).join(', '), phone: c.phone || '',
            email: c.email || '', nextStep: c.nextStep || '', followUp: when(ms(c.followUpAt)), owner: c.ownerName || '', assignedTo: c.assignedName || '',
          })),
        };
      },
    },
    {
      name: 'get_customer',
      title: 'Customer details',
      description: 'Everything on one customer: contact info, stage, notes, quotes (with totals), invoices (with balance), installs, appointments and recent activity.',
      inputSchema: { type: 'object', properties: { id: { type: 'string', description: 'Customer id from search_customers.' } }, required: ['id'] },
      annotations: RO,
      run: async (me, a) => {
        const id = str(a.id, 64);
        if (!id) throw new ToolError('Give a customer id (search_customers finds it).');
        const d = await col(me.org, 'customers').doc(id).get();
        const c = d.data();
        if (!c || (!me.sells && c.ownerId !== me.uid && c.assignedTo !== me.uid)) throw new ToolError('No customer with that id that you can see.');
        const [qs, is, js, acts] = await Promise.all([
          me.sells ? col(me.org, 'quotes').where('customerId', '==', id).get() : null,
          me.sells || me.books ? col(me.org, 'invoices').where('customerId', '==', id).get() : null,
          col(me.org, 'jobs').where('customerId', '==', id).get(),
          d.ref.collection('activity').orderBy('at', 'desc').limit(15).get(),
        ]);
        return {
          id, name: nameOf(c), stage: c.stage || 'lead', address: [c.address, c.city].filter(Boolean).join(', '), phone: c.phone || '',
          email: c.email || '', source: c.source || '', tags: c.tags || [], notes: c.notes || '', nextStep: c.nextStep || '',
          followUp: when(ms(c.followUpAt)), owner: c.ownerName || '', assignedTo: c.assignedName || '', appointment: when(ms(c.apptAt)),
          quotes: qs ? qs.docs.map((x) => quoteSummary(x.data())) : 'not visible to you',
          invoices: is ? is.docs.map((x) => invoiceSummary(x.data())) : 'not visible to you',
          installs: js.docs.map((x) => x.data()).filter((j) => me.sells || (j.crew || []).includes(me.uid)).map((j) => ({
            when: when(ms(j.startAt)), type: j.kind === 'takedown' ? 'take-down' : 'install', status: j.status || 'scheduled', crew: j.crewNames || [],
          })),
          recentActivity: acts.docs.map((x) => x.data()).map((x) => ({ when: when(ms(x.at)), kind: x.kind, by: x.byName || '', text: x.text || '' })),
        };
      },
    },
    {
      name: 'pipeline_summary',
      title: 'Pipeline',
      description: 'Where the sales pipeline stands: customers per stage, follow-ups due or overdue, quotes sent and waiting (with value), sold but not yet installed, and unpaid invoices. Closers, marketing and managers.',
      inputSchema: { type: 'object', properties: {} },
      annotations: RO,
      run: async (me) => {
        if (!me.sells) throw new ToolError('The pipeline is for closers and managers.');
        const [cs, qs, is, js] = await Promise.all([
          col(me.org, 'customers').get(), col(me.org, 'quotes').get(), col(me.org, 'invoices').get(),
          col(me.org, 'jobs').where('status', '==', 'scheduled').get(),
        ]);
        const now = Date.now();
        const byStage = {};
        const due = [];
        for (const d of cs.docs) {
          const c = d.data();
          const s = c.stage || 'lead';
          byStage[s] = (byStage[s] || 0) + 1;
          const f = ms(c.followUpAt);
          if (f && f < now + DAY && !['lost', 'installed'].includes(s) && c.nextStep) {
            due.push({ at: f, id: d.id, name: nameOf(c), stage: s, nextStep: c.nextStep, when: when(f), overdue: f < now, assignedTo: c.assignedName || c.ownerName || '' });
          }
        }
        due.sort((x, y) => x.at - y.at);
        const waiting = qs.docs.map((x) => x.data()).filter((q) => q.status === 'sent').map(quoteSummary)
          .sort((x, y) => (y.sentAtMs || 0) - (x.sentAtMs || 0));
        const scheduledFor = new Set(js.docs.map((x) => x.data().customerId));
        const soldWaiting = cs.docs.filter((d) => d.data().stage === 'sold').map((d) => ({
          id: d.id, name: nameOf(d.data()), installScheduled: scheduledFor.has(d.id),
        }));
        const unpaid = is.docs.map((x) => invoiceSummary(x.data())).filter((i) => i.status === 'sent' && i.balanceCents > 0);
        return {
          customersByStage: byStage,
          followUpsDue: due.slice(0, 40).map(({ at, ...x }) => x),
          quotesWaiting: { count: waiting.length, quotes: waiting.slice(0, 30) },
          soldNotInstalled: soldWaiting,
          unpaidInvoices: { count: unpaid.length, owed: cents(unpaid.reduce((s, i) => s + i.balanceCents, 0)), invoices: unpaid.slice(0, 30) },
        };
      },
    },
    {
      name: 'get_price_book',
      title: 'Price book',
      description: 'The price list quotes are built from (name, unit, price), and the saved quote templates. Use before draft_quote.',
      inputSchema: { type: 'object', properties: {} },
      annotations: RO,
      run: async (me) => {
        if (!me.sells) throw new ToolError('Prices are for closers and managers.');
        const [ps, ts, st] = await Promise.all([
          col(me.org, 'priceBook').get(), col(me.org, 'quoteTemplates').get(), db.doc(`orgs/${me.org}/settings/sales`).get(),
        ]);
        return {
          taxPct: Number(st.get('taxPct')) || 0, depositPct: st.get('depositPct') ?? 50,
          prices: ps.docs.map((x) => x.data()).sort((x, y) => (x.order ?? 1e9) - (y.order ?? 1e9) || String(x.name).localeCompare(y.name))
            .map((p) => ({ id: p.id, name: p.name, unit: p.unit || 'ft', price: cents(p.rate), description: p.description || '' })),
          templates: ts.docs.map((x) => x.data()).map((t) => ({
            name: t.name, options: (t.options || []).map((o) => ({ name: o.name, lines: (o.lines || []).map((l) => `${l.name} × ${l.qty} ${l.unit}`) })),
          })),
        };
      },
    },

    // ------------------------------------------------------------ writes

    {
      name: 'book_appointment',
      title: 'Book, move or cancel an appointment',
      description: 'Closers and managers. book: puts a customer on the calendar at a time (any time, even off the published schedule); '
        + 'it replaces their other upcoming appointments, so it also moves one. Optionally hands it to a closer. '
        + 'cancel: cancels an appointment by id (get_schedule lists them). Times are the company\'s local time. Confirm the day and time first.',
      inputSchema: {
        type: 'object',
        properties: {
          action: { type: 'string', enum: ['book', 'cancel'], description: 'Default book.' },
          customer_id: { type: 'string', description: 'book: from search_customers.' },
          start: { type: 'string', description: 'book: local date and time, "YYYY-MM-DD HH:MM" (24-hour).' },
          minutes: { type: 'integer', minimum: 15, maximum: 480, description: 'Default 60.' },
          closer: { type: 'string', description: 'book: a closer\'s name to hand it to (optional).' },
          appointment_id: { type: 'string', description: 'cancel: which one.' },
        },
      },
      annotations: WRITE,
      run: async (me, a) => {
        if (!me.sells) throw new ToolError('Only closers and managers book appointments here.');
        const appts = col(me.org, 'appointments');
        const stamp = { updatedBy: me.uid, updatedAt: FieldValue.serverTimestamp() };
        const cancelOne = async (id) => {
          const ref = appts.doc(id);
          const x = (await ref.get()).data();
          if (!x) throw new ToolError('No appointment with that id.');
          const b = db.batch();
          b.update(ref, { status: 'cancelled', ...stamp });
          if (Number(x.seat) > 0) b.delete(col(me.org, 'slots').doc(`${x.date}_${x.slot}_${x.seat}`));
          await b.commit();
          return x;
        };
        if (a.action === 'cancel') {
          const id = str(a.appointment_id, 64);
          if (!ID.test(id)) throw new ToolError('Give the appointment id (get_schedule lists them).');
          const x = await cancelOne(id);
          if (x.customerId) await logAct(me, x.customerId, 'appt', `Appointment for ${when(ms(x.startAt))} cancelled (via Claude).`);
          return { done: true, cancelled: `${x.customer || 'Appointment'}, ${when(ms(x.startAt))}` };
        }
        const cid = str(a.customer_id, 64);
        const cref = col(me.org, 'customers').doc(ID.test(cid) ? cid : '_');
        const c = ID.test(cid) ? (await cref.get()).data() : null;
        if (!c) throw new ToolError('Give a customer id (search_customers finds it).');
        const m = /^(\d{4}-\d{2}-\d{2})[ T](\d{1,2}):(\d{2})$/.exec(str(a.start, 20));
        if (!m || +m[2] > 23 || +m[3] > 59) throw new ToolError('start must be "YYYY-MM-DD HH:MM" in 24-hour local time.');
        const slot = +m[2] * 60 + +m[3];
        const startMs = dayStart(m[1], TZ).getTime() + slot * 60000;
        if (startMs < Date.now()) throw new ToolError('That time has already passed.');
        const minutes = Math.min(480, Math.max(15, Number(a.minutes) || 60));
        let closer = null;
        if (a.closer) {
          closer = await findMember(me, a.closer);
          if (!hasRole(closer.m, 'closer', 'manager', 'owner')) throw new ToolError(`${closer.name} is not a closer.`);
        }
        const label = new Intl.DateTimeFormat('en-US', { timeZone: TZ, weekday: 'short', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }).format(new Date(startMs)).replace(/, (\d+:\d+)/, ' at $1');
        const ref = appts.doc();
        await ref.set({
          date: m[1], slot, seat: 0, startAt: Timestamp.fromMillis(startMs), endAt: Timestamp.fromMillis(startMs + minutes * 60000),
          label: label.slice(0, 60), setterId: me.uid, setterName: me.name, closerId: closer?.uid || '', closerName: closer?.name || '',
          houseId: c.houseId || '', customer: nameOf(c).slice(0, 120), phone: str(c.phone, 32),
          address: [c.address, c.city].filter(Boolean).join(', ').slice(0, 200), notes: str(c.notes, 2000), deciders: '',
          lat: c.lat ?? null, lng: c.lng ?? null, customerId: cid, status: 'booked',
          createdAt: FieldValue.serverTimestamp(), ...stamp,
        });
        // Same as booking in the app: it replaces their other upcoming ones.
        const old = (await appts.where('customerId', '==', cid).where('status', '==', 'booked').get()).docs
          .filter((x) => x.id !== ref.id && ms(x.get('startAt')) > Date.now());
        for (const x of old) await cancelOne(x.id);
        const wasLead = ['lead', 'contacted', 'backburner'].includes(c.stage || 'lead');
        const u = { apptAt: Timestamp.fromMillis(startMs), ...stamp };
        if (wasLead) Object.assign(u, { nextStep: '', followUpAt: null, assignedTo: '', assignedName: '', stage: 'appointment', stageAt: FieldValue.serverTimestamp() });
        await cref.update(u);
        await logAct(me, cid, 'appt', `Appointment booked for ${when(startMs)} (via Claude).`);
        if (wasLead) await logAct(me, cid, 'stage', `${STAGE_LABEL[c.stage || 'lead'] || 'Lead'} → Appointment`);
        return { done: true, customer: nameOf(c), when: when(startMs), minutes, closer: closer?.name || '(none yet)', replaced: old.length,
          note: 'No confirmation text was sent; send one from the appointment in Porchlight if wanted.' };
      },
    },
    {
      name: 'set_follow_up',
      title: 'Set or dismiss a follow-up',
      description: 'Sets a customer\'s next follow-up (what to do and when, optionally who does it), or dismisses it (no follow-up). '
        + 'Find the customer with search_customers. Logged on their timeline.',
      inputSchema: {
        type: 'object',
        properties: {
          customer_id: { type: 'string' },
          dismiss: { type: 'boolean', description: 'true: clear the follow-up, nothing next.' },
          next_step: { type: 'string', description: 'What to do, e.g. "Call about the quote".' },
          when: { type: 'string', description: 'Local "YYYY-MM-DD" or "YYYY-MM-DD HH:MM". Default tomorrow 9:00.' },
          assign_to: { type: 'string', description: 'A teammate\'s name (default: whoever has it now, or nobody).' },
        },
        required: ['customer_id'],
      },
      annotations: WRITE,
      run: async (me, a) => {
        const cid = str(a.customer_id, 64);
        if (!ID.test(cid)) throw new ToolError('Give a customer id (search_customers finds it).');
        const ref = col(me.org, 'customers').doc(cid);
        const c = (await ref.get()).data();
        if (!c || !(me.sells || c.ownerId === me.uid || c.assignedTo === me.uid)) throw new ToolError('No customer with that id that you can change.');
        const stamp = { updatedBy: me.uid, updatedAt: FieldValue.serverTimestamp() };
        if (a.dismiss) {
          await ref.update({ nextStep: '', followUpAt: null, assignedTo: '', assignedName: '', ...stamp });
          await logAct(me, cid, 'note', `Dismissed: ${c.nextStep || 'follow up'} (no follow-up) (via Claude)`);
          return { done: true, customer: nameOf(c), followUp: 'none' };
        }
        const step = str(a.next_step, 120) || c.nextStep || 'Follow up';
        let t;
        const w = str(a.when, 20);
        if (w) {
          const m = /^(\d{4}-\d{2}-\d{2})(?:[ T](\d{1,2}):(\d{2}))?$/.exec(w);
          if (!m) throw new ToolError('when must be "YYYY-MM-DD" or "YYYY-MM-DD HH:MM".');
          t = dayStart(m[1], TZ).getTime() + ((m[2] ? +m[2] : 9) * 60 + (m[3] ? +m[3] : 0)) * 60000;
        } else {
          t = dayStart(addDays(localDay(Date.now()), 1), TZ).getTime() + 9 * 3600000;
        }
        const who = a.assign_to ? await findMember(me, a.assign_to) : null;
        const u = { nextStep: step, followUpAt: Timestamp.fromMillis(t), ...stamp };
        if (who) Object.assign(u, { assignedTo: who.uid, assignedName: who.name });
        await ref.update(u);
        await logAct(me, cid, 'note', `Follow-up set (via Claude): ${step}, ${when(t)}${who ? `, for ${who.name}` : ''}`);
        return { done: true, customer: nameOf(c), nextStep: step, when: when(t), assignedTo: who?.name || c.assignedName || '' };
      },
    },
    {
      name: 'save_price',
      title: 'Add, change or remove a price list entry',
      description: 'Managers and marketing. The price list quotes are built from: name, unit (ft, each, flat), price in dollars, description, seasonal. '
        + 'Give item to change or remove one (get_price_book lists them); leave it out to add one. Confirm the price first.',
      inputSchema: {
        type: 'object',
        properties: {
          item: { type: 'string', description: 'An existing entry\'s name or id, to change or remove it.' },
          remove: { type: 'boolean' },
          name: { type: 'string' },
          unit: { type: 'string', enum: ['ft', 'each', 'flat'] },
          price: { type: 'number', description: 'Dollars per unit.' },
          description: { type: 'string' },
          seasonal: { type: 'boolean', description: 'A seasonal (yearly) service.' },
        },
      },
      annotations: WRITE,
      run: async (me, a) => {
        if (!me.crm) throw new ToolError('Only managers and marketing change the price list.');
        const pcol = col(me.org, 'priceBook');
        const all = (await pcol.get()).docs.map((x) => ({ ...x.data(), id: x.id }));
        let old = null;
        if (a.item) {
          const want = norm(a.item);
          old = all.find((p) => p.id === a.item || norm(p.name) === want) || null;
          if (!old) {
            const m = all.filter((p) => norm(p.name).includes(want));
            if (m.length === 1) [old] = m;
            else throw new ToolError(m.length ? `"${a.item}" matches ${m.map((p) => p.name).join('; ')}. Which one?` : `No price list entry matches "${a.item}".`);
          }
        }
        if (a.remove) {
          if (!old) throw new ToolError('Say which entry to remove.');
          await pcol.doc(old.id).delete();
          return { done: true, removed: old.name };
        }
        const u = {};
        const changed = [];
        if (a.name !== undefined && str(a.name, 120) && str(a.name, 120) !== old?.name) { u.name = str(a.name, 120); changed.push(`name: ${u.name}`); }
        if (a.unit !== undefined) {
          if (!['ft', 'each', 'flat'].includes(a.unit)) throw new ToolError('unit must be ft, each or flat.');
          if (a.unit !== old?.unit) { u.unit = a.unit; changed.push(`unit: ${a.unit}`); }
        }
        if (a.price !== undefined && a.price !== null) {
          const r = Math.round(Number(a.price) * 100);
          if (!(r >= 0) || r > 1e9) throw new ToolError('price must be dollars, 0 or more.');
          if (r !== old?.rate) { u.rate = r; changed.push(`price: ${cents(r)}`); }
        }
        if (a.description !== undefined && str(a.description, 500) !== (old?.description || '')) { u.description = str(a.description, 500); changed.push('description'); }
        if (a.seasonal !== undefined && !!a.seasonal !== !!old?.seasonal) { u.seasonal = !!a.seasonal; changed.push(a.seasonal ? 'seasonal' : 'not seasonal'); }
        const stamp = { updatedBy: me.uid, updatedAt: FieldValue.serverTimestamp() };
        if (old) {
          if (!changed.length) return { done: false, message: 'Nothing to change.' };
          await pcol.doc(old.id).update({ ...u, ...stamp });
          return { done: true, entry: u.name || old.name, changed };
        }
        if (!u.name) throw new ToolError('A new entry needs a name.');
        if (all.some((p) => norm(p.name) === norm(u.name))) throw new ToolError(`There is already a "${u.name}". Give item to change it.`);
        if (u.rate === undefined) throw new ToolError('A new entry needs a price.');
        const ref = pcol.doc();
        const order = all.reduce((x, p) => Math.max(x, Number.isInteger(p.order) ? p.order + 1 : 0), 0);
        await ref.set({ id: ref.id, name: u.name, description: u.description || '', unit: u.unit || 'ft', rate: u.rate,
          ...(u.seasonal ? { seasonal: true } : {}), order: Math.min(order, 9999), ...stamp, createdAt: FieldValue.serverTimestamp() });
        return { done: true, added: u.name, unit: u.unit || 'ft', price: cents(u.rate) };
      },
    },
    {
      name: 'edit_shift',
      title: 'Change a shift\'s clock-in or clock-out',
      description: 'Managers only. Corrects the times on one shift (a forgotten clock-out, a wrong clock-in). Get the shift id from get_timesheets. '
        + 'Times are local: "YYYY-MM-DD HH:MM", or just "HH:MM" for the shift\'s own day. A clock-out cannot be in the future. The shift then shows the manager who approved it.',
      inputSchema: {
        type: 'object',
        properties: {
          shift_id: { type: 'string', description: 'id from get_timesheets' },
          clock_in: { type: 'string', description: 'New clock-in, if it changes.' },
          clock_out: { type: 'string', description: 'New clock-out, if it changes (also closes a shift still on the clock).' },
        },
        required: ['shift_id'],
      },
      annotations: WRITE,
      run: async (me, a) => {
        const { ref, s, who } = await findShift(me, a.shift_id);
        const day = localDay(ms(s.start));
        const start = a.clock_in ? atLocal(a.clock_in, day) : ms(s.start);
        const end = a.clock_out ? atLocal(a.clock_out, day, start) : (s.end ? ms(s.end) : null);
        if (!a.clock_in && !a.clock_out) throw new ToolError('Say the new clock-in or clock-out.');
        checkShift(start, end);
        await ref.update({ start: Timestamp.fromMillis(start), end: end == null ? null : Timestamp.fromMillis(end), editedBy: me.uid, editedAt: FieldValue.serverTimestamp() });
        return { done: true, person: who, clockIn: when(start), clockOut: end == null ? 'still on the clock' : when(end), hours: end == null ? null : +((end - start) / 3600000).toFixed(2) };
      },
    },
    {
      name: 'add_break',
      title: 'Add an unpaid break to a shift',
      description: 'Managers only. Takes a break out of a finished shift by splitting it: the shift ends when the break starts, and a second shift starts when it ends. '
        + 'Give the shift id (get_timesheets), when the break started ("HH:MM" on the shift\'s day, or "YYYY-MM-DD HH:MM") and how many minutes it lasted. A shift still on the clock: clock it out first (edit_shift).',
      inputSchema: {
        type: 'object',
        properties: {
          shift_id: { type: 'string' },
          start: { type: 'string', description: 'When the break started.' },
          minutes: { type: 'number', description: 'How long, 1 to 240.' },
        },
        required: ['shift_id', 'start', 'minutes'],
      },
      annotations: WRITE,
      run: async (me, a) => {
        const { ref, s, who } = await findShift(me, a.shift_id);
        if (!s.end) throw new ToolError('That shift is still on the clock. Clock it out first (edit_shift), then add the break.');
        const mins = Math.round(Number(a.minutes));
        if (!(mins >= 1 && mins <= 240)) throw new ToolError('A break is 1 to 240 minutes.');
        const start = ms(s.start), end = ms(s.end);
        const b0 = atLocal(a.start, localDay(start), start), b1 = b0 + mins * 60000;
        if (!(b0 > start && b1 < end)) throw new ToolError(`The break has to fall inside the shift (${when(start)} to ${when(end)}).`);
        const nref = col(me.org, 'sessions').doc(`${s.repId}_${b1}`);
        await db.runTransaction(async (tx) => {
          if ((await tx.get(nref)).exists) throw new ToolError('There is already a shift starting then.');
          tx.update(ref, { end: Timestamp.fromMillis(b0), editedBy: me.uid, editedAt: FieldValue.serverTimestamp() });
          tx.set(nref, {
            repId: s.repId, start: Timestamp.fromMillis(b1), end: Timestamp.fromMillis(end), doors: 0,
            ...(s.jobId ? { jobId: s.jobId, jobName: s.jobName || '' } : {}),
            editedBy: me.uid, editedAt: FieldValue.serverTimestamp(),
          });
        });
        return { done: true, person: who, before: `${when(start)} to ${when(b0)}`, break: `${mins} min`, after: `${when(b1)} to ${when(end)}`, paidHours: +((end - start - mins * 60000) / 3600000).toFixed(2) };
      },
    },
    {
      name: 'add_shift',
      title: 'Add a missed shift',
      description: 'Managers only. Adds a finished shift for a teammate who forgot to clock in. Local times "YYYY-MM-DD HH:MM" (clock_out may be just "HH:MM" on the same day). Optional install (customer name or job id) the hours go to.',
      inputSchema: {
        type: 'object',
        properties: {
          person: { type: 'string', description: 'Teammate name' },
          clock_in: { type: 'string' },
          clock_out: { type: 'string' },
          job: { type: 'string', description: 'Optional: the install these hours were on.' },
        },
        required: ['person', 'clock_in', 'clock_out'],
      },
      annotations: WRITE,
      run: async (me, a) => {
        if (!me.manages) throw new ToolError('Only managers change timesheets.');
        const m = await findMember(me, a.person);
        if (!/^\d{4}-\d{2}-\d{2}/.test(str(a.clock_in, 20))) throw new ToolError('clock_in needs the date: "YYYY-MM-DD HH:MM".');
        const start = atLocal(a.clock_in, '');
        const end = atLocal(a.clock_out, localDay(start), start);
        checkShift(start, end);
        if (end == null) throw new ToolError('Give the clock-out too.');
        const job = a.job ? await findJob(me, a.job) : null;
        const ref = col(me.org, 'sessions').doc(`${m.uid}_${start}`);
        await db.runTransaction(async (tx) => {
          if ((await tx.get(ref)).exists) throw new ToolError('They already have a shift starting then.');
          tx.set(ref, {
            repId: m.uid, start: Timestamp.fromMillis(start), end: Timestamp.fromMillis(end), doors: 0,
            ...(job ? { jobId: job.id, jobName: str(job.customerName || job.address, 160) } : {}),
            editedBy: me.uid, editedAt: FieldValue.serverTimestamp(),
          });
        });
        return { done: true, person: m.name, clockIn: when(start), clockOut: when(end), hours: +((end - start) / 3600000).toFixed(2), job: job?.customerName || '' };
      },
    },
    {
      name: 'remove_shift',
      title: 'Remove a shift',
      description: 'Managers only. Deletes one shift from a timesheet (a duplicate, or a clock-in made by mistake). Shift id from get_timesheets.',
      inputSchema: { type: 'object', properties: { shift_id: { type: 'string' } }, required: ['shift_id'] },
      annotations: WRITE,
      run: async (me, a) => {
        const { ref, s, who } = await findShift(me, a.shift_id);
        await ref.delete();
        return { done: true, person: who, removed: `${when(ms(s.start))} to ${s.end ? when(ms(s.end)) : 'still on the clock'}` };
      },
    },
    {
      name: 'set_customer_stage',
      title: 'Move a customer to a stage, archive or bring back',
      description: 'Moves a customer on the pipeline (lead, contacted, appointment, quoted, sold, installed, lost, backburner) and/or archives or un-archives them. '
        + 'Find them with search_customers. Logged on their timeline.',
      inputSchema: {
        type: 'object',
        properties: {
          customer_id: { type: 'string' },
          stage: { type: 'string', enum: Object.keys(STAGE_LABEL) },
          archived: { type: 'boolean' },
        },
        required: ['customer_id'],
      },
      annotations: WRITE,
      run: async (me, a) => {
        const cid = str(a.customer_id, 64);
        if (!ID.test(cid)) throw new ToolError('Give a customer id (search_customers finds it).');
        const ref = col(me.org, 'customers').doc(cid);
        const c = (await ref.get()).data();
        if (!c || !(me.sells || c.ownerId === me.uid || c.assignedTo === me.uid)) throw new ToolError('No customer with that id that you can change.');
        const u = {};
        if (a.stage) {
          if (!STAGE_LABEL[a.stage]) throw new ToolError('Unknown stage.');
          if (a.stage !== c.stage) Object.assign(u, { stage: a.stage, stageAt: FieldValue.serverTimestamp() });
        }
        if (typeof a.archived === 'boolean' && a.archived !== (c.archived === true)) u.archived = a.archived;
        if (!Object.keys(u).length) return { done: true, customer: nameOf(c), changed: 'nothing (already that way)' };
        await ref.update({ ...u, updatedBy: me.uid, updatedAt: FieldValue.serverTimestamp() });
        if (u.stage) await logAct(me, cid, 'stage', `${STAGE_LABEL[c.stage] || c.stage} → ${STAGE_LABEL[u.stage]} (via Claude)`);
        if ('archived' in u) await logAct(me, cid, 'note', `${u.archived ? 'Archived' : 'Brought back from the archive'} (via Claude)`);
        return { done: true, customer: nameOf(c), stage: STAGE_LABEL[u.stage || c.stage], archived: 'archived' in u ? u.archived : c.archived === true };
      },
    },
    {
      name: 'update_customer',
      title: 'Update a customer',
      description: 'Changes the details on a customer: name, phone, email, street address, city/state/zip, or adds a line to their notes. '
        + 'Only the fields given change; the rest stay. Use search_customers or get_customer first to get the id, and say what you will change before calling. '
        + 'Saved on their timeline as changed by Claude.',
      inputSchema: {
        type: 'object',
        properties: {
          id: { type: 'string', description: 'Customer id from search_customers.' },
          first: { type: 'string' },
          last: { type: 'string' },
          phone: { type: 'string' },
          email: { type: 'string' },
          address: { type: 'string', description: 'Street address, e.g. 123 Main St.' },
          city: { type: 'string', description: 'City, state and zip, e.g. Springfield, IL 62701.' },
          addNote: { type: 'string', description: 'A line to add to the end of their notes (existing notes are kept).' },
        },
        required: ['id'],
      },
      annotations: WRITE,
      run: async (me, a) => {
        const id = str(a.id, 64);
        if (!id) throw new ToolError('Give a customer id (search_customers finds it).');
        const ref = col(me.org, 'customers').doc(id);
        const c = (await ref.get()).data();
        // Who may work a customer, same as the app's rules (canWork).
        if (!c || !(me.sells || c.ownerId === me.uid || c.assignedTo === me.uid)) throw new ToolError('No customer with that id that you can change.');
        const u = {};
        const changed = [];
        const set = (k, v, label) => {
          if (v === undefined || v === null) return;
          const val = str(v, k === 'email' ? 160 : 160);
          if (!val || val === (c[k] || '')) return;
          u[k] = val;
          changed.push(`${label}: ${val}`);
        };
        set('first', a.first, 'first name');
        set('last', a.last, 'last name');
        if (a.phone !== undefined && a.phone !== null) {
          const d = String(a.phone).replace(/\D/g, '').replace(/^1(?=\d{10}$)/, '');
          if (d.length !== 10) throw new ToolError('That phone number is not 10 digits.');
          const pretty = `(${d.slice(0, 3)}) ${d.slice(3, 6)}-${d.slice(6)}`;
          if (pretty !== c.phone) { u.phone = pretty; changed.push(`phone: ${pretty}`); }
        }
        if (a.email !== undefined && a.email !== null) {
          const e = str(a.email, 160).toLowerCase();
          if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(e)) throw new ToolError('That email address does not look right.');
          if (e !== (c.email || '')) { u.email = e; changed.push(`email: ${e}`); }
        }
        set('address', a.address, 'address');
        set('city', a.city, 'city');
        // A new address: the old map spot is wrong. Routes and maps look it up again.
        if ('address' in u || 'city' in u) { u.lat = null; u.lng = null; }
        const note = str(a.addNote, 1000);
        if (note) {
          u.notes = [c.notes, note].filter(Boolean).join('\n').slice(0, 10000);
          changed.push(`note added: ${note}`);
        }
        if (!changed.length) return { done: false, message: 'Nothing to change: those are already their details.' };
        await ref.update({ ...u, updatedAt: FieldValue.serverTimestamp(), updatedBy: me.uid });
        await ref.collection('activity').add({
          kind: 'note', by: me.uid, byName: me.name, at: FieldValue.serverTimestamp(),
          text: `Details changed (via Claude): ${changed.join('; ')}`.slice(0, 2000),
        });
        return { done: true, customer: nameOf({ ...c, ...u }), changed };
      },
    },
    {
      name: 'draft_quote',
      title: 'Draft a quote',
      description: 'Creates a DRAFT quote on a customer for a person to review in Porchlight before it is sent. Nothing goes to the customer. '
        + 'Build options from price book items (get_price_book) with quantities, or start from a saved template and set the feet. '
        + 'Quantities come from the person; do not guess them. Show the person the options and totals before calling.',
      inputSchema: {
        type: 'object',
        properties: {
          customer_id: { type: 'string', description: 'From search_customers.' },
          template: { type: 'string', description: 'Name of a saved quote template to start from (optional).' },
          feet: { type: 'number', description: 'With template: sets every per-foot line to this many feet.' },
          options: {
            type: 'array', maxItems: 20,
            description: 'Options the customer picks one of (ignored if template is given). Each: name, optional note, lines.',
            items: {
              type: 'object',
              properties: {
                name: { type: 'string' },
                note: { type: 'string' },
                lines: {
                  type: 'array', maxItems: 40,
                  items: {
                    type: 'object',
                    properties: {
                      item: { type: 'string', description: 'Price book name or id.' },
                      qty: { type: 'number' },
                      price: { type: 'number', description: 'Dollars per unit. Only for an item not in the price book.' },
                      unit: { type: 'string', enum: ['ft', 'each', 'flat'], description: 'Only for an item not in the price book.' },
                    },
                    required: ['item', 'qty'],
                  },
                },
              },
              required: ['name', 'lines'],
            },
          },
          message: { type: 'string', description: 'Note to the customer shown on the quote (optional).' },
        },
        required: ['customer_id'],
      },
      annotations: WRITE,
      run: async (me, a) => {
        if (!me.sells) throw new ToolError('Only closers and managers can make quotes.');
        const cid = str(a.customer_id, 64);
        const cRef = col(me.org, 'customers').doc(cid);
        const c = (await cRef.get()).data();
        if (!c) throw new ToolError('No customer with that id.');
        const [ps, st] = await Promise.all([col(me.org, 'priceBook').get(), db.doc(`orgs/${me.org}/settings/sales`).get()]);
        const prices = ps.docs.map((x) => x.data());
        const lineOf = (l) => {
          const want = norm(l.item);
          const p = prices.find((x) => x.id === l.item) || prices.find((x) => norm(x.name) === want)
            || (() => { const m = prices.filter((x) => norm(x.name).includes(want)); return m.length === 1 ? m[0] : null; })();
          const qty = Number(l.qty);
          if (!Number.isFinite(qty) || qty <= 0 || qty > 100000) throw new ToolError(`Quantity for "${l.item}" must be more than 0.`);
          if (p) {
            return { name: p.name, description: p.description || '', unit: p.unit || 'ft', qty, rate: Number(p.rate) || 0,
              ...(p.image ? { image: p.image } : {}), ...(p.seasonal ? { seasonal: true } : {}) };
          }
          if (typeof l.price !== 'number' || l.price < 0) {
            throw new ToolError(`"${l.item}" is not in the price book. Use get_price_book, or give a price for a one-off line.`);
          }
          return { name: str(l.item, 120), description: '', unit: ['ft', 'each', 'flat'].includes(l.unit) ? l.unit : 'each', qty, rate: Math.round(l.price * 100) };
        };
        let options, addons = [], message = str(a.message, 2000);
        if (a.template) {
          const ts = await col(me.org, 'quoteTemplates').get();
          const want = norm(a.template);
          const t = ts.docs.map((x) => x.data()).find((x) => norm(x.name) === want)
            || ts.docs.map((x) => x.data()).find((x) => norm(x.name).includes(want));
          if (!t) throw new ToolError(`No template named "${a.template}". get_price_book lists them.`);
          const feet = Number(a.feet);
          options = (t.options || []).map((o) => ({
            name: o.name || '', note: o.note || '', discount: Number(o.discount) || 0, photos: o.photos || [],
            lines: (o.lines || []).map((l) => ({ ...l, qty: l.unit === 'ft' && feet > 0 ? feet : l.qty })),
          }));
          addons = t.addons || [];
          if (!message) message = t.message || '';
        } else {
          if (!Array.isArray(a.options) || !a.options.length) throw new ToolError('Give at least one option with lines, or a template.');
          options = a.options.slice(0, 20).map((o, i) => ({
            name: str(o.name, 80) || `Option ${i + 1}`, note: str(o.note, 500), discount: 0, photos: [],
            lines: (Array.isArray(o.lines) ? o.lines : []).slice(0, 40).map(lineOf),
          }));
          if (options.some((o) => !o.lines.length)) throw new ToolError('Every option needs at least one line.');
        }
        const taxPct = Number(st.get('taxPct')) || 0;
        const depositPct = Number.isInteger(st.get('depositPct')) ? st.get('depositPct') : 50;
        const alphabet = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
        const token = Array.from(randomBytes(24), (b) => alphabet[b % alphabet.length]).join('');
        const id = `h${Date.now().toString(36)}${randomBytes(3).toString('hex')}`;
        const yymmdd = localDay(Date.now()).slice(2).replace(/-/g, '');
        const number = `Q-${yymmdd}-${randomBytes(2).readUInt16BE(0).toString(36).toUpperCase().padStart(3, '0').slice(-3)}`;
        const quote = {
          id, number, customerId: cid, customerName: nameOf(c), ownerId: me.uid, ownerName: me.name, token, message,
          status: 'draft', options, addons, picked: [], taxPct, depositPct, depositAmount: 0, discountPct: 0, discountAmount: 0,
          discountLabel: '', chosen: -1, mode: 'pick', kept: [], signedName: '', homeSale: true,
          sentAt: null, approvedAt: null, validUntil: null,
          updatedBy: me.uid, updatedAt: FieldValue.serverTimestamp(), createdAt: FieldValue.serverTimestamp(),
        };
        await col(me.org, 'quotes').doc(id).set(quote);
        await cRef.collection('activity').add({
          kind: 'note', text: `Quote ${number} started (drafted with Claude)`, by: me.uid, byName: me.name, at: FieldValue.serverTimestamp(),
        });
        const s = quoteSummary(quote);
        return {
          created: true, number, customer: nameOf(c), status: 'draft', options: s.options,
          next: 'Open the customer in Porchlight, check the quote, then send it from there.',
          app: PUBLIC_BASE ? `${PUBLIC_BASE}/app/` : undefined,
        };
      },
    },
  ];

  // --------------------------------------------------------------- helpers


  /** An active teammate by name (or uid). */
  async function findMember(me, q) {
    const want = norm(q);
    const all = (await col(me.org, 'members').where('active', '==', true).get()).docs.map((x) => ({ uid: x.id, name: x.get('name') || '', m: x.data() }));
    const hit = all.find((x) => x.uid === q || norm(x.name) === want)
      || (() => { const m = all.filter((x) => norm(x.name).split(' ').some((w) => w === want) || norm(x.name).startsWith(want)); return m.length === 1 ? m[0] : null; })();
    if (!hit) throw new ToolError(`No teammate matches "${q}". Team: ${all.map((x) => x.name).filter(Boolean).join(', ')}.`);
    return hit;
  }



  /** A shift by id, for a manager to change. */
  async function findShift(me, id) {
    if (!me.manages) throw new ToolError('Only managers change timesheets.');
    const sid = str(id, 200);
    if (!/^[A-Za-z0-9_-]{1,200}$/.test(sid)) throw new ToolError('Give the shift id from get_timesheets.');
    const ref = col(me.org, 'sessions').doc(sid);
    const s = (await ref.get()).data();
    if (!s) throw new ToolError('No shift with that id. get_timesheets lists them.');
    const who = (await col(me.org, 'members').doc(s.repId).get()).get('name') || 'Former teammate';
    return { ref, s, who };
  }

  /**
   * "YYYY-MM-DD HH:MM" or "HH:MM" (on [day]) in local time, with optional am/pm.
   * [after]: a bare "HH:MM" earlier than this goes to the next day (a shift past midnight, under 16 hours).
   */
  function atLocal(w, day, after = 0) {
    const m = /^(?:(\d{4}-\d{2}-\d{2})[ T])?(\d{1,2}):(\d{2})\s*(am|pm)?$/i.exec(str(w, 30));
    if (!m || (!m[1] && !isDay(day))) throw new ToolError(`"${str(w, 30)}" is not a time. Use "YYYY-MM-DD HH:MM" or "HH:MM".`);
    let h = Number(m[2]);
    const min = Number(m[3]);
    if (m[4]) { const pm = m[4].toLowerCase() === 'pm'; if (h < 1 || h > 12) throw new ToolError('Hours are 1 to 12 with am/pm.'); h = (h % 12) + (pm ? 12 : 0); }
    if (h > 23 || min > 59) throw new ToolError(`"${str(w, 30)}" is not a time.`);
    let t = dayStart(m[1] || day, TZ).getTime() + (h * 60 + min) * 60000;
    // Past midnight only for a real overnight shift (under 16 hours), so a
    // typo like 7:00 for 17:00 is refused instead of becoming 23 hours.
    if (!m[1] && after && t < after && t + DAY - after <= 16 * 3600000) t += DAY;
    return t;
  }

  /** The same checks the rules make: ends after it starts, not in the future, at most 24 hours. */
  function checkShift(start, end) {
    if (end == null) return;
    if (end <= start) throw new ToolError('The clock-out has to be after the clock-in.');
    if (end > Date.now() + 60000) throw new ToolError('The clock-out cannot be in the future.');
    if (end - start > DAY) throw new ToolError('That is over 24 hours. Check the dates.');
  }

  /** A line on a customer's timeline. */
  async function logAct(me, customerId, kind, text) {
    await col(me.org, 'customers').doc(customerId).collection('activity').add({
      kind, by: me.uid, byName: me.name, at: FieldValue.serverTimestamp(), text: String(text).slice(0, 2000),
    });
  }


  /** Same math as Quote in lib/crm/quote.dart. */
  function quoteTotals(q) {
    const sub = (o) => (o.lines || []).reduce((s, l) => s + Math.round((Number(l.qty) || 0) * (Number(l.rate) || 0)), 0);
    const isList = q.mode === 'list';
    const extras = [...new Set(q.picked || [])].filter((i) => i >= 0 && i < (q.addons || []).length)
      .reduce((s, i) => s + Math.round((Number(q.addons[i].qty) || 0) * (Number(q.addons[i].rate) || 0)), 0);
    const total = (o) => {
      const after = Math.max(0, sub(o) - (Number(o.discount) || 0));
      const pct = Math.round(after * Math.min(100, Math.max(0, Number(q.discountPct) || 0)) / 100);
      const flat = !isList || o.whole ? Math.max(0, Number(q.discountAmount) || 0) : 0;
      const disc = (Number(o.discount) || 0) + Math.min(after, pct + flat);
      const d = Math.max(0, sub(o) - disc) + extras;
      return d + Math.round(d * (Number(q.taxPct) || 0) / 100);
    };
    let chosen = null;
    if (isList && (q.kept || []).length) {
      const keep = [...new Set(q.kept)].filter((i) => i >= 0 && i < q.options.length);
      chosen = { name: keep.map((i) => q.options[i].name).join(' + '), discount: keep.reduce((s, i) => s + (Number(q.options[i].discount) || 0), 0),
        lines: keep.flatMap((i) => q.options[i].lines || []), whole: true };
    } else if (!isList && q.chosen >= 0 && q.chosen < (q.options || []).length) chosen = q.options[q.chosen];
    return { total, chosen };
  }

  function quoteSummary(q) {
    const { total, chosen } = quoteTotals(q);
    return {
      number: q.number, status: q.status, sentAtMs: ms(q.sentAt) || undefined, sent: when(ms(q.sentAt)), customer: q.customerName || '', customerId: q.customerId,
      by: q.ownerName || '', views: q.views || 0,
      options: (q.options || []).map((o) => ({
        name: o.name, total: cents(total(o)),
        lines: (o.lines || []).map((l) => `${l.name}: ${l.qty} ${l.unit === 'flat' ? '' : l.unit} @ ${cents(l.rate)}`.replace(/\s+@/, ' @')),
      })),
      ...(chosen ? { chosen: chosen.name, chosenTotal: cents(total(chosen)) } : {}),
    };
  }

  function invoiceSummary(i) {
    const fromLines = (i.lines || []).reduce((s, l) => s + Math.round((Number(l.qty) || 0) * (Number(l.rate) || 0)), 0);
    const totalCents = typeof i.total === 'number' ? i.total : fromLines + Math.round(fromLines * (Number(i.taxPct) || 0) / 100);
    const paidCents = (i.payments || []).reduce((s, p) => s + (Number(p.amount) || 0), 0);
    const balanceCents = Math.max(0, totalCents - paidCents);
    return { number: i.number, title: i.title || '', status: i.status, customer: i.customerName || '', total: cents(totalCents), paid: cents(paidCents),
      balance: cents(balanceCents), balanceCents, due: when(ms(i.dueAt)) };
  }

  // ------------------------------------------------------------- protocol

  // SETUP: describe your company here, the same as SYSTEM in assistant.js.
  const instructions = 'Porchlight is this company\'s CRM: leads, customers, appointments, quotes, invoices and installs. '
    + 'Every tool acts as the person who made this connector and sees only what they can see in the app. Times are in ' + TZ + '. '
    + 'Read tools are safe to call freely. book_appointment, schedule_install, set_follow_up and save_price change the schedule, customers and price list, and draft_quote creates a draft quote. '
    + 'Nothing here sends anything to a customer.';

  async function handle(msg, me) {
    const { id, method, params = {} } = msg || {};
    const reply = (result) => ({ jsonrpc: '2.0', id, result });
    const fail = (code, message) => ({ jsonrpc: '2.0', id: id ?? null, error: { code, message } });
    if (!msg || msg.jsonrpc !== '2.0' || typeof method !== 'string') return fail(-32600, 'Invalid request');
    const notification = id === undefined;
    switch (method) {
      case 'initialize': {
        const v = MCP_PROTOCOLS.includes(params.protocolVersion) ? params.protocolVersion : MCP_PROTOCOLS[0];
        return reply({ protocolVersion: v, capabilities: { tools: { listChanged: false } }, serverInfo: { name: 'porchlight', title: 'Porchlight', version: '1.0.0' }, instructions });
      }
      case 'ping':
        return reply({});
      case 'tools/list':
        return reply({ tools: tools.map(({ run, ...t }) => t) });
      case 'tools/call': {
        const t = tools.find((x) => x.name === params.name);
        if (!t) return fail(-32602, `Unknown tool: ${params.name}`);
        try {
          const out = await t.run(me, params.arguments || {});
          return reply({ content: [{ type: 'text', text: JSON.stringify(out, null, 1) }], structuredContent: out, isError: false });
        } catch (e) {
          if (e instanceof ToolError) return reply({ content: [{ type: 'text', text: e.message }], isError: true });
          throw e;
        }
      }
      default:
        if (notification || method.startsWith('notifications/')) return null;
        return fail(-32601, `Method not found: ${method}`);
    }
  }

  /** The person a connector token belongs to, or null. */
  async function auth(token) {
    if (!/^[\w-]{20,64}$/.test(token || '')) return null;
    // Stored as a hash. A link made before that is moved over on first use.
    let ref = db.doc(`private/mcpKeys/keys/${keyHash(token)}`);
    let k = (await ref.get()).data();
    if (!k) {
      const old = db.doc(`private/mcpKeys/keys/${token}`);
      k = (await old.get()).data();
      if (!k) return null;
      await ref.set(k);
      await old.delete();
      await db.doc(`private/mcpKeys/users/${k.org}_${k.uid}`).set({ hash: keyHash(token) }).catch(() => null);
    }
    const me = await whoFor(k.org, k.uid);
    if (!me) return null;
    // Last used, at most once an hour (shown in the app).
    if (Date.now() - ms(k.lastUsedAt) > 3600 * 1000) await ref.update({ lastUsedAt: FieldValue.serverTimestamp() }).catch(() => null);
    return me;
  }

  /** The HTTP side: POST JSON-RPC (one message or a batch), JSON back. */
  async function serve(req, res, logger) {
    res.set('Cache-Control', 'no-store');
    // Token from the path (/api/mcp/{token}) or an Authorization header.
    const fromPath = String(req.path || '').split('/').filter(Boolean).pop();
    const bearer = String(req.get('authorization') || '').replace(/^Bearer\s+/i, '');
    const token = /^[\w-]{20,64}$/.test(fromPath || '') ? fromPath : bearer;
    if (req.method === 'GET' || req.method === 'DELETE') return void res.status(405).set('Allow', 'POST').send('');
    if (req.method !== 'POST') return void res.status(405).send('');
    const me = await auth(token);
    if (!me) return void res.status(401).json({ jsonrpc: '2.0', id: null, error: { code: -32001, message: 'This Porchlight connector link is not valid. Make a new one in the app: Account > Connect Claude.' } });
    let body = req.body;
    if (typeof body === 'string' || Buffer.isBuffer(body)) {
      try {
        body = JSON.parse(String(body));
      } catch {
        return void res.status(400).json({ jsonrpc: '2.0', id: null, error: { code: -32700, message: 'Parse error' } });
      }
    }
    const batch = Array.isArray(body);
    const out = [];
    for (const m of (batch ? body : [body]).slice(0, 20)) {
      try {
        const r = await handle(m, me);
        if (r) out.push(r);
      } catch (e) {
        logger?.error?.('mcp tool failed', { method: m?.method, tool: m?.params?.name, err: String(e?.message || e) });
        out.push({ jsonrpc: '2.0', id: m?.id ?? null, error: { code: -32603, message: 'Something went wrong on the Porchlight side.' } });
      }
    }
    if (!out.length) return void res.status(202).send('');
    res.status(200).json(batch ? out : out[0]);
  }

  return { serve, handle, tools, whoFor, auth };
}
