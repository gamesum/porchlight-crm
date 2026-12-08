import 'package:flutter/material.dart';

import '../theme.dart';
import '../utils.dart';
import 'comms.dart';
import 'customer_screen.dart' show PageBar;

/// Automations > New lead follow-up: the texts and emails every website lead
/// gets after they ask for a quote. Managers only.
class FollowUpScreen extends StatefulWidget {
  const FollowUpScreen({super.key});
  @override
  State<FollowUpScreen> createState() => _FollowUpScreenState();
}

class _FollowUpScreenState extends State<FollowUpScreen> {
  FollowUp? f;
  bool busy = false, dirty = false;

  @override
  void initState() {
    super.initState();
    comms.loadFollowUp().then((x) {
      if (mounted) setState(() => f = x);
    });
  }

  void _touch(VoidCallback fn) => setState(() {
        fn();
        dirty = true;
      });

  Future<void> _save() async {
    final m = ScaffoldMessenger.of(context);
    for (final x in f!.steps) {
      if (x.body.trim().isEmpty || (!x.isText && x.subject.trim().isEmpty)) {
        snack(m, 'Every step needs a message${x.isText ? '' : ' and a subject'}.');
        return;
      }
    }
    setState(() => busy = true);
    final err = await comms.saveFollowUp(f!);
    if (!mounted) return;
    setState(() {
      busy = false;
      if (err == null) dirty = false;
    });
    snack(m, err ?? 'Saved. New website leads get this from now on.');
  }

  Future<void> _edit(FollowStep x, {bool isNew = false}) async {
    var channel = x.channel;
    var day = x.day;
    final subj = TextEditingController(text: x.subject), body = TextEditingController(text: x.body);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(isNew ? 'New step' : 'Edit step'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(spacing: 8, children: [
                  PillChip('Text', on: channel == 'text', onTap: () => setD(() => channel = 'text')),
                  PillChip('Email', on: channel == 'email', onTap: () => setD(() => channel = 'email')),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  const Text('Send'),
                  const SizedBox(width: 8),
                  DropdownButton<int>(
                    value: day,
                    items: [
                      for (final d in const [0, 1, 2, 3, 4, 5, 6, 7, 10, 14, 21, 30, 45, 60])
                        DropdownMenuItem(value: d, child: Text(d == 0 ? 'right away' : '$d day${d == 1 ? '' : 's'} after')),
                    ],
                    onChanged: (v) => setD(() => day = v ?? day),
                  ),
                ]),
                if (channel == 'email')
                  TextField(controller: subj, decoration: const InputDecoration(labelText: 'Subject')),
                const SizedBox(height: 8),
                TextField(
                  controller: body,
                  minLines: channel == 'email' ? 8 : 3,
                  maxLines: 20,
                  maxLength: channel == 'email' ? 20000 : 600,
                  decoration: const InputDecoration(labelText: 'Message'),
                ),
                Text(
                  '{first} {company} {office} fill in per lead.'
                  '${channel == 'text' ? ' Texts always name the company and end with "Reply STOP to opt out." if you leave it off.' : ' An unsubscribe link is added.'}',
                  style: const TextStyle(fontSize: 12, color: C.muted),
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Done')),
          ],
        ),
      ),
    );
    if (ok == true) {
      _touch(() {
        x
          ..channel = channel
          ..day = day
          ..subject = subj.text.trim()
          ..body = body.text.trim();
        if (isNew) f!.steps.add(x);
        f!.steps.sort((a, b) => a.day.compareTo(b.day));
      });
    }
    subj.dispose();
    body.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !dirty,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          final leave = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Leave without saving?'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Stay')),
                TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Leave')),
              ],
            ),
          );
          if (leave == true && context.mounted) {
            setState(() => dirty = false);
            Navigator.of(context).pop();
          }
        },
        child: Scaffold(
          backgroundColor: Colors.white,
          body: SafeArea(
            child: Column(children: [
              PageBar(
                'New Lead Follow-up',
                action: TextButton(
                  onPressed: busy || f == null ? null : _save,
                  child: const Text('Save', maxLines: 1, softWrap: false, style: TextStyle(fontSize: 18, color: C.blue)),
                ),
              ),
              Expanded(
                child: f == null
                    ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
                    : ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 40), children: [
                        const Text(
                          'What every website lead gets after they ask for a quote. It stops when they book '
                          '(leave Lead), reply to a text, or you pause it on the customer.',
                          style: TextStyle(color: C.ink2),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Follow-up on', style: TextStyle(fontWeight: FontWeight.w700)),
                          value: f!.on,
                          onChanged: (v) => _touch(() => f!.on = v),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Send the texts', style: TextStyle(fontWeight: FontWeight.w700)),
                          subtitle: const Text('Turn on once Twilio approves the company number. Emails go out '
                              'either way. Texts only go to leads who checked the text box, Mon-Sat 8 AM to 6 PM.'),
                          value: f!.textsOn,
                          onChanged: (v) => _touch(() => f!.textsOn = v),
                        ),
                        const SizedBox(height: 6),
                        for (final (i, x) in f!.steps.indexed) _step(i, x),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: () => _edit(FollowStep(id: 'step${DateTime.now().millisecondsSinceEpoch}', day: 1),
                              isNew: true),
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('Add a step'),
                        ),
                        TextButton(
                          onPressed: () => _touch(() => f!.steps = defaultFollowUp()),
                          child: const Text('Start over with the suggested steps'),
                        ),
                        const SizedBox(height: 10),
                        PrimaryButton(busy ? 'Saving…' : 'Save', onTap: busy ? null : _save),
                      ]),
              ),
            ]),
          ),
        ),
      );

  Widget _step(int i, FollowStep x) => Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Icon(x.isText ? Icons.sms_outlined : Icons.mail_outline_rounded, color: x.on ? C.blue : C.muted),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: InkWell(
              onTap: () => _edit(x),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  '${x.day == 0 ? 'Right away' : 'Day ${x.day}'} · ${x.isText ? 'Text' : 'Email'}',
                  style: TextStyle(fontWeight: FontWeight.w700, color: x.on ? C.ink : C.muted),
                ),
                if (!x.isText) Text(x.subject, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(x.body, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.ink2)),
              ]),
            ),
          ),
          Column(children: [
            Switch(value: x.on, onChanged: (v) => _touch(() => x.on = v)),
            IconButton(
              tooltip: 'Remove',
              onPressed: () => _touch(() => f!.steps.removeAt(i)),
              icon: const Icon(Icons.delete_outline_rounded, color: C.muted),
            ),
          ]),
        ]),
      );
}
