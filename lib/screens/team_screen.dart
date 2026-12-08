import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../auth.dart';
import '../crm/crm.dart';
import '../crm/quote_screen.dart' show statusBadge;
import '../crm/quote.dart' show money;
import '../crm/sales.dart';
import '../crm/team_pages.dart' show crmNumbers;
import '../store.dart';
import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'role_preview.dart';

/// The roster. Managers assign roles, invite people, and pick whose pins to
/// look at. Everyone else just sees who they work with.
class TeamScreen extends StatefulWidget {
  /// Opened from the Account tab as its own page, so it needs a back button
  /// and a Scaffold of its own.
  final bool pushed;

  /// The Employees page: the same list, and tapping a person shows their
  /// hours, doors, sales and recent activity under their name. Managers.
  final bool details;
  const TeamScreen({super.key, this.pushed = false, this.details = false});
  @override
  State<TeamScreen> createState() => _TeamScreenState();
}

class _TeamScreenState extends State<TeamScreen> {
  late final Stream<List<SentInvite>> _invites = team.sentInvites();

  // Employees page only.
  Span span = Span.week;
  Map<String, RepData>? data;
  String? error;
  final open = <String>{};

  /// Each member's email by uid. Managers only (functions: teamEmails).
  Map<String, String> emails = const {};

  @override
  void initState() {
    super.initState();
    team.refreshRoster();
    if (widget.details) _loadStats();
    if (team.isManager) _loadEmails();
  }

  Future<void> _loadEmails() async {
    try {
      final r = await FirebaseFunctions.instance
          .httpsCallable('teamEmails')
          .call<Map<String, dynamic>>({'org': team.orgId});
      final got = Map<String, dynamic>.from(r.data['emails'] as Map? ?? const {});
      if (mounted) setState(() => emails = got.map((k, v) => MapEntry(k, '$v')));
    } catch (_) {
      // No emails shown; the rest of the screen still works.
    }
  }

  Future<void> _loadStats() async {
    setState(() {
      data = null;
      error = null;
    });
    try {
      final reps = team.roster.where((m) => m.active).toList();
      final got = await Future.wait(reps.map((m) => store.fetchRep(m.uid)));
      if (mounted) setState(() => data = {for (var i = 0; i < reps.length; i++) reps[i].uid: got[i]});
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load hours and doors. Check your connection.');
    }
  }

  bool _onClock(Member m) => data?[m.uid]?.shifts.any((s) => s.running) ?? false;

  /// Everything about one person, shown under their name.
  Widget _details(Member m) {
    final since = span.since;
    final d = data?[m.uid];
    final s = d?.stats(since);
    final n = crmNumbers(m.uid, since);
    Widget stat(String k, String v) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(v, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            Text(k, style: const TextStyle(fontSize: 12, color: C.muted)),
          ]),
        );
    // What they did lately, newest first.
    final ev = <(DateTime, IconData, String)>[
      for (final c in crm.customers.values)
        if (c.ownerId == m.uid) (c.createdAt, Icons.person_add_alt_rounded, 'Added ${c.name}'),
      for (final q in sales.quotes.values)
        if (q.ownerId == m.uid) ...[
          if (q.sentAt != null) (q.sentAt!, Icons.send_rounded, 'Sent quote ${q.number} to ${q.customerName}'),
          if (q.approvedAt != null) (q.approvedAt!, Icons.verified_rounded, '${q.customerName} approved ${q.number}'),
        ],
      for (final sh in d?.shifts ?? const <Session>[]) ...[
        (sh.start, Icons.login_rounded, 'Clocked in'),
        if (sh.end != null) (sh.end!, Icons.logout_rounded, 'Clocked out after ${fmtDur(sh.length)}${sh.doors > 0 ? ', ${sh.doors} doors' : ''}'),
      ],
    ].where((e) => since == null || !e.$1.isBefore(since)).toList()
      ..sort((a, b) => b.$1.compareTo(a.$1));
    final running = d?.shifts.where((x) => x.running).firstOrNull;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: const Color(0xFFF6F7F9), borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          [
            if (running != null) 'On the clock since ${fmtTime(running.start)}' else 'Off the clock',
            if (m.joinedAt != null) 'Joined ${fmtDay(m.joinedAt!)}',
          ].join('  ·  '),
          style: TextStyle(fontWeight: FontWeight.w700, color: running != null ? const Color(0xFF16A34A) : C.ink2),
        ),
        const SizedBox(height: 12),
        if (d == null && error == null)
          const LinearProgressIndicator()
        else if (s == null)
          Text(error ?? '', style: const TextStyle(color: C.red))
        else ...[
          Row(children: [
            stat('Hours', fmtDur(s.time)),
            stat('Doors', '${s.doors}'),
            stat('Doors/hr', s.time.inMinutes == 0 ? '–' : s.doorsPerHour.toStringAsFixed(1)),
            stat('Appts', '${s.appts}'),
          ]),
          const SizedBox(height: 10),
        ],
        Row(children: [
          stat('Customers', '${n.customers}'),
          stat('Quotes sent', '${n.sent}'),
          stat('Won', '${n.won}'),
          stat('Sold', n.sold == 0 ? '\$0' : money(n.sold)),
        ]),
        if (n.collected > 0) ...[
          const SizedBox(height: 6),
          Text('Collected ${money(n.collected)}', style: const TextStyle(fontSize: 12.5, color: C.ink2)),
        ],
        const SizedBox(height: 14),
        const Text('Recent activity', style: TextStyle(fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        if (ev.isEmpty) const Text('Nothing in this period.', style: TextStyle(color: C.muted)),
        for (final (at, icon, what) in ev.take(8))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              Icon(icon, size: 16, color: C.ink2),
              const SizedBox(width: 8),
              Expanded(child: Text(what, style: const TextStyle(fontSize: 13.5))),
              Text(fmtWhen(at), style: const TextStyle(fontSize: 12, color: C.muted)),
            ]),
          ),
      ]),
    );
  }

  ScaffoldMessengerState get _msg => ScaffoldMessenger.of(context);

  Future<void> _invite() async {
    final contactC = TextEditingController();
    final mobileC = TextEditingController();
    final nameC = TextEditingController();
    var role = Role.setter;
    final h = MediaQuery.sizeOf(context).height;

    final ok = await showAppSheet<bool>(
      context: context,
      isScrollControlled: true,
      // Wide enough on a computer for the preview to sit beside the form;
      // never taller than the screen, so Send is always reachable.
      constraints: BoxConstraints(maxWidth: 980, maxHeight: h * 0.92),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: StatefulBuilder(
          builder: (ctx, setSheet) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 5,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                        color: const Color(0xFFD5D9DF), borderRadius: BorderRadius.circular(9)),
                  ),
                ),
                const Text('Invite someone', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                const Text('They get this role the first time they sign in. Add extra roles after they join.',
                    style: TextStyle(fontSize: 14, color: C.ink2)),
                Flexible(
                  child: SingleChildScrollView(
                    child: WithPreview(
                      preview: Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: RolePreview(roles: [role], name: nameC.text),
                      ),
                      form: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                        const FieldLabel('Name'),
                        TextField(
                          controller: nameC,
                          textCapitalization: TextCapitalization.words,
                          onChanged: (_) => setSheet(() {}),
                        ),
                        const FieldLabel('Email'),
                        TextField(
                          controller: contactC,
                          autocorrect: false,
                          keyboardType: TextInputType.emailAddress,
                          decoration: const InputDecoration(hintText: 'rep@example.com'),
                        ),
                        const FieldLabel('Mobile (optional)'),
                        TextField(
                          controller: mobileC,
                          keyboardType: TextInputType.phone,
                          decoration: const InputDecoration(hintText: 'Text the invite here instead of emailing it'),
                        ),
                        const FieldLabel('Role'),
                        for (final r in team.grantableRoles())
                          ListTile(
                            onTap: () => setSheet(() => role = r),
                            contentPadding: EdgeInsets.zero,
                            title: Text(r.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                            subtitle: Text(r.blurb, style: const TextStyle(fontSize: 13, color: C.ink2)),
                            trailing: Icon(
                              role == r ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                              color: role == r ? C.blue : C.muted,
                            ),
                          ),
                        const SizedBox(height: 6),
                        const Text('Porchlight emails the invite. Add a mobile to text it from your phone too.',
                            style: TextStyle(fontSize: 13, color: C.muted)),
                        if (team.isOwner)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(
                              onPressed: _editMessage,
                              style: TextButton.styleFrom(padding: EdgeInsets.zero),
                              child: const Text('Edit the invite message',
                                  style: TextStyle(fontWeight: FontWeight.w600)),
                            ),
                          ),
                      ]),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                // Outside the scrolling part: always on screen.
                PrimaryButton('Send invite', onTap: () => Navigator.pop(ctx, true)),
              ]),
            ),
          ),
        ),
      ),
    );

    final contact = contactC.text.trim(), name = nameC.text.trim(), mobile = mobileC.text.trim();
    contactC.dispose();
    mobileC.dispose();
    nameC.dispose();
    if (ok != true) return;
    final err = await team.invite(contact, role, name);
    if (!mounted) return;
    if (err != null) {
      snack(_msg, err);
      return;
    }
    // Saving the invite is what emails it (inviteEmailed in functions).
    if (mobile.isEmpty) {
      snack(_msg, 'Invite emailed to $contact. They join when they sign in.');
      return;
    }
    try {
      await openSms(mobile, team.renderInvite(name));
      if (mounted) snack(_msg, 'Invite emailed and your texts opened. They join when they sign in.');
    } catch (_) {
      if (mounted) snack(_msg, 'Invite emailed to $contact. Could not open your texts.');
    }
  }

  /// Owner only: reword the text that goes out with every invite.
  Future<void> _editMessage() async {
    final c = TextEditingController(text: team.inviteTemplate);
    final save = await showAppSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Invite message', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text(
                  'Filled in for each person: {name} {from} {company} {code} {link} {via}',
                  style: TextStyle(fontSize: 13, color: C.ink2)),
              const SizedBox(height: 12),
              TextField(controller: c, minLines: 6, maxLines: 12),
              const SizedBox(height: 12),
              PrimaryButton('Save message', onTap: () => Navigator.pop(ctx, true)),
              TextButton(
                onPressed: () => c.text = Team.defaultInviteMessage,
                child: const Text('Reset to default', style: TextStyle(fontWeight: FontWeight.w600)),
              ),
            ])),
          ),
        ),
      ),
    );
    final text = c.text;
    c.dispose();
    if (save != true) return;
    final err = await team.saveInviteMessage(text);
    if (mounted) snack(_msg, err ?? 'Invite message saved.');
  }

  Future<void> _shareCode() async {
    final code = team.joinCode;
    if (code == null) return;
    await showAppSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Center(
              child: Container(
                width: 40,
                height: 5,
                margin: const EdgeInsets.only(bottom: 14),
                decoration:
                    BoxDecoration(color: const Color(0xFFD5D9DF), borderRadius: BorderRadius.circular(9)),
              ),
            ),
            const Text('Join code', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            const Text('Anyone with this code joins as a setter. Promote them after.',
                style: TextStyle(fontSize: 14, color: C.ink2)),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(vertical: 18),
              decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(14)),
              child: Text(
                code,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: 6),
              ),
            ),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: code));
                    Navigator.pop(ctx);
                    snack(_msg, 'Code copied.');
                  },
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    side: const BorderSide(color: C.line),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Copy code',
                      style: TextStyle(fontWeight: FontWeight.w600, color: C.blue)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    Share.share(team.shareBlurb, subject: 'Join ${team.orgName ?? 'the team'}');
                  },
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    side: const BorderSide(color: C.line),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Share link',
                      style: TextStyle(fontWeight: FontWeight.w600, color: C.blue)),
                ),
              ),
            ]),
            if (team.isOwner) ...[
              const SizedBox(height: 6),
              TextButton(
                onPressed: () async {
                  Navigator.pop(ctx);
                  final err = await team.rotateCode();
                  if (mounted) snack(_msg, err ?? 'New code created. The old one stopped working.');
                },
                child: const Text('Change the code',
                    style: TextStyle(fontWeight: FontWeight.w600, color: C.ink2)),
              ),
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  _editMessage();
                },
                child: const Text('Edit the invite message',
                    style: TextStyle(fontWeight: FontWeight.w600, color: C.ink2)),
              ),
            ],
          ])),
        ),
      ),
    );
  }

  /// One place for a teammate: main role, extra roles, a preview of what
  /// they will see, then deactivate or remove.
  Future<void> _roleSheet(Member m) async {
    var main = m.role;
    final extra = {...m.extra};
    final h = MediaQuery.sizeOf(context).height;
    List<Role> picked() => [main, ...assignableRoles.where((r) => extra.contains(r) && r != main)];
    final action = await showAppSheet<String>(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(maxWidth: 980, maxHeight: h * 0.92),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final now = {...m.extra};
          final changed = main != m.role || extra.difference(now).isNotEmpty || now.difference(extra).isNotEmpty;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(m.name, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                Text(m.rolesLabel, style: const TextStyle(color: C.ink2)),
                Flexible(
                  child: SingleChildScrollView(
                    child: WithPreview(
                      preview: Padding(
                        padding: const EdgeInsets.only(top: 14),
                        child: RolePreview(roles: picked(), name: m.name),
                      ),
                      form: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                        const FieldLabel('Main role', top: 14),
                        for (final r in team.grantableRoles([m.role, ...m.extra]))
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            onTap: () => setS(() {
                              main = r;
                              extra.remove(r);
                            }),
                            title: Text(r.label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                            subtitle: Text(r.blurb, style: const TextStyle(fontSize: 12.5)),
                            trailing: Icon(main == r ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                                color: main == r ? C.blue : C.muted),
                          ),
                        const FieldLabel('Extra roles (optional)'),
                        const Text('They can do everything each role they hold can.',
                            style: TextStyle(fontSize: 13, color: C.ink2)),
                        for (final r in team.grantableRoles([m.role, ...m.extra]).where((r) => r != main))
                          CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            value: extra.contains(r),
                            title: Text(r.label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                            onChanged: (v) => setS(() => v == true ? extra.add(r) : extra.remove(r)),
                          ),
                        const Divider(height: 24, color: C.line),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(m.active ? Icons.pause_circle_outline_rounded : Icons.play_circle_outline_rounded,
                              color: m.active ? C.red : C.ink),
                          title: Text(m.active ? 'Deactivate' : 'Reactivate',
                              style: TextStyle(fontWeight: FontWeight.w600, color: m.active ? C.red : C.ink)),
                          subtitle: Text(m.active ? 'Blocks access for now; they stay on the team' : 'Lets them back in'),
                          onTap: () => Navigator.pop(ctx, 'active'),
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.person_remove_outlined, color: C.red),
                          title: const Text('Remove from team',
                              style: TextStyle(fontWeight: FontWeight.w600, color: C.red)),
                          subtitle: const Text('Takes them off the team. Their doors, customers and hours stay in your records'),
                          onTap: () => Navigator.pop(ctx, 'remove'),
                        ),
                      ]),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                PrimaryButton(changed ? 'Save roles' : 'Done', onTap: () => Navigator.pop(ctx, changed ? 'save' : null)),
              ]),
            ),
          );
        },
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'active':
        final err = await team.setActive(m, !m.active);
        if (mounted) snack(_msg, err ?? (m.active ? '${m.name} is deactivated.' : '${m.name} is back on.'));
      case 'remove':
        final yes = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            scrollable: true,
            title: Text('Remove ${m.name} from the team?'),
            content: const Text('They lose access right away and come off the roster. Their doors, customers and '
                'hours stay in your records. To bring them back, invite them again.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: FilledButton.styleFrom(backgroundColor: C.red),
                child: const Text('Remove'),
              ),
            ],
          ),
        );
        if (yes != true) return;
        final err = await team.removeMember(m);
        if (mounted) snack(_msg, err ?? '${m.name} was removed from the team.');
      case 'save':
        final list = picked();
        var err = main != m.role ? await team.setRole(m, main) : null;
        if (err == null) {
          final fresh = team.roster.where((x) => x.uid == m.uid).firstOrNull ?? m;
          err = await team.setExtraRoles(fresh, list.skip(1).toList());
        }
        if (mounted) snack(_msg, err ?? '${m.name}: ${list.map((r) => r.label).join(' + ')}.');
    }
  }

  /// An invite that has not been used: when it went out, Resend, Cancel.
  Widget _inviteRow(SentInvite i) => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        leading: const CircleAvatar(
          backgroundColor: C.field,
          child: Icon(Icons.mail_outline_rounded, color: C.ink2, size: 20),
        ),
        title: Text(i.name.isEmpty ? i.email : i.name, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text([
          i.email,
          i.role.label,
          if (i.at != null) 'sent ${fmtDay(i.at!)}',
        ].join('  ·  ')),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          TextButton(
            onPressed: () async {
              final err = await team.invite(i.email, i.role, i.name);
              if (mounted) snack(_msg, err ?? 'Invite emailed again to ${i.email}.');
            },
            child: const Text('Resend'),
          ),
          TextButton(
            onPressed: () async {
              final err = await team.cancelInvite(i);
              if (mounted) snack(_msg, err ?? 'Invite to ${i.email} cancelled.');
            },
            child: const Text('Cancel invite', style: TextStyle(color: C.red)),
          ),
        ]),
      );

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
        child: Text(t, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: .5, color: C.muted)),
      );

  @override
  Widget build(BuildContext context) =>
      widget.pushed ? Scaffold(resizeToAvoidBottomInset: false, body: _body()) : _body();

  Widget _body() => ListenableBuilder(
        listenable: team,
        builder: (context, _) {
          final myUid = Auth.instance.user?.uid;
          final list = team.roster;
          return Column(children: [
            Container(
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
              child: SafeArea(
                bottom: false,
                child: Row(children: [
                  SizedBox(
                    width: team.isManager && team.joinCode != null ? 96 : 48,
                    child: widget.pushed
                        ? const Align(alignment: Alignment.centerLeft, child: BackButton(color: C.blue))
                        : null,
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Column(children: [
                        Text(widget.details ? 'Employees' : 'Team',
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text(team.orgName ?? '',
                            style: const TextStyle(
                                fontSize: 12, fontWeight: FontWeight.w600, color: C.ink2)),
                      ]),
                    ),
                  ),
                  if (team.isManager && team.joinCode != null)
                    IconButton(
                      onPressed: _shareCode,
                      tooltip: 'Join code',
                      icon: const Icon(Icons.qr_code_rounded, color: Color(0xFF3D4B5F)),
                    ),
                  if (widget.details)
                    IconButton(
                      onPressed: _loadStats,
                      tooltip: 'Refresh hours and doors',
                      icon: const Icon(Icons.refresh_rounded, color: Color(0xFF3D4B5F)),
                    ),
                  IconButton(
                    onPressed: team.isManager ? _invite : null,
                    tooltip: 'Invite someone',
                    icon: Icon(Icons.person_add_alt_1_rounded,
                        color: team.isManager ? const Color(0xFF3D4B5F) : C.line),
                  ),
                ]),
              ),
            ),
            if (team.spying)
              Container(
                width: double.infinity,
                color: C.blue2,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(children: [
                  const Icon(Icons.visibility_outlined, size: 18, color: C.blue),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Viewing ${team.spyName}',
                        style: const TextStyle(fontWeight: FontWeight.w700, color: C.blue)),
                  ),
                  TextButton(
                    onPressed: () => team.viewRep(null),
                    child: const Text('Back to mine', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ]),
              ),
            Expanded(
              child: StreamBuilder<List<SentInvite>>(
                stream: _invites,
                builder: (context, snap) {
                  final sent = snap.data ?? const <SentInvite>[];
                  return ListView(children: [
                    if (widget.details) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                        child: Seg(
                          options: const ['Today', 'Week', 'Month', 'All'],
                          selected: [Span.today, Span.week, Span.month, Span.all].indexOf(span),
                          onTap: (i) => setState(() => span = [Span.today, Span.week, Span.month, Span.all][i]),
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: Text('Tap someone to see their hours, doors, sales and activity.',
                            style: TextStyle(fontSize: 13, color: C.muted)),
                      ),
                    ],
                    if (list.isEmpty) const EmptyState('Nobody here yet.\nInvite your first rep.'),
                    if (list.isNotEmpty) _section('TEAM  ·  ${list.length}'),
                    for (final (i, m) in list.indexed) ...[
                      if (i > 0) const Divider(height: 1, indent: 16, color: C.line),
                      _row(m, myUid),
                      if (widget.details && open.contains(m.uid)) _details(m),
                    ],
                    if (team.isManager) ...[
                      _section('INVITES SENT  ·  ${sent.length}'),
                      if (sent.isEmpty)
                        const Padding(
                          padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                          child: Text('No invites waiting. Everyone you invited has joined.', style: TextStyle(color: C.muted)),
                        ),
                      for (final i in sent) _inviteRow(i),
                      const SizedBox(height: 24),
                    ],
                  ]);
                },
              ),
            ),
          ]);
        },
      );

  Widget _row(Member m, String? myUid) {
    final isMe = m.uid == myUid;
    final watching = team.viewingRepId == m.uid;
    final clock = widget.details && _onClock(m);
    final expanded = widget.details && open.contains(m.uid);
    return ListTile(
      onTap: widget.details && m.active
          ? () => setState(() => expanded ? open.remove(m.uid) : open.add(m.uid))
          : null,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Avatar(
        name: m.name,
        url: m.photoUrl,
        bg: !m.active
            ? C.field
            : m.role == Role.owner
                ? const Color(0xFFFFF1D6)
                : C.blue2,
        fg: !m.active
            ? C.muted
            : m.role == Role.owner
                ? const Color(0xFFB4690E)
                : C.blue,
      ),
      // Where they are on the pay ladder ("Trainee 3"). Pay is private: only
      // managers and the bookkeeper can read rates, so nobody else gets a badge.
      title: Row(children: [
        Flexible(
          child: Text(m.name.isEmpty ? 'Unnamed' : m.name,
              overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        ),
      ]),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(
          [m.rolesLabel, if (isMe) 'You', if (!m.active) 'Inactive', if (clock) 'On the clock'].join('  ·  '),
          style: TextStyle(fontSize: 14, color: m.active ? C.ink2 : C.red),
        ),
        // Managers only: emails come from teamEmails, which refuses anyone else.
        if (team.isManager && (emails[m.uid] ?? '').isNotEmpty)
          SelectableText(emails[m.uid]!, style: const TextStyle(fontSize: 13, color: C.muted)),
      ]),
      trailing: !team.isManager
          ? null
          : Row(mainAxisSize: MainAxisSize.min, children: [
              if (!isMe)
                IconButton(
                  tooltip: watching ? 'Stop viewing' : 'View their pins',
                  onPressed: () => team.viewRep(watching ? null : m.uid),
                  icon: Icon(
                    watching ? Icons.visibility_rounded : Icons.visibility_outlined,
                    color: watching ? C.blue : C.muted,
                  ),
                ),
              // The owner's row has no menu at all: their role and access are
              // not something anybody gets to change.
              if (m.role == Role.owner)
                const Padding(
                  padding: EdgeInsets.only(right: 12),
                  child: Icon(Icons.lock_outline_rounded, size: 20, color: C.muted),
                )
              else
                IconButton(
                  tooltip: 'Roles, deactivate or remove',
                  onPressed: isMe ? null : () => _roleSheet(m),
                  icon:
                      Icon(Icons.more_horiz_rounded, color: isMe ? C.line : const Color(0xFF3D4B5F)),
                ),
              if (widget.details && m.active)
                Icon(expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: C.muted),
            ]),
    );
  }
}
