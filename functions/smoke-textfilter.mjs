// Emulator smoke test for the text filter and "next automation". Not deployed.
//   firebase emulators:exec --only firestore --project demo-porchlight "node smoke-textfilter.mjs"
import assert from 'node:assert/strict';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

process.env.GCLOUD_PROJECT = 'demo-porchlight';
const { textFilter, nextAutomations, reachOf, WEB_CONSENT_PREFIX, WEB_CONSENT_SOURCE } = await import('./index.js');
const db = getFirestore();
const org = 'tf';
await db.doc(`orgs/${org}`).set({ name: 'Your Company' });
const consent = (id, phone, extra = {}) => db.doc(`orgs/${org}/smsConsent/${id}`).set({
  customerId: id, phone, source: WEB_CONSENT_SOURCE, text: `${WEB_CONSENT_PREFIX} Msg rates apply.`, at: Timestamp.now(), ...extra,
});
const reason = async (p) => { try { return await p; } catch (e) { return e.message; } };

await db.doc(`orgs/${org}/customers/a`).set({ first: 'Ann', phone: '8015550001', smsOk: true, stage: 'quoted' });
await consent('a', '8015550001');
// No consent.
await db.doc(`orgs/${org}/customers/b`).set({ first: 'Bo', phone: '8015550002', smsOk: true });
assert.equal(await reason(textFilter(org, '+18015550002', 'Hi', 'b', { purpose: 'info' })), 'no-web-consent');
// Info passes, and gets the sender name and STOP line.
const ok = await textFilter(org, '+18015550001', 'Your quote is ready https://your-project-id.web.app/q?x', 'a', { purpose: 'info', auto: true });
assert.match(ok, /^Your Company: Your quote/);
assert.match(ok, /Reply STOP to opt out\.$/);
// Marketing needs its own opt-in.
assert.equal(await reason(textFilter(org, '+18015550001', 'Leave us a review', 'a', { purpose: 'marketing' })), 'no-marketing-consent');
await consent('a', '8015550001', { marketing: true });
// Even with a marketing opt-in: marketing is email only, never a text.
assert.equal(await reason(textFilter(org, '+18015550001', 'Leave us a review', 'a', { purpose: 'marketing' })), 'no-marketing-consent');
// Content.
assert.equal(await reason(textFilter(org, '+18015550001', 'See bit.ly/abc', 'a', {})), 'link-shortener');
assert.equal(await reason(textFilter(org, '+18015550001', 'Free beer at install', 'a', {})), 'prohibited-content');
assert.equal(await reason(textFilter(org, '+18015550001', 'x'.repeat(1700), 'a', {})), 'too-long');
// STOP on the number blocks every customer with it.
await db.doc(`orgs/${org}/smsOptOuts/+18015550001`).set({ phone: '+18015550001' });
assert.equal(await reason(textFilter(org, '+18015550001', 'Hi', 'a', {})), 'opted-out');
await db.doc(`orgs/${org}/smsOptOuts/+18015550001`).delete();
// Do not disturb: nothing automatic, but a text someone types still goes.
await db.doc(`orgs/${org}/customers/a`).set({ paused: true }, { merge: true });
assert.equal(await reason(textFilter(org, '+18015550001', 'Reminder', 'a', { auto: true })), 'paused');
assert.equal(await textFilter(org, '+18015550001', 'On my way', 'a', {}), 'On my way');
await db.doc(`orgs/${org}/customers/a`).set({ paused: false }, { merge: true });
const blocks = await db.collection(`orgs/${org}/textBlocks`).get();
assert.ok(blocks.size >= 6, 'blocks are logged');

// Reach and next.
await db.doc(`orgs/${org}/customers/e`).set({ first: 'Em', email: 'em@x.com', stage: 'quoted' });
await db.doc(`orgs/${org}/quotes/qe`).set({ customerId: 'e', number: 'Q-9', status: 'sent', sentAt: Timestamp.now(), token: 't'.repeat(24) });
await db.doc(`orgs/${org}/automations/settings`).set({ quoteFollowUp: { on: true, days: 3 }, reviewUrl: 'https://g.page/r/x/review' });
let n = await nextAutomations(org, 'e');
assert.equal(n.reach.email, true);
assert.equal(n.reach.text, false);
assert.equal(n.next[0].name, 'Quote Q-9 follow-up');
assert.equal(n.next[0].channel, 'email');
// Phone only, opted in: informational by text; review (marketing) blocked without the marketing box.
await db.doc(`orgs/${org}/customers/p`).set({ first: 'Pi', phone: '8015550003', smsOk: true, stage: 'quoted' });
await consent('p', '8015550003');
await db.doc(`orgs/${org}/quotes/qp`).set({ customerId: 'p', number: 'Q-10', status: 'sent', sentAt: Timestamp.now(), token: 'u'.repeat(24) });
n = await nextAutomations(org, 'p');
assert.equal(n.next.find((x) => x.name === 'Quote Q-10 follow-up').channel, 'text');
assert.equal(n.next.find((x) => x.name === 'Review request').channel, 'none');
// Nothing on file.
await db.doc(`orgs/${org}/customers/z`).set({ first: 'Zed', stage: 'quoted' });
await db.doc(`orgs/${org}/quotes/qz`).set({ customerId: 'z', number: 'Q-11', status: 'sent', sentAt: Timestamp.now(), token: 'v'.repeat(24) });
n = await nextAutomations(org, 'z');
assert.equal(n.next[0].channel, 'none');
assert.match(n.next[0].why, /No email or phone/);
assert.ok(await reachOf(org, 'z', {}));
console.log('smoke-textfilter: all good');
process.exit(0);
