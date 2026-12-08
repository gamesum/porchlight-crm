import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../crm/crm.dart';
import '../crm/customer_screen.dart';
import '../crm/sales.dart';
import '../crm/jobs.dart';
import '../crm/on_our_way.dart';
import '../crm/team_pages.dart' show TasksScreen;
import '../models.dart';
import '../schedule.dart';
import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'calendar_screen.dart' show showAppt;

/// One thing on someone's day: an appointment or a job.
class UpEvent {
  final Appt? appt;
  final Job? job;
  const UpEvent.appt(Appt this.appt) : job = null;
  const UpEvent.job(Job this.job) : appt = null;
  DateTime get start => appt?.startAt ?? job!.startAt;
  DateTime get end => appt?.endAt ?? job!.endAt;
  String get who => appt?.details.customer ?? job!.customerName;
  String get what => appt != null ? 'Appointment' : (job!.isTakedown ? 'Take-down' : 'Install');
}

/// Next: a job in progress, else the soonest open appointment or job.
/// Last: the latest one still needing wrap-up (no outcome on an appointment,
/// a job never marked done) in the past 3 days. Pure, for tests.
({UpEvent? next, UpEvent? last}) pickUpNext({required List<Appt> appts, required List<Job> jobs, required DateTime now}) {
  final going = jobs.where((j) => j.started && !j.done).toList()..sort((a, b) => b.startedAt!.compareTo(a.startedAt!));
  final upcoming = <UpEvent>[
    for (final a in appts)
      if (a.status == ApptStatus.booked && a.endAt.isAfter(now)) UpEvent.appt(a),
    for (final j in jobs)
      if (!j.done && !j.started && j.endAt.isAfter(now)) UpEvent.job(j),
  ]..sort((a, b) => a.start.compareTo(b.start));
  final since = now.subtract(const Duration(days: 3));
  final wrap = <UpEvent>[
    for (final a in appts)
      if (a.status == ApptStatus.booked && !a.endAt.isAfter(now) && a.endAt.isAfter(since)) UpEvent.appt(a),
    for (final j in jobs)
      if (!j.done && !j.started && !j.endAt.isAfter(now) && j.endAt.isAfter(since)) UpEvent.job(j),
  ]..sort((a, b) => b.end.compareTo(a.end));
  return (
    next: going.isNotEmpty ? UpEvent.job(going.first) : upcoming.firstOrNull,
    last: wrap.firstOrNull,
  );
}

/// The top of everyone's Home: what is next (or going on now), the last
/// thing still to wrap up, and what is due, with the buttons for each.
class UpNextCard extends StatefulWidget {
  final void Function(House)? onOpenHouse;
  const UpNextCard({super.key, this.onOpenHouse});
  @override
  State<UpNextCard> createState() => _UpNextCardState();
}

class _UpNextCardState extends State<UpNextCard> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Next moves on as the day goes by.
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _push(Widget w) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => w));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([schedule, jobs, crm, team]),
        builder: (context, _) {
          final me = team.me?.uid ?? '';
          final now = DateTime.now();
          var appts = schedule.appts.values.where((a) => a.status != ApptStatus.cancelled && (a.setterId == me || a.closerId == me)).toList();
          var js = jobs.jobs.values.where((j) => j.crew.contains(me)).toList();
          // A manager with nothing of their own sees the team's.
          final team_ = appts.isEmpty && js.isEmpty && team.isManager;
          if (team_) {
            appts = schedule.appts.values.where((a) => a.status != ApptStatus.cancelled).toList();
            js = jobs.jobs.values.toList();
          }
          final p = pickUpNext(appts: appts, jobs: js, now: now);
          const unlogged = <Object>[]; const tasks = 0;
          final dayEnd = DateTime(now.year, now.month, now.day + 1);
          final follow = crm.customers.values.where((c) => c.followUpAt != null && c.followUpAt!.isBefore(dayEnd) && c.assignee == me).length;
          if (p.next == null && p.last == null && unlogged.isEmpty && tasks == 0 && follow == 0) return const SizedBox.shrink();
          return Container(
            margin: const EdgeInsets.only(bottom: 16),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(color: C.blue.withValues(alpha: .35)),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (p.next != null) _event(p.next!, now, label: p.next!.job?.started == true ? 'Now' : 'Up next', team: team_),
              if (p.last != null) ...[
                if (p.next != null) const Divider(height: 24),
                _event(p.last!, now, label: 'Last, to wrap up', team: team_),
              ],
              if (tasks > 0 || follow > 0) ...[
                const Divider(height: 24),
                Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  const Text('Due:', style: TextStyle(fontWeight: FontWeight.w800)),
                  if (follow > 0)
                    ActionChip(
                      avatar: const Icon(Icons.alarm_rounded, size: 18),
                      label: Text('$follow follow-up${follow == 1 ? '' : 's'} today'),
                      onPressed: () => _push(const TasksScreen()),
                    ),
                ]),
              ],
            ]),
          );
        },
      );

  Widget _event(UpEvent e, DateTime now, {required String label, required bool team}) {
    final j = e.job, a = e.appt;
    final today = DateUtils.isSameDay(e.start, now);
    final when = '${today ? 'Today' : DateFormat('EEE, MMM d').format(e.start)} ${fmtTime(e.start)}';
    final addr = a?.details.address ?? j!.address;
    final phone = a?.details.phone ?? j!.phone;
    final lat = a?.details.lat ?? j?.lat, lng = a?.details.lng ?? j?.lng;
    final past = !e.end.isAfter(now);
    final btns = <Widget>[
      if (!past && !(j?.done ?? false))
        FilledButton.icon(
          onPressed: () => j != null ? sendOnOurWay(context, j) : sendOnOurWayAppt(context, a!),
          icon: const Icon(Icons.local_shipping_outlined, size: 18),
          label: const Text('On our way'),
        ),
      if (lat != null && lng != null)
        OutlinedButton.icon(
          onPressed: () => openDirections(lat, lng),
          icon: const Icon(Icons.directions_outlined, size: 18),
          label: const Text('Directions'),
        ),
      if (phone.isNotEmpty)
        OutlinedButton.icon(
          onPressed: () => openTel(phone.replaceAll(RegExp(r'[^0-9+]'), '')),
          icon: const Icon(Icons.call_outlined, size: 18),
          label: const Text('Call'),
        ),
      if (a != null) ...[
        OutlinedButton.icon(
          onPressed: () => showAppt(context, a, onOpen: widget.onOpenHouse),
          icon: Icon(past ? Icons.fact_check_outlined : Icons.event_note_outlined, size: 18),
          label: Text(past ? 'How did it go?' : 'Details'),
        ),
        if (a.details.customerId.isNotEmpty && crm.customers[a.details.customerId] != null)
          OutlinedButton.icon(
            onPressed: () => _push(CustomerScreen(id: a.details.customerId)),
            icon: const Icon(Icons.person_outline_rounded, size: 18),
            label: const Text('Customer'),
          ),
      ],
      if (j != null) ...[
        if (!j.started && !j.done && !past)
          OutlinedButton.icon(
            onPressed: () => jobs.start(j),
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: const Text('Start job'),
          ),
        // The handoff notes, photos and materials are behind Open job.
      ],
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label.toUpperCase(), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: .6, color: C.blue)),
      const SizedBox(height: 4),
      Text('${e.what}: ${e.who.isEmpty ? 'Customer' : e.who}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
      Text([
        j?.started == true && !j!.done ? 'Started ${fmtTime(j.startedAt!)}' : when,
        if (addr.isNotEmpty) addr,
        if (team && a != null && a.closerName.isNotEmpty) a.closerName,
        if (team && j != null && j.crewNames.isNotEmpty) crewLine(j),
      ].join('  ·  '), style: const TextStyle(color: C.ink2)),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: btns),
    ]);
  }
}
