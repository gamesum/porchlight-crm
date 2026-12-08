import 'package:flutter/material.dart';

import '../schedule.dart';
import '../screens/calendar_screen.dart' show pickApptTime;
import '../texts.dart';
import '../utils.dart';
import 'crm.dart';
import 'customer.dart';

/// Books a CRM customer onto the calendar: an open block from the published
/// hours, or (managers and marketing) any time at all. Links the booking to
/// the customer, moves a lead to Appointment, and offers the confirmation
/// text. A booking they already had comes off the calendar.
Future<Appt?> bookForCustomer(BuildContext context, Customer c) async {
  final m = ScaffoldMessenger.of(context);
  if (!context.mounted) return null;

  final details = ApptDetails(
    houseId: c.houseId,
    customerId: c.id,
    customer: c.name,
    phone: c.phone,
    address: c.fullAddress,
    notes: c.notes,
    lat: c.lat,
    lng: c.lng,
  );
  Appt? a;
  String? err;
  // An open block, or a custom time even if it is on nobody's schedule.
  final p = await pickApptTime(context);
  if (p == null) return null;
  if (p.at != null) {
    (a, err) = await schedule.bookAt(p.at!, details);
  } else {
    (a, err) = await schedule.book(p.slot!.$1, p.slot!.$2, details);
  }
  if (a == null) {
    snack(m, err ?? 'Could not book that time.');
    return null;
  }
  final booked = a;

  for (final old in schedule.appts.values
      .where((x) => x.id != booked.id && x.details.customerId == c.id && x.status == ApptStatus.booked && !x.past)
      .toList()) {
    await schedule.cancel(old);
  }
  final wasLead = c.stage == Stage.lead || c.stage == Stage.contacted || c.stage == Stage.backburner;
  c.apptAt = booked.startAt;
  if (wasLead) {
    // The call-the-lead follow-up is done: they booked.
    c
      ..nextStep = ''
      ..followUpAt = null
      ..assignedTo = ''
      ..assignedName = '';
  }
  await crm.save(c);
  await crm.log(c.id, ActKind.appt, 'Appointment booked for ${fmtWhen(booked.startAt)}.');
  if (wasLead) await crm.setStage(c, Stage.appointment);
  snack(m, 'On the calendar: ${fmtWhen(booked.startAt)}',
      action: c.phone.isNotEmpty ? 'Send confirmation' : null, onAction: () async {
    final res = await Texts.send(TextKind.confirm, appt: booked);
    if (res.isNotEmpty) snack(m, res);
  });
  return booked;
}
