import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../models.dart';
import '../store.dart';
import '../theme.dart';
import '../utils.dart';

typedef _Filter = (String, bool Function(House));

/// The Leads tab is people, not pins. A house earns a row only once there
/// is someone or something to follow up on: a saved lead, a scheduled call
/// back, or a real conversation at the door. Not Home / Not Interested /
/// No Soliciting stay on the map and out of here.
bool isContact(House h) =>
    h.lead != null ||
    h.callbackAt != null ||
    h.status == KnockStatus.callback ||
    h.status == KnockStatus.conversation ||
    h.status == KnockStatus.interested ||
    h.status == KnockStatus.appointment ||
    h.status == KnockStatus.customer;

final List<_Filter> _filters = [
  ('All', (h) => true),
  ('Active', (h) =>
      h.status == KnockStatus.interested ||
      h.status == KnockStatus.appointment ||
      (h.lead != null && h.status != KnockStatus.customer)),
  ('Call Backs', (h) => h.status == KnockStatus.callback),
  ('Clients', (h) => h.status == KnockStatus.customer),
  ('Conversations', (h) => h.status == KnockStatus.conversation),
];

class ContactsScreen extends StatefulWidget {
  final void Function(House) onOpen;

  /// Inside the Customers tab, which draws its own title bar.
  final bool embedded;
  const ContactsScreen({super.key, required this.onOpen, this.embedded = false});
  @override
  State<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends State<ContactsScreen> {
  int filter = 0;
  String q = '';
  final searchC = TextEditingController();

  @override
  void dispose() {
    searchC.dispose();
    super.dispose();
  }

  /// Leads leave as a CSV file - names, phones, appointments. This is the
  /// export that carries people; Home shares knock numbers as text.
  Future<void> _exportCsv() async {
    final m = ScaffoldMessenger.of(context);
    final n = store.houses.values.where(isContact).length;
    if (n == 0) {
      snack(m, 'No leads to export yet.');
      return;
    }
    try {
      // From bytes, so the same code works on the phone and on the web.
      final name = 'porchlight-leads-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.csv';
      final f = XFile.fromData(utf8.encode(store.csv(only: isContact)), mimeType: 'text/csv', name: name);
      await Share.shareXFiles([f], fileNameOverrides: [name],
          subject: 'Porchlight leads', text: '$n leads from Porchlight');
    } catch (_) {
      snack(m, 'Could not export right now.');
    }
  }

  bool _matches(House h) {
    if (q.isEmpty) return true;
    final l = h.lead;
    return [h.fullAddress, l?.name, l?.phone, h.note, l?.notes]
        .whereType<String>()
        .join(' ')
        .toLowerCase()
        .contains(q.toLowerCase());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final all = store.houses.values.where(isContact).toList();
          final list = all.where(_filters[filter].$2).where(_matches).toList()
            ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
          return Column(children: [
            if (!widget.embedded) Container(
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
              child: SafeArea(
                bottom: false,
                child: Row(children: [
                  const SizedBox(width: 48),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Column(children: [
                        const Text('Leads',
                            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text('${all.length} Lead${all.length == 1 ? '' : 's'}',
                            style:
                                const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: C.ink2)),
                      ]),
                    ),
                  ),
                  IconButton(
                    onPressed: _exportCsv,
                    tooltip: 'Export leads as CSV',
                    icon: const Icon(Icons.ios_share_rounded, color: Color(0xFF3D4B5F)),
                  ),
                ]),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Container(
                height: 48,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(999)),
                child: Row(children: [
                  SearchClearIcon(
                      controller: searchC, onChanged: (v) => setState(() => q = v.trim()), color: const Color(0xFF3D4B5F)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: searchC,
                      onChanged: (v) => setState(() => q = v.trim()),
                      style: const TextStyle(fontSize: 16),
                      decoration: bare('Search by name or address'),
                    ),
                  ),
                ]),
              ),
            ),
            Container(
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(children: [
                  for (var i = 0; i < _filters.length; i++)
                    GestureDetector(
                      onTap: () => setState(() => filter = i),
                      child: Container(
                        margin: const EdgeInsets.only(right: 26),
                        padding: const EdgeInsets.only(top: 14, bottom: 11),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                                color: i == filter ? const Color(0xFF5B7083) : Colors.transparent, width: 3),
                          ),
                        ),
                        child: Text(
                          _filters[i].$1,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: i == filter ? FontWeight.w700 : FontWeight.w500,
                            color: i == filter ? C.ink : C.muted,
                          ),
                        ),
                      ),
                    ),
                ]),
              ),
            ),
            Expanded(
              child: list.isEmpty
                  ? ListView(children: [
                      EmptyState(all.isEmpty
                          ? 'No leads yet.\nThey show up when a door turns into a\nconversation, a call back, or a lead.'
                          : 'Nothing here yet.'),
                    ])
                  : ListView.separated(
                      itemCount: list.length,
                      separatorBuilder: (_, __) => const Divider(height: 1, indent: 64, color: C.line),
                      itemBuilder: (_, i) => _row(list[i]),
                    ),
            ),
          ]);
        },
      );

  Widget _row(House h) {
    final name = h.lead?.name ?? '';
    return InkWell(
      onTap: () => widget.onOpen(h),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          DotPin(color: h.status.color),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name.isNotEmpty ? '$name, ${h.address}' : (h.fullAddress.isEmpty ? h.address : h.fullAddress),
                  style: const TextStyle(fontSize: 16, height: 1.35)),
              const SizedBox(height: 2),
              Text('${h.status.label}  ·  Last update: ${fmtDate(h.updatedAt)}',
                  style: const TextStyle(fontSize: 14, color: C.ink2)),
            ]),
          ),
        ]),
      ),
    );
  }
}
