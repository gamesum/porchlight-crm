import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'customer_screen.dart' show PageBar;

const apiBase = 'https://your-project-id.web.app/api/v1';
const apiDocs = 'https://your-project-id.web.app/api-docs';

/// What a webhook can listen for, in the words the screen shows.
const hookEvents = {
  'customer.created': 'New customer or lead',
  'customer.stage_changed': 'Customer moves to a new stage',
  'quote.approved': 'Quote approved',
  'invoice.paid': 'Invoice paid in full',
  'subscriber.created': 'New mailing list signup',
  'inventory.low': 'Inventory item drops to its reorder point',
};

final _when = DateFormat('MMM d, h:mm a');

/// Business Settings > Connections: API keys and webhooks, for Zapier, Make
/// or a partner's own software. Everything is written by the manageApiKey and
/// manageWebhook functions; this screen only reads.
class ConnectionsScreen extends StatefulWidget {
  const ConnectionsScreen({super.key});
  @override
  State<ConnectionsScreen> createState() => _ConnectionsScreenState();
}

class _ConnectionsScreenState extends State<ConnectionsScreen> {
  bool busy = false;

  CollectionReference<Map<String, dynamic>> _col(String name) =>
      FirebaseFirestore.instance.collection('orgs/${team.orgId}/$name');

  Future<Map<String, dynamic>?> _call(String fn, Map<String, dynamic> data, {Duration? timeout}) async {
    final m = ScaffoldMessenger.of(context);
    setState(() => busy = true);
    try {
      final callable = FirebaseFunctions.instance
          .httpsCallable(fn, options: HttpsCallableOptions(timeout: timeout ?? const Duration(seconds: 70)));
      final r = await callable.call<Map<String, dynamic>>({'org': team.orgId, ...data});
      return r.data;
    } on FirebaseFunctionsException catch (e) {
      snack(m, e.message ?? 'That did not work.');
    } catch (_) {
      snack(m, 'That did not go through. Check your connection.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
    return null;
  }

  Future<void> _copy(String text, String what) async {
    final m = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: text));
    snack(m, '$what copied.');
  }

  Future<bool> _confirm(String title, String body, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(yes, style: const TextStyle(color: C.red))),
          ],
        ),
      ) ==
      true;

  // ---- API keys

  Future<void> _newKey() async {
    final nameC = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('New API key'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: nameC,
            autofocus: true,
            maxLength: 60,
            decoration: const InputDecoration(labelText: 'Name', hintText: 'Zapier, Make, Partner CRM...'),
          ),
          const Text('Anyone with the key can read and change your customers, so give it only to tools you trust.',
              style: TextStyle(fontSize: 13, color: C.muted)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, nameC.text.trim()), child: const Text('Create')),
        ],
      ),
    );
    nameC.dispose();
    if (name == null || name.isEmpty) return;
    final r = await _call('manageApiKey', {'action': 'create', 'name': name});
    final key = r?['key'] as String?;
    if (key == null || !mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Copy your key now'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('This is the only time it is shown. Paste it into the tool you are connecting.'),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(10)),
            child: SelectableText(key, style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
          ),
          const FieldLabel('HighLevel webhook URL'),
          const Text('For a HighLevel workflow\'s Webhook action: method POST, this URL, no headers.',
              style: TextStyle(fontSize: 13, color: C.muted)),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(10)),
            child: SelectableText('$apiBase/highlevel?key=$key', style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => _copy('$apiBase/highlevel?key=$key', 'HighLevel URL'), child: const Text('Copy HighLevel URL')),
          TextButton(onPressed: () => _copy(key, 'Key'), child: const Text('Copy key')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
        ],
      ),
    );
  }

  Future<void> _revoke(Map<String, dynamic> k) async {
    final ok = await _confirm('Delete "${k['name']}"?',
        'Anything using this key stops working right away. This cannot be undone.', 'Delete key');
    if (ok) await _call('manageApiKey', {'action': 'revoke', 'id': k['id']});
  }

  // ---- HighLevel

  Future<void> _connectHighLevel() async {
    final tokenC = TextEditingController(), locC = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Connect HighLevel'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text(
              'In HighLevel, open Settings > Private Integrations > Create new integration. Give it the scopes '
              'View Contacts and View Opportunities, then copy its token here. The location id is in '
              'Settings > Business Profile.',
              style: TextStyle(fontSize: 13, color: C.muted),
            ),
            TextField(
              controller: tokenC,
              obscureText: true,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Private integration token', hintText: 'pit-...'),
            ),
            TextField(controller: locC, autocorrect: false, decoration: const InputDecoration(labelText: 'Location id')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Connect')),
        ],
      ),
    );
    final token = tokenC.text.trim(), loc = locC.text.trim();
    tokenC.dispose();
    locC.dispose();
    if (ok != true || token.isEmpty || loc.isEmpty) return;
    final r = await _call('highLevel', {'action': 'connect', 'token': token, 'locationId': loc});
    if (r != null) await _syncHighLevel();
  }

  Future<void> _syncHighLevel() async {
    final m = ScaffoldMessenger.of(context);
    final r = await _call('highLevel', {'action': 'sync'}, timeout: const Duration(minutes: 9));
    if (r != null) snack(m, 'HighLevel synced: ${_hlSummary(r)}.');
  }

  Future<void> _disconnectHighLevel() async {
    if (await _confirm('Disconnect HighLevel?',
        'The nightly sync stops and the token is deleted. Customers already synced stay.', 'Disconnect')) {
      await _call('highLevel', {'action': 'disconnect'});
    }
  }

  String _hlSummary(Map r) {
    int n(String k) => (r[k] as num?)?.toInt() ?? 0;
    return [
      '${n('contacts')} contacts',
      if (n('created') > 0) '${n('created')} added',
      if (n('updated') > 0) '${n('updated')} updated',
      if (n('stageMoves') > 0) '${n('stageMoves')} moved stage',
    ].join(', ');
  }

  Widget _highLevel() => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: _col('integrations').doc('highlevel').snapshots(),
        builder: (context, snap) {
          final s = snap.data?.data() ?? const <String, dynamic>{};
          final on = s['connected'] == true;
          final err = (s['lastError'] as String?) ?? '';
          final last = s['lastResult'] as Map?;
          final onlyHere = (last?['onlyHere'] as num?)?.toInt() ?? 0;
          return _card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ListTile(
              leading: Icon(Icons.sync_rounded, color: on ? C.blue : C.muted),
              title: const Text('HighLevel', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(
                !on
                    ? 'Not connected. Connect it and every HighLevel contact and pipeline stage comes into Porchlight each night.'
                    : s['syncing'] == true
                        ? 'Syncing now...'
                        : last == null
                            ? 'Connected. Not synced yet.'
                            : 'Synced ${_ago(s['lastSyncAt'])}: ${_hlSummary(last)}.'
                                '${onlyHere > 0 ? '\n$onlyHere open leads are in Porchlight but not HighLevel.' : ''}'
                                '\nRuns every night at 2:30 AM.',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
            if (err.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Last try failed: $err', style: const TextStyle(fontSize: 12.5, color: C.red)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Wrap(spacing: 4, children: [
                if (!on) TextButton(onPressed: busy ? null : _connectHighLevel, child: const Text('Connect HighLevel')),
                if (on) TextButton(onPressed: busy ? null : _syncHighLevel, child: const Text('Sync now')),
                if (on) TextButton(onPressed: busy ? null : _connectHighLevel, child: const Text('Change token')),
                if (on)
                  TextButton(
                    onPressed: busy ? null : _disconnectHighLevel,
                    child: const Text('Disconnect', style: TextStyle(color: C.red)),
                  ),
              ]),
            ),
          ]));
        },
      );

  // ---- webhooks

  Future<void> _editHook([Map<String, dynamic>? h]) async {
    final urlC = TextEditingController(text: h?['url'] as String? ?? '');
    final picked = <String>{...((h?['events'] as List?)?.cast<String>() ?? const ['customer.created'])};
    final secret = h?['secret'] as String?;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(h == null ? 'New webhook' : 'Webhook'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: urlC,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(labelText: 'Send to (https://...)', hintText: 'https://hooks.zapier.com/...'),
              ),
              const FieldLabel('When'),
              for (final e in hookEvents.entries)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: picked.contains(e.key),
                  title: Text(e.value),
                  onChanged: (v) => set(() => v == true ? picked.add(e.key) : picked.remove(e.key)),
                ),
              if (secret != null) ...[
                const FieldLabel('Signing secret'),
                Row(children: [
                  Expanded(
                    child: Text('${secret.substring(0, 12)}...',
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 13, color: C.ink2)),
                  ),
                  TextButton(onPressed: () => _copy(secret, 'Secret'), child: const Text('Copy')),
                ]),
                const Text('Optional: lets the receiving app check a request really came from Porchlight.',
                    style: TextStyle(fontSize: 12.5, color: C.muted)),
              ],
            ]),
          ),
          actions: [
            if (h != null)
              TextButton(onPressed: () => Navigator.pop(ctx, 'delete'), child: const Text('Delete', style: TextStyle(color: C.red))),
            if (h != null) TextButton(onPressed: () => Navigator.pop(ctx, 'test'), child: const Text('Send test')),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
          ],
        ),
      ),
    );
    final url = urlC.text.trim();
    urlC.dispose();
    if (action == null || !mounted) return;
    if (action == 'delete') {
      if (await _confirm('Delete this webhook?', 'Porchlight stops sending to $url.', 'Delete')) {
        await _call('manageWebhook', {'action': 'delete', 'id': h!['id']});
      }
      return;
    }
    if (action == 'test') return _test(h!);
    await _call('manageWebhook', {
      'action': 'save',
      if (h != null) 'id': h['id'],
      'url': url,
      'events': picked.toList(),
      'on': h?['on'] ?? true,
    });
  }

  Future<void> _toggle(Map<String, dynamic> h, bool on) =>
      _call('manageWebhook', {'action': 'save', 'id': h['id'], 'url': h['url'], 'events': h['events'], 'on': on});

  Future<void> _test(Map<String, dynamic> h) async {
    final r = await _call('manageWebhook', {'action': 'test', 'id': h['id']});
    if (r == null || !mounted) return;
    final err = (r['error'] as String?) ?? '';
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(err.isEmpty ? 'Test delivered' : 'Test did not go through'),
        content: Text(err.isEmpty
            ? '${h['url']} answered ${r['status']}. Porchlight sent a "ping" event.'
            : '${h['url']} did not accept it: $err.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  // ---- layout

  Widget _section(String title, String blurb, VoidCallback onAdd, String addLabel) => Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
            TextButton.icon(
              onPressed: busy ? null : onAdd,
              icon: const Icon(Icons.add_rounded),
              label: Text(addLabel),
            ),
          ]),
          Text(blurb, style: const TextStyle(color: C.ink2, fontSize: 14)),
        ]),
      );

  Widget _card(Widget child) => Container(
        margin: const EdgeInsets.only(top: 8),
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(12)),
        child: child,
      );

  String _ago(dynamic t) => t is Timestamp ? _when.format(t.toDate()) : 'never';

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Column(children: [
            const PageBar('Connections'),
            if (busy) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 40), children: [
                const Text(
                  'Connect Porchlight to Zapier, Make, or a partner\'s own software. An API key lets a tool '
                  'read and update your customers. A webhook tells a tool the moment something happens here.',
                  style: TextStyle(color: C.ink2, fontSize: 14.5),
                ),
                _card(Column(children: [
                  ListTile(
                    leading: const Icon(Icons.link_rounded, color: C.blue),
                    title: const Text('API address'),
                    subtitle: const Text(apiBase, style: TextStyle(fontFamily: 'monospace', fontSize: 12.5)),
                    trailing: IconButton(
                      tooltip: 'Copy',
                      onPressed: () => _copy(apiBase, 'Address'),
                      icon: const Icon(Icons.copy_rounded, size: 20),
                    ),
                  ),
                  const Divider(height: 1, color: C.line),
                  ListTile(
                    leading: const Icon(Icons.menu_book_outlined, color: C.blue),
                    title: const Text('API guide'),
                    subtitle: const Text('Every endpoint and webhook, with examples. Send this to your partner.'),
                    trailing: const Icon(Icons.open_in_new_rounded, size: 20, color: C.muted),
                    onTap: () => launchUrl(Uri.parse(apiDocs)),
                  ),
                ])),
                const Padding(
                  padding: EdgeInsets.only(top: 24),
                  child: Text('HighLevel', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                ),
                _highLevel(),
                _section('API keys', 'Each tool gets its own key, so you can cut one off without breaking the others. '
                    'A key stops working if the person who made it leaves or loses access.', _newKey, 'New key'),
                StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: _col('apiKeys').orderBy('createdAt', descending: true).snapshots(),
                  builder: (context, snap) {
                    final keys = snap.data?.docs.map((d) => d.data()).toList() ?? const [];
                    if (snap.connectionState == ConnectionState.waiting && keys.isEmpty) {
                      return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
                    }
                    if (keys.isEmpty) return _card(const ListTile(title: Text('No keys yet.', style: TextStyle(color: C.muted))));
                    return _card(Column(children: [
                      for (final (i, k) in keys.indexed) ...[
                        if (i > 0) const Divider(height: 1, color: C.line),
                        ListTile(
                          leading: const Icon(Icons.key_rounded, color: C.ink2),
                          title: Text(k['name'] as String? ?? 'Key', style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text(
                            '${k['prefix'] ?? 'pl_'}...  ·  by ${k['createdByName'] ?? ''}  ·  last used ${_ago(k['lastUsedAt'])}',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                          trailing: IconButton(
                            tooltip: 'Delete key',
                            onPressed: busy ? null : () => _revoke(k),
                            icon: const Icon(Icons.delete_outline_rounded, color: C.muted),
                          ),
                        ),
                      ],
                    ]));
                  },
                ),
                _section('Webhooks', 'Porchlight posts to these addresses when the events you pick happen. '
                    'In Zapier, use "Webhooks by Zapier > Catch Hook" and paste its address here.', _editHook, 'New webhook'),
                StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: _col('webhooks').orderBy('createdAt').snapshots(),
                  builder: (context, snap) {
                    final hooks = snap.data?.docs.map((d) => d.data()).toList() ?? const [];
                    if (snap.connectionState == ConnectionState.waiting && hooks.isEmpty) {
                      return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
                    }
                    if (hooks.isEmpty) {
                      return _card(const ListTile(title: Text('No webhooks yet.', style: TextStyle(color: C.muted))));
                    }
                    return _card(Column(children: [
                      for (final (i, h) in hooks.indexed) ...[
                        if (i > 0) const Divider(height: 1, color: C.line),
                        _hookTile(h),
                      ],
                    ]));
                  },
                ),
              ]),
            ),
          ]),
        ),
      );

  Widget _hookTile(Map<String, dynamic> h) {
    final err = (h['lastError'] as String?) ?? '';
    final events = ((h['events'] as List?) ?? const []).map((e) => hookEvents[e] ?? '$e').join(', ');
    final last = h['lastAt'] == null
        ? 'Nothing sent yet'
        : err.isEmpty
            ? 'Last sent ${_ago(h['lastAt'])}: OK'
            : 'Last try ${_ago(h['lastAt'])} failed: $err';
    return ListTile(
      onTap: busy ? null : () => _editHook(h),
      leading: Icon(Icons.webhook_rounded, color: h['on'] == true ? C.blue : C.muted),
      title: Text(h['url'] as String? ?? '', maxLines: 1, overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5)),
      subtitle: Text('$events\n$last', style: TextStyle(fontSize: 12.5, color: err.isEmpty ? C.ink2 : C.red)),
      isThreeLine: true,
      trailing: Switch(value: h['on'] == true, onChanged: busy ? null : (v) => _toggle(h, v)),
    );
  }
}
