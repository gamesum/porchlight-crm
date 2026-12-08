import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'auth.dart';
import 'legal.dart';

/// Permission to send data to Claude (Anthropic), asked once per person on
/// each device before anything goes to it. App Store guideline 5.1.2(i): an
/// app must say what personal data goes to a third-party AI service and get
/// the person's permission first. Withdraw in Account (forgetAiConsent).
const _key = 'porchlight.aiConsent.v1';

String _keyFor() => '$_key.${Auth.instance.user?.uid ?? ''}';

Future<bool> hasAiConsent() async => (await SharedPreferences.getInstance()).getBool(_keyFor()) == true;

Future<void> forgetAiConsent() async => (await SharedPreferences.getInstance()).remove(_keyFor());

/// True when the person has agreed, asking them first if they have not.
Future<bool> ensureAiConsent(BuildContext context) async {
  if (await hasAiConsent()) return true;
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Send this to Claude?'),
      content: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        const Text(
          'Claude is an AI made by Anthropic, a company outside Porchlight. To answer you, Porchlight sends Anthropic:',
          style: TextStyle(height: 1.35),
        ),
        const SizedBox(height: 8),
        const Text(
          '• what you type or say (voice is turned into text on your phone first)\n'
          '• any photos you attach, like receipts\n'
          '• the Porchlight records it needs to answer, which can include customer names, addresses, '
          'phone numbers, jobs, quotes, inventory and hours. Only what your role can already see.',
          style: TextStyle(height: 1.4),
        ),
        const SizedBox(height: 8),
        const Text(
          'Anthropic processes it to answer and does not use it to train its models. '
          'Nothing is sent until you agree. You can turn this off in Account.',
          style: TextStyle(height: 1.35),
        ),
        TextButton(
          style: TextButton.styleFrom(padding: EdgeInsets.zero),
          onPressed: () => launchUrl(Uri.parse(privacyUrl), mode: LaunchMode.externalApplication),
          child: const Text('Privacy policy'),
        ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Agree and send')),
      ],
    ),
  );
  if (ok == true) {
    await (await SharedPreferences.getInstance()).setBool(_keyFor(), true);
    return true;
  }
  return false;
}
