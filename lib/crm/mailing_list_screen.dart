import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../theme.dart';
import '../utils.dart';
import 'comms.dart';
import 'crm.dart';
import 'csv_io.dart' show parseCsv;
import 'customer_screen.dart' show CustomerScreen, PageBar;
import 'quote_screen.dart' show statusBadge;

final _day = DateFormat('MMM d, y');
final _emailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

/// Addresses in one exported CSV, each with whether it is an opt-out.
/// Mailchimp's audience export is a zip of subscribed_*.csv,
/// unsubscribed_*.csv and cleaned_*.csv (bounced); the file name says which.
/// Any other CSV works too: the first column whose header mentions email.
/// Returns (rows, how many lines had no usable address).
(List<(String, bool)>, int) mailingRowsFromCsv(String name, String text) {
  final n = name.toLowerCase();
  final optOut = n.contains('unsubscribed') || n.contains('cleaned');
  final rows = parseCsv(text.startsWith('﻿') ? text.substring(1) : text);
  if (rows.isEmpty) return (const [], 0);
  final head = rows.first.map((h) => h.trim().toLowerCase()).toList();
  var col = head.indexOf('email address');
  if (col < 0) col = head.indexWhere((h) => h.replaceAll(RegExp('[^a-z]'), '').contains('email')); // "E-mail" too
  if (col < 0) return (const [], rows.length - 1);
  final out = <(String, bool)>[];
  var bad = 0;
  for (final r in rows.skip(1)) {
    final e = col < r.length ? r[col].trim().toLowerCase() : '';
    if (e.isEmpty && r.every((c) => c.trim().isEmpty)) continue; // blank line
    if (_emailRe.hasMatch(e)) {
      out.add((e, optOut));
    } else {
      bad++;
    }
  }
  return (out, bad);
}

/// The mailing list: email-only signups from the website (the $100 offer
/// pop-up, the visualizer download) plus anyone added by hand. Kept out of
/// the pipeline; email them from Email blasts > Mailing list. Managers only.
class MailingListScreen extends StatefulWidget {
  const MailingListScreen({super.key});
  @override
  State<MailingListScreen> createState() => _MailingListScreenState();
}

class _MailingListScreenState extends State<MailingListScreen> {
  String q = '', filter = 'all';

  bool _isCustomer(Subscriber x) => x.customerId.isNotEmpty && crm.customers.containsKey(x.customerId);

  bool _passes(Subscriber x, String f) => switch (f) {
        'subscribed' => x.subscribed,
        'unsubscribed' => !x.subscribed,
        'customers' => _isCustomer(x),
        _ => true,
      };

  Future<void> _add() async {
    final m = ScaffoldMessenger.of(context);
    final emailC = TextEditingController(), noteC = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Add to mailing list'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: emailC,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(labelText: 'Email'),
          ),
          const SizedBox(height: 10),
          TextField(controller: noteC, maxLength: 500, decoration: const InputDecoration(labelText: 'Note (optional)')),
          const Text('Only add people who asked to hear from you.', style: TextStyle(fontSize: 13, color: C.muted)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
        ],
      ),
    );
    if (ok == true) {
      final err = await comms.addSubscriber(emailC.text, note: noteC.text);
      snack(m, err ?? 'Added.');
    }
    emailC.dispose();
    noteC.dispose();
  }

  /// Pick one or more CSVs (all three files of a Mailchimp export at once).
  Future<void> _import() async {
    final m = ScaffoldMessenger.of(context);
    final r = await FilePicker.pickFiles(
        type: FileType.custom, allowedExtensions: const ['csv'], allowMultiple: true, withData: true);
    if (r == null || r.files.isEmpty) return;
    final rows = <(String, bool)>[];
    var bad = 0;
    for (final f in r.files) {
      if (f.bytes == null) continue;
      final (got, skipped) = mailingRowsFromCsv(f.name, utf8.decode(f.bytes!, allowMalformed: true));
      rows.addAll(got);
      bad += skipped;
    }
    if (rows.isEmpty) {
      snack(m, 'No email addresses found. Pick the CSV files from your Mailchimp export.');
      return;
    }
    final outs = rows.where((x) => x.$2).length;
    if (!mounted) return;
    final go = await _confirm(
      'Import ${rows.length} address${rows.length == 1 ? '' : 'es'}?',
      '${rows.length - outs} subscribed${outs > 0 ? ', $outs unsubscribed or bounced (kept so they are never emailed)' : ''}.'
          '${bad > 0 ? ' $bad line${bad == 1 ? '' : 's'} had no valid email and will be skipped.' : ''}'
          ' Addresses already on the list stay as they are, except an opt-out in the file always wins.'
          ' Nobody gets a welcome email.',
      'Import',
    );
    if (!go) return;
    try {
      final (added, dupes, optedOut) = await comms.importSubscribers(rows, 'mailchimp');
      snack(m, 'Added $added. $dupes already on the list${optedOut > 0 ? ', $optedOut of them now unsubscribed' : ''}.');
    } catch (e) {
      debugPrint('Porchlight: import subscribers failed $e');
      snack(m, 'Import stopped partway. Check your connection and import again: nothing is added twice.');
    }
  }

  Future<bool> _confirm(String title, String body, String yes, {bool danger = false}) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(yes, style: TextStyle(color: danger ? C.red : C.blue)),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _open(Subscriber x) async {
    final m = ScaffoldMessenger.of(context);
    final noteC = TextEditingController(text: x.note);
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: SelectableText(x.email, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
              ),
              statusBadge(x.subscribed ? 'Subscribed' : 'Unsubscribed',
                  x.subscribed ? const Color(0xFF0A7C66) : const Color(0xFF8E98A6)),
            ]),
            const SizedBox(height: 10),
            for (final line in [
              'Signed up: ${x.createdAt == null ? 'just now' : _day.format(x.createdAt!)} · ${x.sourceLabel}',
              if (x.code.isNotEmpty) 'Offer code shown: ${x.code}',
              if (x.source != 'by hand')
                x.welcomeSentAt == null ? 'Welcome email: not sent yet' : 'Welcome email sent ${_day.format(x.welcomeSentAt!)}',
              'Marketing emails sent: ${x.emails}${x.lastEmailAt == null ? '' : ' · last ${_day.format(x.lastEmailAt!)}'}',
              if (!x.subscribed && x.unsubscribedAt != null) 'Unsubscribed ${_day.format(x.unsubscribedAt!)}',
              if (_isCustomer(x)) 'Became a customer: ${crm.customers[x.customerId]!.name}',
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(line, style: const TextStyle(color: C.ink2)),
              ),
            const FieldLabel('Note'),
            TextField(controller: noteC, maxLength: 500, minLines: 1, maxLines: 4),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(onPressed: () => Navigator.pop(ctx, 'note'), child: const Text('Save note')),
            ),
            if (_isCustomer(x))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.person_outline_rounded, color: C.blue),
                title: const Text('Open customer'),
                onTap: () => Navigator.pop(ctx, 'customer'),
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(x.subscribed ? Icons.unsubscribe_outlined : Icons.mark_email_read_outlined, color: C.blue),
              title: Text(x.subscribed ? 'Unsubscribe' : 'Re-subscribe'),
              onTap: () => Navigator.pop(ctx, 'toggle'),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.delete_outline_rounded, color: C.red),
              title: const Text('Delete from list', style: TextStyle(color: C.red)),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ]),
        ),
      ),
    );
    final note = noteC.text;
    noteC.dispose();
    if (!mounted) return;
    switch (action) {
      case 'note':
        snack(m, await comms.saveSubscriberNote(x, note) ?? 'Note saved.');
      case 'customer':
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CustomerScreen(id: x.customerId)));
      case 'toggle':
        if (!x.subscribed &&
            !await _confirm('Re-subscribe ${x.email}?',
                'Only do this if they asked you to. They unsubscribed, and the law requires honoring that.', 'Re-subscribe')) {
          return;
        }
        snack(m, await comms.setSubscribed(x, !x.subscribed) ?? (x.subscribed ? 'Unsubscribed.' : 'Re-subscribed.'));
      case 'delete':
        if (await _confirm('Delete ${x.email}?',
            'They come off the list completely. To stop emailing someone, Unsubscribe keeps the record that they opted out.',
            'Delete',
            danger: true)) {
          snack(m, await comms.deleteSubscriber(x) ?? 'Deleted.');
        }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: ListenableBuilder(
            listenable: Listenable.merge([comms, crm]),
            builder: (context, _) {
              final all = comms.mailingList;
              final needle = q.trim().toLowerCase();
              final list = all.where((x) => _passes(x, filter) && (needle.isEmpty || x.email.contains(needle))).toList();
              int n(String f) => all.where((x) => _passes(x, f)).length;
              return Column(children: [
                PageBar(
                  'Mailing List',
                  action: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: 'Import from Mailchimp (CSV)',
                      onPressed: _import,
                      icon: const Icon(Icons.upload_file_outlined, color: C.blue, size: 26),
                    ),
                    IconButton(
                      tooltip: 'Add an address',
                      onPressed: _add,
                      icon: const Icon(Icons.add_rounded, color: C.blue, size: 28),
                    ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text(
                      'Email signups from the website. Not in the pipeline. Email them from Email blasts, '
                      'Send to: Mailing list.',
                      style: TextStyle(color: C.ink2),
                    ),
                    const SizedBox(height: 10),
                    SearchField(
                      onChanged: (v) => setState(() => q = v),
                      decoration: const InputDecoration(hintText: 'Search email'),
                    ),
                    const SizedBox(height: 10),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final (f, label) in const [
                        ('all', 'All'),
                        ('subscribed', 'Subscribed'),
                        ('unsubscribed', 'Unsubscribed'),
                        ('customers', 'Became customers'),
                      ])
                        PillChip('$label ${n(f)}', on: filter == f, onTap: () => setState(() => filter = f)),
                    ]),
                  ]),
                ),
                Expanded(
                  child: list.isEmpty
                      ? ListView(children: [
                          EmptyState(all.isEmpty
                              ? 'No signups yet.\nPeople who enter their email for the website offer show up here.\n'
                                  'Moving from Mailchimp? Tap the upload button and pick its CSV files.'
                              : 'Nobody matches.'),
                        ])
                      : ListView.separated(
                          itemCount: list.length,
                          separatorBuilder: (_, __) => const Divider(height: 1, color: C.line),
                          itemBuilder: (_, i) {
                            final x = list[i];
                            return ListTile(
                              title: Text(x.email, style: const TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: Text([
                                x.sourceLabel,
                                if (x.createdAt != null) _day.format(x.createdAt!),
                                if (_isCustomer(x)) 'Customer: ${crm.customers[x.customerId]!.name}',
                              ].join(' · ')),
                              trailing: statusBadge(x.subscribed ? 'Subscribed' : 'Unsubscribed',
                                  x.subscribed ? const Color(0xFF0A7C66) : const Color(0xFF8E98A6)),
                              onTap: () => _open(x),
                            );
                          },
                        ),
                ),
              ]);
            },
          ),
        ),
      );
}
