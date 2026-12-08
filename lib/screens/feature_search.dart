import 'package:flutter/material.dart';

import '../crm/analytics_screen.dart';
import '../crm/automation_map.dart';
import '../crm/connections_screen.dart';
import '../crm/email_screens.dart';
import '../crm/mailing_list_screen.dart';
import '../crm/price_book_screen.dart';
import '../crm/sales.dart';
import '../crm/settings_screen.dart';
import '../crm/team_pages.dart';
import '../crm/texts.dart';
import '../crm/texts_screen.dart';
import '../team.dart';
import '../theme.dart';
import 'account_screen.dart' show NotificationSettingsScreen;
import 'team_screen.dart';

/// One thing you can find: [words] are what people might type for it.
class _Hit {
  final String title, sub, words;
  final IconData icon;
  final void Function(BuildContext) open;
  const _Hit(this.title, this.sub, this.icon, this.open, {this.words = ''});
}

void _go(BuildContext c, Widget w) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => w));

/// Everything this person can open, by role (the same gates as the Account tab).
List<_Hit> _index() => [
      _Hit('Team', 'Roster, invites, roles', Icons.groups_outlined, (c) => _go(c, const TeamScreen(pushed: true)),
          words: 'people invite employee role permissions members'),
      if (!team.backOffice)
        _Hit('Tasks', 'Every follow-up: overdue, today, coming up', Icons.task_alt_rounded,
            (c) => _go(c, const Scaffold(body: TasksScreen())), words: 'todo follow up callback reminder'),
      if (team.isManager)
        _Hit('Analytics', 'LTV:CAC, profit per job, funnel, ad spend', Icons.query_stats_rounded,
            (c) => _go(c, const Scaffold(body: AnalyticsScreen())),
            words: 'analytics metrics kpi ltv cac lifetime value acquisition cost profit margin funnel dashboard'),
      if (team.isManager)
        _Hit('Employees', 'Who is on the clock, hours, doors, sales', Icons.badge_outlined,
            (c) => _go(c, const EmployeesScreen(pushed: true)), words: 'staff clock doors stats'),
      if (texts.allowed)
        _Hit('Inbox', 'Every text and email with customers', Icons.forum_outlined, (c) => _go(c, const TextsScreen()),
            words: 'texts sms messages email replies conversation'),
      if (sales.allowed)
        _Hit('Price list', 'What quotes are built from', Icons.sell_outlined, (c) => _go(c, const PriceBookScreen()),
            words: 'price catalog product per foot'),
      if (team.runsCrm) ...[
        _Hit('Business settings', 'Payments, quote defaults, automations, data', Icons.tune_rounded,
            (c) => _go(c, const SettingsScreen()), words: 'settings configure'),
        _Hit('Automations', 'Turn each automated message on or off, change the words', Icons.bolt_outlined,
            (c) => _go(c, const AutomationsScreen()),
            words: 'follow up reminder review request google review link financing postal address bins out missed call no answer welcome seasonal invoice'),
        _Hit('What sends', 'Every automated message, what it needs, and the log', Icons.account_tree_outlined,
            (c) => _go(c, const AutomationMapScreen()),
            words: 'automations log blocked texts consent opt in stop tcpa compliance sent messages'),
        _Hit('Email blasts', 'Marketing email to a stage, tag or list', Icons.campaign_outlined, (c) => _go(c, const CampaignsScreen()),
            words: 'campaign newsletter marketing blast'),
        _Hit('Mailing list', 'Email signups from the website', Icons.mail_outline_rounded, (c) => _go(c, const MailingListScreen()),
            words: 'subscribers signups newsletter'),
        _Hit('Connections', 'API keys and webhooks', Icons.hub_outlined, (c) => _go(c, const ConnectionsScreen()),
            words: 'api webhook zapier make integration highlevel twilio key'),
        for (final (title, sub, icon, open) in settingsForSearch())
          _Hit(title, sub, icon, (c) => open(c), words: 'settings'),
      ],
      _Hit('Notifications', 'Choose what you hear about', Icons.notifications_none_rounded,
          (c) => _go(c, const NotificationSettingsScreen()), words: 'push alerts sounds'),
      // Things that live on a customer page: tell people where.
      _Hit('Customer photos', 'Open a customer, then Photos: Add photos', Icons.add_a_photo_outlined, (c) => _tip(c, 'Open a customer and scroll to Photos.'),
          words: 'pictures house images upload notes'),
      _Hit('Send a review link', 'Open a customer, then Review: Send review link', Icons.star_outline_rounded,
          (c) => _tip(c, 'Open a customer and scroll to Review.'), words: 'review google rating stars'),
      _Hit('Next automation for a customer', 'Open a customer: Next automation', Icons.schedule_send_outlined,
          (c) => _tip(c, 'Open a customer and scroll to Next automation.'), words: 'automation upcoming queued'),
      _Hit('Move a customer in the pipeline', 'Open a customer: tap the stage, or Move to', Icons.arrow_forward_rounded,
          (c) => _tip(c, 'Open a customer and tap their stage under their name.'), words: 'stage pipeline sold installed lost'),
      _Hit('Preview a quote or invoice', 'Open it: Preview as customer (not counted as their open)', Icons.visibility_outlined,
          (c) => _tip(c, 'Open the quote or invoice and tap Preview as customer.'), words: 'preview view open link customer sees'),
      _Hit('Installation agreement', 'Open a customer: Agreement', Icons.draw_outlined,
          (c) => _tip(c, 'Open a customer and scroll to Agreement.'), words: 'contract sign agreement esign'),
    ];

void _tip(BuildContext c, String msg) => ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(msg)));

/// Search across Porchlight's features and settings.
class FeatureSearchScreen extends StatefulWidget {
  const FeatureSearchScreen({super.key});
  @override
  State<FeatureSearchScreen> createState() => _FeatureSearchScreenState();
}

class _FeatureSearchScreenState extends State<FeatureSearchScreen> {
  final all = _index();
  String q = '';

  int _score(_Hit h) {
    final words = q.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return 1;
    final t = h.title.toLowerCase(), rest = '${h.sub} ${h.words}'.toLowerCase();
    var s = 0;
    for (final w in words) {
      if (t.startsWith(w)) {
        s += 4;
      } else if (t.contains(w)) {
        s += 3;
      } else if (rest.contains(w)) {
        s += 1;
      } else {
        return 0; // every word has to match somewhere
      }
    }
    return s;
  }

  @override
  Widget build(BuildContext context) {
    final hits = [for (final h in all) (h, _score(h))].where((x) => x.$2 > 0).toList()..sort((a, b) => b.$2.compareTo(a.$2));
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        titleSpacing: 0,
        title: SearchField(
          autofocus: true,
          onChanged: (v) => setState(() => q = v.trim()),
          decoration: const InputDecoration(hintText: 'Search Porchlight', border: InputBorder.none, filled: false),
        ),
      ),
      body: hits.isEmpty
          ? const Center(child: Text('Nothing matches.', style: TextStyle(color: C.muted)))
          : ListView(children: [
              for (final (h, _) in hits)
                ListTile(
                  leading: Icon(h.icon, color: C.blue),
                  title: Text(h.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(h.sub),
                  onTap: () => h.open(context),
                ),
            ]),
    );
  }
}

/// The search box at the top of the Account tab; opens the search.
class FeatureSearchBox extends StatelessWidget {
  const FeatureSearchBox({super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Material(
          color: C.field,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _go(context, const FeatureSearchScreen()),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              child: Row(children: [
                Icon(Icons.search_rounded, color: C.muted),
                SizedBox(width: 10),
                Text('Search settings and features', style: TextStyle(color: C.muted, fontSize: 15)),
              ]),
            ),
          ),
        ),
      );
}
