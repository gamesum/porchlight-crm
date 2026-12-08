import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../team.dart';
import '../theme.dart';
import '../utils.dart';

/// Puts this person's Porchlight calendar (appointments, installs, their
/// follow-ups) in Google Calendar, through a private link Google subscribes
/// to (functions/index.js calendarFeed). Read-only on Google's side; Google
/// refreshes it every few hours.
Future<void> showGoogleCalendar(BuildContext context) async {
  final m = ScaffoldMessenger.of(context);
  String url;
  try {
    url = await _link('get');
  } catch (e) {
    snack(m, 'Could not make your calendar link. Check your connection.');
    return;
  }
  if (!context.mounted) return;
  await showSheet<void>(context, (ctx) => _Sheet(url: url));
}

Future<String> _link(String action) async {
  final r = await FirebaseFunctions.instance
      .httpsCallable('calendarLink')
      .call<Map<String, dynamic>>({'org': team.orgId, 'action': action});
  return r.data['url'] as String;
}

class _Sheet extends StatefulWidget {
  final String url;
  const _Sheet({required this.url});
  @override
  State<_Sheet> createState() => _SheetState();
}

class _SheetState extends State<_Sheet> {
  late String url = widget.url;
  bool busy = false;

  /// Google's "add a calendar from a link" page, with this link filled in.
  Uri get _google => Uri.parse(
      'https://calendar.google.com/calendar/render?cid=${Uri.encodeComponent(url.replaceFirst('https://', 'webcal://'))}');

  Future<void> _reset() async {
    final m = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Make a new link?'),
        content: const Text('The old link stops working, so Google Calendar stops showing Porchlight until you add the new one. '
            'Do this if you shared the link by mistake.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Make a new link')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => busy = true);
    try {
      final u = await _link('reset');
      if (mounted) setState(() => url = u);
      snack(m, 'New link made. Add it to Google Calendar again.');
    } catch (_) {
      snack(m, 'Could not make a new link. Check your connection.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Show Porchlight in Google Calendar', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            const Text(
              'Your appointments, installs and follow-ups show up in Google Calendar on your phone and computer. '
              'Changes are still made here in Porchlight; Google picks them up every few hours.',
              style: TextStyle(color: C.ink2),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: busy ? null : () => launchUrl(_google, mode: LaunchMode.externalApplication),
                style: FilledButton.styleFrom(backgroundColor: C.blue, padding: const EdgeInsets.symmetric(vertical: 14)),
                icon: const Icon(Icons.event_available_rounded),
                label: const Text('Add to Google Calendar'),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'This opens Google Calendar in your browser. Click Add once, signed in to the Google account '
              'whose calendar you use. After that it shows in the Google Calendar app too.',
              style: TextStyle(fontSize: 12.5, color: C.muted),
            ),
            const SizedBox(height: 14),
            // Google's button adds it to whichever account the browser opens
            // first, often not the one you look at. This asks which account.
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: busy
                    ? null
                    : () async {
                        final m = ScaffoldMessenger.of(context);
                        await Clipboard.setData(ClipboardData(text: url));
                        snack(m, 'Link copied. Pick your Google account, paste it under "URL of calendar", then Add calendar.');
                        await launchUrl(
                            Uri.parse('https://accounts.google.com/AccountChooser?continue=${Uri.encodeComponent('https://calendar.google.com/calendar/u/0/r/settings/addbyurl')}'),
                            mode: LaunchMode.externalApplication);
                      },
                icon: const Icon(Icons.manage_accounts_outlined, size: 18),
                label: const Text('Not showing? Pick the Google account and paste the link'),
              ),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: busy
                      ? null
                      : () async {
                          await Clipboard.setData(ClipboardData(text: url));
                          if (context.mounted) snack(ScaffoldMessenger.of(context), 'Link copied. Keep it private.');
                        },
                  icon: const Icon(Icons.link_rounded, size: 18),
                  label: const Text('Copy link (other calendar apps)'),
                ),
              ),
            ]),
            const SizedBox(height: 4),
            TextButton(
              onPressed: busy ? null : _reset,
              child: const Text('Make a new link (stops the old one)'),
            ),
          ])),
        ),
      );
}
