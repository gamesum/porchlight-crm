import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'comms.dart';
import 'crm.dart';
import 'customer.dart';
import 'customer_screen.dart' show PageBar;

Future<Map<String, dynamic>> _call(Map<String, dynamic> data) async {
  final r = await FirebaseFunctions.instance.httpsCallable('automationInfo').call<Map<String, dynamic>>({'org': team.orgId, ...data});
  return Map<String, dynamic>.from(r.data);
}

/// Every message Porchlight sends on its own: what sets it off, what it needs,
/// and how it goes. [rule] is its switch in Automations (null: always on).
class _Msg {
  final String name, trigger, to;
  final String? rule;
  final List<String> needs;
  final bool marketing;
  const _Msg(this.name, this.trigger, this.needs, {this.rule, this.to = 'Customer', this.marketing = false});
}

const _textNeeds = 'Texts: they ticked the text box on the website, have not replied STOP, Mon-Sat 8 AM to 6 PM';
const _infoChannel = 'Email; no email: a text, if they ticked the text box';

const _catalog = <(String, List<_Msg>)>[
  ('New leads', [
    _Msg('Lead follow-up series', 'A website, Meta or Google lead comes in; each step on its day', [
      'One text when they fill in the form; every later step is an email',
      'Still a Lead, follow-up not paused, not a HighLevel lead',
      _textNeeds,
      'Emails: an email on file, not unsubscribed',
      'Stops when they reply or move past Lead',
    ], rule: 'leadFollowUp'),
    _Msg('Missed-call text', 'Someone calls the company number and nobody picks up', [_textNeeds], rule: 'missedCall'),
    _Msg('No-answer text', 'A rep marks a follow-up call "No answer"', [_textNeeds, 'At most once a day'], rule: 'noAnswer'),
  ]),
  ('Quotes and invoices', [
    _Msg('Quote follow-up', 'A sent quote is not approved after the wait', ['Quote still Sent', _infoChannel], rule: 'quoteFollowUp'),
    _Msg('Thank-you for approving', 'They approve a quote', [_infoChannel], rule: 'quoteThanks'),
    _Msg('Deposit invoice', 'They approve a quote that has a deposit', [
      'Made right away and sent in the approval email',
    ]),
    _Msg('Invoice reminder', 'An invoice is past due by the wait', ['Still owed, not already reminded by hand', _infoChannel],
        rule: 'invoiceReminder'),
  ]),
  ('Installs', [
    _Msg('Install date booked', 'An install is booked, or moved to a new date', [
      'Says they do not need to be home: just a few hours of attic access and the garage for the controller',
      "Email, 5 minutes after it is booked (Don't send on the install stops it); a text only if they have no email",
      'Also by hand: Send date notice on the install',
    ], rule: 'installBooked'),
    _Msg('On our way', 'Someone on the job taps On our way and picks how far out they are', [
      'A text in their name from the company number (sent by a person, not automatic)',
      'Only to customers who ticked the text box on the website',
    ]),
  ]),
  ('After the install', [
    _Msg('Balance invoice', 'The install is marked done', [
      'What is left on their quote after the deposit',
      'Email; a text only if they have no email. Neither: you and their rep get a reminder',
    ], rule: 'balanceInvoice'),
    _Msg('Review request', 'Marked Installed or a final invoice is paid in full, whichever is first (once)', [
      'Your Google review link is set',
      'Marketing: email only, to anyone not unsubscribed. Never a text',
      '5 stars go on to Google; 4 or fewer come to you as feedback',
    ], rule: 'reviewRequest', marketing: true),
  ]),
  ('Seasonal lights', [
    _Msg('Bins-out reminder', 'The evening before a seasonal install (4 to 8 PM)', [_textNeeds, 'No text opt-in: by email'],
        rule: 'binsOut'),
    _Msg('Take-down bins reminder', 'The evening before a take-down', [_textNeeds, 'No text opt-in: by email'],
        rule: 'binsOutTakedown'),
    _Msg('Season invoice', 'A seasonal job is marked done', ['Email; a text only if they have no email'], rule: 'seasonInvoice'),
  ]),
  ('Mailing list', [
    _Msg('Welcome with \$100 off code', 'Someone signs up for the mailing list', ['Email, with an unsubscribe link and your postal address'],
        rule: 'subscriberWelcome', marketing: true),
  ]),
  ('Your team', [
    _Msg('Quote or invoice opened', 'The customer opens their link (not Preview as customer)', ['Push to their rep'], to: 'Rep'),
    _Msg('Low rating', 'A customer rates 4 stars or fewer and writes why', ['Push to their rep, on their timeline'], to: 'Rep'),
    _Msg('Stale lead reminder', 'No contact for the wait', ['Push to their rep'], rule: 'staleLead', to: 'Rep'),
  ]),
];

/// Automations: every message that goes out on its own, and the log.
class AutomationMapScreen extends StatefulWidget {
  const AutomationMapScreen({super.key});
  @override
  State<AutomationMapScreen> createState() => _AutomationMapScreenState();
}

class _AutomationMapScreenState extends State<AutomationMapScreen> {
  Map<String, bool>? on;
  Map<String, dynamic>? log;
  String? logErr;

  @override
  void initState() {
    super.initState();
    comms.loadRules().then((r) {
      if (mounted) setState(() => on = {for (final x in r.$1) x.key: x.on});
    });
    _call({'op': 'log'}).then((j) {
      if (mounted) setState(() => log = j);
    }).catchError((Object e) {
      if (mounted) setState(() => logErr = e is FirebaseFunctionsException ? e.message : 'Could not load the log.');
    });
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 2,
        child: Scaffold(
          backgroundColor: Colors.white,
          body: SafeArea(
            child: Column(children: [
              const PageBar('What sends'),
              const TabBar(tabs: [Tab(text: 'Messages'), Tab(text: 'Log')]),
              Expanded(child: TabBarView(children: [_messages(), _log()])),
            ]),
          ),
        ),
      );

  Widget _messages() => ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 40), children: [
        const Text(
            'Everything Porchlight sends on its own, what sets it off and what it needs. Turn them on and off, '
            'and change the words, in Automations.',
            style: TextStyle(color: C.ink2, height: 1.35)),
        const SizedBox(height: 8),
        _rulesCard(),
        for (final (title, msgs) in _catalog) ...[
          Padding(
            padding: const EdgeInsets.only(top: 22, bottom: 2),
            child: Text(title.toUpperCase(),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: .6, color: C.muted)),
          ),
          for (final m in msgs) _msg(m),
        ],
      ]);

  Widget _rulesCard() => Container(
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(14)),
        child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Every text passes the text filter', style: TextStyle(fontWeight: FontWeight.w700)),
          SizedBox(height: 6),
          Text(
            '• Opt-in: they ticked the text box on your website (your Twilio number is registered as web-form opt-in).\n'
            '• No marketing texts, ever (review requests, offers): marketing goes by email only.\n'
            '• STOP is honored for that number, everywhere.\n'
            '• Automated texts and emails only in business hours, Mon-Sat 8 AM to 6 PM. Anything due outside them waits.\n'
            '• Starts with your company name, ends "Reply STOP to opt out."\n'
            '• No link shorteners, no prohibited content, under 1,600 characters.\n'
            'Phone and no email: informational messages go by text. Email and no phone: everything by email. '
            'Blocked texts show in Log.',
            style: TextStyle(color: C.ink2, height: 1.4, fontSize: 13.5),
          ),
        ]),
      );

  Widget _msg(_Msg m) {
    final state = m.rule == null ? true : on?[m.rule];
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(14, 10, 12, 12),
      decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(m.name, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700))),
          if (m.marketing) _pill('Marketing', C.muted),
          const SizedBox(width: 6),
          _pill(state == null ? '…' : (state ? 'On' : 'Off'), state == false ? C.muted : const Color(0xFF15803D)),
        ]),
        const SizedBox(height: 4),
        Text('When: ${m.trigger}', style: const TextStyle(color: C.ink2, fontSize: 13.5)),
        Text('To: ${m.to}', style: const TextStyle(color: C.ink2, fontSize: 13.5)),
        for (final n in m.needs) Text('• $n', style: const TextStyle(color: C.muted, fontSize: 13)),
      ]),
    );
  }

  Widget _pill(String t, Color c) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: c.withValues(alpha: .12), borderRadius: BorderRadius.circular(999)),
        child: Text(t, style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w700)),
      );

  Widget _log() {
    if (logErr != null) return Center(child: Text(logErr!, style: const TextStyle(color: C.muted)));
    final l = log;
    if (l == null) return const Center(child: CircularProgressIndicator(strokeWidth: 2.4));
    final sent = List<Map>.from(l['sent'] as List), blocked = List<Map>.from(l['blocked'] as List);
    String who(String id) => crm.customers[id]?.name ?? '';
    String day(num? at) => at == null || at == 0 ? '' : fmtDay(DateTime.fromMillisecondsSinceEpoch(at.toInt()));
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 40), children: [
      const Text('BLOCKED TEXTS', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: .6, color: C.muted)),
      if (blocked.isEmpty) const Padding(padding: EdgeInsets.only(top: 6), child: Text('None.', style: TextStyle(color: C.muted))),
      for (final b in blocked)
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: const Icon(Icons.block_rounded, color: C.red),
          title: Text('${who('${b['customerId']}').isEmpty ? 'Unknown number' : who('${b['customerId']}')} · ${b['why']}'),
          subtitle: Text('${day(b['at'] as num?)} · ${b['body']}', maxLines: 2, overflow: TextOverflow.ellipsis),
        ),
      const SizedBox(height: 18),
      const Text('SENT', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: .6, color: C.muted)),
      for (final x in sent) _sentRow(x, who, day),
    ]);
  }

  /// automationLog keys are "<what>_<id>"; the id is a customer, quote or invoice.
  Widget _sentRow(Map x, String Function(String) who, String Function(num?) day) {
    final key = '${x['key']}';
    final i = key.indexOf('_');
    final what = i < 0 ? key : key.substring(0, i), id = i < 0 ? '' : key.substring(i + 1);
    final name = who(id);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: const Icon(Icons.check_circle_outline_rounded, color: Color(0xFF15803D)),
      title: Text('${_label(what)}${name.isEmpty ? '' : ' · $name'}'),
      subtitle: Text([
        day(x['at'] as num?),
        // How it went out: SMS, Email, or both (older entries don't say).
        if ((x['channels'] as List? ?? const []).isNotEmpty)
          [for (final c in x['channels'] as List) c == 'email' ? 'Email' : 'SMS'].join(' + '),
        if (x['manual'] == true) 'sent by hand',
      ].where((s) => s.isNotEmpty).join(' · ')),
    );
  }

  static String _label(String k) => switch (k) {
        'quoteFollowUp' => 'Quote follow-up',
        'quoteThanks' => 'Thank-you for approving',
        'invoiceReminder' => 'Invoice reminder',
        'reviewRequest' => 'Review request (email)',
        'reviewText' => 'Review request (text)',
        'missedCall' => 'Missed-call text',
        'staleLead' => 'Stale lead reminder',
        'subscriberWelcome' => 'Mailing list welcome',
        _ => k.startsWith('binsOut') ? 'Bins-out reminder' : k,
      };
}

/// The customer page's "Next automation": what goes out to them next, when,
/// and how, or why nothing can reach them.
class NextAutomationCard extends StatefulWidget {
  const NextAutomationCard({super.key, required this.customer});
  final Customer customer;
  @override
  State<NextAutomationCard> createState() => _NextAutomationCardState();
}

class _NextAutomationCardState extends State<NextAutomationCard> {
  Map<String, dynamic>? data;
  String? err;
  var all = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(NextAutomationCard old) {
    super.didUpdateWidget(old);
    // A stage move changes what is next.
    if (old.customer.stage != widget.customer.stage || old.customer.id != widget.customer.id) _load();
  }

  void _load() => _call({'op': 'next', 'customerId': widget.customer.id}).then((j) {
        if (mounted) {
          setState(() {
            data = j;
            err = null;
          });
        }
      }).catchError((Object e) {
        if (mounted) setState(() => err = e is FirebaseFunctionsException ? e.message : 'Could not load.');
      });

  @override
  Widget build(BuildContext context) {
    final d = data;
    final next = d == null ? const <Map>[] : List<Map>.from(d['next'] as List);
    final reach = d?['reach'] as Map?;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 4),
        child: Row(children: [
          const Expanded(child: Text('Next automation', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
          if (next.length > 1)
            TextButton(onPressed: () => setState(() => all = !all), child: Text(all ? 'Less' : 'All ${next.length}')),
        ]),
      ),
      if (err != null) Text(err!, style: const TextStyle(color: C.muted)),
      if (d == null && err == null) const Text('Working it out…', style: TextStyle(color: C.muted)),
      if (d != null && next.isEmpty) const Text('Nothing queued for them right now.', style: TextStyle(color: C.muted)),
      for (final x in all ? next : next.take(1)) _row(x),
      if (reach != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(_reach(reach), style: const TextStyle(color: C.muted, fontSize: 12.5))),
    ]);
  }

  Widget _row(Map x) {
    final at = (x['at'] as num?)?.toInt();
    final when = at == null
        ? '${x['when']}'
        : at <= DateTime.now().millisecondsSinceEpoch
            ? 'Next automation run (within the hour)'
            : '${fmtDay(DateTime.fromMillisecondsSinceEpoch(at))} · ${x['when']}';
    final none = x['channel'] == 'none';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(none ? Icons.block_rounded : (x['channel'] == 'text' ? Icons.sms_outlined : Icons.mail_outline_rounded),
            size: 20, color: none ? C.red : C.blue),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${x['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(when, style: const TextStyle(color: C.ink2, fontSize: 13)),
            Text(none ? 'Will not reach them: ${x['why']}' : 'By ${x['channel']}',
                style: TextStyle(color: none ? C.red : C.muted, fontSize: 13)),
          ]),
        ),
      ]),
    );
  }

  static String _reach(Map r) {
    final parts = <String>[
      r['email'] == true ? 'Email ok' : 'No email',
      r['optedOut'] == true ? 'Replied STOP' : (r['text'] == true ? 'Texts ok' : (r['phone'] == true ? 'No text opt-in' : 'No phone')),
      if (r['highLevel'] == true) 'HighLevel lead',
    ];
    return parts.join(' · ');
  }
}
