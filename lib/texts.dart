import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import 'crm/crm.dart';
import 'crm/customer.dart';
import 'models.dart';
import 'schedule.dart';
import 'team.dart';
import 'utils.dart';

/// The two customer texts:
///   confirm  - the setter confirms the free quote appointment
///   onMyWay  - the closer is heading over
///
/// The company number (Twilio, functions/index.js `sendText`) only texts
/// people with a website checkbox consent on file: it is registered as
/// customer care texts with a web form opt-in only. Door-booked customers,
/// and anyone else without that record, get these from the rep's own phone:
/// the texting app opens with the same words ready to send. Same when Twilio
/// is not set up or there is no signal.
enum TextKind { confirm, onMyWay }

extension TextKindX on TextKind {
  String get id => this == TextKind.confirm ? 'confirm' : 'onMyWay';
  String get label => this == TextKind.confirm ? 'Send confirmation' : 'On my way';
  String get sentMsg => this == TextKind.confirm ? 'Confirmation sent' : '"On my way" sent';
}

String _first(String s) => s.trim().split(RegExp(r'\s+')).first;

/// The fallback, sent from the rep's own phone. Same words as TEMPLATES in
/// functions/index.js, minus the company number's no-reply line: a customer
/// can answer a rep's own number.
String textBody(TextKind k, {required String customer, DateTime? at}) {
  final first = _first(customer).isEmpty ? 'there' : _first(customer);
  final rep = _first(team.me?.name ?? '').isEmpty ? 'your rep' : _first(team.me!.name);
  final company = team.orgName ?? 'Your Company';
  if (k == TextKind.confirm) {
    final when = at == null ? '' : ' on ${DateFormat('EEE, MMM d').format(at)} ${arrivalWindow(at)}';
    return 'Hi $first, this is $rep with $company. '
        "You're all set for your free quote$when. "
        "We'll text when we're on the way.";
  }
  return "Hi $first, it's $rep with $company. "
      "I'm on my way for your appointment and will be there shortly. See you soon!";
}

/// What a customer is told about when we arrive: a half-hour window, never a
/// time to the minute. 2:10 PM -> "between 2 and 2:30 PM". Same as fmtWindow
/// in functions/index.js.
String arrivalWindow(DateTime at) {
  final a = DateTime(at.year, at.month, at.day, at.hour, at.minute < 30 ? 0 : 30);
  final b = a.add(const Duration(minutes: 30));
  String t(DateTime x) => DateFormat(x.minute == 0 ? 'h a' : 'h:mm a').format(x);
  final ta = t(a), tb = t(b);
  final pa = ta.split(' ').last, pb = tb.split(' ').last;
  return pa == pb ? 'between ${ta.split(' ').first} and $tb' : 'between $ta and $tb';
}

/// How far out the crew is, as a range. Same as etaRange in functions/index.js.
String etaRange(int m) {
  if (m < 55) {
    final r = (m / 5).round() * 5;
    final lo = r < 10 ? 10 : r;
    final hi = lo + (lo < 30 ? 10 : 15);
    return hi >= 60 ? '$lo minutes to an hour' : '$lo to $hi minutes';
  }
  if (m < 90) return 'about an hour';
  if (m < 120) return 'about an hour and a half';
  return 'about ${(m / 60).round()} hours';
}

class Texts {
  Texts._();

  /// Sends [k] for an appointment, or for a lead with no booking. Returns
  /// the message to show the rep.
  static Future<String> send(TextKind k, {Appt? appt, House? house}) async {
    final apptId = appt?.id ?? house?.lead?.apptId ?? '';
    final houseId = house?.id ?? appt?.details.houseId ?? '';
    final phone = appt?.details.phone ?? house?.lead?.phone ?? '';
    final customer = appt?.details.customer ?? house?.lead?.name ?? '';
    final at = appt?.startAt ?? house?.lead?.apptAt;
    final tel = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (tel.isEmpty) return 'Add a phone number first.';

    // Lands on the customer's timeline either way it goes out.
    void logIt(String how, String body) {
      if (crm.customers.containsKey(houseId)) {
        unawaited(crm.log(houseId, ActKind.text, '${k.label} text $how', body: body));
      }
    }

    Future<String> fallback() async {
      final body = textBody(k, customer: customer, at: at);
      logIt('opened on the phone (prefilled; they may have changed it)', body);
      await openSms(tel, body);
      return '';
    }

    final org = team.orgId;
    if (org == null) return fallback();
    try {
      final res = await FirebaseFunctions.instance.httpsCallable('sendText').call<Map<String, dynamic>>({
        'org': org,
        'kind': k.id,
        if (apptId.isNotEmpty) 'apptId': apptId else 'houseId': houseId,
      });
      final data = res.data;
      if (data['duplicate'] == true) return 'Already sent a minute ago.';
      logIt('sent from the company number', data['body'] as String? ?? '');
      final name = _first(customer);
      return name.isEmpty ? '${k.sentMsg}.' : '${k.sentMsg} to $name.';
    } on FirebaseFunctionsException catch (e) {
      debugPrint('Porchlight: sendText ${e.code} ${e.message}');
      // No website consent, not set up yet, not deployed, or no signal:
      // use the rep's own phone instead.
      if ((e.message ?? '').contains('no-web-consent') ||
          (e.message ?? '').contains('texting-not-set-up') ||
          e.code == 'not-found' ||
          e.code == 'unavailable' ||
          e.code == 'deadline-exceeded' ||
          (e.code == 'internal' && e.message == 'INTERNAL')) {
        return fallback();
      }
      return e.message ?? 'The text did not go through.';
    } catch (e) {
      debugPrint('Porchlight: sendText failed $e');
      return fallback();
    }
  }
}
