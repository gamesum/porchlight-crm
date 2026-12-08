import 'package:flutter/material.dart';

import '../store.dart';
import '../team.dart';
import '../screens/team_screen.dart';
import '../theme.dart';
import '../utils.dart';
import 'call_outcome.dart';
import 'crm.dart';
import 'customer.dart';
import 'customer_screen.dart';
import 'quote.dart';
import 'sales.dart';

/// Every follow-up in one list: overdue, today, coming up. Like QuoteIQ's
/// Reminders & Tasks. A setter sees their own customers' (crm only loads
/// those); closers and managers see everyone's.
class TasksScreen extends StatefulWidget {
  const TasksScreen({super.key});
  @override
  State<TasksScreen> createState() => _TasksScreenState();
}

class _TasksScreenState extends State<TasksScreen> {
  bool mine = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: crm,
        builder: (context, _) {
          final me = team.me?.uid ?? '';
          final all = crm.customers.values
              .where((c) => c.followUpAt != null || c.nextStep.isNotEmpty)
              .where((c) => !mine || c.assignee == me)
              .toList()
            ..sort((a, b) => (a.followUpAt ?? DateTime(3000)).compareTo(b.followUpAt ?? DateTime(3000)));
          final now = DateTime.now();
          final endOfDay = DateTime(now.year, now.month, now.day + 1);
          final groups = <(String, List<Customer>)>[
            ('Overdue', all.where((c) => c.followUpAt != null && c.followUpAt!.isBefore(now)).toList()),
            ('Today', all.where((c) => c.followUpAt != null && !c.followUpAt!.isBefore(now) && c.followUpAt!.isBefore(endOfDay)).toList()),
            ('Coming up', all.where((c) => c.followUpAt != null && !c.followUpAt!.isBefore(endOfDay)).toList()),
            ('No date', all.where((c) => c.followUpAt == null).toList()),
          ];
          return Column(children: [
            TabHeader('Tasks', subtitle: '${all.length} follow-up${all.length == 1 ? '' : 's'}'),
            if (team.runsCrm || team.isCloser)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Seg(options: const ['Everyone', 'Mine'], selected: mine ? 1 : 0, onTap: (i) => setState(() => mine = i == 1)),
              ),
            Expanded(
              child: all.isEmpty
                  ? ListView(children: const [
                      EmptyState('No follow-ups.\nSet one from a customer page:\n"Add a follow-up".'),
                    ])
                  : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 40), children: [
                      for (final (title, list) in groups)
                        if (list.isNotEmpty) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: 14, bottom: 4),
                            child: Text('$title · ${list.length}',
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: .5,
                                    color: title == 'Overdue' ? C.red : C.muted)),
                          ),
                          for (final c in list) _row(c, overdue: title == 'Overdue'),
                        ],
                    ]),
            ),
          ]);
        },
      );

  Widget _row(Customer c, {required bool overdue}) => Container(
        margin: const EdgeInsets.only(top: 8),
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(12)),
        child: ListTile(
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CustomerScreen(id: c.id))),
          leading: Icon(overdue ? Icons.alarm_rounded : Icons.check_circle_outline_rounded,
              color: overdue ? C.red : C.ink2),
          title: Text(c.nextStep.isEmpty ? 'Follow up with ${c.name}' : c.nextStep,
              style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text([
            c.name,
            if (c.followUpAt != null) fmtWhen(c.followUpAt!),
            if (c.assigneeName.isNotEmpty && c.assignee != team.me?.uid) 'For ${c.assigneeName}',
          ].join(' · ')),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
              tooltip: 'Dismiss (no follow-up)',
              onPressed: () => dismissFollowUp(context, c),
              icon: const Icon(Icons.close_rounded, size: 20, color: C.ink2),
            ),
            TextButton(onPressed: () => askCallOutcome(context, c), child: const Text('Done')),
          ]),
        ),
      );
}

/// One rep's numbers in a time window.
class RepLine {
  final Member m;
  final Stats doors;
  final bool onClock;
  final int customers, quotesSent, quotesWon, sold, collected;
  const RepLine(this.m, this.doors, this.onClock, this.customers, this.quotesSent, this.quotesWon, this.sold, this.collected);
}

/// Something someone did, for the activity log.
class TeamEvent {
  final DateTime at;
  final String who, what;
  final IconData icon;
  const TeamEvent(this.at, this.who, this.what, this.icon);
}

/// The CRM half of a rep's numbers, from what the app already holds.
/// Kept apart from the widget so it can be tested.
({int customers, int sent, int won, int sold, int collected}) crmNumbers(String uid, DateTime? since) {
  bool inSpan(DateTime? t) => t != null && (since == null || !t.isBefore(since));
  final quotes = sales.quotes.values.where((q) => q.ownerId == uid);
  var sold = 0;
  for (final q in quotes.where((q) => q.status == QuoteStatus.approved && inSpan(q.approvedAt))) {
    final o = q.chosenOption;
    if (o != null) sold += q.total(o);
  }
  var collected = 0;
  for (final i in sales.invoices.values.where((i) => i.ownerId == uid)) {
    for (final p in i.payments) {
      if (inSpan(p.at)) collected += p.amount;
    }
  }
  return (
    customers: crm.customers.values.where((c) => c.ownerId == uid && inSpan(c.createdAt)).length,
    sent: quotes.where((q) => inSpan(q.sentAt)).length,
    won: quotes.where((q) => q.status == QuoteStatus.approved && inSpan(q.approvedAt)).length,
    sold: sold,
    collected: collected,
  );
}

/// Employees: the Team list, with each person's hours, doors, sales and
/// recent activity under their name (TeamScreen with details on).
class EmployeesScreen extends StatelessWidget {
  final bool pushed;
  const EmployeesScreen({super.key, this.pushed = false});
  @override
  Widget build(BuildContext context) => TeamScreen(details: true, pushed: pushed);
}
