import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'automation_map.dart' show AutomationMapScreen;
import 'comms.dart';
import 'crm.dart';
import 'customer.dart';
import 'customer_screen.dart' show PageBar;
import 'follow_up_screen.dart';
import 'quote_screen.dart' show statusBadge;
import 'texts.dart' show prettyPhone;

/// Write one email to one customer. Pops true once it went out.
class EmailComposeScreen extends StatefulWidget {
  final Customer customer;
  final String subject, body;
  const EmailComposeScreen({super.key, required this.customer, this.subject = '', this.body = ''});
  @override
  State<EmailComposeScreen> createState() => _EmailComposeScreenState();
}

class _EmailComposeScreenState extends State<EmailComposeScreen> {
  late final c = widget.customer;
  late final subjC = TextEditingController(text: widget.subject);
  late final bodyC = TextEditingController(
      text: widget.body.isNotEmpty
          ? widget.body
          : 'Hi ${c.first.isEmpty ? 'there' : c.first},\n\n\n\n${team.me?.name ?? ''}\n${team.orgName ?? ''}');
  bool busy = false;

  @override
  void dispose() {
    subjC.dispose();
    bodyC.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final m = ScaffoldMessenger.of(context);
    if (subjC.text.trim().isEmpty || bodyC.text.trim().isEmpty) {
      snack(m, 'Add a subject and a message.');
      return;
    }
    setState(() => busy = true);
    final msg = await comms.emailCustomer(c, subjC.text.trim(), bodyC.text.trim());
    if (!mounted) return;
    setState(() => busy = false);
    if (msg.isNotEmpty) snack(m, msg);
    if (msg.isEmpty || msg.startsWith('Email sent')) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Column(children: [
            PageBar(
              'Email',
              action: TextButton(
                onPressed: busy ? null : _send,
                child: const Text('Send', style: TextStyle(fontSize: 18, color: C.blue)),
              ),
            ),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(18, 0, 18, 40), children: [
                Text('To ${c.name} · ${c.email}', style: const TextStyle(color: C.ink2)),
                const FieldLabel('Subject'),
                TextField(controller: subjC, textCapitalization: TextCapitalization.sentences),
                const FieldLabel('Message'),
                TextField(controller: bodyC, minLines: 10, maxLines: 30, textCapitalization: TextCapitalization.sentences),
                const SizedBox(height: 8),
                const Text('Sent from the company email. It shows on their timeline.',
                    style: TextStyle(fontSize: 13, color: C.muted)),
                const SizedBox(height: 20),
                PrimaryButton(busy ? 'Sending…' : 'Send email', onTap: busy ? null : _send),
              ]),
            ),
          ]),
        ),
      );
}

/// Email blasts: past sends and drafts.
class CampaignsScreen extends StatelessWidget {
  const CampaignsScreen({super.key});

  void _open(BuildContext context, Campaign k) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CampaignEditScreen(campaign: k)));

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: ListenableBuilder(
            listenable: comms,
            builder: (context, _) {
              final list = comms.all;
              return Column(children: [
                PageBar(
                  'Email Blasts',
                  action: IconButton(
                    onPressed: () => _open(context, Campaign(id: '')),
                    icon: const Icon(Icons.add_rounded, color: C.blue, size: 28),
                  ),
                ),
                Expanded(
                  child: list.isEmpty
                      ? ListView(children: const [
                          EmptyState('No email blasts yet.\nTap + to write one to a stage or tag,\n'
                              'like every Sold customer before the holidays.'),
                        ])
                      : ListView.separated(
                          itemCount: list.length,
                          separatorBuilder: (_, __) => const Divider(height: 1, color: C.line),
                          itemBuilder: (_, i) {
                            final k = list[i];
                            return ListTile(
                              title: Text(k.subject.isEmpty ? '(no subject)' : k.subject,
                                  style: const TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: Text(k.draft
                                  ? 'Draft'
                                  : [
                                      if (k.sentAt != null) fmtWhen(k.sentAt!),
                                      '${k.sent} sent',
                                      if (k.sentByName.isNotEmpty) k.sentByName,
                                    ].join(' · ')),
                              trailing: statusBadge(k.draft ? 'Draft' : (k.status == 'sending' ? 'Sending' : 'Sent'),
                                  k.draft ? const Color(0xFF8E98A6) : const Color(0xFF0A7C66)),
                              onTap: () => _open(context, k),
                            );
                          },
                        ),
                ),
              ]);
            },
          ),
        ),
      );
}

class CampaignEditScreen extends StatefulWidget {
  final Campaign campaign;
  const CampaignEditScreen({super.key, required this.campaign});
  @override
  State<CampaignEditScreen> createState() => _CampaignEditScreenState();
}

class _CampaignEditScreenState extends State<CampaignEditScreen> {
  late final k = widget.campaign;
  late final subjC = TextEditingController(text: k.subject);
  late final bodyC = TextEditingController(
      text: k.body.isNotEmpty ? k.body : 'Hi {first},\n\n\n\n${team.me?.name ?? ''}\n{company}');
  bool busy = false;

  @override
  void dispose() {
    subjC.dispose();
    bodyC.dispose();
    super.dispose();
  }

  void _pull() {
    k
      ..subject = subjC.text.trim()
      ..body = bodyC.text.trim();
  }

  Future<void> _run(Future<String?> Function() job, {bool close = false}) async {
    final m = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    _pull();
    if (k.subject.isEmpty || k.body.isEmpty) {
      snack(m, 'Add a subject and a message.');
      return;
    }
    setState(() => busy = true);
    final msg = await job();
    if (!mounted) return;
    setState(() => busy = false);
    if (msg != null && msg.isNotEmpty) snack(m, msg);
    if (close && (msg == null || msg.startsWith('Sent'))) nav.pop();
  }

  Future<void> _send(int n) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('Email $n ${n == 1 ? 'person' : 'people'}?'),
        content: const Text('This cannot be undone. Anyone who unsubscribed is skipped automatically.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Send')),
        ],
      ),
    );
    if (ok == true) await _run(() => comms.sendCampaign(k), close: true);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([crm, comms]),
        builder: (context, _) {
          final everyone = crm.customers.values;
          final n = k.count(everyone, comms.subscribers.values);
          final custOn = k.list != 'subscribers';
          final tags = {for (final c in everyone) ...c.tags}.toList()..sort();
          final locked = !k.draft;
          return Scaffold(
            backgroundColor: Colors.white,
            body: SafeArea(
              child: Column(children: [
                PageBar(
                  locked ? 'Sent Email' : 'Email Blast',
                  action: locked
                      ? null
                      : TextButton(
                          onPressed: busy ? null : () => _run(() => comms.saveCampaign(k), close: true),
                          child: const Text('Save', style: TextStyle(fontSize: 18, color: C.blue)),
                        ),
                ),
                Expanded(
                  child: ListView(padding: const EdgeInsets.fromLTRB(18, 0, 18, 40), children: [
                    if (locked)
                      Text('Sent to ${k.sent} ${k.sent == 1 ? 'person' : 'people'}'
                          '${k.sentAt == null ? '' : ' on ${fmtWhen(k.sentAt!)}'}'
                          '${k.failed > 0 ? ' · ${k.failed} failed' : ''}',
                          style: const TextStyle(color: C.ink2)),
                    const FieldLabel('Send to'),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final (v, label) in const [
                        ('customers', 'Customers'),
                        ('subscribers', 'Mailing list'),
                        ('both', 'Both'),
                      ])
                        PillChip(label, on: k.list == v, onTap: () {
                          if (!locked) setState(() => k.list = v);
                        }),
                    ]),
                    if (custOn) const FieldLabel('Which customers'),
                    if (custOn)
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final s in Stage.values)
                        PillChip(s.label,
                            on: k.stages.contains(s.name),
                            onTap: () {
                              if (locked) return;
                              setState(() => k.stages.contains(s.name) ? k.stages.remove(s.name) : k.stages.add(s.name));
                            }),
                    ]),
                    if (custOn && tags.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        for (final t in tags)
                          PillChip('#$t',
                              on: k.tags.contains(t),
                              onTap: () {
                                if (locked) return;
                                setState(() => k.tags.contains(t) ? k.tags.remove(t) : k.tags.add(t));
                              }),
                      ]),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      '${switch (k.list) {
                        'subscribers' => 'Everyone on the mailing list',
                        'both' => k.stages.isEmpty && k.tags.isEmpty
                            ? 'Every customer and the mailing list'
                            : 'Matching customers and the mailing list',
                        _ => k.stages.isEmpty && k.tags.isEmpty ? 'Every customer' : 'Matching customers',
                      }} with an email who haven\'t unsubscribed, one email per address: $n',
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    const FieldLabel('Subject'),
                    TextField(controller: subjC, enabled: !locked, textCapitalization: TextCapitalization.sentences),
                    const FieldLabel('Message'),
                    TextField(
                        controller: bodyC,
                        enabled: !locked,
                        minLines: 10,
                        maxLines: 30,
                        textCapitalization: TextCapitalization.sentences),
                    const SizedBox(height: 6),
                    const Text(
                        '{first}, {name} and {company} fill in per customer ({first} is "there" for the mailing list). '
                        'An unsubscribe link is added.',
                        style: TextStyle(fontSize: 13, color: C.muted)),
                    if (!locked) ...[
                      const SizedBox(height: 20),
                      PrimaryButton(busy ? 'Working…' : 'Send to $n', onTap: busy || n == 0 ? null : () => _send(n)),
                      Center(
                        child: TextButton(
                          onPressed: busy ? null : () => _run(() => comms.sendCampaign(k, test: true)),
                          child: const Text('Send me a test'),
                        ),
                      ),
                    ],
                    if (k.id.isNotEmpty && k.draft)
                      Center(
                        child: TextButton(
                          onPressed: () async {
                            final nav = Navigator.of(context);
                            await comms.deleteCampaign(k);
                            nav.pop();
                          },
                          child: const Text('Delete draft', style: TextStyle(color: C.red)),
                        ),
                      ),
                  ]),
                ),
              ]),
            ),
          );
        },
      );
}

/// Turn automatic texts and emails on and off, and edit their words.
class AutomationsScreen extends StatefulWidget {
  const AutomationsScreen({super.key});
  @override
  State<AutomationsScreen> createState() => _AutomationsScreenState();
}

class _AutomationsScreenState extends State<AutomationsScreen> {
  List<Rule>? rules;
  final reviewC = TextEditingController(), financeC = TextEditingController(), postalC = TextEditingController(), officeC = TextEditingController();
  bool busy = false;
  String textingNumber = '';

  @override
  void initState() {
    super.initState();
    comms.textingNumber().then((n) {
      if (mounted) setState(() => textingNumber = n);
    });
    comms.loadRules().then((r) {
      if (!mounted) return;
      setState(() {
        rules = r.$1;
        reviewC.text = r.$2;
        financeC.text = r.$3;
        postalC.text = r.$4;
        officeC.text = r.$5;
      });
    });
  }

  @override
  void dispose() {
    reviewC.dispose();
    financeC.dispose();
    postalC.dispose();
    officeC.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final m = ScaffoldMessenger.of(context);
    setState(() => busy = true);
    final f = financeC.text.trim();
    if (f.isNotEmpty && !f.startsWith('https://')) {
      setState(() => busy = false);
      snack(m, 'The financing link must start with https://');
      return;
    }
    final err = await comms.saveRules(rules!, reviewC.text, financingUrl: f, postalAddress: postalC.text, officePhone: officeC.text);
    if (!mounted) return;
    setState(() => busy = false);
    snack(m, err ?? 'Saved.');
  }

  /// What each automation does, in plain words, and what its wait counts from.
  static const _about = {
    'quoteFollowUp': ("Emails the customer if they haven't approved a quote you sent.", 'after the quote is sent'),
    'quoteThanks': ('Emails the customer as soon as they approve a quote.', ''),
    'invoiceReminder': ('Emails the customer when an invoice is past due.', 'after the due date'),
    'installBooked': (
      'Texts and emails the customer the moment their install is booked or moved: the date, that they do not need to be '
          'home, and that we just need attic access for a few hours and the garage for the controller. Also on each install '
          'as "Send date notice".',
      ''
    ),
    'reviewRequest': ('Asks for a rating when you mark a job Installed or it is paid in full (once). 5 stars go on to your Google review link; 4 or fewer come to you as feedback.', 'after it is marked Installed or paid in full'),
    'missedCall': ('Texts anyone who calls the company number when nobody picks up. Calls ring the office line first.', ''),
    'noAnswer': (
      'When a rep marks a follow-up call "No answer", this text goes out from the company number and a call back '
          'is put on their list for later the same day (10 AM the next morning if that would be after 7 PM). '
          'Only customers who agreed to texts get the text, at most once a day.',
      ''
    ),
    'staleLead': ("Reminds the rep when a customer hasn't been contacted. Nothing goes to the customer.", 'with no contact'),
    'subscriberWelcome': ('Emails each new mailing list signup their \$100 off code right away.', ''),
    'balanceInvoice': (
      'When an install is marked done, the invoice for what is left on their quote (after the deposit) is made '
          'and sent. When this is off, or they have no email or textable phone, you and their rep get a reminder '
          'to send it instead.',
      ''
    ),
    'seasonInvoice': (
      'When a seasonal install is marked done, the invoice is made and sent: the quote balance the first year '
          '(after the deposit), then the season price on their seasonal details.',
      ''
    ),
    'binsOut': ('The evening before a seasonal install (between 4 and 8 PM), tells them you are coming.', ''),
    'binsOutTakedown': ('The evening before a take-down (between 4 and 8 PM), asks them to put their empty bins out.', ''),
  };

  /// The {fields} a message can use, by name.
  static const _fields = {
    'first': 'First name',
    'company': 'Company name',
    'rep': 'Rep name',
    'link': 'Quote or invoice link',
    'amount': 'Amount due',
    'number': 'Invoice number',
    'reviewUrl': 'Review link',
    'code': 'Offer code',
    'day': 'Visit day',
    'date': 'Install date',
    'phone': 'Office phone',
    'time': 'Arrival time',
  };

  List<String> _fieldsFor(Rule r) => switch (r.key) {
        'seasonInvoice' || 'balanceInvoice' => ['first', 'company', 'amount', 'number', 'link'],
        'binsOut' || 'binsOutTakedown' => ['first', 'company', 'day', 'time'],
        'quoteFollowUp' || 'quoteThanks' => ['first', 'company', 'rep', 'link'],
        'invoiceReminder' => ['first', 'company', 'amount', 'number', 'link'],
        'reviewRequest' => ['first', 'company', 'reviewUrl'],
        'installBooked' => ['first', 'company', 'date', 'phone'],
        'subscriberWelcome' => ['company', 'code'],
        'missedCall' => ['company'],
        'noAnswer' => ['first', 'rep', 'company'],
        _ => ['first', 'company'],
      };

  /// A message as the customer would read it, with made-up details.
  String _sample(String s) {
    final v = {
      'first': 'Pat',
      'company': team.orgName ?? 'Your company',
      'rep': team.me?.name ?? 'Your rep',
      'link': '[quote link]',
      'amount': '\$1,250.00',
      'number': 'INV-1042',
      'reviewUrl': reviewC.text.trim().isEmpty ? '[your review link]' : reviewC.text.trim(),
      'code': 'AG100',
      'day': 'Tue, Nov 4',
      'date': 'Tuesday, November 4',
      'phone': '(555) 010-0000',
      'office': officeC.text.trim().isEmpty ? '[your office phone]' : officeC.text.trim(),
      'time': '9:30 AM',
    };
    return s.replaceAllMapped(RegExp(r'\{(\w+)\}'), (m) => v[m[1]] ?? m[0]!);
  }

  /// Tap a field to put it in the message where the cursor is.
  Widget _insert(TextEditingController c, Rule r) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SizedBox(height: 10),
        const Text('Tap to add their details:', style: TextStyle(fontSize: 13, color: C.ink2)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final f in _fieldsFor(r))
            ActionChip(
              label: Text(_fields[f]!),
              onPressed: () {
                final sel = c.selection;
                final at = sel.isValid ? sel.start : c.text.length;
                final end = sel.isValid ? sel.end : c.text.length;
                c.value = TextEditingValue(
                  text: c.text.replaceRange(at, end, '{$f}'),
                  selection: TextSelection.collapsed(offset: at + f.length + 2),
                );
              },
            ),
        ]),
      ]);

  Future<void> _edit(Rule r) async {
    final s = TextEditingController(text: r.subject), b = TextEditingController(text: r.body);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${r.title} email'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(controller: s, decoration: const InputDecoration(labelText: 'Subject')),
              const SizedBox(height: 10),
              TextField(controller: b, minLines: 8, maxLines: 20, decoration: const InputDecoration(labelText: 'Message')),
              _insert(b, r),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Done')),
        ],
      ),
    );
    if (ok == true) {
      setState(() {
        r.subject = s.text.trim();
        r.body = b.text.trim();
      });
    }
    s.dispose();
    b.dispose();
  }

  Future<void> _editText(Rule r) async {
    final b = TextEditingController(text: r.text);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${r.title} text'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(controller: b, minLines: 3, maxLines: 10, maxLength: 600, decoration: const InputDecoration(labelText: 'Text')),
              const Text('If you leave them out, the company name and "Reply STOP to opt out." are added for you.',
                  style: TextStyle(fontSize: 13, color: C.ink2)),
              _insert(b, r),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Done')),
        ],
      ),
    );
    if (ok == true && b.text.trim().isNotEmpty) setState(() => r.text = b.text.trim());
    b.dispose();
  }

  Rule? _r(String key) => rules!.where((r) => r.key == key).firstOrNull;

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Column(children: [
            PageBar(
              'Automations',
              action: TextButton(
                onPressed: busy || rules == null ? null : _save,
                child: const Text('Save', style: TextStyle(fontSize: 18, color: C.blue)),
              ),
            ),
            Expanded(
              child: rules == null
                  ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
                  : ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 40), children: [
                      const Text(
                          'These go out on their own. Turn each one on or off, and tap a message to change the words. '
                          'Each customer gets each one only once.',
                          style: TextStyle(color: C.ink2, height: 1.35)),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: () => Navigator.of(context)
                            .push(MaterialPageRoute<void>(builder: (_) => const AutomationMapScreen())),
                        icon: const Icon(Icons.account_tree_outlined),
                        label: const Text('What sends: every message, what it needs, and the log'),
                      ),
                      _section('New leads'),
                      _followUpCard(),
                      if (_r('missedCall') case final r?) _rule(r),
                      if (_r('noAnswer') case final r?) _rule(r),
                      _section('Quotes and invoices'),
                      for (final k in const ['quoteFollowUp', 'quoteThanks', 'invoiceReminder'])
                        if (_r(k) case final r?) _rule(r),
                      _section('Installs'),
                      if (_r('installBooked') case final r?) _rule(r),
                      _section('After the install'),
                      if (_r('balanceInvoice') case final r?) _rule(r),
                      if (_r('reviewRequest') case final r?) _rule(r),
                      _section('Seasonal lights'),
                      for (final k in const ['binsOut', 'binsOutTakedown', 'seasonInvoice'])
                        if (_r(k) case final r?) _rule(r),
                      _section('Mailing list'),
                      if (_r('subscriberWelcome') case final r?) _rule(r),
                      _section('Reminders for your team'),
                      if (_r('staleLead') case final r?) _rule(r),
                      _section('Setup'),
                      ..._setup(),
                      const SizedBox(height: 20),
                      PrimaryButton(busy ? 'Saving…' : 'Save', onTap: busy ? null : _save),
                    ]),
            ),
          ]),
        ),
      );

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.only(top: 26, bottom: 2),
        child: Text(title.toUpperCase(),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: .6, color: C.muted)),
      );

  Widget _card(List<Widget> children) => Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.fromLTRB(14, 6, 10, 12),
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );

  /// A message preview: what it is, the words as the customer sees them, Edit.
  Widget _preview(IconData icon, String label, String words, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Material(
          color: C.field,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(icon, size: 16, color: C.ink2),
                  const SizedBox(width: 6),
                  Expanded(child: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: C.ink2))),
                  const Text('Edit', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: C.ink2)),
                  const Icon(Icons.chevron_right_rounded, size: 18, color: C.ink2),
                ]),
                const SizedBox(height: 4),
                Text(words, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.ink, height: 1.3)),
              ]),
            ),
          ),
        ),
      );

  /// Email only (review request: marketing, never texted), or email first
  /// (a text only when there is no email). Texts are for the personal
  /// moments: the lead form, on our way, bins out (server: EMAIL_FIRST).
  static const _emailOnly = {
    'reviewRequest', 'installBooked', 'balanceInvoice', 'seasonInvoice', 'quoteFollowUp', 'quoteThanks', 'invoiceReminder',
  };

  Widget _rule(Rule r) {
    if (_emailOnly.contains(r.key)) r.channel = 'email';
    final (about, from) = _about[r.key] ?? (r.help, '');
    final email = r.emails && r.channel != 'text', text = r.text != null && r.channel != 'email';
    final days = {0, 1, 2, 3, 4, 5, 7, 10, 14, 21, 30, r.days}.where((d) => r.key != 'staleLead' || d > 0).toList()..sort();
    String dayLabel(int d) => d == 0
        ? (r.key == 'invoiceReminder' ? 'On the due date' : 'Right away')
        : '$d ${d == 1 ? 'day' : 'days'} $from';
    return _card([
      Row(children: [
        Expanded(child: Text(r.title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
        Switch(value: r.on, onChanged: (v) => setState(() => r.on = v)),
      ]),
      Opacity(
        opacity: r.on ? 1 : .5,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(about, style: const TextStyle(color: C.ink2, height: 1.35)),
          if (from.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(children: [
              const SizedBox(width: 64, child: Text('When', style: TextStyle(fontWeight: FontWeight.w600))),
              Expanded(
                child: DropdownButton<int>(
                  value: r.days,
                  isExpanded: true,
                  underline: const SizedBox(),
                  items: [for (final d in days) DropdownMenuItem(value: d, child: Text(dayLabel(d)))],
                  onChanged: (v) => setState(() => r.days = v ?? r.days),
                ),
              ),
            ]),
          ],
          if (r.hours != null) ...[
            const SizedBox(height: 8),
            Row(children: [
              const SizedBox(width: 64, child: Text('Call back', style: TextStyle(fontWeight: FontWeight.w600))),
              Expanded(
                child: DropdownButton<int>(
                  value: r.hours,
                  isExpanded: true,
                  underline: const SizedBox(),
                  items: [
                    for (final h in {1, 2, 3, 4, r.hours!}.toList()..sort())
                      DropdownMenuItem(value: h, child: Text('$h hour${h == 1 ? '' : 's'} later')),
                  ],
                  onChanged: (v) => setState(() => r.hours = v ?? r.hours),
                ),
              ),
            ]),
          ],
          if (r.channel != null && !_emailOnly.contains(r.key)) ...[
            const SizedBox(height: 4),
            Row(children: [
              const SizedBox(width: 64, child: Text('Send by', style: TextStyle(fontWeight: FontWeight.w600))),
              Expanded(
                child: Wrap(spacing: 8, runSpacing: 6, children: [
                  for (final (v, label) in const [('text', 'Text'), ('email', 'Email'), ('both', 'Both')])
                    PillChip(label, on: r.channel == v, onTap: () => setState(() => r.channel = v)),
                ]),
              ),
            ]),
            if (r.channel == 'text')
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text("Customers who didn't agree to texts get the email instead.",
                    style: TextStyle(fontSize: 13, color: C.muted)),
              ),
          ],
          if (text) _preview(Icons.sms_outlined, 'Text message', _sample(r.text!), () => _editText(r)),
          if (_emailOnly.contains(r.key) && r.key != 'reviewRequest' && r.text != null)
            _preview(Icons.sms_outlined, 'Text (only if they have no email)', _sample(r.text!), () => _editText(r)),
          if (const ['reviewRequest', 'binsOut', 'binsOutTakedown'].contains(r.key) && r.channel == 'text')
            _preview(Icons.mail_outline_rounded, "Email (for customers who didn't agree to texts)",
                '${_sample(r.subject)}\n${_sample(r.body)}', () => _edit(r)),
          if (email) _preview(Icons.mail_outline_rounded, 'Email', '${_sample(r.subject)}\n${_sample(r.body)}', () => _edit(r)),
          if (r.key == 'reviewRequest') ...[
            const FieldLabel('Your review link'),
            TextField(
              controller: reviewC,
              keyboardType: TextInputType.url,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'https://g.page/r/…/review',
                helperText: 'Required. Nothing sends until this is filled in.',
              ),
            ),
          ],
        ]),
      ),
    ]);
  }

  Widget _followUpCard() => Container(
        margin: const EdgeInsets.only(top: 10),
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
        child: ListTile(
          contentPadding: const EdgeInsets.fromLTRB(14, 6, 10, 6),
          title: const Text('New lead follow-up', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          subtitle: const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('The texts and emails every website lead gets over their first week. Tap to see and change them.',
                style: TextStyle(height: 1.35)),
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const FollowUpScreen())),
        ),
      );

  Future<void> _connect() async {
    setState(() => busy = true);
    final r = await comms.connectTexting();
    if (!mounted) return;
    setState(() => busy = false);
    if (r.needsSetup) return _twilioSetup();
    await _connected(r.ok, r.message);
  }

  /// One text from the company number to the manager's own phone, and whether it arrived.
  Future<void> _testText() async {
    setState(() => busy = true);
    String title, body;
    try {
      final r = await FirebaseFunctions.instance
          .httpsCallable('testText', options: HttpsCallableOptions(timeout: const Duration(seconds: 70)))
          .call<Map<String, dynamic>>({'org': team.orgId});
      final d = r.data;
      final to = prettyPhone('${d['to'] ?? ''}');
      final status = '${d['status'] ?? ''}';
      final why = '${d['error'] ?? ''}'.trim();
      final code = d['code'];
      title = switch (status) { 'delivered' => 'Delivered', 'undelivered' || 'failed' || 'refused' => 'Not delivered', _ => 'Sent' };
      body = switch (status) {
        'delivered' => 'The test reached $to. Texting from the company number works.',
        'undelivered' || 'failed' || 'refused' =>
          'Twilio could not deliver it to $to${code == null ? '' : ' (error $code)'}.${why.isEmpty ? '' : ' $why'}'
              '${code == 30032 ? ' The toll-free number is not verified yet: finish verification in the Twilio console.' : ''}',
        _ => 'Twilio accepted it for $to and it is still on its way ($status). Check your phone in a minute.',
      };
    } on FirebaseFunctionsException catch (e) {
      title = 'Could not send';
      body = e.message ?? 'Something went wrong.';
    } catch (_) {
      title = 'Could not send';
      body = 'Check your connection and try again.';
    }
    if (!mounted) return;
    setState(() => busy = false);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  /// Says how it went, in a box that stays until they close it.
  Future<void> _connected(bool ok, String message) async {
    final n = await comms.textingNumber();
    if (!mounted) return;
    setState(() => textingNumber = n);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(ok ? 'Texting connected' : 'Could not connect'),
        content: Text(ok ? '$message Replies to your texts and missed calls now show up in Texts.' : message),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  /// The Twilio account details, entered once.
  Future<void> _twilioSetup() async {
    final sid = TextEditingController(), token = TextEditingController(), from = TextEditingController(text: '(555) 010-0001');
    var error = '';
    var working = false;
    final done = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Connect your Twilio account'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text(
                    'Log in at console.twilio.com. On the home page, under Account Info, copy the Account SID and the '
                    'Auth Token (tap Show) into the boxes below.',
                    style: TextStyle(color: C.ink2, height: 1.35)),
                const SizedBox(height: 12),
                TextField(controller: sid, decoration: const InputDecoration(labelText: 'Account SID', hintText: 'AC…')),
                const SizedBox(height: 10),
                TextField(controller: token, obscureText: true, decoration: const InputDecoration(labelText: 'Auth Token')),
                const SizedBox(height: 10),
                TextField(
                  controller: from,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'Your Twilio texting number'),
                ),
                if (error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(error, style: const TextStyle(color: C.red)),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: working ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
            TextButton(
              onPressed: working
                  ? null
                  : () async {
                      set(() {
                        working = true;
                        error = '';
                      });
                      final r = await comms.connectTexting(sid: sid.text.trim(), token: token.text.trim(), from: from.text.trim());
                      if (!ctx.mounted) return;
                      if (r.ok) return Navigator.pop(ctx, r.message);
                      set(() {
                        working = false;
                        error = r.message;
                      });
                    },
              child: Text(working ? 'Connecting…' : 'Connect'),
            ),
          ],
        ),
      ),
    );
    sid.dispose();
    token.dispose();
    from.dispose();
    if (done != null && mounted) await _connected(true, done);
  }

  /// Texting connection, mailing address and financing link.
  List<Widget> _setup() => [
        _card([
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Texting', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          ),
          const SizedBox(height: 4),
          Text(
            textingNumber.isEmpty
                ? 'Not connected yet. Connect once so replies to your texts, and missed calls to the company number, '
                    'show up in Texts.'
                : 'Connected to ${prettyPhone(textingNumber)}. Replies show up in Texts; calls ring the office '
                    'line first.',
            style: const TextStyle(color: C.ink2, height: 1.35),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 4, children: [
            OutlinedButton(
              onPressed: busy ? null : _connect,
              child: Text(busy ? 'Connecting…' : (textingNumber.isEmpty ? 'Connect texting' : 'Connect again')),
            ),
            if (textingNumber.isNotEmpty)
              TextButton(onPressed: busy ? null : _twilioSetup, child: const Text('Change Twilio account')),
            if (textingNumber.isNotEmpty && team.isManager)
              TextButton(onPressed: busy ? null : _testText, child: const Text('Send test text to me')),
          ]),
        ]),
        const FieldLabel('Company mailing address'),
        TextField(
          controller: postalC,
          maxLength: 200,
          decoration: const InputDecoration(
            hintText: 'Street or PO Box, city, state ZIP',
            helperText: 'The law requires it at the bottom of marketing emails. A PO Box works.',
          ),
        ),
        const FieldLabel('Office phone'),
        TextField(
          controller: officeC,
          keyboardType: TextInputType.phone,
          maxLength: 30,
          decoration: const InputDecoration(
            hintText: '(555) 123-4567',
            helperText: 'The line customers call. Goes in texts, email footers and {office} in follow-ups.',
          ),
        ),
        const FieldLabel('Financing link (optional)'),
        TextField(
          controller: financeC,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            hintText: 'https://…',
            helperText: 'Adds an "Apply for financing" button to your quotes. Leave blank if you don\'t need it.',
          ),
        ),
      ];
}
