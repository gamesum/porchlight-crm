import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import 'phone/softphone.dart';
import 'store.dart';

String fmtWhen(DateTime d) => DateFormat('EEE, MMM d, h:mm a').format(d);
String fmtDate(DateTime d) => DateFormat('MMMM d, y').format(d);

const _abbr = {
  'Avenue': 'Ave', 'Street': 'St', 'Drive': 'Dr', 'Road': 'Rd', 'Lane': 'Ln', 'Court': 'Ct',
  'Circle': 'Cir', 'Boulevard': 'Blvd', 'Place': 'Pl', 'Parkway': 'Pkwy', 'Terrace': 'Ter',
  'Highway': 'Hwy', 'North': 'N', 'South': 'S', 'East': 'E', 'West': 'W',
};
String shortStreet(String s) => s.split(' ').map((w) => _abbr[w] ?? w).join(' ');

/// Shared time window for the Home stats and the map pin filter.
enum Span { today, days3, week, month, year, all }

extension SpanX on Span {
  String get label => switch (this) {
        Span.today => 'Today',
        Span.days3 => '3 Days',
        Span.week => 'Week',
        Span.month => 'Month',
        Span.year => 'Year',
        Span.all => 'All Time',
      };

  /// Start of the window, or null for all time.
  DateTime? get since {
    final n = DateTime.now();
    final t = DateTime(n.year, n.month, n.day);
    return switch (this) {
      Span.today => t,
      Span.days3 => t.subtract(const Duration(days: 2)),
      Span.week => t.subtract(const Duration(days: 6)),
      Span.month => t.subtract(const Duration(days: 29)),
      Span.year => DateTime(n.year - 1, n.month, n.day),
      Span.all => null,
    };
  }
}

/// "2h 15m" / "45m" — for time on the doors.
String fmtDur(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60;
  if (h <= 0) return '${m}m';
  return '${h}h ${m}m';
}

String fmtDay(DateTime d) => DateFormat('EEE, MMM d').format(d);
String fmtTime(DateTime d) => DateFormat('h:mm a').format(d);


void snack(ScaffoldMessengerState m, String msg, {String? action, VoidCallback? onAction}) {
  m
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(showCloseIcon: true, 
      content: Text(msg),
      duration: Duration(seconds: action != null ? 5 : 2),
      // A snackbar with a button otherwise stays until tapped and covers the
      // buttons at the bottom of the screen.
      persist: false,
      action: action == null ? null : SnackBarAction(label: action, onPressed: onAction ?? () {}),
    ));
}

void snackUndo(ScaffoldMessengerState m, String msg) => snack(m, msg, action: 'Undo', onAction: () {
      if (store.undo()) snack(m, 'Undone.');
    });

Future<DateTime?> pickDateTime(BuildContext ctx, DateTime? initial) async {
  final now = DateTime.now();
  final first = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 1));
  var init = initial ?? now;
  if (init.isBefore(first)) init = now;
  final d = await showDatePicker(
      context: ctx, initialDate: init, firstDate: first, lastDate: now.add(const Duration(days: 365)));
  if (d == null || !ctx.mounted) return null;
  final t = await showTimePicker(context: ctx, initialTime: TimeOfDay.fromDateTime(init));
  if (t == null) return null;
  return DateTime(d.year, d.month, d.day, t.hour, t.minute);
}

/// Every Call button. On the web with Twilio connected it calls from the
/// browser on the company number (phone/softphone.dart); otherwise the dialer.
Future<void> openTel(String tel) => softphone.call(tel);

Future<void> openSms(String tel, String body) {
  final sep = defaultTargetPlatform == TargetPlatform.iOS ? '&' : '?';
  return launchUrl(Uri.parse('sms:$tel${sep}body=${Uri.encodeComponent(body)}'));
}

Future<void> openEmail(String to, String subject, String body) => launchUrl(Uri(
      scheme: 'mailto',
      path: to,
      // Uri's own query encoder turns spaces into '+', which mail apps show.
      query: 'subject=${Uri.encodeComponent(subject)}&body=${Uri.encodeComponent(body)}',
    ));

Future<void> openDirections(double lat, double lng) => launchUrl(
      Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng'),
      mode: LaunchMode.externalApplication,
    );

/// Are you sure? True only when they tap [yes].
Future<bool> confirm(BuildContext context, String title, String body, {String yes = 'Delete'}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(yes)),
        ],
      ),
    ) ==
    true;
