import 'dart:async';

import 'package:flutter/material.dart';

import '../crm/crm.dart';
import '../models.dart';
import '../schedule.dart';
import '../store.dart';
import '../theme.dart';
import '../utils.dart';
import 'calendar_screen.dart';

/// Full-screen "Create a Lead" form. Pops with true when saved.
class LeadScreen extends StatefulWidget {
  final House house;
  final bool atDoor; // true when converting a door that wasn't logged yet
  const LeadScreen({super.key, required this.house, required this.atDoor});
  @override
  State<LeadScreen> createState() => _LeadScreenState();
}

class _LeadScreenState extends State<LeadScreen> {
  House get h => widget.house;
  late final Lead l0 = h.lead ?? Lead();
  late final addrC = TextEditingController(text: h.fullAddress);
  late final firstC = TextEditingController(text: l0.first);
  late final lastC = TextEditingController(text: l0.last);
  late final phoneC = TextEditingController(text: l0.phone);
  late final emailC = TextEditingController(text: l0.email);
  late final notesC = TextEditingController(text: l0.notes);
  late String type = l0.type;
  late String deciders = l0.deciders;

  /// A newly picked calendar block, booked when the form is saved.
  (String, int)? slot;

  /// Or a custom time (any day and time, off the schedule), booked on save.
  DateTime? customAt;

  /// The existing appointment is being dropped.
  bool dropAppt = false;
  bool busy = false;

  static const _dec = ['yes', 'no', 'unsure'];

  /// What the appointment box shows: the new pick, else the current time.
  DateTime? get apptAt {
    final s = slot;
    if (s != null) return schedule.days[s.$1]?.at(s.$2) ?? dayOf(s.$1).add(Duration(minutes: s.$2));
    if (customAt != null) return customAt;
    return dropAppt ? null : l0.apptAt;
  }

  @override
  void dispose() {
    for (final c in [addrC, firstC, lastC, phoneC, emailC, notesC]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (busy) return;
    final m = ScaffoldMessenger.of(context);
    final first = firstC.text.trim(), phone = phoneC.text.trim();
    if (first.isEmpty && phone.isEmpty) {
      snack(m, 'Add a name or phone number.');
      return;
    }
    final typed = addrC.text.trim();
    if (typed.isNotEmpty && typed != h.fullAddress) {
      final m = RegExp(r'^(\d+[A-Za-z]?)\s+([^,]+)(?:,\s*(.+))?$').firstMatch(typed);
      if (m != null) {
        h.number = m.group(1)!;
        h.street = m.group(2)!.trim();
        if (m.group(3) != null) h.city = m.group(3)!.trim();
      } else {
        h.street = typed;
      }
      h.pending = false;
    }

    // A door that was never logged gets its id now, so the booking can
    // point at it.
    if (h.id.isEmpty) h.id = Store.newId();
    final details = ApptDetails(
      houseId: h.id,
      customer: [first, lastC.text.trim()].where((e) => e.isNotEmpty).join(' '),
      phone: phone,
      address: h.fullAddress,
      notes: notesC.text.trim(),
      deciders: deciders,
      lat: h.lat,
      lng: h.lng,
    );
    var apptAt = dropAppt ? null : l0.apptAt;
    var apptId = dropAppt ? '' : l0.apptId;
    final old = l0.apptId.isEmpty ? null : schedule.appts[l0.apptId];
    final s = slot;
    if (s != null || customAt != null) {
      // Booking needs the server: two setters must not get the same seat.
      setState(() => busy = true);
      final (a, err) = s != null ? await schedule.book(s.$1, s.$2, details) : await schedule.bookAt(customAt!, details);
      if (!mounted) return;
      setState(() => busy = false);
      if (a == null) {
        snack(m, err ?? 'Could not book that time.');
        return;
      }
      if (old != null && old.status == ApptStatus.booked) await schedule.cancel(old);
      apptAt = a.startAt;
      apptId = a.id;
    } else if (dropAppt && old != null && old.status == ApptStatus.booked) {
      await schedule.cancel(old);
    } else if (apptId.isNotEmpty) {
      // Same time; keep the closer's copy of the details current.
      schedule.updateDetails(apptId, details);
    }
    if (!mounted) return;

    final status = type == 'customer'
        ? KnockStatus.customer
        : (apptAt != null ? KnockStatus.appointment : KnockStatus.interested);
    store.log(h, status, atDoor: widget.atDoor, apply: (x) {
      x.lead = Lead(
        type: type,
        first: first,
        last: lastC.text.trim(),
        phone: phone,
        email: emailC.text.trim(),
        apptAt: apptAt,
        apptId: apptId,
        deciders: deciders,
        notes: notesC.text.trim(),
      );
    });
    // The person behind the door, shared with closers and managers.
    unawaited(crm.syncHouse(h));
    Navigator.pop(context, true);
  }

  Widget _h2(String t) => Padding(
        padding: const EdgeInsets.only(top: 22, bottom: 4),
        child: Text(t, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
              child: Row(children: [
                IconButton(
                  onPressed: () => Navigator.pop(context, false),
                  icon: const Icon(Icons.chevron_left_rounded, color: C.blue, size: 34),
                ),
                Expanded(
                  child: Text(
                    h.lead == null ? 'Create a Lead' : 'Edit Lead',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: Color(0xFF333A45)),
                  ),
                ),
                TextButton(
                  onPressed: busy ? null : _save,
                  child: const Text('Save', style: TextStyle(fontSize: 18, color: C.blue)),
                ),
              ]),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 40),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  _h2('Client Address'),
                  const FieldLabel('Address'),
                  TextField(controller: addrC, textCapitalization: TextCapitalization.words),
                  const FieldLabel('Type'),
                  Seg(
                    options: const ['Lead', 'Customer'],
                    selected: type == 'customer' ? 1 : 0,
                    onTap: (i) => setState(() => type = i == 1 ? 'customer' : 'lead'),
                  ),
                  _h2('Contact Information'),
                  const Text('Please enter as much information as possible',
                      style: TextStyle(fontSize: 15, color: Color(0xFF3D4450))),
                  Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const FieldLabel('First Name'),
                        TextField(controller: firstC, textCapitalization: TextCapitalization.words),
                      ]),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const FieldLabel('Last Name'),
                        TextField(controller: lastC, textCapitalization: TextCapitalization.words),
                      ]),
                    ),
                  ]),
                  const FieldLabel('Phone'),
                  TextField(controller: phoneC, keyboardType: TextInputType.phone),
                  const FieldLabel('Email'),
                  TextField(controller: emailC, keyboardType: TextInputType.emailAddress),
                  _h2('Appointment'),
                  const FieldLabel('Pick an open time, or a custom time'),
                  pickerBox(apptAt == null ? 'Pick a time' : fmtWhen(apptAt!), () async {
                    final p = await pickApptTime(context);
                    if (p != null) {
                      setState(() {
                        slot = p.slot;
                        customAt = p.at;
                        dropAppt = false;
                      });
                    }
                  }),
                  if (slot != null || customAt != null)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text('Booked when you tap Save.', style: TextStyle(fontSize: 13, color: C.muted)),
                    ),
                  if (apptAt != null) ...[
                    const SizedBox(height: 10),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      PillChip('No appointment',
                          onTap: () => setState(() {
                                slot = null;
                                customAt = null;
                                dropAppt = true;
                              })),
                    ]),
                  ],
                  const FieldLabel('Will every decision maker be there?'),
                  Seg(
                    options: const ['Yes', 'No', 'Not sure'],
                    selected: _dec.contains(deciders) ? _dec.indexOf(deciders) : null,
                    onTap: (i) => setState(() => deciders = deciders == _dec[i] ? '' : _dec[i]),
                  ),
                  _h2('Notes'),
                  const FieldLabel('How they do lights now, what bugs them, anything about the house', top: 8),
                  TextField(controller: notesC, minLines: 4, maxLines: 8),
                  const SizedBox(height: 20),
                  PrimaryButton(busy ? 'Booking…' : 'Save Lead', onTap: busy ? null : _save),
                ],
              ),
            ),
          ]),
        ),
      );
}
