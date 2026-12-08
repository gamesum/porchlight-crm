import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../team.dart';
import '../theme.dart';
import '../utils.dart';

/// Owner: make photos uploaded before uploads were shrunk as light as new
/// ones (functions/shrink_old.js). Asks first, then shows progress.
Future<void> shrinkOldPhotos(BuildContext context) async {
  final m = ScaffoldMessenger.of(context);
  if (!team.isOwner) return snack(m, 'Only the owner can do this.');
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Make old photos lighter?'),
      content: const Text(
        'Photos uploaded before today are often 3-8 MB each. This replaces each big one with a lighter copy '
        '(the same size new uploads are), so they load faster. Links keep working.\n\n'
        'Catalog, tool, lesson, customer, quote and chat photos. Receipts and your logo are left as they are. '
        'It can take a few minutes and can\'t be undone.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Make them lighter')),
      ],
    ),
  );
  if (go != true || !context.mounted) return;
  await showDialog<void>(context: context, barrierDismissible: false, builder: (_) => const _Progress());
}

class _Progress extends StatefulWidget {
  const _Progress();
  @override
  State<_Progress> createState() => _ProgressState();
}

class _ProgressState extends State<_Progress> {
  int checked = 0, shrunk = 0, saved = 0;
  String folder = '';
  String? error;
  bool done = false;

  static const _names = {'inventory': 'catalog and tools', 'training': 'lessons', 'customerPhotos': 'customers', 'quotePhotos': 'quotes', 'chat': 'chat'};

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final fn = FirebaseFunctions.instance.httpsCallable('shrinkOldPhotos', options: HttpsCallableOptions(timeout: const Duration(minutes: 9)));
    Map<String, dynamic>? next;
    try {
      do {
        final r = await fn.call<Map<String, dynamic>>({'org': team.orgId, if (next != null) 'next': next});
        final d = Map<String, dynamic>.from(r.data);
        if (!mounted) return;
        setState(() {
          checked += (d['checked'] as num? ?? 0).toInt();
          shrunk += (d['shrunk'] as num? ?? 0).toInt();
          saved += ((d['before'] as num? ?? 0) - (d['after'] as num? ?? 0)).toInt();
          folder = d['folder'] as String? ?? folder;
        });
        next = d['next'] == null ? null : Map<String, dynamic>.from(d['next'] as Map);
      } while (next != null);
      if (mounted) setState(() => done = true);
    } on FirebaseFunctionsException catch (e) {
      if (mounted) setState(() => error = e.message ?? 'It stopped. Run it again to pick up the rest.');
    } catch (_) {
      if (mounted) setState(() => error = 'It stopped (connection). Run it again to pick up the rest.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final mb = (saved / (1024 * 1024)).toStringAsFixed(1);
    return AlertDialog(
      scrollable: true,
      title: Text(done ? 'Done' : error != null ? 'Stopped' : 'Making photos lighter…'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (!done && error == null) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 10),
          if (folder.isNotEmpty) Text('Now: ${_names[folder] ?? folder}', style: const TextStyle(color: C.ink2)),
        ],
        Text('Looked at $checked files. Made $shrunk lighter, saving $mb MB.'),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: const TextStyle(color: C.red))),
      ]),
      actions: [
        if (done || error != null) FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }
}
