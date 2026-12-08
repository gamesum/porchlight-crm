import 'package:flutter/material.dart';

import '../nav_tabs.dart';
import '../team.dart';
import '../theme.dart';

/// What someone with [roles] gets: their phone tabs, drawn as a small phone,
/// and plain lists of what they can and cannot do. Shown beside the role
/// pickers (invite, change role, extra roles) so a manager sees the result
/// before saving. Mirrors the real gates in team.dart, main.dart and the rules.
class RolePreview extends StatelessWidget {
  final List<Role> roles;
  final String name;
  const RolePreview({super.key, required this.roles, this.name = ''});

  bool _any(bool Function(Role) f) => roles.any(f);

  /// The phone tabs this person starts with (nav_tabs.dart).
  List<(IconData, String)> get tabs => [for (final t in defaultNavTabs(roles)) (t.icon, t.label)];

  (List<String>, List<String>) get abilities {
    final manages = _any((r) => r.manages);
    final crm = _any((r) => r.runsCrm);
    final closer = roles.contains(Role.closer);
    final sells = crm || closer;
    final books = _any((r) => r.keepsBooks);
    final backOffice = roles.isNotEmpty && roles.every((r) => r.backOffice);
    final can = <String>[
      if (!backOffice) 'Knock doors on the map and book appointments',
      if (closer || crm) 'See every appointment and record sold / no sale',
      if (sells) 'Send quotes and invoices, see prices',
      if (sells) 'Text and email customers from the Inbox',
      if (crm) 'Run automations, email blasts and the price list',
      if (manages) 'Invite people, set roles, publish calendar hours',
      if (manages) 'See every rep\'s doors, hours and sales',
      if (roles.contains(Role.installer)) 'See the installs they are on, mark them done',
      if (books) 'Keep the Books: review, reconcile, reports, mark reimbursements paid',
      if (_any((r) => r.seesTimesheets)) 'See everyone\'s timesheets and export them for payroll',
      'Clock in and out',
      'Ask for a reimbursement',
    ];
    final cannot = <String>[
      if (backOffice) 'The door map and customers',
      if (!sells) 'Prices, quotes and invoices',
      if (!manages) 'Invite people or change anyone\'s role',
      if (!books) 'The Books',
      if (books && !roles.contains(Role.owner)) 'Connect banks or approve reimbursements (owner only)',
    ];
    return (can, cannot);
  }

  @override
  Widget build(BuildContext context) {
    final (can, cannot) = abilities;
    final first = name.trim().split(' ').first;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: const Color(0xFFF6F7F9), borderRadius: BorderRadius.circular(16)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          const Icon(Icons.visibility_outlined, size: 18, color: C.ink2),
          const SizedBox(width: 6),
          Expanded(
            child: Text('Preview: what ${first.isEmpty ? 'they' : first} will see',
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          ),
        ]),
        const SizedBox(height: 4),
        Text(roles.map((r) => r.label).join(' + '), style: const TextStyle(color: C.ink2, fontWeight: FontWeight.w600)),
        const SizedBox(height: 12),
        _phone(),
        const SizedBox(height: 14),
        const Text('They can', style: TextStyle(fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        for (final t in can) _line(Icons.check_circle_rounded, const Color(0xFF16A34A), t),
        if (cannot.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text('They can\'t', style: TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          for (final t in cannot) _line(Icons.block_rounded, C.muted, t),
        ],
      ]),
    );
  }

  Widget _line(IconData i, Color c, String t) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(i, size: 16, color: c),
          const SizedBox(width: 6),
          Expanded(child: Text(t, style: const TextStyle(fontSize: 13.5))),
        ]),
      );

  /// A small phone: the first screen they land on, and their tab bar.
  Widget _phone() {
    final t = tabs;
    final backOffice = roles.isNotEmpty && roles.every((r) => r.backOffice);
    return Center(
      child: Container(
        width: 250,
        height: 300,
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: const Color(0xFF1F2733), width: 6),
          borderRadius: BorderRadius.circular(26),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            alignment: Alignment.center,
            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
            child: Text(backOffice ? 'Home' : 'Map', style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: backOffice
                  ? Column(children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(10)),
                        child: Column(children: [
                          const Text('Off the clock', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                          const SizedBox(height: 6),
                          Container(
                            height: 26,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: const Color(0xFF16A34A), borderRadius: BorderRadius.circular(8)),
                            child: const Text('Clock in',
                                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12)),
                          ),
                        ]),
                      ),
                      const SizedBox(height: 8),
                      _bar(roles.contains(Role.installer) ? 'Today\'s installs' : 'To review in the Books'),
                      _bar(roles.contains(Role.bookkeeper) ? 'Invoices due · bills' : 'Coming up'),
                    ])
                  : Container(
                      decoration: BoxDecoration(color: const Color(0xFFE8F0E3), borderRadius: BorderRadius.circular(10)),
                      alignment: Alignment.bottomCenter,
                      padding: const EdgeInsets.all(8),
                      child: Container(
                        height: 26,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: C.blue, borderRadius: BorderRadius.circular(13)),
                        child: const Text('Start Door Knocking',
                            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 11.5)),
                      ),
                    ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(vertical: 6),
            decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
            child: Row(children: [
              for (final (i, (icon, label)) in t.indexed)
                Expanded(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, size: 17, color: i == 0 ? C.blue : const Color(0xFF3D4B5F)),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(label, style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.w600, color: C.ink2)),
                    ),
                  ]),
                ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _bar(String t) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(8)),
        child: Text(t, style: const TextStyle(fontSize: 11.5, color: C.ink2)),
      );
}

/// Puts [preview] beside [form] on a wide screen, under it on a phone.
class WithPreview extends StatelessWidget {
  final Widget form, preview;
  const WithPreview({super.key, required this.form, required this.preview});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => box.maxWidth >= 720
            ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: form),
                const SizedBox(width: 18),
                SizedBox(width: 320, child: preview),
              ])
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                form,
                const SizedBox(height: 14),
                preview,
              ]),
      );
}
