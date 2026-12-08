import 'package:flutter/material.dart';

import '../auth.dart';
import '../chat/chat.dart';
import '../crm/company_logo.dart';
import '../crm/sales.dart';
import '../crm/settings_screen.dart' show CompanyProfileScreen;
import '../crm/texts.dart';
import '../team.dart';
import '../theme.dart';
import 'addons_screen.dart';

/// The computer's sidebar (QuoteIQ-style): company at the top, the field
/// tools, then the CRM group. Indexes match `Tabs` in main.dart.
class DeskNav extends StatelessWidget {
  final int index;
  final ValueChanged<int> onTap;
  const DeskNav({super.key, required this.index, required this.onTap});

  static const home = 0,
      map = 1,
      calendar = 2,
      customers = 3,
      account = 4,
      quotes = 5,
      invoices = 6,
      prices = 7,
      pipeline = 8,
      reports = 9,
      installs = 10,
      tasks = 11,
      employees = 12,
      inbox = 13,
      routes = 14,
      booksTab = 15,
      reimburse = 16,
      timesheets = 17,
      chat = 18,
      training = 19,
      inventory = 20,
      analytics = 21;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([team, sales, texts, chats]),
        builder: (context, _) {
          final org = team.orgName ?? 'Porchlight';
          final me = team.me;
          return Container(
            width: 236,
            color: Colors.white,
            child: Column(children: [
              // Tapping the company opens Company profile (logo and name).
              InkWell(
                onTap: team.isManager
                    ? () => Navigator.of(context)
                        .push(MaterialPageRoute<void>(builder: (_) => const CompanyProfileScreen()))
                    : null,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 18, 12, 14),
                  child: Row(children: [
                    Tooltip(
                      message: team.isOwner ? 'Change logo and company name' : 'Company profile',
                      child: CompanyLogo(url: team.logoUrl, name: org),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(org,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                        Text(me?.name ?? Auth.instance.user?.email ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5, color: C.ink2)),
                      ]),
                    ),
                    if (team.isManager) const Icon(Icons.edit_outlined, size: 16, color: C.muted),
                  ]),
                ),
              ),
              const Divider(height: 1, color: C.line),
              Expanded(
                child: ListView(padding: const EdgeInsets.symmetric(vertical: 10), children: team.backOffice ? _office() : [
                  _item(Icons.space_dashboard_outlined, 'Dashboard', home),
                  if (texts.allowed) _item(Icons.forum_outlined, 'Inbox', inbox, badge: texts.unread),
                  _item(Icons.question_answer_outlined, 'Team chat', chat, badge: chats.unreadCount),
                  _item(Icons.calendar_month_outlined, 'Calendar', calendar),
                  _item(Icons.task_alt_rounded, 'Tasks', tasks),
                  _section('CRM'),
                  _item(Icons.view_kanban_outlined, 'Pipeline', pipeline),
                  _item(Icons.people_alt_outlined, 'Customers', customers),
                  if (sales.allowed) ...[
                    _item(Icons.request_quote_outlined, 'Quotes', quotes),
                    _item(Icons.receipt_long_outlined, 'Invoices', invoices),
                    _item(Icons.sell_outlined, 'Price List', prices),
                    _item(Icons.insights_outlined, 'Reports', reports),
                    if (team.isManager) _item(Icons.query_stats_rounded, 'Analytics', analytics),
                  ],
                  if (team.isManager) ...[
                    _section('TEAM'),
                    _item(Icons.badge_outlined, 'Employees', employees),
                  ],
                  _section('SETTINGS'),
                  _item(Icons.account_circle_outlined, 'Account', account),
                  if (team.isManager) _addonsLink(context),
                ]),
              ),
            ]),
          );
        },
      );

  /// Installers and bookkeepers: their clock, calendar and own work only.
  List<Widget> _office() => [
        _item(Icons.home_outlined, 'Home', home),
        _item(Icons.calendar_month_outlined, 'Calendar', calendar),
        _item(Icons.question_answer_outlined, 'Team chat', chat, badge: chats.unreadCount),
        _section('SETTINGS'),
        _item(Icons.account_circle_outlined, 'Account', account),
      ];

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(22, 18, 16, 6),
        child: Text(t,
            style: const TextStyle(fontSize: 11.5, letterSpacing: 0.8, fontWeight: FontWeight.w700, color: C.muted)),
      );

  /// The paid add-ons this copy doesn't include, and where to get them.
  Widget _addonsLink(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 1),
        child: Material(
          color: C.blue2,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AddonsScreen())),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(children: [
                Icon(Icons.extension_outlined, size: 20, color: C.blue),
                SizedBox(width: 12),
                Text('Add-ons', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: C.blue)),
              ]),
            ),
          ),
        ),
      );

  Widget _item(IconData icon, String label, int i, {int badge = 0}) {
    final on = index == i;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      child: Material(
        color: on ? C.blue2 : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => onTap(i),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(children: [
              Icon(icon, size: 20, color: on ? C.blue : const Color(0xFF3D4B5F)),
              const SizedBox(width: 12),
              Text(label,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: on ? FontWeight.w700 : FontWeight.w600,
                    color: on ? C.ink : C.ink2,
                  )),
              if (badge > 0) ...[
                const Spacer(),
                Badge(label: Text(badge > 99 ? '99+' : '$badge'), backgroundColor: C.blue),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}
