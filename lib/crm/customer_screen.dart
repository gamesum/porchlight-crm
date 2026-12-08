import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models.dart';
import '../store.dart';
import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'review_link.dart';
import 'automation_map.dart' show NextAutomationCard;
import 'customer_photos.dart';
import 'handoff.dart';
import 'book_appt.dart';
import 'call_outcome.dart';
import 'crm.dart';
import 'customer.dart';
import 'email_screens.dart';
import 'fee_waiver.dart';
import 'invoice.dart';
import 'jobs.dart';
import 'invoice_screen.dart';
import 'quote.dart';
import 'quote_screen.dart';
import 'sales.dart';
import 'texts.dart';
import 'texts_screen.dart' show TextThreadScreen;

/// Back chevron, centered title, one action on the right. Same look as the
/// lead form.
class PageBar extends StatelessWidget {
  final String title;
  final Widget? action;
  final VoidCallback? onBack;
  const PageBar(this.title, {super.key, this.action, this.onBack});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
        child: Row(children: [
          IconButton(
            onPressed: onBack ?? () => Navigator.maybePop(context),
            icon: const Icon(Icons.chevron_left_rounded, color: C.blue, size: 34),
          ),
          Expanded(
            child: Text(title,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: Color(0xFF333A45))),
          ),
          // At least as wide as the back button so the title stays centered,
          // but free to grow: a fixed width wrapped "Save" onto two lines.
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 64),
            child: Align(alignment: Alignment.centerRight, widthFactor: 1, child: action),
          ),
        ]),
      );
}

/// One customer: who they are, where they are in the sale, and everything
/// that has happened with them.
class CustomerScreen extends StatefulWidget {
  final String id;
  final void Function(House)? onOpenHouse;
  const CustomerScreen({super.key, required this.id, this.onOpenHouse});
  @override
  State<CustomerScreen> createState() => _CustomerScreenState();
}

class _CustomerScreenState extends State<CustomerScreen> {
  final noteC = TextEditingController();
  /// The history, listened to once for the whole page: the tabs come and
  /// go, and the stream can only be listened to once.
  List<Activity> _acts = const [];
  StreamSubscription<List<Activity>>? _actsSub;

  /// Set when the rep calls a lead or someone with a follow-up from here;
  /// coming back to the app then asks how the call went.
  String? _calledId;
  late final AppLifecycleListener _life = AppLifecycleListener(onResume: _afterCall);

  @override
  void initState() {
    super.initState();
    _life;
    _actsSub = crm.activity(widget.id).listen((a) {
      if (mounted) setState(() => _acts = a);
    }, onError: (Object e) => debugPrint('Porchlight: activity failed $e'));
  }

  @override
  void dispose() {
    _life.dispose();
    _actsSub?.cancel();
    noteC.dispose();
    super.dispose();
  }

  void _afterCall() {
    final c = _calledId == null ? null : crm.customers[_calledId];
    _calledId = null;
    if (c != null && mounted) askCallOutcome(context, c, title: 'How did the call go?');
  }

  Future<void> _call(Customer c) async {
    await crm.log(c.id, ActKind.call, 'Called ${c.phone}');
    if (c.followUpAt != null || c.stage == Stage.lead) _calledId = c.id;
    await openTel(c.telDigits);
  }

  /// Closers and managers text from the company number in the app (the
  /// conversation, replies included); everyone else from their own phone.
  Future<void> _text(Customer c) async {
    if (texts.allowed) {
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TextThreadScreen(phone: c.phone)));
      return;
    }
    await crm.log(c.id, ActKind.text, 'Texted from ${team.me?.name ?? 'a rep'}\'s phone');
    await openSms(c.telDigits, '');
  }

  /// A website lead's automatic texts and emails: running, paused, or
  /// stopped because they replied. Pause or resume it here.
  Widget _autoFollowUp(Customer c) {
    final off = texts.paused[c.id] == true;
    final replied = texts.stopReason[c.id] == 'replied';
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
      child: Row(children: [
        Icon(Icons.route_outlined, color: off ? C.muted : C.blue),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Automatic follow-up', style: TextStyle(fontWeight: FontWeight.w700)),
            Text(
              replied
                  ? 'Stopped: they replied to a text.'
                  : off
                      ? 'Paused.'
                      : 'Running. Stops when they book or reply.',
              style: const TextStyle(color: C.ink2, fontSize: 13),
            ),
          ]),
        ),
        Switch(
          value: !off,
          onChanged: (on) async {
            final m = ScaffoldMessenger.of(context);
            final err = await texts.setFollowUpPaused(c.id, !on);
            if (err != null) snack(m, err);
          },
        ),
      ]),
    );
  }

  Future<void> _email(Customer c) => Navigator.of(context).push(MaterialPageRoute<bool>(
        builder: (_) => EmailComposeScreen(customer: c, subject: team.orgName ?? 'Your Company'),
      ));

  void _map(Customer c) {
    final h = store.houses[c.houseId];
    if (h != null && widget.onOpenHouse != null) {
      Navigator.of(context).popUntil((r) => r.isFirst);
      widget.onOpenHouse!(h);
    } else if (c.lat != null && c.lng != null) {
      openDirections(c.lat!, c.lng!);
    }
  }

  Future<void> _note(Customer c) async {
    final t = noteC.text.trim();
    if (t.isEmpty) return;
    noteC.clear();
    FocusScope.of(context).unfocus();
    await crm.log(c.id, ActKind.note, t);
  }

  Future<void> _addTag(Customer c) async {
    final tc = TextEditingController();
    final t = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Add a tag'),
        content: TextField(
          controller: tc,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'e.g. Christmas, Referral, HOA'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, tc.text), child: const Text('Add')),
        ],
      ),
    );
    tc.dispose();
    final tag = t?.trim() ?? '';
    if (tag.isEmpty || tag.length > 30 || c.tags.contains(tag) || c.tags.length >= 20) return;
    c.tags.add(tag);
    await crm.save(c);
  }

  /// Archive: off the customer list and pipeline, history kept. Undo from
  /// the Archived filter.
  Future<void> _archive(Customer c) async {
    final m = ScaffoldMessenger.of(context);
    final on = !c.isArchived;
    final err = await crm.setArchived(c, on);
    snack(m, err ?? (on ? '${c.name} archived. Find them under the Archived filter.' : '${c.name} is back on the list.'));
  }

  Future<void> _delete(Customer c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('Delete ${c.name}?'),
        content: const Text('Their notes and history go with them. The door stays on the map.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete', style: TextStyle(color: C.red))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final err = await crm.delete(c);
    if (err != null) {
      snack(m, err);
    } else {
      nav.pop();
    }
  }

  /// Which tab is showing (see [_tabs]).
  String _tab = 'Overview';

  List<String> get _tabs => ['Overview', if (sales.allowed) 'Money', 'Photos', 'History', 'Details'];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([crm, sales, texts]),
        builder: (context, _) {
          final c = crm.customers[widget.id];
          if (c == null) {
            return const Scaffold(
              body: SafeArea(child: Column(children: [PageBar('Customer'), EmptyState('This customer is gone.')])),
            );
          }
          final tabs = _tabs;
          if (!tabs.contains(_tab)) _tab = tabs.first;
          return Scaffold(
            backgroundColor: Colors.white,
            body: SafeArea(
              child: Column(children: [
                PageBar(
                  'Customer',
                  action: TextButton(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute<Customer>(
                      builder: (_) => CustomerEditScreen(customer: Customer.fromJson({...c.toJson(), 'id': c.id})),
                    )),
                    child: const Text('Edit', style: TextStyle(fontSize: 17, color: C.blue)),
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    children: [
                      _header(c),
                      _qualified(c),
                      const SizedBox(height: 16),
                      _actions(c),
                      const SizedBox(height: 18),
                      Seg(
                        options: tabs,
                        selected: tabs.indexOf(_tab),
                        onTap: (i) => setState(() => _tab = tabs[i]),
                      ),
                      const SizedBox(height: 14),
                      ...switch (_tab) {
                        'Money' => _money(c),
                        // Their house, the runs, notes: also what installers plan from (on their job card).
                        'Photos' => [if (Firebase.apps.isNotEmpty) CustomerPhotosSection(customerId: c.id)],
                        'History' => _history(c),
                        'Details' => _details(c),
                        _ => _overview(c),
                      },
                    ],
                  ),
                ),
              ]),
            ),
          );
        },
      );

  // ---------- top of the page ----------

  /// Who they are, where they are in the sale, and how to reach them.
  Widget _header(Customer c) {
    final sub = [if (c.fullAddress.isNotEmpty) c.fullAddress, if (c.phone.isNotEmpty) c.phone].join('  ·  ');
    final hl = c.tags.any((t) => t.toLowerCase() == 'highlevel');
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Avatar(name: c.name, size: 56, bg: c.stage.color.withValues(alpha: .14), fg: c.stage.color),
      const SizedBox(width: 14),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(c.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.15)),
          if (sub.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, color: C.ink2)),
          ],
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            _stagePill(c),
            // One tap to the next step of the pipeline; the pill picks any stage.
            if (_nextStage(c) case final n?)
              _smallChip(Icons.arrow_forward_rounded, 'Move to ${n.label}', () => crm.setStage(c, n)),
            if (hl) _smallChip(Icons.hub_outlined, 'HighLevel', _aboutHighLevel),
            // Do not disturb: one tap pauses every automatic text and email.
            _smallChip(c.paused ? Icons.do_not_disturb_on_rounded : Icons.do_not_disturb_off_outlined,
                c.paused ? 'Paused: tap to resume' : 'Pause messages', () => _setPaused(c, !c.paused), warn: c.paused),
            if (c.fullAddress.isNotEmpty)
              _smallChip(Icons.copy_rounded, 'Copy address', () {
                Clipboard.setData(ClipboardData(text: c.fullAddress));
                snack(ScaffoldMessenger.of(context), 'Address copied.');
              }),
          ]),
        ]),
      ),
    ]);
  }

  /// "Qualified lead", how marketing gets paid. Managers tick it; everyone
  /// else sees it once ticked.
  Widget _qualified(Customer c) {
    final can = team.isManager;
    if (!can && !c.qualified) return const SizedBox.shrink();
    final who = [
      if (c.qualifiedByName.isNotEmpty) c.qualifiedByName,
      if (c.qualifiedAt != null) fmtDay(c.qualifiedAt!),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: can ? () => _toggleQualified(c) : null,
        child: Row(children: [
          Checkbox(
            value: c.qualified,
            onChanged: can ? (_) => _toggleQualified(c) : null,
            activeColor: const Color(0xFF16A34A),
          ),
          const Text('Qualified lead', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          if (c.qualified) ...[
            const SizedBox(width: 10),
            _QualifiedAmount(key: ValueKey('qa-${c.id}'), customer: c, canEdit: can),
          ],
          if (c.qualified && who.isNotEmpty) ...[
            const SizedBox(width: 8),
            Flexible(child: Text(who, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: C.muted))),
          ],
        ]),
      ),
    );
  }

  Future<void> _toggleQualified(Customer c) async {
    final m = ScaffoldMessenger.of(context);
    final err = await crm.setQualified(c, !c.qualified);
    if (err != null) snack(m, err);
  }

  /// The pipeline step after theirs: Lead → … → Installed. Lost and
  /// Backburner pick back up at Contacted.
  Stage? _nextStage(Customer c) => switch (c.stage) {
        Stage.lead => Stage.contacted,
        Stage.contacted => Stage.appointment,
        Stage.appointment => Stage.quoted,
        Stage.quoted => Stage.sold,
        Stage.sold => Stage.installed,
        Stage.installed => null,
        Stage.lost || Stage.backburner => Stage.contacted,
      };

  /// The stage. Tap to change it.
  Widget _stagePill(Customer c) => Material(
        color: c.stage.color,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: () => _pickStage(c),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 5, 6, 5),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(c.stage.label,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: Colors.white)),
              const Icon(Icons.arrow_drop_down_rounded, color: Colors.white, size: 20),
            ]),
          ),
        ),
      );

  Widget _smallChip(IconData icon, String label, VoidCallback onTap, {bool warn = false}) => Material(
        color: warn ? const Color(0xFFFEF3C7) : C.blue2,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 15, color: warn ? const Color(0xFFB45309) : C.blue),
              const SizedBox(width: 5),
              Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: warn ? const Color(0xFFB45309) : C.blue)),
            ]),
          ),
        ),
      );

  void _pickStage(Customer c) => showSheet<void>(
        context,
        (ctx) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                grabHandle(),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Text('Stage', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                ),
                for (final s in Stage.values)
                  ListTile(
                    leading: Container(
                        width: 14, height: 14, decoration: BoxDecoration(color: s.color, shape: BoxShape.circle)),
                    title: Text(s.label, style: TextStyle(fontWeight: s == c.stage ? FontWeight.w700 : FontWeight.w500)),
                    trailing: s == c.stage ? const Icon(Icons.check_rounded, color: C.blue) : null,
                    onTap: () {
                      Navigator.pop(ctx);
                      if (s != c.stage) crm.setStage(c, s);
                    },
                  ),
              ]),
            ),
          ),
        ),
      );

  void _aboutHighLevel() => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('HighLevel lead'),
          content: const Text(
              'Their pipeline stage comes from HighLevel, and HighLevel sends their lead follow-ups and appointment '
              'texts. Porchlight still sends their quotes, invoices, reminders and install notices, and anything you '
              'send by hand.'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
        ),
      );

  /// Call, text, email, map, and New (everything you can start for them).
  Widget _actions(Customer c) {
    // The circle and its label are one button.
    Widget btn(IconData i, String label, VoidCallback? onTap, {bool primary = false}) => Expanded(
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(children: [
                Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                      color: onTap == null ? C.field : (primary ? C.blue : C.blue2), shape: BoxShape.circle),
                  child: Icon(i, color: onTap == null ? C.muted : (primary ? Colors.white : C.blue)),
                ),
                const SizedBox(height: 5),
                Text(label,
                    style: TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w600, color: onTap == null ? C.muted : C.ink2)),
              ]),
            ),
          ),
        );
    final hasTel = c.telDigits.isNotEmpty;
    final hasPlace = store.houses.containsKey(c.houseId) || c.lat != null;
    return Row(children: [
      btn(Icons.call_outlined, 'Call', hasTel ? () => _call(c) : null),
      btn(Icons.sms_outlined, 'Text', hasTel ? () => _text(c) : null),
      btn(Icons.mail_outline_rounded, 'Email', c.hasEmail ? () => _email(c) : null),
      btn(Icons.location_on_outlined, 'Map', hasPlace ? () => _map(c) : null),
      btn(Icons.add_rounded, 'New', () => _newMenu(c), primary: true),
    ]);
  }

  /// Everything you can start for a customer, in one place.
  void _newMenu(Customer c) {
    final next = c.apptAt != null && c.apptAt!.isAfter(DateTime.now());
    showSheet<void>(context, (ctx) {
      Widget item(IconData icon, String label, String? sub, VoidCallback onTap) => ListTile(
            leading: Icon(icon, color: C.blue),
            title: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: sub == null ? null : Text(sub),
            onTap: () {
              Navigator.pop(ctx);
              onTap();
            },
          );
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              grabHandle(),
              item(Icons.event_available_rounded, next ? 'Reschedule appointment' : 'Book an appointment',
                  next ? 'Now ${fmtWhen(c.apptAt!)}' : null, () => bookForCustomer(context, c)),
              item(Icons.alarm_add_rounded, c.followUpAt == null ? 'Set a follow-up' : 'Change the follow-up', null,
                  () => _editFollowUp(c)),
              if (sales.allowed) ...[
                item(Icons.request_quote_outlined, 'New quote', null, () => _newQuote(c)),
                item(Icons.receipt_long_outlined, 'New invoice', null, () => newInvoice(context, c)),
              ],
            ]),
          ),
        ),
      );
    });
  }

  // ---------- tabs ----------

  /// What needs doing, the notes, and the latest few things that happened.
  List<Widget> _overview(Customer c) {
    // Deposit paid: the sales rep's install handoff (edges, controller, notes).
    final handoff = Firebase.apps.isNotEmpty ? HandoffCard(customer: c) : const SizedBox.shrink();
    final next = c.apptAt != null && c.apptAt!.isAfter(DateTime.now()) ? c.apptAt : null;
    final unbilled = sales.allowed ? sales.unbilledFor(c.id) : const <Quote>[];
    final cards = <Widget>[
      if (c.followUpAt != null || c.nextStep.isNotEmpty) _followUp(c),
      if (next != null)
        _infoCard(Icons.event_available_rounded, C.blue, 'Appointment', fmtWhen(next),
            action: 'Reschedule', onAction: () => bookForCustomer(context, c)),
      for (final q in unbilled) _unbilledCard(q),
      if (onlineSource(c.source) && c.stage == Stage.lead && texts.allowed) _autoFollowUp(c),
    ];
    return [
      if (cards.isEmpty)
        _infoCard(Icons.check_circle_outline_rounded, C.muted, 'Nothing scheduled', 'No follow-up or appointment set.',
            action: 'Set follow-up', onAction: () => _editFollowUp(c))
      else
        for (final w in cards) Padding(padding: const EdgeInsets.only(bottom: 10), child: w),
      handoff,
      const SizedBox(height: 6),
      _NotesCard(customer: c),
      _section('Recent activity', action: 'See all', onAction: () => setState(() => _tab = 'History')),
      _timeline(c, limit: 3),
    ];
  }

  List<Widget> _history(Customer c) => [
        Row(children: [
          const Expanded(child: Text('Timeline', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
          TextButton.icon(
            onPressed: _syncing ? null : () => _syncTimeline(c),
            icon: _syncing
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.sync_rounded, size: 20),
            label: Text(_syncing ? 'Syncing…' : 'Sync'),
          ),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
            child: TextField(
              controller: noteC,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'Add a note'),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            onPressed: () => _note(c),
            style: IconButton.styleFrom(backgroundColor: C.blue),
            icon: const Icon(Icons.send_rounded, color: Colors.white),
          ),
        ]),
        const SizedBox(height: 8),
        _timeline(c),
      ];

  List<Widget> _details(Customer c) => [
        _info(c),
        const SizedBox(height: 24),
        Center(
          child: TextButton.icon(
            onPressed: () => _archive(c),
            icon: Icon(c.isArchived ? Icons.unarchive_outlined : Icons.archive_outlined, color: C.ink2),
            label: Text(c.isArchived ? 'Unarchive customer' : 'Archive customer', style: const TextStyle(color: C.ink2)),
          ),
        ),
        if (team.runsCrm) ...[
          Center(
            child: TextButton.icon(
              onPressed: () => _delete(c),
              icon: const Icon(Icons.delete_outline_rounded, color: C.red),
              label: const Text('Delete customer', style: TextStyle(color: C.red)),
            ),
          ),
        ],
      ];

  /// A section title, with an optional link on the right.
  Widget _section(String title, {String? action, VoidCallback? onAction}) => Padding(
        padding: const EdgeInsets.only(top: 22, bottom: 4),
        child: Row(children: [
          Expanded(child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
          if (action != null) TextButton(onPressed: onAction, child: Text(action)),
        ]),
      );

  /// One plain card: icon, title, a line under it, and an optional button.
  Widget _infoCard(IconData icon, Color color, String title, String sub, {String? action, VoidCallback? onAction}) =>
      Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          Icon(icon, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              Text(sub, style: const TextStyle(fontSize: 13, color: C.ink2)),
            ]),
          ),
          if (action != null) TextButton(onPressed: onAction, child: Text(action)),
        ]),
      );


  /// Set or change the follow-up: what to do next, and when to be reminded.
  Future<void> _editFollowUp(Customer c) async {
    final stepC = TextEditingController(text: c.nextStep);
    var when = c.followUpAt ?? DateTime.now().add(const Duration(days: 1)).copyWith(hour: 10, minute: 0);
    // Who does it: anyone active on the team. Default: whoever has it now.
    final people = team.roster.where((p) => p.active).toList()..sort((a, b) => a.name.compareTo(b.name));
    var who = c.followUpAt == null && c.nextStep.isEmpty ? (team.me?.uid ?? c.assignee) : c.assignee;
    if (!people.any((p) => p.uid == who)) who = team.me?.uid ?? '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          scrollable: true,
          title: const Text('Follow-up'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              controller: stepC,
              autofocus: true,
              maxLength: 200,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'e.g. Call about the quote, send photos'),
            ),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final (label, days) in const [('Tomorrow', 1), ('3 days', 3), ('1 week', 7), ('2 weeks', 14)])
                ActionChip(
                  label: Text(label),
                  onPressed: () => setD(() => when = DateTime.now().add(Duration(days: days)).copyWith(hour: 10, minute: 0)),
                ),
            ]),
            const SizedBox(height: 10),
            pickerBox(fmtWhen(when), () async {
              final d = await pickDateTime(ctx, when);
              if (d != null) setD(() => when = d);
            }),
            if (people.length > 1) ...[
              const FieldLabel('Assigned to', top: 12),
              DropdownButtonFormField<String>(
                initialValue: who.isEmpty ? null : who,
                isExpanded: true,
                items: [
                  for (final p in people)
                    DropdownMenuItem(
                      value: p.uid,
                      child: Text(p.uid == team.me?.uid ? '${p.name} (me)' : '${p.name} · ${p.rolesLabel}',
                          overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (v) => setD(() => who = v ?? who),
              ),
            ],
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    final step = stepC.text.trim();
    stepC.dispose();
    if (ok != true) return;
    final p = people.where((x) => x.uid == who).firstOrNull;
    final toOwner = p == null || p.uid == c.ownerId;
    c
      ..nextStep = step.isEmpty ? 'Follow up' : step
      ..followUpAt = when
      ..assignedTo = toOwner ? '' : p.uid
      ..assignedName = toOwner ? '' : p.name;
    await crm.save(c);
    await crm.log(c.id, ActKind.note,
        'Follow-up set for ${fmtWhen(when)}: ${c.nextStep}${c.assigneeName.isEmpty ? '' : ' (${c.assigneeName})'}');
  }

  Widget _followUp(Customer c) {
    if (c.followUpAt == null && c.nextStep.isEmpty) {
      return OutlinedButton.icon(
        onPressed: () => _editFollowUp(c),
        icon: const Icon(Icons.alarm_add_rounded),
        label: const Text('Set a follow-up'),
      );
    }
    final late = c.followUpAt != null && c.followUpAt!.isBefore(DateTime.now());
    final color = late ? C.red : const Color(0xFFF59E0B);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(children: [
        Icon(late ? Icons.alarm_rounded : Icons.alarm_on_rounded, color: color),
        const SizedBox(width: 12),
        Expanded(
          child: InkWell(
            onTap: () => _editFollowUp(c),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(c.nextStep.isEmpty ? 'Follow up' : c.nextStep,
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              if (c.followUpAt != null)
                Text('${late ? 'Overdue · ' : ''}${fmtWhen(c.followUpAt!)}',
                    style: TextStyle(fontSize: 13, color: late ? C.red : C.ink2, fontWeight: FontWeight.w600)),
              if (c.assigneeName.isNotEmpty)
                Text(c.assignee == team.me?.uid ? 'For you' : 'For ${c.assigneeName}',
                    style: const TextStyle(fontSize: 13, color: C.ink2)),
            ]),
          ),
        ),
        IconButton(
          tooltip: 'Dismiss (no follow-up)',
          onPressed: () => dismissFollowUp(context, c),
          icon: const Icon(Icons.close_rounded, size: 20, color: C.ink2),
        ),
        TextButton(onPressed: () => askCallOutcome(context, c), child: const Text('Done')),
      ]),
    );
  }

  Widget _info(Customer c) {
    Widget line(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 118, child: Text(k, style: const TextStyle(fontSize: 14, color: C.muted))),
            Expanded(child: SelectableText(v, style: const TextStyle(fontSize: 15))),
          ]),
        );
    Widget card(List<Widget> children) => Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
          decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
        );
    Widget label(String t) => Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 6),
          child: Text(t, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: .4, color: C.muted)),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      card([
        if (c.phone.isNotEmpty) line('Phone', c.phone),
        if (c.email.isNotEmpty) line('Email', c.email),
        if (c.fullAddress.isNotEmpty) line('Address', c.fullAddress),
        if (c.apptAt != null) line('Appointment', fmtWhen(c.apptAt!)),
        line('Source', sourceLabel(c.channel)),
        if (c.ownerName.isNotEmpty) line('Brought in by', c.ownerName),
        line('Customer since', fmtDate(c.createdAt)),
      ]),
      label('TAGS'),
      Wrap(spacing: 6, runSpacing: 6, children: [
          for (final t in c.tags)
            InputChip(
              label: Text(t),
              onDeleted: () {
                c.tags.remove(t);
                crm.save(c);
              },
            ),
          ActionChip(
            avatar: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Tag'),
            onPressed: () => _addTag(c),
          ),
        ]),
      label('PERMISSIONS'),
      card([
        _toggle('Marketing emails', c.emailOk, (v) {
          c.emailOk = v;
          crm.save(c);
        }),
        _toggle('Texts (website consent only)', c.smsOk, (v) {
          c.smsOk = v;
          crm.save(c);
        }),
        _toggle('Do not disturb (pause automatic texts and emails)', c.paused, (v) => _setPaused(c, v)),
      ]),
    ]);
  }

  /// The customer's own page: their quotes, invoices and install date.
  Future<String?> _portalLink(Customer c) async {
    final org = team.orgId;
    if (org == null) return null;
    if (c.portalToken.isEmpty) {
      c.portalToken = newToken();
      final err = await crm.save(c);
      if (err != null) {
        c.portalToken = '';
        if (mounted) snack(ScaffoldMessenger.of(context), err);
        return null;
      }
    }
    return '$publicBase/c?o=$org&c=${c.id}&t=${c.portalToken}';
  }

  Widget _portal(Customer c) => Container(
        margin: const EdgeInsets.only(top: 22),
        padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
        decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          const Icon(Icons.badge_outlined, size: 20, color: C.ink2),
          const SizedBox(width: 10),
          const Expanded(
            child: Text('Their page: quotes, invoices and install date',
                style: TextStyle(fontSize: 14, color: C.ink2)),
          ),
          TextButton(
            onPressed: () async {
              final m = ScaffoldMessenger.of(context);
              final link = await _portalLink(c);
              if (link == null) return;
              await Clipboard.setData(ClipboardData(text: link));
              snack(m, 'Link copied. Text or email it to them.');
            },
            child: const Text('Copy link'),
          ),
          TextButton(
            onPressed: () async {
              final link = await _portalLink(c);
              if (link != null) await launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication);
            },
            child: const Text('Open'),
          ),
        ]),
      );

  void _push(Widget w) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => w));

  Future<void> _newQuote(Customer c) async {
    final q = await Navigator.of(context).push(MaterialPageRoute<Quote>(
      builder: (_) => QuoteEditScreen(quote: QuoteEditScreen.blank(c)),
    ));
    if (q != null && mounted) _push(QuoteScreen(id: q.id));
  }

  /// Quotes and invoices, for the people who handle money.
  List<Widget> _money(Customer c) {
    final qs = sales.quotesFor(c.id), inv = sales.invoicesFor(c.id);
    final owed = inv.where((i) => i.status == InvoiceStatus.sent).fold(0, (s, i) => s + i.balance);
    Widget head(String t, String action, VoidCallback onTap, {bool first = false}) => Padding(
          padding: EdgeInsets.only(top: first ? 0 : 18, bottom: 4),
          child: Row(children: [
            Expanded(child: Text(t, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
            if (action.isNotEmpty)
              TextButton.icon(onPressed: onTap, icon: const Icon(Icons.add_rounded, size: 20), label: Text(action)),
          ]),
        );
    Widget row(String title, String sub, String amount, (String, Color) badge, VoidCallback onTap) => InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  Text(sub, style: const TextStyle(fontSize: 13, color: C.muted)),
                ]),
              ),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(amount, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                statusBadge(badge.$1, badge.$2),
              ]),
            ]),
          ),
        );
    return [
      // Sold but not all billed yet (usually the balance after the deposit).
      for (final q in sales.unbilledFor(c.id)) _unbilledCard(q),
      head('Quotes', 'New quote', () => _newQuote(c), first: sales.unbilledFor(c.id).isEmpty),
      if (qs.isEmpty) const Text('No quotes yet.', style: TextStyle(color: C.muted)),
      for (final q in qs)
        row('Quote ${q.number}', '${q.options.length} option${q.options.length == 1 ? '' : 's'} · ${fmtDay(q.createdAt)}',
            q.rangeLabel, (q.status.label, q.status.color), () => _push(QuoteScreen(id: q.id))),
      head(owed > 0 ? 'Invoices · ${money(owed)} owed' : 'Invoices', 'New invoice', () => newInvoice(context, c)),
      if (inv.isEmpty) const Text('No invoices yet.', style: TextStyle(color: C.muted)),
      ...[
        for (final i in inv)
          row('Invoice ${i.number}', i.title.isEmpty ? fmtDay(i.createdAt) : i.title, money(i.total),
              sales.invoicePill(i),
              () => _push(InvoiceScreen(id: i.id))),
      ],
      // These read Firestore live; skipped only where Firebase isn't running
      // (the widget tests), never in the app.
      if (Firebase.apps.isNotEmpty) ...[
        FeeWaiverSection(customer: c),
        ReviewSection(customer: c),
        NextAutomationCard(customer: c),
      ],
      _portal(c),
    ];
  }

  /// "$1,200 not invoiced yet" with one tap to bill it.
  Widget _unbilledCard(Quote q) {
    final left = sales.unbilled(q);
    final billed = sales.billedOn(q.id) ?? 0;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7E8),
        border: Border.all(color: const Color(0xFFF5D9A8)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${money(left)} not invoiced yet',
                style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(
                'Quote ${q.number}: ${money(q.total(q.chosenOption!))}'
                '${billed > 0 ? ', ${money(billed)} already paid or billed' : ''}',
                style: const TextStyle(fontSize: 13, color: C.ink2)),
          ]),
        ),
        const SizedBox(width: 8),
        FilledButton(onPressed: () => _invoiceBalance(q), child: const Text('Invoice balance')),
      ]),
    );
  }

  Future<void> _invoiceBalance(Quote q) async {
    final m = ScaffoldMessenger.of(context);
    final (inv, err) = await sales.invoiceBalance(q);
    if (!mounted) return;
    if (inv == null) {
      snack(m, err ?? 'Could not make the invoice.');
      return;
    }
    // Opens on the invoice to look over and send (text, email or link).
    _push(InvoiceScreen(id: inv.id));
  }

  /// Do not disturb on or off, logged on the timeline so everyone sees why
  /// the follow-ups stopped.
  Future<void> _setPaused(Customer c, bool v) async {
    final m = ScaffoldMessenger.of(context);
    setState(() => c.paused = v);
    final err = await crm.save(c);
    if (err != null) {
      setState(() => c.paused = !v);
      return snack(m, err);
    }
    await crm.log(c.id, ActKind.note,
        v ? 'Do not disturb on: automatic texts and emails paused.' : 'Do not disturb off: automatic texts and emails back on.');
    snack(m, v ? 'Paused. Nothing automatic goes to ${c.first.isEmpty ? 'them' : c.first} until you turn it off.' : 'Automatic messages back on.');
  }

  Widget _toggle(String label, bool v, ValueChanged<bool> onChanged) => Row(children: [
        Expanded(child: Text(label, style: const TextStyle(fontSize: 15))),
        Switch(value: v, onChanged: onChanged),
      ]);

  /// [limit]: only the newest few (Overview).
  bool _syncing = false;

  /// Pulls new email and (HighLevel customers) the HighLevel side now.
  Future<void> _syncTimeline(Customer c) async {
    final m = ScaffoldMessenger.of(context);
    setState(() => _syncing = true);
    try {
      final r = await FirebaseFunctions.instance
          .httpsCallable('timelineSync', options: HttpsCallableOptions(timeout: const Duration(minutes: 9)))
          .call<Map<String, dynamic>>({'org': team.orgId, 'customerId': c.id});
      final d = Map<String, dynamic>.from(r.data);
      final n = (d['emails'] as num? ?? 0).toInt();
      snack(m, [n > 0 ? '$n new email${n == 1 ? '' : 's'} filed' : 'Email is up to date', if (d['highLevel'] == true) 'HighLevel synced'].join(' · '));
    } catch (_) {
      snack(m, 'Could not sync. Check your connection.');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Widget _timeline(Customer c, {int? limit}) {
    final knocks = store.houses[c.houseId]?.knocks ?? const <Knock>[];
    var items = [..._acts, ...knocks.map(Activity.fromKnock)]..sort((a, b) => b.at.compareTo(a.at));
    if (limit != null && items.length > limit) items = items.take(limit).toList();
    if (items.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Text('Nothing yet.', style: TextStyle(color: C.muted)),
      );
    }
    return Column(children: [for (final a in items) _ActRow(key: ValueKey(a.id), act: a, customerId: c.id)]);
  }
}

/// One line of a customer's history. Emails and texts open to show what the
/// customer was actually sent.
class _ActRow extends StatefulWidget {
  final Activity act;
  final String customerId;
  const _ActRow({super.key, required this.act, required this.customerId});
  @override
  State<_ActRow> createState() => _ActRowState();
}

class _ActRowState extends State<_ActRow> {
  bool open = false, looking = false;

  /// The words, once known: saved on the entry, or found in the Inbox.
  String? words;

  Activity get a => widget.act;

  bool get _message =>
      (a.kind == ActKind.email || a.kind == ActKind.text) && a.by != 'customer' && !a.text.startsWith('Opted out');

  /// A text from the company number is saved word for word as the entry
  /// itself; nothing more to show.
  bool get _textIsWords => a.kind == ActKind.text && a.body.isEmpty && (a.by == 'auto' || a.byName == 'Automation');

  @override
  void initState() {
    super.initState();
    if (a.body.isNotEmpty) words = a.body;
  }

  /// Entries from before the words were saved: an email sent from the
  /// company address is still in the Inbox, close to the same minute.
  Future<void> _lookUp() async {
    final org = team.orgId;
    if (org == null) return;
    setState(() => looking = true);
    String? found;
    try {
      final q = await FirebaseFirestore.instance
          .collection('orgs/$org/messages')
          .where('customerId', isEqualTo: widget.customerId)
          .get();
      final subject = a.text.startsWith('Emailed: ') ? a.text.substring(9) : '';
      Map<String, dynamic>? best;
      var gap = const Duration(minutes: 10);
      for (final d in q.docs) {
        final m = d.data();
        if (m['dir'] != 'out') continue;
        if ((a.kind == ActKind.email) != (m['channel'] == 'email')) continue;
        if (subject.isNotEmpty && m['subject'] != subject) continue;
        final at = (m['at'] as Timestamp?)?.toDate();
        if (at == null) continue;
        final g = at.difference(a.at).abs();
        if (g < gap) {
          gap = g;
          best = m;
        }
      }
      if (best != null) {
        final b = '${best['body'] ?? ''}'.trim();
        final subj = '${best['subject'] ?? ''}'.trim();
        found = subj.isEmpty ? b : 'Subject: $subj\n\n$b';
      }
    } catch (e) {
      debugPrint('Porchlight: message look-up failed $e');
    }
    if (!mounted) return;
    setState(() {
      looking = false;
      words = found ?? '';
    });
  }

  void _toggle() {
    setState(() => open = !open);
    if (open && words == null && !looking) _lookUp();
  }

  @override
  Widget build(BuildContext context) {
    final canOpen = _message && !_textIsWords;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 32,
          height: 32,
          decoration: const BoxDecoration(color: C.field, shape: BoxShape.circle),
          child: Icon(a.kind.icon, size: 18, color: C.ink2),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (a.kind == ActKind.text || a.kind == ActKind.email)
              Padding(padding: const EdgeInsets.only(bottom: 3), child: ChannelTag(email: a.kind == ActKind.email)),
            Text(a.text, style: const TextStyle(fontSize: 15, height: 1.3)),
            const SizedBox(height: 2),
            Text([fmtWhen(a.at), if (a.byName.isNotEmpty) a.byName].join('  ·  '),
                style: const TextStyle(fontSize: 12.5, color: C.muted)),
            if (canOpen)
              InkWell(
                onTap: _toggle,
                child: Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 2),
                  child: Text(open ? 'Hide message' : 'Show message',
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: C.blue)),
                ),
              ),
            if (canOpen && open)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(10)),
                child: looking
                    ? const Text('Finding it…', style: TextStyle(color: C.muted))
                    : (words ?? '').isEmpty
                        ? const Text(
                            'The words were not saved for this one. Messages sent from now on keep them.',
                            style: TextStyle(fontSize: 13.5, color: C.muted))
                        : SelectableText(words!, style: const TextStyle(fontSize: 14, height: 1.4)),
              ),
          ]),
        ),
      ]),
    );
  }
}

/// Notes about the customer, always visible and edited in place.
/// The amount beside "Qualified lead": what marketing is paid for it.
/// Managers type it (saved on Enter or when the box loses focus).
class _QualifiedAmount extends StatefulWidget {
  final Customer customer;
  final bool canEdit;
  const _QualifiedAmount({super.key, required this.customer, required this.canEdit});

  @override
  State<_QualifiedAmount> createState() => _QualifiedAmountState();
}

class _QualifiedAmountState extends State<_QualifiedAmount> {
  late final ctl = TextEditingController(text: '${widget.customer.qualifiedAmount}');
  final focus = FocusNode();

  @override
  void initState() {
    super.initState();
    focus.addListener(() {
      if (!focus.hasFocus) _save();
    });
  }

  @override
  void didUpdateWidget(_QualifiedAmount old) {
    super.didUpdateWidget(old);
    final v = '${widget.customer.qualifiedAmount}';
    if (!focus.hasFocus && ctl.text != v) ctl.text = v;
  }

  @override
  void dispose() {
    ctl.dispose();
    focus.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final c = widget.customer;
    final n = int.tryParse(ctl.text.replaceAll(RegExp(r'[^0-9]'), ''));
    if (n == null) {
      ctl.text = '${c.qualifiedAmount}';
      return;
    }
    final m = ScaffoldMessenger.of(context);
    final err = await crm.setQualifiedAmount(c, n);
    if (err != null) {
      snack(m, err);
      if (mounted) ctl.text = '${c.qualifiedAmount}';
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.canEdit) {
      return Text('\$${widget.customer.qualifiedAmount}',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Color(0xFF16A34A)));
    }
    return SizedBox(
      width: 92,
      child: TextField(
        controller: ctl,
        focusNode: focus,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => focus.unfocus(),
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        decoration: const InputDecoration(
          isDense: true,
          prefixText: '\$ ',
          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          border: OutlineInputBorder(),
        ),
      ),
    );
  }
}

class _NotesCard extends StatefulWidget {
  final Customer customer;
  const _NotesCard({required this.customer});
  @override
  State<_NotesCard> createState() => _NotesCardState();
}

class _NotesCardState extends State<_NotesCard> {
  late final ctl = TextEditingController(text: widget.customer.notes);
  bool editing = false, busy = false;

  @override
  void didUpdateWidget(_NotesCard old) {
    super.didUpdateWidget(old);
    // Someone else changed them while we were only reading.
    if (!editing && ctl.text != widget.customer.notes) ctl.text = widget.customer.notes;
  }

  @override
  void dispose() {
    ctl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final c = widget.customer;
    final m = ScaffoldMessenger.of(context);
    final before = c.notes;
    c.notes = ctl.text.trim();
    setState(() => busy = true);
    final err = await crm.save(c);
    if (!mounted) return;
    if (err != null) {
      c.notes = before;
      snack(m, err);
    }
    setState(() {
      busy = false;
      editing = err != null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final notes = widget.customer.notes;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        border: Border.all(color: const Color(0xFFFDE68A)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.sticky_note_2_outlined, size: 20, color: Color(0xFFB45309)),
          const SizedBox(width: 8),
          const Expanded(child: Text('Notes', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
          if (editing) ...[
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                        editing = false;
                        ctl.text = notes;
                      }),
              child: const Text('Cancel'),
            ),
            TextButton(onPressed: busy ? null : _save, child: const Text('Save')),
          ] else
            TextButton(onPressed: () => setState(() => editing = true), child: Text(notes.isEmpty ? 'Add' : 'Edit')),
        ]),
        if (editing)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextField(
              controller: ctl,
              autofocus: true,
              minLines: 4,
              maxLines: 16,
              maxLength: 10000,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                  hintText: 'Gate code, dog, which side of the house, what they care about…', fillColor: Colors.white),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(right: 8, top: 2),
            child: notes.isEmpty
                ? const Text('Nothing yet.', style: TextStyle(color: C.muted))
                : SelectableText(notes, style: const TextStyle(fontSize: 15, height: 1.4)),
          ),
      ]),
    );
  }
}

/// Add or edit a customer by hand. Pops with the saved customer.
class CustomerEditScreen extends StatefulWidget {
  final Customer customer;
  const CustomerEditScreen({super.key, required this.customer});
  @override
  State<CustomerEditScreen> createState() => _CustomerEditScreenState();
}

class _CustomerEditScreenState extends State<CustomerEditScreen> {
  late final c = widget.customer;
  late final firstC = TextEditingController(text: c.first);
  late final lastC = TextEditingController(text: c.last);
  late final phoneC = TextEditingController(text: c.phone);
  late final emailC = TextEditingController(text: c.email);
  late final addrC = TextEditingController(text: c.address);
  late final _place = Customer.splitCity(c.city);
  late final cityC = TextEditingController(text: _place.$1);
  late final stateC = TextEditingController(text: _place.$2);
  late final zipC = TextEditingController(text: _place.$3);
  late final notesC = TextEditingController(text: c.notes);
  late String source = c.channel;
  bool busy = false;

  @override
  void dispose() {
    for (final x in [firstC, lastC, phoneC, emailC, addrC, cityC, stateC, zipC, notesC]) {
      x.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (busy) return;
    final m = ScaffoldMessenger.of(context);
    if (firstC.text.trim().isEmpty && phoneC.text.trim().isEmpty && emailC.text.trim().isEmpty) {
      snack(m, 'Add a name, phone or email.');
      return;
    }
    final isNew = c.id.isEmpty;
    c
      ..first = firstC.text.trim()
      ..last = lastC.text.trim()
      ..phone = phoneC.text.trim()
      ..email = emailC.text.trim()
      ..address = addrC.text.trim()
      ..city = Customer.joinCity(cityC.text, stateC.text, zipC.text)
      ..notes = notesC.text.trim()
      ..source = source;
    setState(() => busy = true);
    final err = await crm.save(c);
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      snack(m, err);
      return;
    }
    if (isNew) await crm.log(c.id, ActKind.stage, 'Added by hand (${sourceLabel(source).toLowerCase()})');
    if (mounted) Navigator.pop(context, c);
  }

  /// Same delete as the bottom of the customer page, but where people look
  /// for it. Edit is only opened from that page, so on success this closes
  /// both and lands back on the list.
  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('Delete ${c.name}?'),
        content: const Text('Their notes and history go with them. The door stays on the map.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete', style: TextStyle(color: C.red))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    setState(() => busy = true);
    final err = await crm.delete(c);
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      snack(m, err);
      return;
    }
    nav
      ..pop()
      ..pop();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Column(children: [
            PageBar(
              c.id.isEmpty ? 'New Customer' : 'Edit Customer',
              action: TextButton(
                onPressed: busy ? null : _save,
                child: const Text('Save', maxLines: 1, softWrap: false, style: TextStyle(fontSize: 18, color: C.blue)),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 40),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  Row(children: [
                    Expanded(child: _field('First Name', firstC, cap: TextCapitalization.words)),
                    const SizedBox(width: 10),
                    Expanded(child: _field('Last Name', lastC, cap: TextCapitalization.words)),
                  ]),
                  _field('Phone', phoneC, type: TextInputType.phone),
                  _field('Email', emailC, type: TextInputType.emailAddress),
                  _field('Street Address', addrC, cap: TextCapitalization.words),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(flex: 5, child: _field('City', cityC, cap: TextCapitalization.words)),
                    const SizedBox(width: 10),
                    Expanded(flex: 2, child: _field('State', stateC, cap: TextCapitalization.characters)),
                    const SizedBox(width: 10),
                    Expanded(flex: 3, child: _field('Zip', zipC, type: TextInputType.number)),
                  ]),
                  const FieldLabel('Source'),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final s in sources)
                      PillChip(sourceLabel(s), on: source == s, onTap: () => setState(() => source = s)),
                  ]),
                  const FieldLabel('Notes'),
                  TextField(controller: notesC, minLines: 3, maxLines: 8),
                  const SizedBox(height: 20),
                  PrimaryButton(busy ? 'Saving…' : 'Save Customer', onTap: busy ? null : _save),
                  if (c.id.isNotEmpty && team.runsCrm) ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: busy ? null : _delete,
                        icon: const Icon(Icons.delete_outline_rounded, color: C.red),
                        label: const Text('Delete Customer', style: TextStyle(color: C.red, fontSize: 16)),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: C.red),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ]),
        ),
      );

  Widget _field(String label, TextEditingController ctl,
          {TextInputType? type, TextCapitalization cap = TextCapitalization.none}) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        FieldLabel(label),
        TextField(controller: ctl, keyboardType: type, textCapitalization: cap),
      ]);
}
