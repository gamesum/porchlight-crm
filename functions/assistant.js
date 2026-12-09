// Ask Claude: the chat bubble managers have on every screen.
//
// Claude answers questions about all of Porchlight with the same tools as
// the Claude connector (functions/mcp.js): schedule, customers, pipeline,
// timesheets, inventory, tools, price list. Those run as the manager, with
// their role's view. Tools that change something (adjust_inventory,
// draft_quote) never run here: Claude's call comes back as a proposal, and
// it only happens when the person taps Approve (op 'apply').
//
// Secret: ANTHROPIC_API_KEY. Questions count against the same daily caps as
// Claude in Inventory (private/invAssist/*).

import { createHash, randomBytes } from 'node:crypto';
// Loaded on first use (see index.js: keeps every function's cold start short).
let Anthropic;
import { ASK_PER_DAY, ASSIST_MODEL, ORG_ASK_PER_DAY } from './shared.js';

const MAX_STEPS = 8; // tool rounds per question
const MAX_TURNS = 24;
const MAX_IMAGES = 4;
const MAX_KEPT_IMAGES = 8;
const MAX_IMAGE_B64 = 6 * 1024 * 1024;
const IMAGE_TYPES = ['image/jpeg', 'image/png', 'image/webp', 'image/gif'];
const MAX_RESULT = 60000; // characters of one tool result sent back to Claude

// SETUP: describe your company here (trade, service area, what you sell), and
// the same in `instructions` in functions/mcp.js. The key: SERVICES.md#anthropic-claude.
const SYSTEM = `You are the assistant inside Porchlight, the app this company runs on: leads, appointments, customers, quotes, invoices and installs.
You are talking with a manager. Answer their questions by looking things up with the tools; never guess numbers, names or dates. Today's date and who they are are given below, so you don't need whoami for that.
When a question needs several lookups that don't depend on each other, call those tools together in one turn instead of one after another.
Tools that change something (book_appointment, schedule_install, set_follow_up, save_price, draft_quote, update_customer) are not run when you call them: the call is shown to the person as a proposal to approve. Call each one once with exactly what you mean, then tell them what you proposed. Never say it is done.
For quotes, quantities and measurements come from the person; do not invent them.
Appointments: book_appointment books a customer (it also moves an existing one) or cancels; schedule_install sets an install's crew, start and hours; set_follow_up sets or dismisses a follow-up; save_price edits the price list. Times are the company's local time; work out the exact date from today's date.
To add or fix a customer's details (address, phone, email, name, a note), find them with search_customers, then call update_customer with only the fields that change. If the person gives a full address, split it: street in address, "City, ST zip" in city.
Write for a phone screen: short, plain words, the answer first. Plain text only: no markdown (no **bold**, no # headings, no tables). Simple lines starting with "- " are fine for lists.`;

export function makeAssistant({ db, HttpsError, FieldValue, mcp, claude, bucket = null, TZ = 'America/Denver', logger = console }) {
  const str = (v, n = 200) => String(v ?? '').trim().slice(0, n);
  const ID = /^(?!__.*__$)[A-Za-z0-9_-]{1,64}$/;
  const localDay = (t) => new Intl.DateTimeFormat('en-CA', { timeZone: TZ, year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date(t));
  const writes = new Set(mcp.tools.filter((t) => t.annotations?.readOnlyHint === false).map((t) => t.name));
  // Same order every time, so the tools + instructions prefix caches.
  const toolDefs = mcp.tools.map((t) => ({ name: t.name, description: t.description, input_schema: t.inputSchema }));

  async function who(org, uid) {
    const me = await mcp.whoFor(org, uid);
    if (!me) throw new HttpsError('permission-denied', 'Not on this team.');
    if (!me.manages) throw new HttpsError('permission-denied', 'Ask Claude is for managers.');
    return me;
  }

  async function countUse(me) {
    const ref = db.doc(`private/invAssist/use/${me.org}_${me.uid}`);
    const all = db.doc(`private/invAssist/org/${me.org}`);
    const day = localDay(Date.now());
    await db.runTransaction(async (tx) => {
      const d = (await tx.get(ref)).data() || {};
      const o = (await tx.get(all)).data() || {};
      const n = d.day === day ? Number(d.n) || 0 : 0;
      const on = o.day === day ? Number(o.n) || 0 : 0;
      if (n >= ASK_PER_DAY) throw new HttpsError('resource-exhausted', `That's ${ASK_PER_DAY} questions today. It resets tomorrow.`);
      if (on >= ORG_ASK_PER_DAY) throw new HttpsError('resource-exhausted', 'The team has used today\'s Claude questions. It resets tomorrow.');
      tx.set(ref, { day, n: n + 1, at: FieldValue.serverTimestamp() });
      tx.set(all, { day, n: on + 1, at: FieldValue.serverTimestamp() });
    });
  }

  /** The app's conversation → Claude's. Pictures stay with their message (newest 8). */
  function messagesFrom(d, refOf = () => null) {
    const raw = Array.isArray(d.messages) ? d.messages.slice(-MAX_TURNS) : [];
    const okImg = (x) => IMAGE_TYPES.includes(x?.type) && typeof x?.data === 'string' && x.data.length > 0 && x.data.length <= MAX_IMAGE_B64 && /^[A-Za-z0-9+/=]+$/.test(x.data.slice(0, 200));
    let budget = MAX_KEPT_IMAGES;
    const keep = raw.map(() => []);
    for (let i = raw.length - 1; i >= 0; i--) {
      if (raw[i]?.role === 'assistant' || !Array.isArray(raw[i]?.images)) continue;
      keep[i] = raw[i].images.filter(okImg).slice(0, Math.min(MAX_IMAGES, Math.max(0, budget)));
      budget -= keep[i].length;
    }
    const out = [];
    let n = 0;
    raw.forEach((m, i) => {
      const role = m?.role === 'assistant' ? 'assistant' : 'user';
      const text = str(m?.text, 6000);
      if (!text) return;
      const content = [...keep[i].flatMap((x) => {
        const ref = refOf(x);
        return [{ type: 'text', text: `Picture ${++n}${ref ? ` (ref ${ref})` : ''}:` }, { type: 'image', source: { type: 'base64', media_type: x.type, data: x.data } }];
      }), { type: 'text', text }];
      if (out.length && out[out.length - 1].role === role) out[out.length - 1].content.push(...content);
      else out.push({ role, content });
    });
    while (out.length && out[0].role !== 'user') out.shift();
    if (!out.length || out[out.length - 1].role !== 'user') throw new HttpsError('invalid-argument', 'Ask something.');
    return out;
  }

  /** A plain sentence for a proposal. */
  async function labelOf(me, name, a, ctx = {}) {
    if (name === 'adjust_inventory') {
      const verb = { receive: 'Receive', transfer: 'Move', adjust: Number(a.qty) < 0 ? 'Take off' : 'Add', writeoff: 'Write off' }[a.type] || 'Change';
      const where = [a.from && `from ${a.from}`, a.to && `to ${a.to}`, a.place && `at ${a.place}`].filter(Boolean).join(' ');
      return `${verb} ${Math.abs(Number(a.qty) || 0)} ${str(a.item, 80)}${where ? ` ${where}` : ''}${a.note ? ` (${str(a.note, 80)})` : ''}`;
    }
    if (name === 'draft_quote') {
      let who = str(a.customer_id, 64);
      if (ID.test(who)) {
        const c = (await db.doc(`orgs/${me.org}/customers/${who}`).get()).data();
        if (c) who = [c.first, c.last].filter(Boolean).join(' ') || c.address || who;
      }
      const opts = Array.isArray(a.options) ? a.options.length : 0;
      return `Draft a quote for ${who}${a.template ? ` from the ${str(a.template, 60)} template${a.feet ? `, ${a.feet} ft` : ''}` : opts ? ` with ${opts} option${opts === 1 ? '' : 's'}` : ''} (a draft; nothing is sent)`;
    }
    if (name === 'receive_stock') {
      const ls = (Array.isArray(a.lines) ? a.lines : []).map((l) => `${Number(l?.qty) || 0} ${str(l?.item, 60)}${l?.cost != null && l?.cost !== '' ? ` @ $${Number(l.cost).toFixed(2)}` : ''}${l?.new ? ' (new)' : ''}`);
      return `Receive at ${str(a.place, 60)}${a.vendor ? ` from ${str(a.vendor, 60)}` : ''}: ${ls.join(', ')}${a.picture ? ' (receipt kept)' : ''}`;
    }
    if (name === 'stock_order') {
      const ls = (Array.isArray(a.lines) ? a.lines : []).map((l) => `${Number(l?.qty) || 0} ${str(l?.item, 60)}`).join(', ');
      if (a.action === 'cancel') return `Cancel order #${str(a.order, 20)}`;
      if (a.action === 'receive') return `Receive order #${str(a.order, 20)} at ${str(a.place, 60)}: ${ls || 'everything still due'}`;
      return `New ${a.status === 'ordered' ? '' : 'draft '}order${a.vendor ? ` from ${str(a.vendor, 60)}` : ''}: ${ls}`;
    }
    if (name === 'save_tool') {
      const bits = ['name', 'category', 'brand', 'model', 'serial', 'qty', 'place', 'condition', 'cost', 'notes']
        .filter((k) => a[k] !== undefined && a[k] !== null && a[k] !== '')
        .map((k) => (k === 'cost' ? `$${Number(a.cost).toFixed(2)} each` : `${k} ${str(a[k], 60)}`));
      return a.tool ? `Change tool ${str(a.tool, 60)}: ${bits.join(', ') || 'nothing'}` : `Add tool: ${bits.join(', ')}`;
    }
    if (name === 'update_tool') {
      const verb = { take: 'Check out', return: 'Put back', repair: 'Flag for repair:', missing: 'Flag missing:', good: 'Back in service:' }[a.action] || 'Update';
      return `${verb} ${str(a.tool, 60)}`;
    }
    if (name === 'log_materials') {
      const ls = (Array.isArray(a.lines) ? a.lines : []).map((l) => `${Number(l?.qty) || 0} ${str(l?.item, 60)}`).join(', ');
      return `${a.returned ? 'Return' : 'Log used'} on ${str(a.job, 60)} ${a.returned ? 'to' : 'from'} ${str(a.from, 60)}: ${ls}`;
    }
    if (name === 'book_appointment') {
      if (a.action === 'cancel') return `Cancel appointment ${str(a.appointment_id, 40)}`;
      let who = str(a.customer_id, 64);
      if (ID.test(who)) {
        const c = (await db.doc(`orgs/${me.org}/customers/${who}`).get()).data();
        if (c) who = [c.first, c.last].filter(Boolean).join(' ') || c.address || who;
      }
      return `Book ${who} for ${str(a.start, 20)}${a.minutes ? ` (${Number(a.minutes)} min)` : ''}${a.closer ? ` with ${str(a.closer, 60)}` : ''}`;
    }
    if (name === 'schedule_install') {
      const bits = [a.crew && `crew ${(Array.isArray(a.crew) ? a.crew : [a.crew]).join(', ')}`, a.add && `add ${[].concat(a.add).join(', ')}`,
        a.remove && `remove ${[].concat(a.remove).join(', ')}`, a.start && `start ${str(a.start, 20)}`, a.hours && `${Number(a.hours)} hours`].filter(Boolean);
      return `Install for ${str(a.job, 60)}: ${bits.join(', ')}`;
    }
    if (name === 'set_follow_up') {
      let who = str(a.customer_id, 64);
      if (ID.test(who)) {
        const c = (await db.doc(`orgs/${me.org}/customers/${who}`).get()).data();
        if (c) who = [c.first, c.last].filter(Boolean).join(' ') || c.address || who;
      }
      if (a.dismiss) return `Dismiss the follow-up for ${who} (no follow-up)`;
      return `Follow up with ${who}: ${str(a.next_step, 80) || 'follow up'}, ${str(a.when, 20) || 'tomorrow 9:00'}${a.assign_to ? `, for ${str(a.assign_to, 60)}` : ''}`;
    }
    if (name === 'save_price') {
      if (a.remove) return `Remove ${str(a.item, 80)} from the price list`;
      const bits = [a.name && a.item && `name ${str(a.name, 80)}`, a.price != null && `$${Number(a.price).toFixed(2)}${a.unit ? `/${a.unit}` : ''}`,
        a.price == null && a.unit && `unit ${a.unit}`, a.description && 'description', a.seasonal != null && (a.seasonal ? 'seasonal' : 'not seasonal')].filter(Boolean);
      return `${a.item ? `Change price list: ${str(a.item, 80)}` : `Add to price list: ${str(a.name, 80)}`}${bits.length ? ` (${bits.join(', ')})` : ''}`;
    }
    if (name === 'set_item_photo') {
      const n = ctx.pictureNo?.get(str(a.picture, 40).replace(/^ref\s*/i, ''));
      return `Use ${n ? `picture ${n}` : 'the picture'} as the photo for ${str(a.item, 80)}`;
    }
    if (name === 'merge_inventory_items') {
      const list = (Array.isArray(a.merge) ? a.merge : [a.merge]).filter(Boolean).map((x) => str(x, 80));
      return `Merge ${list.join(', ')} into ${str(a.keep, 80)} (stock moves over; the duplicate${list.length === 1 ? ' is' : 's are'} hidden)`;
    }
    if (name === 'save_inventory_item') {
      const bits = ['unit', 'sku', 'category', 'vendor', 'min', 'reorderQty'].filter((k) => a[k] !== undefined && a[k] !== null && a[k] !== '').map((k) => `${k} ${str(a[k], 40)}`);
      if (a.cost !== undefined && a.cost !== null) bits.push(`cost $${Number(a.cost).toFixed(2)}`);
      const head = a.item ? `Change inventory item ${str(a.item, 80)}${a.name ? ` (name: ${str(a.name, 80)})` : ''}` : `Add inventory item ${str(a.name, 80)}`;
      const pic = a.picture ? ctx.pictureNo?.get(str(a.picture, 40).replace(/^ref\s*/i, '')) : null;
      return `${head}${bits.length ? `: ${bits.join(', ')}` : ''}${a.picture ? `; photo: ${pic ? `picture ${pic}` : 'the picture'}` : ''}${Number(a.qty) > 0 ? `; receive ${Number(a.qty)} at ${str(a.place, 60)}` : ''}`;
    }
    if (name === 'update_customer') {
      let who = str(a.id, 64);
      if (ID.test(who)) {
        const c = (await db.doc(`orgs/${me.org}/customers/${who}`).get()).data();
        if (c) who = [c.first, c.last].filter(Boolean).join(' ') || c.address || who;
      }
      const parts = [
        a.first && `first name ${str(a.first, 60)}`, a.last && `last name ${str(a.last, 60)}`,
        a.phone && `phone ${str(a.phone, 30)}`, a.email && `email ${str(a.email, 80)}`,
        a.address && `address ${str(a.address, 100)}`, a.city && `city ${str(a.city, 80)}`,
        a.addNote && `note "${str(a.addNote, 100)}"`,
      ].filter(Boolean);
      return `Update ${who}: ${parts.join(', ') || 'no changes'}`;
    }
    if (['edit_shift', 'add_break', 'remove_shift'].includes(name)) {
      let who = 'a shift', at = '';
      const sid = str(a.shift_id, 200);
      if (/^[A-Za-z0-9_-]{1,200}$/.test(sid)) {
        const sh = (await db.doc(`orgs/${me.org}/sessions/${sid}`).get()).data();
        if (sh) {
          who = (await db.doc(`orgs/${me.org}/members/${sh.repId}`).get()).get('name') || 'Former teammate';
          at = new Intl.DateTimeFormat('en-US', { timeZone: TZ, weekday: 'short', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }).format(sh.start.toDate());
        }
      }
      const shift = `${who}'s shift${at ? ` from ${at}` : ''}`;
      if (name === 'remove_shift') return `Remove ${shift} from the timesheet`;
      if (name === 'add_break') return `Take a ${Number(a.minutes) || 0} min unpaid break out of ${shift}, starting ${str(a.start, 20)}`;
      return `Change ${shift}: ${[a.clock_in && `clock in ${str(a.clock_in, 20)}`, a.clock_out && `clock out ${str(a.clock_out, 20)}`].filter(Boolean).join(', ') || 'no changes'}`;
    }
    if (name === 'add_shift') {
      return `Add a shift for ${str(a.person, 60)}: ${str(a.clock_in, 20)} to ${str(a.clock_out, 20)}${a.job ? ` on ${str(a.job, 60)}` : ''}`;
    }
    if (name === 'set_customer_stage') {
      let who = str(a.customer_id, 64);
      if (ID.test(who)) {
        const c = (await db.doc(`orgs/${me.org}/customers/${who}`).get()).data();
        if (c) who = [c.first, c.last].filter(Boolean).join(' ') || c.address || who;
      }
      return `${[a.stage && `Move ${who} to ${a.stage}`, typeof a.archived === 'boolean' && `${a.archived ? 'Archive' : 'Un-archive'} ${a.stage ? 'them' : who}`].filter(Boolean).join(' and ') || `No change for ${who}`}`;
    }
    return name;
  }

  /** Pictures they sent, saved (once each) so a tool can use one as an item photo. data → ref. */
  async function savePictures(me, d) {
    const refs = new Map();
    if (!bucket) return refs;
    const imgs = (Array.isArray(d.messages) ? d.messages.slice(-MAX_TURNS) : [])
      .filter((m) => m?.role !== 'assistant' && Array.isArray(m?.images))
      .flatMap((m) => m.images.slice(0, MAX_IMAGES))
      .filter((x) => IMAGE_TYPES.includes(x?.type) && typeof x?.data === 'string' && x.data.length > 0 && x.data.length <= MAX_IMAGE_B64)
      .slice(-MAX_KEPT_IMAGES);
    await Promise.all(imgs.map(async (x) => {
      const ref = createHash('sha256').update(x.data).digest('hex').slice(0, 24);
      try {
        const f = bucket().file(`orgs/${me.org}/claudeUploads/${ref}`);
        const [ok] = await f.exists();
        if (!ok) await f.save(Buffer.from(x.data, 'base64'), { resumable: false, contentType: x.type, metadata: { metadata: { by: me.uid } } });
        refs.set(x.data, ref);
      } catch (e) {
        logger.warn('assistant: picture not saved', String(e?.message || e));
      }
    }));
    return refs;
  }

  async function ask(me, d) {
    const refs = await savePictures(me, d);
    const conv = messagesFrom(d, (x) => refs.get(x.data) || null);
    const pictureNo = new Map();
    for (const m of conv) for (const b of m.content) {
      const hit = b.type === 'text' && /^Picture (\d+) \(ref ([a-f0-9]{24})\):$/.exec(b.text);
      if (hit) pictureNo.set(hit[2], Number(hit[1]));
    }
    await countUse(me);
    const system = [{ type: 'text', text: SYSTEM, cache_control: { type: 'ephemeral' } }, { type: 'text', text: `Today: ${localDay(Date.now())} (${TZ}). Talking with ${me.name || 'a manager'} (${me.roles.join(', ')}).` }];
    const proposals = [];
    const looked = [];
    let reply = '';
    Anthropic ??= (await import('@anthropic-ai/sdk')).default;
    for (let step = 0; step < MAX_STEPS; step++) {
      let r;
      try {
        r = await (await claude()).beta.messages.create({
          model: ASSIST_MODEL, max_tokens: 16000,
          betas: ['server-side-fallback-2026-07-01'], fallbacks: 'default',
          // Lookups and short answers: low effort keeps it quick (a few seconds per round).
          output_config: { effort: 'low' },
          system, tools: toolDefs, messages: conv,
        });
      } catch (e) {
        if (e instanceof Anthropic.RateLimitError) throw new HttpsError('resource-exhausted', 'Claude is busy. Try again in a minute.');
        if (e instanceof Anthropic.AuthenticationError) throw new HttpsError('failed-precondition', 'Claude is not set up for Porchlight yet.');
        if (e instanceof Anthropic.BadRequestError) {
          logger.error('assistant: bad request', String(e.message));
          throw new HttpsError('invalid-argument', 'Claude could not read that. Try a shorter message or a smaller picture.');
        }
        if (e instanceof Anthropic.APIError) {
          logger.error('assistant: api error', e.status, String(e.message));
          throw new HttpsError('unavailable', 'Claude did not answer. Try again.');
        }
        throw e;
      }
      if (r.stop_reason === 'refusal') return { reply: 'Claude could not help with that one.', proposals: [], looked };
      conv.push({ role: 'assistant', content: r.content });
      reply = r.content.filter((b) => b.type === 'text').map((b) => b.text).join('\n').trim() || reply;
      if (r.stop_reason === 'pause_turn') continue;
      const calls = r.content.filter((b) => b.type === 'tool_use');
      if (!calls.length) break;
      const results = [];
      for (const call of calls) {
        const tool = mcp.tools.find((t) => t.name === call.name);
        if (!tool) {
          results.push({ type: 'tool_result', tool_use_id: call.id, content: `No tool called ${call.name}.`, is_error: true });
          continue;
        }
        if (writes.has(call.name)) {
          const id = `p${randomBytes(9).toString('hex')}`;
          proposals.push({ id, tool: call.name, args: call.input || {}, label: await labelOf(me, call.name, call.input || {}, { pictureNo }) });
          results.push({ type: 'tool_result', tool_use_id: call.id, content: 'Not done yet: this is shown to the person as a proposal, and it only happens if they approve it. Tell them what you proposed; do not call it again.' });
          continue;
        }
        try {
          const out = await tool.run(me, call.input || {});
          looked.push(tool.title || tool.name);
          const text = JSON.stringify(out);
          results.push({ type: 'tool_result', tool_use_id: call.id, content: text.length > MAX_RESULT ? `${text.slice(0, MAX_RESULT)}… (cut off; ask for a narrower range)` : text });
        } catch (e) {
          results.push({ type: 'tool_result', tool_use_id: call.id, content: e?.message || 'That lookup failed.', is_error: true });
        }
      }
      // All results in one message (keeps parallel calls working).
      conv.push({ role: 'user', content: results });
      if (step === MAX_STEPS - 1) reply = reply || 'That took too many lookups. Try asking something narrower.';
    }
    return { reply: str(reply, 8000), proposals, looked: [...new Set(looked)] };
  }

  /** Runs the proposals the person approved. Each runs once, even if approved twice. */
  async function apply(me, d) {
    const list = (Array.isArray(d.proposals) ? d.proposals : []).slice(0, 20);
    if (!list.length) throw new HttpsError('invalid-argument', 'Nothing to approve.');
    const results = [];
    for (const p of list) {
      const id = str(p?.id, 40);
      const label = str(p?.label, 300);
      const tool = mcp.tools.find((t) => t.name === p?.tool);
      if (!/^p[a-f0-9]{18}$/.test(id) || !tool || !writes.has(tool.name)) {
        results.push({ ok: false, label, error: 'That can\'t be approved here.' });
        continue;
      }
      const mark = db.doc(`private/invAssist/applied/${me.org}_${id}`);
      try {
        await mark.create({ at: FieldValue.serverTimestamp(), uid: me.uid, tool: tool.name });
      } catch {
        results.push({ ok: true, label, already: true });
        continue;
      }
      try {
        const out = await tool.run(me, p.args && typeof p.args === 'object' ? p.args : {});
        results.push({ ok: true, label, result: out });
      } catch (e) {
        await mark.delete().catch(() => null); // let them try again
        results.push({ ok: false, label, error: e?.message || 'That did not go through.' });
      }
    }
    return { results, done: results.filter((x) => x.ok).length };
  }

  async function call(req) {
    const uid = req.auth?.uid;
    if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
    const d = req.data || {};
    const org = str(d.org, 64);
    if (!ID.test(org)) throw new HttpsError('invalid-argument', 'org missing');
    const me = await who(org, uid);
    if (d.op === 'ask') return ask(me, d);
    if (d.op === 'apply') return apply(me, d);
    throw new HttpsError('invalid-argument', 'Unknown op.');
  }

  return { call, messagesFrom, labelOf };
}
