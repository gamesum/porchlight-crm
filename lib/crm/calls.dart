import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../phone/softphone.dart';
import '../theme.dart';
import '../utils.dart';
import 'book_appt.dart';
import 'crm.dart';
import 'customer.dart';
import 'texts.dart';

/// How a call went. Saved on the call (messages/call_<sid>.disposition) and
/// on the customer's history when the number is a customer.
enum CallDisposition {
  talked('Talked', Icons.phone_in_talk_rounded, C.blue),
  voicemail('Left a voicemail', Icons.voicemail_rounded, C.ink2),
  callBack('Call back later', Icons.schedule_rounded, Color(0xFFB7791F)),
  booked('Booked an appointment', Icons.event_available_rounded, Color(0xFF0A7C66)),
  notInterested('Not interested', Icons.do_not_disturb_on_outlined, C.muted),
  wrongNumber('Wrong number or spam', Icons.block_rounded, C.red);

  final String label;
  final IconData icon;
  final Color color;
  const CallDisposition(this.label, this.icon, this.color);

  static CallDisposition? of(String name) => values.where((d) => d.name == name).firstOrNull;
}

String _when(DateTime d) {
  final now = DateTime.now();
  final today = d.year == now.year && d.month == now.month && d.day == now.day;
  return today ? DateFormat('h:mm a').format(d) : DateFormat('MMM d, h:mm a').format(d);
}

IconData callIcon(Msg m) => m.missed
    ? Icons.phone_missed_rounded
    : m.incoming
        ? Icons.phone_callback_rounded
        : Icons.phone_forwarded_rounded;

Customer? _customerOf(Msg m) {
  final c = crm.customers[m.customerId];
  if (c != null) return c;
  final p = e164(m.phone);
  if (p.isEmpty) return null;
  return crm.customers.values.where((x) => x.telDigits.isNotEmpty && e164(x.phone) == p).firstOrNull;
}

/// "How did it go?" for one call. Also logs it on the customer and does the
/// obvious next step: Booked opens booking, Not interested moves to Lost,
/// Call back later sets a follow-up for tomorrow morning.
Future<void> askCallDisposition(BuildContext context, Msg m) async {
  final sm = ScaffoldMessenger.of(context);
  final c = _customerOf(m);
  final picked = await showModalBottomSheet<CallDisposition>(
    context: context,
    backgroundColor: Colors.white,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('How did it go?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              Text('${c?.name ?? prettyPhone(m.phone)} · ${m.callLabel}', style: const TextStyle(color: C.ink2)),
            ]),
          ),
          for (final d in CallDisposition.values)
            if (c != null || (d != CallDisposition.booked && d != CallDisposition.notInterested))
              ListTile(
                leading: CircleAvatar(backgroundColor: d.color.withValues(alpha: .12), child: Icon(d.icon, color: d.color)),
                title: Text(d.label, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: switch (d) {
                  CallDisposition.booked => const Text('Puts it on the calendar'),
                  CallDisposition.notInterested => const Text('Moves them to Lost'),
                  CallDisposition.callBack when c != null => const Text('Follow-up tomorrow at 10 AM'),
                  _ => null,
                },
                selected: m.disposition == d.name,
                onTap: () => Navigator.pop(ctx, d),
              ),
        ]),
      ),
    ),
  );
  if (picked == null) return;
  final err = await texts.setDisposition(m, picked.name);
  if (err != null) return snack(sm, err);
  if (c == null) return;
  await crm.log(c.id, ActKind.call, '${m.callLabel}: ${picked.label.toLowerCase()}.');
  // The server's "Call them back" from a missed call is handled now.
  if (picked != CallDisposition.callBack && c.nextStep == 'Call them back') {
    c
      ..nextStep = ''
      ..followUpAt = null;
    await crm.save(c);
  }
  switch (picked) {
    case CallDisposition.callBack:
      c
        ..nextStep = 'Call them back'
        ..followUpAt = DateTime.now().add(const Duration(days: 1)).copyWith(hour: 10, minute: 0, second: 0);
      await crm.save(c);
      snack(sm, 'Follow-up set for tomorrow at 10 AM.');
    case CallDisposition.booked:
      if (context.mounted) await bookForCustomer(context, c);
    case CallDisposition.notInterested:
      if (c.stage != Stage.lost) await crm.setStage(c, Stage.lost);
      snack(sm, 'Moved to Lost.');
    default:
  }
}

/// One call: who, when, how long, how it went, and Call back.
/// [inThread]: inside a conversation, so no name and no open-thread tap.
class CallTile extends StatelessWidget {
  final Msg m;
  final bool inThread;
  final VoidCallback? onOpen;
  const CallTile(this.m, {super.key, this.inThread = false, this.onOpen});

  @override
  Widget build(BuildContext context) {
    final c = _customerOf(m);
    final d = CallDisposition.of(m.disposition);
    final color = m.missed ? C.red : C.ink2;
    final sub = [
      if (!inThread) m.callLabel,
      _when(m.at!),
      if (!m.incoming && m.byName.isNotEmpty) m.byName,
    ].join(' · ');
    final mark = d == null
        ? TextButton(
            onPressed: () => askCallDisposition(context, m),
            style: TextButton.styleFrom(foregroundColor: m.missed ? C.red : C.blue, visualDensity: VisualDensity.compact),
            child: const Text('How did it go?'),
          )
        : ActionChip(
            avatar: Icon(d.icon, size: 16, color: d.color),
            label: Text(d.label, style: const TextStyle(fontSize: 12.5)),
            tooltip: m.dispositionByName.isEmpty ? 'Change' : 'Marked by ${m.dispositionByName}. Tap to change.',
            visualDensity: VisualDensity.compact,
            onPressed: () => askCallDisposition(context, m),
          );
    final callBack = IconButton(
      tooltip: 'Call back',
      onPressed: e164(m.phone).isEmpty ? null : () => softphone.call(m.phone),
      icon: const Icon(Icons.call_rounded, color: Color(0xFF0A7C66)),
    );
    if (inThread) {
      return Center(
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
          decoration: BoxDecoration(
            border: Border.all(color: m.missed ? C.red.withValues(alpha: .35) : C.line),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
            Icon(callIcon(m), size: 18, color: color),
            Text(m.callLabel, style: TextStyle(fontWeight: FontWeight.w700, color: color)),
            Text(sub, style: const TextStyle(fontSize: 12, color: C.muted)),
            mark,
          ]),
        ),
      );
    }
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: m.missed && !m.read ? C.red : C.field,
        child: Icon(callIcon(m), color: m.missed && !m.read ? Colors.white : color, size: 21),
      ),
      title: Text(c?.name ?? prettyPhone(m.phone),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontWeight: m.missed && d == null ? FontWeight.w800 : FontWeight.w600)),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(sub, style: TextStyle(color: m.missed ? C.red : null)),
        Align(alignment: Alignment.centerLeft, child: mark),
      ]),
      trailing: callBack,
      onTap: onOpen,
    );
  }
}
