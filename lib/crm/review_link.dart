import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'customer.dart';

/// The Review section of a customer page: their rating, if any, and the
/// manual send. The link (/r) asks for stars first: 5 go on to Google,
/// 4 or fewer stay with us as feedback. The automation sends the same link
/// on Installed or paid in full, once; sending here stops it sending again.
class ReviewSection extends StatelessWidget {
  const ReviewSection({super.key, required this.customer});
  final Customer customer;

  @override
  Widget build(BuildContext context) {
    final org = team.orgId;
    if (org == null) return const SizedBox.shrink();
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.doc('orgs/$org/reviews/${customer.id}').snapshots(),
      builder: (context, snap) {
        final d = snap.data?.data();
        final rating = (d?['rating'] as num?)?.toInt() ?? 0;
        final feedback = d?['feedback'] as String? ?? '';
        final at = (d?['ratedAt'] as Timestamp?)?.toDate();
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 18, bottom: 4),
            child: Row(children: [
              const Expanded(child: Text('Review', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
              TextButton.icon(
                onPressed: () => _sendSheet(context, customer),
                icon: const Icon(Icons.star_outline_rounded, size: 20),
                label: Text(d == null ? 'Send review link' : 'Send again'),
              ),
            ]),
          ),
          if (rating == 0)
            Text(d == null ? 'Not sent yet. It goes out by itself when they are Installed or paid in full.' : 'Sent, not rated yet.',
                style: const TextStyle(color: C.muted))
          else ...[
            Row(children: [
              for (var i = 1; i <= 5; i++)
                Icon(i <= rating ? Icons.star_rounded : Icons.star_outline_rounded, size: 20, color: const Color(0xFFF5A623)),
              const SizedBox(width: 8),
              Text(rating == 5 ? 'Sent on to Google' : 'Kept private', style: const TextStyle(color: C.muted, fontSize: 13)),
              if (at != null) Text(' · ${fmtDay(at)}', style: const TextStyle(color: C.muted, fontSize: 13)),
            ]),
            if (feedback.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 4), child: Text('"$feedback"', style: const TextStyle(color: C.ink2))),
          ],
        ]);
      },
    );
  }
}

Future<Map<String, dynamic>> _call(Map<String, dynamic> data) async {
  final r = await FirebaseFunctions.instance.httpsCallable('reviewLink').call<Map<String, dynamic>>({'org': team.orgId, ...data});
  return Map<String, dynamic>.from(r.data);
}

Future<void> _sendSheet(BuildContext context, Customer c) async {
  final m = ScaffoldMessenger.of(context);
  final how = await showModalBottomSheet<String>(
    context: context,
    builder: (_) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const ListTile(
          title: Text('Send review link', style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text('5 stars go on to Google. 4 or fewer come to you as feedback. '
              'A review request is marketing, so it goes by email only.'),
        ),
        ListTile(
          leading: const Icon(Icons.mail_outline_rounded),
          title: const Text('Email it'),
          enabled: c.hasEmail,
          onTap: () => Navigator.pop(context, 'email'),
        ),
        ListTile(
          leading: const Icon(Icons.link_rounded),
          title: const Text('Copy link'),
          onTap: () => Navigator.pop(context, 'copy'),
        ),
      ]),
    ),
  );
  if (how == null) return;
  try {
    if (how == 'copy') {
      final r = await _call({'op': 'link', 'customerId': c.id});
      await Clipboard.setData(ClipboardData(text: r['link'] as String));
      snack(m, 'Review link copied.');
    } else {
      await _call({'op': 'send', 'how': how, 'customerId': c.id});
      snack(m, how == 'text' ? 'Review link texted.' : 'Review link emailed.');
    }
  } on FirebaseFunctionsException catch (e) {
    snack(m, e.message ?? 'Could not send the review link.');
  } catch (_) {
    snack(m, 'Could not send the review link. Check your connection.');
  }
}
