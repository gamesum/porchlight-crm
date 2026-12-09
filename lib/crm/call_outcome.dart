import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'book_appt.dart';
import 'crm.dart';
import 'customer.dart';

/// What happened on a follow-up.
enum CallOutcome { noAnswer, talked, booked, notInterested, done }

/// "How did it go?" for a customer's follow-up. Asked by the Done button on
/// the customer page and in Tasks, and after calling from the customer page.
/// No answer runs on the server (functions noAnswer): the missed-you text
/// and a call back later today. The rest is saved here.
Future<void> askCallOutcome(BuildContext context, Customer c, {String title = 'How did it go?'}) async {
  final m = ScaffoldMessenger.of(context);
  final picked = await showModalBottomSheet<CallOutcome>(
    context: context,
    backgroundColor: Colors.white,
    builder: (ctx) {
      Widget opt(CallOutcome o, IconData icon, Color color, String label, String sub) => ListTile(
            leading: CircleAvatar(backgroundColor: color.withValues(alpha: .12), child: Icon(icon, color: color)),
            title: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(sub),
            onTap: () => Navigator.pop(ctx, o),
          );
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                Text(c.name, style: const TextStyle(color: C.ink2)),
              ]),
            ),
            opt(CallOutcome.noAnswer, Icons.phone_missed_rounded, C.red, 'No answer',
                'Texts them that we missed them (if they agreed to texts) and sets a call back for later today'),
            opt(CallOutcome.talked, Icons.phone_in_talk_rounded, C.blue, 'Talked to them', 'Add a note and pick the next follow-up'),
            opt(CallOutcome.booked, Icons.event_available_rounded, const Color(0xFF0A7C66), 'Booked an appointment',
                'Puts it on the calendar and moves them to Appointment'),
            opt(CallOutcome.notInterested, Icons.do_not_disturb_on_outlined, C.muted, 'Not interested', 'Moves them to Lost'),
            opt(CallOutcome.done, Icons.check_rounded, C.ink2, 'Just mark it done', 'Not a call, or nothing to record'),
          ]),
        ),
      );
    },
  );
  if (picked == null || !context.mounted) return;
  switch (picked) {
    case CallOutcome.noAnswer:
      await _noAnswer(m, c);
    case CallOutcome.talked:
      await _talked(context, m, c);
    case CallOutcome.booked:
      await crm.log(c.id, ActKind.call, 'Called: booked an appointment.');
      if (context.mounted) await bookForCustomer(context, c);
    case CallOutcome.notInterested:
      await _clear(c);
      await crm.log(c.id, ActKind.call, 'Called: not interested.');
      if (c.stage != Stage.lost) await crm.setStage(c, Stage.lost);
      snack(m, 'Moved to Lost.');
    case CallOutcome.done:
      final step = c.nextStep.isEmpty ? 'follow up' : c.nextStep;
      await _clear(c);
      await crm.log(c.id, ActKind.note, 'Done: $step');
  }
}

/// Dismiss: the follow-up goes away with nothing scheduled after it, and no
/// questions (2026-11-18). Undo from the snackbar puts it back.
Future<void> dismissFollowUp(BuildContext context, Customer c) async {
  final m = ScaffoldMessenger.of(context);
  final step = c.nextStep, at = c.followUpAt, to = c.assignedTo, toName = c.assignedName;
  await _clear(c);
  await crm.log(c.id, ActKind.note, 'Dismissed: ${step.isEmpty ? 'follow up' : step} (no follow-up)');
  m
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(persist: false, showCloseIcon: true, 
      content: Text('Dismissed. No follow-up for ${c.name}.'),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () async {
          c
            ..nextStep = step
            ..followUpAt = at
            ..assignedTo = to
            ..assignedName = toName;
          await crm.save(c);
        },
      ),
    ));
}

Future<void> _clear(Customer c) async {
  c
    ..nextStep = ''
    ..followUpAt = null
    ..assignedTo = ''
    ..assignedName = '';
  await crm.save(c);
}

Future<void> _noAnswer(ScaffoldMessengerState m, Customer c) async {
  try {
    final r = await FirebaseFunctions.instance
        .httpsCallable('noAnswer')
        .call<Map<String, dynamic>>({'org': team.orgId, 'customerId': c.id});
    final when = r.data['when'] as String? ?? 'later';
    final why = r.data['why'] as String? ?? '';
    final texted = r.data['texted'] == true;
    final note = texted
        ? 'Texted them.'
        : switch (why) {
            'no-consent' => "No text: they haven't agreed to texts.",
            'no-phone' => 'No text: no mobile number.',
            'quiet-hours' => 'No text: outside business hours (Mon-Sat 8 AM to 6 PM).',
            'already-today' => 'Already texted them today.',
            'off' => 'The No answer text is off in Automations.',
            'highlevel' => 'No text: HighLevel handles their messages.',
            _ => 'The text did not go through.',
          };
    snack(m, '$note Call back $when.');
  } on FirebaseFunctionsException catch (e) {
    snack(m, e.message ?? 'That did not work.');
  } catch (_) {
    snack(m, 'That did not go through. Check your connection.');
  }
}

Future<void> _talked(BuildContext context, ScaffoldMessengerState m, Customer c) async {
  final noteC = TextEditingController();
  DateTime? at(int days) => days < 0 ? null : DateTime.now().add(Duration(days: days)).copyWith(hour: 10, minute: 0, second: 0);
  var pick = 1; // the chip's days; 0 after picking a time by hand
  DateTime? next = at(pick);
  final stepC = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: const Text('Talked to them'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              controller: noteC,
              autofocus: true,
              minLines: 2,
              maxLines: 5,
              maxLength: 1500,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'What did they say?'),
            ),
            const FieldLabel('Next follow-up', top: 4),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final (label, days) in const [('None', -1), ('Tomorrow', 1), ('3 days', 3), ('1 week', 7), ('2 weeks', 14)])
                ChoiceChip(
                  label: Text(label),
                  selected: pick == days,
                  onSelected: (_) => set(() {
                    pick = days;
                    next = at(days);
                  }),
                ),
            ]),
            if (next != null) ...[
              const SizedBox(height: 10),
              pickerBox(fmtWhen(next!), () async {
                final d = await pickDateTime(ctx, next);
                if (d != null) {
                  set(() {
                    pick = 0;
                    next = d;
                  });
                }
              }),
              const SizedBox(height: 8),
              TextField(
                controller: stepC,
                maxLength: 200,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(hintText: 'Next step, e.g. Call back after they talk to spouse'),
              ),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    ),
  );
  final note = noteC.text.trim(), step = stepC.text.trim();
  noteC.dispose();
  stepC.dispose();
  if (ok != true) return;
  c
    ..nextStep = next == null ? '' : (step.isEmpty ? 'Follow up' : step)
    ..followUpAt = next
    ..lastContactAt = DateTime.now();
  await crm.save(c);
  await crm.log(c.id, ActKind.call, 'Called: talked to them.${note.isEmpty ? '' : ' $note'}');
  snack(m, next == null ? 'Saved.' : 'Saved. Next follow-up ${fmtWhen(next!)}.');
}
