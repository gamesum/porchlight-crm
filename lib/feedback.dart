import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'team.dart';
import 'theme.dart';

/// Account > Send feedback: an idea or a problem, straight to the people who
/// make Porchlight (functions/index.js `feedback`), not to the company.
Future<void> showFeedback(BuildContext context, {String page = ''}) async {
  final m = ScaffoldMessenger.of(context);
  final sent = await showSheet<bool>(context, (_) => _FeedbackSheet(page: page));
  if (sent == true) m.showSnackBar(const SnackBar(content: Text('Thanks! We read every message.')));
}

class _FeedbackSheet extends StatefulWidget {
  final String page;
  const _FeedbackSheet({required this.page});
  @override
  State<_FeedbackSheet> createState() => _FeedbackSheetState();
}

class _FeedbackSheetState extends State<_FeedbackSheet> {
  final text = TextEditingController();
  int kind = 0;
  bool busy = false;
  String? error;
  static const _kinds = ['idea', 'problem', 'other'];

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (text.text.trim().length < 3) {
      setState(() => error = 'Write a few words first.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final nav = Navigator.of(context);
    String app = '';
    try {
      final p = await PackageInfo.fromPlatform();
      app = '${p.version}+${p.buildNumber}';
    } catch (_) {}
    try {
      await FirebaseFunctions.instance.httpsCallable('feedback').call({
        'org': team.orgId ?? '',
        'kind': _kinds[kind],
        'text': text.text.trim(),
        'app': app,
        'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
        'page': widget.page,
      });
      nav.pop(true);
    } on FirebaseFunctionsException catch (e) {
      if (mounted) setState(() => error = e.message ?? 'Could not send it. Try again.');
    } catch (_) {
      if (mounted) setState(() => error = 'Could not send it. Check your connection and try again.');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Send feedback', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          const Text('An idea, something broken, anything. It goes straight to the people who make Porchlight.',
              style: TextStyle(color: C.ink2)),
          const SizedBox(height: 14),
          Seg(options: const ['Idea', 'Problem', 'Other'], selected: kind, onTap: (i) => setState(() => kind = i)),
          const SizedBox(height: 12),
          TextField(
            controller: text,
            autofocus: true,
            minLines: 4,
            maxLines: 8,
            maxLength: 4000,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
                hintText: kind == 1 ? 'What happened, and what did you expect?' : 'Tell us what you think'),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(error!, style: const TextStyle(color: C.red, fontWeight: FontWeight.w600)),
            ),
          const Text('We reply to the email you signed in with.', style: TextStyle(color: C.muted, fontSize: 12.5)),
          const SizedBox(height: 12),
          PrimaryButton(busy ? 'Sending...' : 'Send', onTap: busy ? null : _send),
        ]),
      );
}
