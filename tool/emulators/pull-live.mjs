// Saves a READ-ONLY copy of the live company's data to this computer, so the
// app can be tried on real jobs, materials and books in the local emulators
// without any way of changing the live project. See README.md.
//
//   LIVE_TOKEN="$(gcloud auth print-access-token)" node tool/emulators/pull-live.mjs [folder]
//
// It only ever sends reads (runQuery / GET). The copy goes OUTSIDE the repo
// (default: ../live-copy next to the repo folder) and must never be committed:
// it holds customer names and addresses, pay rates and bank transactions.
//
// Left out on purpose, so the copy cannot reach anyone or anything outside:
//   - secrets and sign-ins: the top-level `private` collection, API keys,
//     bank links, integrations, Stripe sessions, calendar and connector links,
//     push tokens, and any field whose name says token / secret / password / key;
//   - outbound things: webhooks, queued emails, campaigns, text threads;
//   - every phone number and email address (replaced with made-up ones).
import { mkdirSync, createWriteStream, writeFileSync } from 'node:fs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';

const PROJECT = 'your-project-id';
const ORG = process.env.LIVE_ORG || 'your-company-id';
const token = (process.env.LIVE_TOKEN || '').trim();
if (!token) {
  console.error('Set LIVE_TOKEN to a Google access token for an account that can read the project (see the top of this file).');
  process.exit(1);
}
const here = dirname(fileURLToPath(import.meta.url));
const out = resolve(process.argv[2] || resolve(here, '../../../live-copy'));
if (out.startsWith(resolve(here, '../..'))) {
  console.error('The copy must live outside the repo, so it can never be committed.');
  process.exit(1);
}
mkdirSync(out, { recursive: true });

const ROOT = `projects/${PROJECT}/databases/(default)/documents`;
const API = `https://firestore.googleapis.com/v1/${ROOT}`;
const headers = { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' };

// Collections under the company that never come down (at any depth).
const SKIP = new Set([
  'private', 'apiKeys', 'bankLinks', 'integrations', 'webhooks', 'tokens', 'calendar',
  'stripeOpen', 'stripePayments', 'stripeSessions', 'pendingEmails', 'campaigns', 'subscribers',
  'smsConsent', 'messages', 'chats', 'posts', 'metaEvents', 'adClicks', 'courseKeys', 'hlIgnored',
  'agreements', 'employeeAgreements', 'automationLog', 'paymentAlerts',
]);
const SECRET_KEY = /token|secret|password|passwd|apikey|api_key|accesskey|privatekey|^key$|signature|sig$/i;
const fake = (kind, v) => {
  const h = createHash('sha256').update(String(v)).digest('hex');
  return kind === 'phone' ? `801555${String(parseInt(h.slice(0, 6), 16) % 10000).padStart(4, '0')}` : `person-${h.slice(0, 8)}@example.test`;
};
const EMAIL = /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g;
const PHONE = /(?:\+?1[-. ]?)?\(?\b[2-9]\d{2}\)?[-. ]\d{3}[-. ]\d{4}\b|\+1[2-9]\d{9}\b/g;

/** Firestore REST fields with secrets dropped and contact details replaced. */
function scrub(fields) {
  const o = {};
  for (const [k, v] of Object.entries(fields || {})) {
    if (SECRET_KEY.test(k)) continue;
    o[k] = scrubValue(k, v);
  }
  return o;
}
function scrubValue(k, v) {
  if (v.mapValue) return { mapValue: { fields: scrub(v.mapValue.fields) } };
  if (v.arrayValue) return { arrayValue: { values: (v.arrayValue.values || []).map((x) => scrubValue(k, x)) } };
  if (typeof v.stringValue === 'string' && v.stringValue) {
    if (/phone|mobile|^cell$|^tel$|forwardTo/i.test(k)) return { stringValue: fake('phone', v.stringValue) };
    if (/email/i.test(k)) return { stringValue: fake('email', v.stringValue) };
    // An address or a number typed into some other field (a note, a text's body).
    if (/url|path|receipt|sku/i.test(k)) return v;
    const s = v.stringValue.replace(EMAIL, (m) => fake('email', m)).replace(PHONE, (m) => fake('phone', m.replace(/\D/g, '')));
    if (s !== v.stringValue) return { stringValue: s };
  }
  return v;
}

async function call(url, body) {
  for (let i = 0; ; i++) {
    const r = await fetch(url, body ? { method: 'POST', headers, body: JSON.stringify(body) } : { headers });
    if (r.ok) return r.json();
    if (i < 4 && (r.status === 429 || r.status >= 500)) { await new Promise((s) => setTimeout(s, 1500 * (i + 1))); continue; }
    throw new Error(`${r.status} ${(await r.text()).slice(0, 300)}`);
  }
}

const file = createWriteStream(resolve(out, 'firestore.jsonl'));
const counts = {};
let kept = 0, skipped = 0;
const write = (name, fields) => {
  const path = name.slice(ROOT.length + 1);
  file.write(JSON.stringify({ path, fields: scrub(fields) }) + '\n');
  kept++;
};

// 1. The company document and everything under it, in pages by name.
const orgName = `${ROOT}/orgs/${ORG}`;
const org = await call(`${API}/orgs/${ORG}`);
write(org.name, org.fields);
let last = null;
for (;;) {
  const q = { structuredQuery: {
    from: [{ allDescendants: true }],
    orderBy: [{ field: { fieldPath: '__name__' }, direction: 'ASCENDING' }],
    limit: 1000,
    ...(last ? { startAt: { values: [{ referenceValue: last }], before: false } } : {}),
  } };
  const rows = (await call(`${API}/orgs/${ORG}:runQuery`, q)).filter((r) => r.document);
  for (const { document: d } of rows) {
    const segs = d.name.slice(orgName.length + 1).split('/');
    // Collection names sit at the even positions: jobs/{id}/photos/{id}.
    if (segs.some((s, i) => i % 2 === 0 && SKIP.has(s))) { skipped++; continue; }
    counts[segs[0]] = (counts[segs[0]] || 0) + 1;
    write(d.name, d.fields);
  }
  if (rows.length < 1000) break;
  last = rows[rows.length - 1].document.name;
  process.stdout.write(`\r${kept} documents...`);
}

// 2. The profile of each person on the team (not their push tokens or inbox).
const people = [];
const members = await call(`${API}/orgs/${ORG}/members?pageSize=300`);
for (const m of members.documents || []) {
  const uid = m.name.split('/').pop();
  people.push({ uid, name: m.fields?.name?.stringValue || '', role: m.fields?.role?.stringValue || '', active: m.fields?.active?.booleanValue === true });
  try {
    const u = await call(`${API}/users/${uid}`);
    write(u.name, u.fields);
  } catch { /* no profile */ }
}
// 3. The number counters (order numbers and the like).
try {
  for (const c of (await call(`${API}/counters?pageSize=300`)).documents || []) write(c.name, c.fields);
} catch { /* none */ }

await new Promise((r) => file.end(r));
writeFileSync(resolve(out, 'people.json'), JSON.stringify({ org: ORG, pulledAt: new Date().toISOString(), people }, null, 2));
console.log(`\rSaved ${kept} documents to ${out} (${skipped} left out).`);
console.log(Object.entries(counts).sort((a, b) => b[1] - a[1]).map(([k, n]) => `${k} ${n}`).join(', '));
