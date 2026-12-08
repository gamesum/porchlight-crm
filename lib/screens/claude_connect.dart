import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import '../ai_consent.dart';

/// Connect Claude: a private connector link (functions/mcp.js) this person
/// adds in Claude, so Claude can look up their schedule, customers, hours,
/// inventory and tools, and (after asking) move stock or draft a quote. It
/// acts as them and sees only what they can see here.
Future<void> showClaudeConnect(BuildContext context) async {
  if (!await ensureAiConsent(context) || !context.mounted) return;
  final m = ScaffoldMessenger.of(context);
  Map<String, dynamic> r;
  try {
    r = await _link('get');
  } catch (e) {
    snack(m, 'Could not reach Porchlight. Check your connection.');
    return;
  }
  if (!context.mounted) return;
  await showSheet<void>(context, (ctx) => _Sheet(url: r['url'] as String?, linked: r['linked'] == true || r['url'] != null, lastUsed: r['lastUsedAt'] as int?));
}

Future<Map<String, dynamic>> _link(String action) async {
  final r = await FirebaseFunctions.instance
      .httpsCallable('mcpLink')
      .call<Map<String, dynamic>>({'org': team.orgId, 'action': action});
  return Map<String, dynamic>.from(r.data);
}

class _Sheet extends StatefulWidget {
  final String? url;
  final bool linked;
  final int? lastUsed;
  const _Sheet({required this.url, required this.linked, this.lastUsed});
  @override
  State<_Sheet> createState() => _SheetState();
}

class _SheetState extends State<_Sheet> {
  late String? url = widget.url;
  // A link is kept only as a hash, so it can be shown just once, when made.
  late bool linked = widget.linked;
  bool busy = false;

  Future<void> _do(String action, String done) async {
    final m = ScaffoldMessenger.of(context);
    setState(() => busy = true);
    try {
      final r = await _link(action);
      if (mounted) {
        setState(() {
          url = r['url'] as String?;
          linked = r['linked'] == true || url != null;
        });
      }
      snack(m, done);
    } catch (_) {
      snack(m, 'Could not do that. Check your connection.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> _sure(String title, String body, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(yes)),
          ],
        ),
      ) ==
      true;

  Widget _step(int n, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CircleAvatar(radius: 11, backgroundColor: C.blue, child: Text('$n', style: const TextStyle(fontSize: 12, color: Colors.white, fontWeight: FontWeight.w700))),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(height: 1.35))),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final u = url;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Connect Claude', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            const Text(
              'Ask Claude things like "what\'s my next install?", "how are my hours this week?", "how many 100 ft spools are on Truck 2?" '
              'or "who hasn\'t clocked out?" and it answers from Porchlight. It can also move stock and draft quotes, '
              'but it asks you first, and a quote is only a draft until you send it from here.',
              style: TextStyle(color: C.ink2),
            ),
            const SizedBox(height: 6),
            const Text('Claude sees only what you can see in Porchlight.', style: TextStyle(color: C.ink2, fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            if (!linked)
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: busy ? null : () => _do('make', 'Link made. Copy it into Claude now.'),
                  style: FilledButton.styleFrom(backgroundColor: C.blue, padding: const EdgeInsets.symmetric(vertical: 14)),
                  icon: const Icon(Icons.link_rounded),
                  label: const Text('Make my connector link'),
                ),
              )
            else ...[
              if (u == null)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(12)),
                  child: Text(
                    'Claude is connected.${widget.lastUsed != null ? ' Last used ${fmtDay(DateTime.fromMillisecondsSinceEpoch(widget.lastUsed!))}.' : ''} '
                    'The link works like a password, so it is shown only once, when it is made. '
                    'To add Porchlight to Claude again, make a new link below (the old one stops).',
                    style: const TextStyle(height: 1.35),
                  ),
                )
              else ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(12)),
                child: SelectableText(u, style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5)),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: busy
                      ? null
                      : () async {
                          await Clipboard.setData(ClipboardData(text: u));
                          if (context.mounted) snack(ScaffoldMessenger.of(context), 'Copied. Keep it private: it works like a password.');
                        },
                  style: FilledButton.styleFrom(backgroundColor: C.blue, padding: const EdgeInsets.symmetric(vertical: 14)),
                  icon: const Icon(Icons.copy_rounded),
                  label: const Text('Copy link'),
                ),
              ),
              if (widget.lastUsed != null && u == widget.url)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Last used by Claude ${fmtDay(DateTime.fromMillisecondsSinceEpoch(widget.lastUsed!))}.',
                      style: const TextStyle(fontSize: 12.5, color: C.muted)),
                ),
              const SizedBox(height: 6),
              const Text('Copy it now: for safety it is not shown again.', style: TextStyle(fontSize: 12.5, color: C.muted)),
              ],
              const SizedBox(height: 16),
              const Text('Add it to Claude', style: TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              _step(1, 'On a computer, open claude.ai, then Settings > Connectors.'),
              _step(2, 'Click "Add custom connector". Name it Porchlight and paste the link. Leave the advanced settings empty.'),
              _step(3, 'In a chat, turn Porchlight on from the tools menu. It works in the Claude phone app too once it is added.'),
              TextButton.icon(
                onPressed: () => launchUrl(Uri.parse('https://claude.ai/settings/connectors'), mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: const Text('Open Claude connector settings'),
              ),
              const Divider(height: 24),
              TextButton(
                onPressed: busy
                    ? null
                    : () async {
                        if (await _sure('Make a new link?', 'The old link stops working. Remove the old connector in Claude and add the new link. '
                            'Do this if you shared the link by mistake.', 'Make a new link')) {
                          await _do('reset', 'New link made. Put it in Claude in place of the old one.');
                        }
                      },
                child: const Text('Make a new link (stops the old one)'),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () async {
                        if (await _sure('Turn off Claude?', 'Claude loses access to Porchlight right away.', 'Turn off')) {
                          await _do('off', 'Claude is disconnected.');
                        }
                      },
                style: TextButton.styleFrom(foregroundColor: C.red),
                child: const Text('Turn off'),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}
