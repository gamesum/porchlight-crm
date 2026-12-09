import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../schedule.dart';
import '../team.dart';
import '../texts.dart';
import '../utils.dart';
import 'jobs.dart';

/// "On our way": how far out, then a text to the customer in your name from
/// the company number (functions: onOurWay). Always a button someone taps,
/// never automatic. One of the personal texts; the rest goes by email.
Future<void> sendOnOurWay(BuildContext context, Job j) => _send(context, j.customerName, {'jobId': j.id});

/// The same, for a sales appointment.
Future<void> sendOnOurWayAppt(BuildContext context, Appt a) => _send(context, a.details.customer, {'apptId': a.id});

Future<void> _send(BuildContext context, String who, Map<String, dynamic> target) async {
  final m = ScaffoldMessenger.of(context);
  final name = who.isEmpty ? 'the customer' : who;
  final minutes = await showModalBottomSheet<int>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('On our way', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          Text('Texts $name from the company number, in your name (emails them if they have not agreed to texts). How far out are you?'),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final (label, mins) in const [('10 min', 10), ('15 min', 15), ('20 min', 20), ('30 min', 30), ('45 min', 45), ('1 hour', 60)])
              ActionChip(label: Text(label), onPressed: () => Navigator.pop(ctx, mins)),
          ]),
        ]),
      ),
    ),
  );
  if (minutes == null) return;
  try {
    final r = await FirebaseFunctions.instance
        .httpsCallable('onOurWay')
        .call<Map<String, dynamic>>({'org': team.orgId, 'minutes': minutes, ...target});
    final eta = etaRange(minutes);
    // No text opt-in: the server emails it instead, with a link to turn texts on.
    final how = r.data['via'] == 'email' ? 'Emailed (no text opt-in)' : 'Sent';
    snack(m, '$how. $name was told ${eta.startsWith('about') ? eta : 'about $eta'}.');
  } on FirebaseFunctionsException catch (e) {
    snack(m, e.message ?? 'The text did not go out.');
  } catch (_) {
    snack(m, 'That did not go through. Check your connection.');
  }
}
