import 'google_calendar.dart';
import 'package:flutter/material.dart';

import 'company_calendar.dart';
import 'package:intl/intl.dart';

import '../models.dart';
import '../schedule.dart';
import '../store.dart';
import '../team.dart';
import '../texts.dart';
import '../theme.dart';
import '../utils.dart';

const _green = Color(0xFF16A34A);
const _amber = Color(0xFFD97706);

/// The team calendar. Managers set and publish hours one day at a time;
/// setters book into the published blocks; closers see and work every
/// appointment.
class CalendarScreen extends StatefulWidget {
  final void Function(House) onOpen;
  const CalendarScreen({super.key, required this.onOpen});
  @override
  State<CalendarScreen> createState() => CalendarScreenState();
}

class CalendarScreenState extends State<CalendarScreen> {
  /// Days before today the strip shows, so yesterday's outcomes can be set.
  static const _back = 7;
  static const _ahead = 60;
  static const _chipW = 58.0;

  String day = dayKey(DateTime.now());
  int view = 0; // 0 = company (everything), 1 = day, 2 = upcoming appointments
  int workView = 0; // installers, bookkeepers: 0 = company, 1 = my jobs
  bool mineOnly = false;
  final _strip = ScrollController(initialScrollOffset: (_back - 1) * _chipW);

  @override
  void dispose() {
    _strip.dispose();
    super.dispose();
  }

  /// Jumps to a day, e.g. from a notification.
  void focusDate(String d) {
    setState(() {
      day = d;
      view = 1;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollTo(d));
  }

  void _scrollTo(String d) {
    if (!_strip.hasClients) return;
    final i = dayOf(d).difference(_today).inDays + _back;
    _strip.animateTo(((i - 1) * _chipW).clamp(0, _strip.position.maxScrollExtent),
        duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  DateTime get _today {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  ScaffoldMessengerState get _msg => ScaffoldMessenger.of(context);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([schedule, team]),
        // Installers and bookkeepers have no appointments: they get their own calendar.
        builder: (context, _) => Column(children: [
          TabHeader(
            'Calendar',
            subtitle: view == 0
                ? 'Everything on the company calendar'
                : team.isManager
                    ? 'Set and publish hours day by day'
                    : (schedule.seesAll ? 'Every appointment on the team' : 'Book into open times'),
            actions: [
              IconButton(
                tooltip: 'Show in Google Calendar',
                onPressed: () => showGoogleCalendar(context),
                icon: const Icon(Icons.sync_alt_rounded, color: Color(0xFF3D4B5F)),
              ),
              IconButton(
                tooltip: 'Jump to a date',
                onPressed: _jump,
                icon: const Icon(Icons.event_outlined, color: Color(0xFF3D4B5F)),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Seg(
              options: const ['Company', 'Day', 'Upcoming'],
              selected: view,
              onTap: (i) => setState(() => view = i),
            ),
          ),
          if (schedule.error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Text(schedule.error!, style: const TextStyle(color: C.red, fontWeight: FontWeight.w600)),
            ),
          Expanded(child: switch (view) { 0 => const CompanyCalendar(), 1 => _dayView(), _ => _upcomingView() }),
        ]),
      );

  Future<void> _jump() async {
    final d = await showDatePicker(
      context: context,
      initialDate: dayOf(day),
      firstDate: _today.subtract(const Duration(days: _back)),
      lastDate: _today.add(const Duration(days: _ahead)),
    );
    if (d != null) focusDate(dayKey(d));
  }

  // ---------------------------------------------------------------- day view

  Widget _dayView() {
    final h = schedule.days[day];
    final slots = schedule.slotsFor(day);
    final dayAppts = schedule.apptsOn(day);
    final known = {for (final v in slots) v.slot};
    final stray = h == null ? dayAppts : dayAppts.where((a) => !known.contains(a.slot)).toList();

    return Column(children: [
      const SizedBox(height: 12),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          Text(DateFormat('MMMM y').format(dayOf(day)),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: C.ink2)),
          const Spacer(),
          if (day != dayKey(_today))
            TextButton(
              onPressed: () => focusDate(dayKey(_today)),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              child: const Text('Today', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
        ]),
      ),
      _stripView(),
      const Divider(height: 1, color: C.line),
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 14, 16, 30), children: [
          Row(children: [
            Expanded(
              child: Text(DateFormat('EEEE, MMMM d').format(dayOf(day)),
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
            ),
            if (h != null && team.isManager) _statusPill(h),
          ]),
          const SizedBox(height: 10),
          if (!schedule.ready)
            const Padding(
              padding: EdgeInsets.all(30),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
            )
          else if (h == null)
            ..._noHours()
          else ...[
            if (!h.published) _draftCard(h),
            if (team.isManager)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(children: [
                  Expanded(
                    child: Text(
                      '${fmtMinutes(h.start)} to ${fmtMinutes(h.slots.last)} starts  ·  '
                      '${h.step} min  ·  ${h.seats} per block',
                      style: const TextStyle(fontSize: 14, color: C.ink2),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _editHours(h),
                    child: const Text('Edit hours', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ]),
              ),
            for (final v in slots) _slotRow(h, v),
          ],
          if (stray.isNotEmpty) ...[
            const FieldLabel('Other bookings this day', top: 18),
            for (final a in stray) _apptCard(a),
          ],
        ]),
      ),
    ]);
  }

  Widget _stripView() => SizedBox(
        height: 78,
        child: ListView.builder(
          controller: _strip,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          itemExtent: _chipW,
          itemCount: _back + _ahead + 1,
          itemBuilder: (_, i) {
            final d = _today.add(Duration(days: i - _back));
            final k = dayKey(d);
            final on = k == day;
            final h = schedule.days[k];
            final Color? dot;
            if (h == null) {
              dot = null;
            } else if (!h.published) {
              dot = _amber;
            } else {
              dot = schedule.openOn(k) > 0 ? _green : C.muted;
            }
            final isToday = k == dayKey(_today);
            return GestureDetector(
              onTap: () => setState(() => day = k),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: on ? C.blue : Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: on ? C.blue : (isToday ? C.blue : C.line)),
                ),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Text(DateFormat('EEE').format(d),
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: on ? Colors.white : C.ink2)),
                  const SizedBox(height: 2),
                  Text('${d.day}',
                      style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: on ? Colors.white : C.ink)),
                  const SizedBox(height: 4),
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: dot == null ? Colors.transparent : (on ? Colors.white : dot),
                      shape: BoxShape.circle,
                    ),
                  ),
                ]),
              ),
            );
          },
        ),
      );

  Widget _statusPill(DayHours h) {
    final (text, color) = h.published ? ('Published', _green) : ('Draft', _amber);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: color.withAlpha(26), borderRadius: BorderRadius.circular(99)),
      child: Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 13)),
    );
  }

  List<Widget> _noHours() {
    final past = dayOf(day).isBefore(_today);
    if (team.isManager && !past) {
      return [
        _note('No hours set for this day. Setters cannot book it until you set hours and publish.'),
        const SizedBox(height: 14),
        PrimaryButton('Set hours', onTap: () => _editHours(schedule.template(day))),
      ];
    }
    return [
      const EmptyState('No times open this day.\nYour manager opens times one day at a time.'),
    ];
  }

  Widget _note(String text, {Color bg = C.field, Color fg = C.ink2}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
        child: Text(text, style: TextStyle(fontSize: 14, color: fg, fontWeight: FontWeight.w500)),
      );

  Widget _draftCard(DayHours h) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF7E6),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFFCD9A0)),
          ),
          child: Row(children: [
            const Expanded(
              child: Text('Draft. Setters cannot see this day until you publish it.',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Color(0xFF92400E))),
            ),
            const SizedBox(width: 10),
            FilledButton(
              onPressed: () async {
                final err = await schedule.saveDay(h, publish: true);
                if (mounted) snack(_msg, err ?? 'Published. Setters can book ${fmtDay(dayOf(h.date))}.');
              },
              style: FilledButton.styleFrom(backgroundColor: C.blue),
              child: const Text('Publish', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      );

  Widget _slotRow(DayHours h, SlotView v) {
    final start = h.at(v.slot);
    final past = start.isBefore(DateTime.now());
    final bookable = h.published && !past && !v.full;
    final String label;
    final Color color;
    if (v.closed) {
      (label, color) = ('Closed', C.muted);
    } else if (past) {
      (label, color) = ('Past', C.muted);
    } else if (v.full) {
      (label, color) = ('Full', C.red);
    } else {
      (label, color) = (v.seats == 1 ? 'Open' : '${v.left} of ${v.seats} open', _green);
    }
    final end = start.add(Duration(minutes: h.step));
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
      child: Column(children: [
        InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: bookable ? () => _bookFromCalendar(h, v.slot) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(children: [
              Expanded(
                child: Text('${fmtTime(start)} – ${fmtTime(end)}',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: v.closed || past ? C.muted : C.ink,
                      decoration: v.closed ? TextDecoration.lineThrough : null,
                    )),
              ),
              Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 14)),
              if (bookable) ...[
                const SizedBox(width: 6),
                const Icon(Icons.add_circle_outline_rounded, color: C.blue, size: 22),
              ],
            ]),
          ),
        ),
        for (final a in v.appts)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: _apptCard(a, compact: true),
          ),
      ]),
    );
  }

  Widget _apptCard(Appt a, {bool compact = false}) {
    final (text, color) = _statusLook(a.status);
    return InkWell(
      onTap: () => showAppt(context, a, onOpen: widget.onOpen),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: compact ? EdgeInsets.zero : const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: compact ? C.field : Colors.white,
          border: compact ? null : Border.all(color: C.line),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(children: [
          Container(width: 4, height: 38, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(9))),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(a.details.customer.isEmpty ? 'Customer' : a.details.customer,
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(
                [
                  if (!compact) fmtWhen(a.startAt),
                  if (a.details.address.isNotEmpty) a.details.address,
                ].join('  ·  '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: C.ink2),
              ),
              Text(
                [
                  'Set by ${a.mine ? 'you' : a.setterName}',
                  a.closerId.isEmpty ? 'No closer yet' : 'Closer: ${a.mineToClose ? 'you' : a.closerName}',
                ].join('  ·  '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: C.muted),
              ),
            ]),
          ),
          if (a.status != ApptStatus.booked)
            Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 13)),
        ]),
      ),
    );
  }

  // ----------------------------------------------------------- upcoming view

  Widget _upcomingView() {
    final list = schedule.upcoming(mineOnly: !schedule.seesAll || mineOnly);
    final now = DateTime.now();
    // Closers and managers close the loop on what already happened.
    final needs = !schedule.seesAll
        ? const <Appt>[]
        : (schedule.appts.values
            .where((a) => a.status == ApptStatus.booked && a.endAt.isBefore(now))
            .where((a) => team.runsCrm || a.mineToClose || a.closerId.isEmpty)
            .toList()
          ..sort((a, b) => b.startAt.compareTo(a.startAt)));
    // One date heading above each day's appointments.
    final rows = <Widget>[];
    String? lastDay;
    for (final a in list) {
      if (a.date != lastDay) {
        rows.add(FieldLabel(DateFormat('EEEE, MMM d').format(a.startAt), top: lastDay == null ? 14 : 18));
        lastDay = a.date;
      }
      rows.add(_apptCard(a));
    }
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 30), children: [
      if (schedule.seesAll)
        Row(children: [
          PillChip('Everyone', on: !mineOnly, onTap: () => setState(() => mineOnly = false)),
          const SizedBox(width: 8),
          PillChip('Mine', on: mineOnly, onTap: () => setState(() => mineOnly = true)),
        ]),
      if (needs.isNotEmpty) ...[
        const FieldLabel('Needs an outcome', top: 14),
        for (final a in needs.take(20)) _apptCard(a),
      ],
      if (list.isEmpty) const EmptyState('No appointments coming up.') else ...rows,
    ]);
  }

  // ----------------------------------------------------------------- booking

  /// A setter tapped an open block. Pick which of their leads it is for.
  Future<void> _bookFromCalendar(DayHours h, int slot) async {
    final now = DateTime.now();
    final leads = store.houses.values
        .where((x) =>
            x.lead != null &&
            x.status != KnockStatus.customer &&
            !(x.lead!.apptAt != null && x.lead!.apptAt!.isAfter(now)))
        .toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final start = h.at(slot);
    final picked = await showSheet<House>(
      context,
      (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), children: [
          grabHandle(),
          Text('Book ${fmtWhen(start)}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text('Who is it for?', style: TextStyle(fontSize: 14, color: C.ink2)),
          const SizedBox(height: 8),
          if (leads.isEmpty)
            _note('No leads waiting for a time. To book someone new, tap their house on the map '
                'and Convert to Lead. The form lets you pick an open time.')
          else
            for (final x in leads.take(40))
              ListTile(
                contentPadding: EdgeInsets.zero,
                onTap: () => Navigator.pop(ctx, x),
                leading: DotPin(color: x.status.color),
                title: Text(x.lead!.name.isEmpty ? x.address : x.lead!.name,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(x.address, style: const TextStyle(fontSize: 13, color: C.ink2)),
                trailing: const Icon(Icons.chevron_right_rounded, color: C.muted),
              ),
        ]),
      ),
    );
    if (picked == null || !mounted) return;
    final (a, err) = await schedule.book(h.date, slot, detailsFor(picked));
    if (!mounted) return;
    if (a == null) {
      snack(_msg, err ?? 'Could not book that time.');
      return;
    }
    linkHouse(picked, a);
    final tel = picked.lead?.telDigits ?? '';
    final m = _msg;
    snack(m, 'Booked: ${fmtWhen(a.startAt)}',
        action: tel.isNotEmpty ? 'Send confirmation' : null,
        onAction: () async {
          final res = await Texts.send(TextKind.confirm, appt: a);
          if (res.isNotEmpty) snack(m, res);
        });
  }

  // ------------------------------------------------------------ hours editor

  Future<void> _editHours(DayHours base) async {
    final res = await showSheet<String>(context, (ctx) => _HoursEditor(base: base));
    if (res != null && mounted && res.isNotEmpty) snack(_msg, res);
  }
}

(String, Color) _statusLook(ApptStatus s) => switch (s) {
      ApptStatus.booked => ('Booked', C.blue),
      ApptStatus.sold => ('Sold', const Color(0xFF0A7C66)),
      ApptStatus.noSale => ('No sale', C.muted),
      ApptStatus.noShow => ('No show', _amber),
      ApptStatus.cancelled => ('Cancelled', C.red),
    };

// -------------------------------------------------------------------------
// Appointment detail
// -------------------------------------------------------------------------

/// Opens an appointment's details and whatever this person may do with it.
Future<void> showAppt(BuildContext context, Appt a, {void Function(House)? onOpen}) =>
    showSheet<void>(context, (ctx) => _ApptSheet(id: a.id, onOpen: onOpen));

class _ApptSheet extends StatelessWidget {
  final String id;
  final void Function(House)? onOpen;
  const _ApptSheet({required this.id, this.onOpen});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: schedule,
        builder: (context, _) {
          final a = schedule.appts[id];
          if (a == null) {
            return const SafeArea(child: Padding(padding: EdgeInsets.all(30), child: Text('That appointment is gone.')));
          }
          return _body(context, a);
        },
      );

  Widget _body(BuildContext context, Appt a) {
    final m = ScaffoldMessenger.of(context);
    final (text, color) = _statusLook(a.status);
    final d = a.details;
    final isCloser = team.isCloser;
    final canCancel = a.status == ApptStatus.booked && (a.mine || team.runsCrm) && !a.past;
    final canOutcome = team.runsCrm || a.mineToClose;
    final house = store.houses[d.houseId];
    final tel = d.phone.replaceAll(RegExp(r'[^0-9+]'), '');

    Future<void> run(Future<String?> op, String ok) async {
      final err = await op;
      snack(m, err ?? ok);
    }

    return SafeArea(
      child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), children: [
        grabHandle(),
        Row(children: [
          Expanded(
            child: Text(d.customer.isEmpty ? 'Customer' : d.customer,
                style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: color.withAlpha(26), borderRadius: BorderRadius.circular(99)),
            child: Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 13)),
          ),
        ]),
        const SizedBox(height: 4),
        Text('${fmtWhen(a.startAt)} – ${fmtTime(a.endAt)}', style: const TextStyle(fontSize: 15, color: C.ink2)),
        if (d.address.isNotEmpty) Text(d.address, style: const TextStyle(fontSize: 15, color: C.ink2)),
        const SizedBox(height: 12),
        Row(children: [
          if (tel.isNotEmpty) ...[
            _act('Call', () => openTel(tel)),
            const SizedBox(width: 8),
            _act('Text', () => openSms(tel, '')),
            const SizedBox(width: 8),
          ],
          if (d.lat != null && d.lng != null) _act('Directions', () => openDirections(d.lat!, d.lng!)),
        ]),
        // One-tap texts from the company number: setters confirm the quote,
        // closers say they are on the way.
        if (tel.isNotEmpty && a.status == ApptStatus.booked && !a.past) ...[
          const SizedBox(height: 10),
          Row(children: [
            if (a.mine || team.runsCrm) _textBtn(m, TextKind.confirm, a, Icons.mark_chat_read_outlined),
            if ((a.mine || team.runsCrm) && (a.mineToClose || team.runsCrm)) const SizedBox(width: 8),
            if (a.mineToClose || team.runsCrm) _textBtn(m, TextKind.onMyWay, a, Icons.directions_car_outlined),
          ]),
        ],
        const SizedBox(height: 6),
        _line('Set by', a.mine ? 'You' : a.setterName),
        _line('Closer', a.closerId.isEmpty ? 'Not assigned' : (a.mineToClose ? 'You' : a.closerName)),
        if (d.phone.isNotEmpty) _line('Phone', d.phone),
        if (d.deciders.isNotEmpty)
          _line('Decision makers there', switch (d.deciders) { 'yes' => 'Yes', 'no' => 'No', _ => 'Not sure' }),
        if (d.notes.isNotEmpty) ...[
          const FieldLabel('Setter notes'),
          Text(d.notes, style: const TextStyle(fontSize: 15, height: 1.4)),
        ],
        const SizedBox(height: 14),
        if (isCloser && a.status == ApptStatus.booked && a.closerId.isEmpty)
          PrimaryButton('Take this appointment',
              onTap: () => run(schedule.assignCloser(a, team.me), 'It is yours.')),
        if (isCloser && a.mineToClose && a.status == ApptStatus.booked)
          TextButton(
            onPressed: () => run(schedule.assignCloser(a, null), 'Handed back.'),
            child: const Text('Hand it back', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        if (team.runsCrm && a.status == ApptStatus.booked)
          OutlinedButton.icon(
            onPressed: () async {
              final picked = await _pickCloser(context, a);
              if (picked == null) return;
              await run(schedule.assignCloser(a, picked.uid.isEmpty ? null : picked),
                  picked.uid.isEmpty ? 'Closer removed.' : '${picked.name} is closing it.');
            },
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
              side: const BorderSide(color: C.line),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            icon: const Icon(Icons.person_pin_outlined, color: C.blue),
            label: Text(a.closerId.isEmpty ? 'Assign a closer' : 'Change closer',
                style: const TextStyle(fontWeight: FontWeight.w700, color: C.blue)),
          ),
        if (canOutcome && a.status != ApptStatus.cancelled) ...[
          const FieldLabel('Outcome'),
          Row(children: [
            for (final s in [ApptStatus.sold, ApptStatus.noSale, ApptStatus.noShow]) ...[
              Expanded(
                child: PillChip(s.label,
                    on: a.status == s,
                    onTap: () => run(schedule.setStatus(a, a.status == s ? ApptStatus.booked : s), 'Saved.')),
              ),
              const SizedBox(width: 6),
            ],
          ]),
        ],
        if (house != null && onOpen != null)
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              onOpen!(house);
            },
            child: const Text('Open the house on the map', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        if (canCancel)
          TextButton(
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  scrollable: true,
                  title: const Text('Cancel this appointment?'),
                  content: const Text('The time opens up for someone else to book.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it')),
                    TextButton(
                        onPressed: () => Navigator.pop(c, true),
                        child: const Text('Cancel it', style: TextStyle(color: C.red))),
                  ],
                ),
              );
              if (ok != true) return;
              final err = await schedule.cancel(a);
              if (err == null) unlinkHouse(a);
              snack(m, err ?? 'Appointment cancelled.');
            },
            child: const Text('Cancel appointment', style: TextStyle(color: C.red, fontWeight: FontWeight.w700)),
          ),
      ]),
    );
  }

  Future<Member?> _pickCloser(BuildContext context, Appt a) => showSheet<Member>(
        context,
        (ctx) {
          final people = team.roster
              .where((m) => m.active && (m.has(Role.closer) || m.roles.any((r) => r.manages)))
              .toList();
          return SafeArea(
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), children: [
              grabHandle(),
              const Text('Who is closing it?', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              if (people.isEmpty) const Text('Nobody on the team is a closer yet.', style: TextStyle(color: C.ink2)),
              for (final p in people)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  onTap: () => Navigator.pop(ctx, p),
                  leading: Avatar(name: p.name, url: p.photoUrl),
                  title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(p.rolesLabel),
                  trailing: p.uid == a.closerId ? const Icon(Icons.check_rounded, color: C.blue) : null,
                ),
              if (a.closerId.isNotEmpty)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  onTap: () => Navigator.pop(ctx, const Member(uid: '', name: '', role: Role.closer, active: true)),
                  leading: const CircleAvatar(backgroundColor: C.field, child: Icon(Icons.close_rounded, color: C.muted)),
                  title: const Text('No closer', style: TextStyle(fontWeight: FontWeight.w600)),
                ),
            ]),
          );
        },
      );

  Widget _textBtn(ScaffoldMessengerState m, TextKind k, Appt a, IconData icon) => Expanded(
        child: FilledButton.icon(
          onPressed: () async {
            final res = await Texts.send(k, appt: a);
            if (res.isNotEmpty) snack(m, res);
          },
          style: FilledButton.styleFrom(
            backgroundColor: C.blue,
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          icon: Icon(icon, size: 20),
          label: Text(k.label, style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
      );

  Widget _line(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          Expanded(child: Text(k, style: const TextStyle(fontSize: 15, color: C.ink2))),
          Text(v, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        ]),
      );

  Widget _act(String label, VoidCallback onTap) => Expanded(
        child: OutlinedButton(
          onPressed: onTap,
          style: OutlinedButton.styleFrom(
            side: const BorderSide(color: C.line),
            padding: const EdgeInsets.symmetric(vertical: 10),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          child: Text(label, style: const TextStyle(color: C.blue, fontWeight: FontWeight.w600, fontSize: 14)),
        ),
      );
}

// -------------------------------------------------------------------------
// Manager: hours for a day
// -------------------------------------------------------------------------

class _HoursEditor extends StatefulWidget {
  final DayHours base;
  const _HoursEditor({required this.base});
  @override
  State<_HoursEditor> createState() => _HoursEditorState();
}

class _HoursEditorState extends State<_HoursEditor> {
  late final DayHours h = DayHours.fromJson({...widget.base.toJson(), 'publishedAt': null})
    ..publishedAt = widget.base.publishedAt;
  final Set<String> alsoDays = {};
  bool busy = false;
  String? error;

  bool get _exists => schedule.days.containsKey(h.date);

  Future<void> _pickTime(bool first) async {
    final m = first ? h.start : h.last;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: m ~/ 60, minute: m % 60));
    if (t == null) return;
    setState(() {
      final v = t.hour * 60 + t.minute;
      if (first) {
        h.start = v;
        if (h.last < v) h.last = v;
      } else {
        h.last = v < h.start ? h.start : v;
      }
      h.closed.removeWhere((c) => !h.slots.contains(c));
    });
  }

  Future<void> _save(bool? publish) async {
    setState(() {
      busy = true;
      error = null;
    });
    final nav = Navigator.of(context);
    var err = await schedule.saveDay(h, publish: publish);
    var copied = 0;
    if (err == null) {
      for (final d in alsoDays) {
        final other = h.copyTo(d);
        // Keep whatever a day already was unless this save sets it.
        other.published = publish ?? h.published;
        final e = await schedule.saveDay(other, publish: publish ?? h.published);
        if (e == null) copied++;
      }
    }
    if (!mounted) return;
    if (err != null) {
      setState(() {
        busy = false;
        error = err;
      });
      return;
    }
    final what = h.published ? 'Published' : 'Saved as a draft';
    nav.pop(copied == 0 ? '$what.' : '$what, plus $copied more ${copied == 1 ? 'day' : 'days'}.');
  }

  Future<void> _clear() async {
    final nav = Navigator.of(context);
    final err = await schedule.clearDay(h.date);
    if (!mounted) return;
    if (err != null) {
      setState(() => error = err);
    } else {
      nav.pop('Hours cleared.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final booked = schedule.locksOn(h.date);
    final lost = booked.where((l) => !h.fits(l.slot)).length;
    final today = DateTime.now();
    final nextDays = [
      for (var i = 0; i < 21; i++) dayKey(DateTime(today.year, today.month, today.day + i)),
    ].where((d) => d != h.date).toList();
    return SafeArea(
      child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), children: [
        grabHandle(),
        Text('Hours for ${fmtDay(dayOf(h.date))}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        const Text('Appointments start every block from the first time to the last.',
            style: TextStyle(fontSize: 14, color: C.ink2)),
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const FieldLabel('First start'),
              pickerBox(fmtMinutes(h.start), () => _pickTime(true)),
            ]),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const FieldLabel('Last start'),
              pickerBox(fmtMinutes(h.last), () => _pickTime(false)),
            ]),
          ),
        ]),
        const FieldLabel('Block length'),
        Seg(
          options: [for (final b in blockChoices) '$b min'],
          selected: blockChoices.contains(h.step) ? blockChoices.indexOf(h.step) : null,
          onTap: (i) => setState(() {
            h.step = blockChoices[i];
            h.closed.removeWhere((c) => !h.slots.contains(c));
          }),
        ),
        const FieldLabel('Appointments per block'),
        Row(children: [
          IconButton.outlined(
            onPressed: h.seats > 1 ? () => setState(() => h.seats--) : null,
            icon: const Icon(Icons.remove_rounded),
          ),
          SizedBox(
            width: 48,
            child: Text('${h.seats}',
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
          ),
          IconButton.outlined(
            onPressed: h.seats < 20 ? () => setState(() => h.seats++) : null,
            icon: const Icon(Icons.add_rounded),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Text('One per closer working that day', style: TextStyle(fontSize: 13, color: C.muted)),
          ),
        ]),
        FieldLabel('${h.openSlots.length} blocks. Tap one to close it'),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final s in h.slots)
            GestureDetector(
              onTap: () => setState(() => h.closed.contains(s) ? h.closed.remove(s) : h.closed.add(s)),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                decoration: BoxDecoration(
                  color: h.closed.contains(s) ? C.field : C.blue2,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(fmtMinutes(s),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: h.closed.contains(s) ? C.muted : C.blue,
                      decoration: h.closed.contains(s) ? TextDecoration.lineThrough : null,
                    )),
              ),
            ),
        ]),
        if (lost > 0)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              '$lost booked ${lost == 1 ? 'appointment falls' : 'appointments fall'} outside these hours. '
              '${lost == 1 ? 'It stays' : 'They stay'} booked.',
              style: const TextStyle(fontSize: 13, color: _amber, fontWeight: FontWeight.w600),
            ),
          ),
        const FieldLabel('Use the same hours on', top: 18),
        SizedBox(
          height: 40,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final d in nextDays) ...[
              PillChip(
                '${DateFormat('EEE d').format(dayOf(d))}${schedule.days[d]?.published == true ? ' •' : ''}',
                on: alsoDays.contains(d),
                onTap: () => setState(() => alsoDays.contains(d) ? alsoDays.remove(d) : alsoDays.add(d)),
              ),
              const SizedBox(width: 6),
            ],
          ]),
        ),
        if (error != null) ...[
          const SizedBox(height: 12),
          Text(error!, style: const TextStyle(color: C.red, fontWeight: FontWeight.w600)),
        ],
        const SizedBox(height: 16),
        if (busy)
          const Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.4)))
        else if (h.published) ...[
          PrimaryButton('Save changes', onTap: () => _save(null)),
          TextButton(
            onPressed: () => _save(false),
            child: const Text('Unpublish (hide from setters)', style: TextStyle(fontWeight: FontWeight.w700, color: _amber)),
          ),
        ] else ...[
          PrimaryButton('Publish', onTap: () => _save(true)),
          TextButton(
            onPressed: () => _save(false),
            child: const Text('Save as draft', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
        if (_exists && booked.isEmpty && !busy)
          TextButton(
            onPressed: _clear,
            child: const Text('Clear this day', style: TextStyle(color: C.red, fontWeight: FontWeight.w700)),
          ),
      ]),
    );
  }
}

// -------------------------------------------------------------------------
// Slot picker, used by the lead form
// -------------------------------------------------------------------------

/// What was picked: an open, published block ([slot]: date and minute,
/// booked against its seat), or a custom time ([at]) outside the hours.
class PickedTime {
  final (String, int)? slot;
  final DateTime? at;
  const PickedTime.slot((String, int) this.slot) : at = null;
  const PickedTime.custom(DateTime this.at) : slot = null;
}

/// Lets anyone booking pick an open block, or a custom time even when it is
/// not on anyone's schedule (2026-11-18).
Future<PickedTime?> pickApptTime(BuildContext context) =>
    showSheet<PickedTime>(context, (ctx) => const _SlotPicker());

class _SlotPicker extends StatefulWidget {
  const _SlotPicker();
  @override
  State<_SlotPicker> createState() => _SlotPickerState();
}

class _SlotPickerState extends State<_SlotPicker> {
  String? day;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: schedule,
        builder: (context, _) {
          final days = schedule.openDays();
          final sel = (day != null && days.contains(day)) ? day! : (days.isEmpty ? null : days.first);
          final h = sel == null ? null : schedule.days[sel];
          final now = DateTime.now();
          final open = sel == null || h == null
              ? const <SlotView>[]
              : schedule.slotsFor(sel).where((v) => !v.full && h.at(v.slot).isAfter(now)).toList();
          return SafeArea(
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), children: [
              grabHandle(),
              const Text('Pick an open time', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text('Times your manager has published, or pick a custom time below.',
                  style: TextStyle(fontSize: 14, color: C.ink2)),
              const SizedBox(height: 14),
              if (!schedule.ready)
                const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
              else if (days.isEmpty)
                const EmptyState('No times are open yet.\nYour manager publishes times one day at a time.')
              else ...[
                SizedBox(
                  height: 40,
                  child: ListView(scrollDirection: Axis.horizontal, children: [
                    for (final d in days) ...[
                      PillChip(DateFormat('EEE, MMM d').format(dayOf(d)),
                          on: d == sel, onTap: () => setState(() => day = d)),
                      const SizedBox(width: 6),
                    ],
                  ]),
                ),
                const SizedBox(height: 14),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final v in open)
                    ActionChip(
                      onPressed: () => Navigator.pop(context, PickedTime.slot((sel!, v.slot))),
                      backgroundColor: Colors.white,
                      side: const BorderSide(color: C.line),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(99)),
                      label: Text(
                        v.seats > 1 ? '${fmtMinutes(v.slot)}  (${v.left})' : fmtMinutes(v.slot),
                        style: const TextStyle(fontWeight: FontWeight.w600, color: C.blue),
                      ),
                    ),
                ]),
              ],
              const SizedBox(height: 16),
              const Divider(height: 1, color: C.line),
              const SizedBox(height: 8),
              // Any day and time, even outside the hours on the calendar.
              TextButton.icon(
                onPressed: () async {
                  final nav = Navigator.of(context);
                  final first = sel == null ? null : schedule.days[sel];
                  final start = first != null && open.isNotEmpty
                      ? first.at(open.first.slot)
                      : DateTime.now().add(const Duration(days: 1)).copyWith(hour: 17, minute: 0, second: 0, millisecond: 0, microsecond: 0);
                  final at = await pickDateTime(context, start);
                  if (at == null) return;
                  if (!at.isAfter(DateTime.now())) {
                    if (context.mounted) snack(ScaffoldMessenger.of(context), 'Pick a time that has not passed yet.');
                    return;
                  }
                  nav.pop(PickedTime.custom(at));
                },
                icon: const Icon(Icons.edit_calendar_rounded, size: 18),
                label: const Text('Custom time (any day and time)'),
              ),
            ]),
          );
        },
      );
}
