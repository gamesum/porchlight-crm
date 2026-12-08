import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../phone/softphone.dart';
import '../theme.dart';
import '../utils.dart';
import 'calls.dart';
import 'crm.dart';
import 'customer_screen.dart' show CustomerScreen, PageBar;
import 'texts.dart';

String _when(DateTime d) {
  final now = DateTime.now();
  if (d.year == now.year && d.month == now.month && d.day == now.day) return DateFormat('h:mm a').format(d);
  if (now.difference(d).inDays < 6) return DateFormat('EEE').format(d);
  return DateFormat('MMM d').format(d);
}

enum _Show { all, unread, calls, texts, emails }

/// The Inbox: every text, call and one-to-one email with customers, sent and
/// received, newest conversation first. Calls shows the call history. A tab on its own ([tab]) or pushed.
class TextsScreen extends StatefulWidget {
  final bool tab;
  const TextsScreen({super.key, this.tab = false});
  @override
  State<TextsScreen> createState() => _TextsScreenState();
}

class _TextsScreenState extends State<TextsScreen> {
  _Show show = _Show.all;

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: ListenableBuilder(
            listenable: Listenable.merge([texts, crm]),
            builder: (context, _) {
              final list = texts.threads.where((t) => switch (show) {
                    _Show.all => true,
                    _Show.unread => t.unread > 0,
                    _Show.calls => false,
                    _Show.texts => !t.isEmail && t.msgs.any((m) => !m.isCall),
                    _Show.emails => t.isEmail,
                  }).toList();
              final calls = show == _Show.calls ? texts.calls : const <Msg>[];
              final newText = IconButton(
                tooltip: 'New text',
                onPressed: () => _newText(context),
                icon: const Icon(Icons.edit_square, color: C.blue),
              );
              return Column(children: [
                if (widget.tab)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 8, 2),
                    child: Row(children: [
                      const Expanded(
                        child: Text('Inbox', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: C.ink)),
                      ),
                      newText,
                    ]),
                  )
                else
                  PageBar('Inbox', action: newText),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Row(children: [
                    for (final (s, label) in [
                      (_Show.all, 'All'),
                      (_Show.unread, texts.unread > 0 ? 'Unread (${texts.unread})' : 'Unread'),
                      (_Show.calls, texts.missedOpen > 0 ? 'Calls (${texts.missedOpen} missed)' : 'Calls'),
                      (_Show.texts, 'Texts'),
                      (_Show.emails, 'Emails'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(label),
                          selected: show == s,
                          onSelected: (_) => setState(() => show = s),
                        ),
                      ),
                  ]),
                ),
                const Divider(height: 1, color: C.line),
                Expanded(
                  child: show == _Show.calls
                      ? calls.isEmpty
                          ? ListView(children: const [
                              EmptyState('No calls yet.\nCalls to and from the company number show up here.'),
                            ])
                          : ListView.separated(
                              itemCount: calls.length,
                              separatorBuilder: (_, __) => const Divider(height: 1, color: C.line),
                              itemBuilder: (_, i) => CallTile(calls[i],
                                  onOpen: e164(calls[i].phone).isEmpty
                                      ? null
                                      : () => Navigator.of(context).push(MaterialPageRoute<void>(
                                          builder: (_) => TextThreadScreen(phone: calls[i].phone)))),
                            )
                      : list.isEmpty
                      ? ListView(children: [
                          EmptyState(switch (show) {
                            _Show.unread => 'Nothing unread.',
                            _Show.emails =>
                              'No emails yet.\nEvery email with a customer shows up here: from Porchlight and from the company Gmail.',
                            _ => 'Nothing yet.\nEvery text, call and email with a customer shows up here.',
                          }),
                        ])
                      : ListView.separated(
                          itemCount: list.length,
                          separatorBuilder: (_, __) => const Divider(height: 1, color: C.line),
                          itemBuilder: (_, i) => _row(context, list[i]),
                        ),
                ),
              ]);
            },
          ),
        ),
      );

  Widget _row(BuildContext context, Thread t) {
    final c = t.customer;
    final unread = t.unread;
    final last = t.last;
    final preview = last.isCall
        ? last.callLabel
        : '${last.isEmail ? 'Email' : 'SMS'} · '
            '${last.isEmail ? '${last.subject}: ${last.body.replaceAll(RegExp(r'\s+'), ' ')}' : last.body}';
    final hot = unread > 0 ? (last.missed ? C.red : C.blue) : null;
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: hot ?? C.field,
        child: Icon(last.isCall ? callIcon(last) : t.isEmail ? Icons.mail_outline_rounded : Icons.sms_outlined,
            color: hot != null ? Colors.white : C.muted, size: 21),
      ),
      title: Text(c?.name ?? (t.isEmail ? t.email : prettyPhone(t.phone)),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontWeight: unread > 0 ? FontWeight.w800 : FontWeight.w600)),
      subtitle: Text('${last.incoming || last.isCall ? '' : '${last.byName.isEmpty ? 'Sent' : last.byName}: '}$preview',
          maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Text(_when(last.at!), style: const TextStyle(fontSize: 12, color: C.muted)),
        if (unread > 0)
          Container(
            margin: const EdgeInsets.only(top: 4),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
            decoration: BoxDecoration(color: C.blue, borderRadius: BorderRadius.circular(10)),
            child: Text('$unread', style: const TextStyle(color: Colors.white, fontSize: 12)),
          ),
      ]),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => t.isEmail ? EmailThreadScreen(email: t.email) : TextThreadScreen(phone: t.phone))),
    );
  }


  Future<void> _newText(BuildContext context) async {
    final ctl = TextEditingController();
    final phone = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Text a number'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'Phone'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Next')),
        ],
      ),
    );
    ctl.dispose();
    if (phone == null || !context.mounted) return;
    if (e164(phone).isEmpty) {
      snack(ScaffoldMessenger.of(context), 'That does not look like a phone number.');
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TextThreadScreen(phone: phone)));
  }
}

/// One conversation, with a reply box. Replies go from the company number.
class TextThreadScreen extends StatefulWidget {
  final String phone;
  const TextThreadScreen({super.key, required this.phone});
  @override
  State<TextThreadScreen> createState() => _TextThreadScreenState();
}

class _TextThreadScreenState extends State<TextThreadScreen> {
  final ctl = TextEditingController();
  bool busy = false;
  int _marked = -1;

  @override
  void dispose() {
    ctl.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final body = ctl.text.trim();
    if (body.isEmpty || busy) return;
    final m = ScaffoldMessenger.of(context);
    setState(() => busy = true);
    final err = await texts.reply(widget.phone, body);
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      snack(m, err);
    } else {
      ctl.clear();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: ListenableBuilder(
            listenable: Listenable.merge([texts, crm]),
            builder: (context, _) {
              final t = texts.threadFor(widget.phone);
              final msgs = t?.msgs ?? const <Msg>[];
              final c = t?.customer ??
                  crm.customers.values
                      .where((x) => x.telDigits.isNotEmpty && e164(x.phone) == e164(widget.phone))
                      .firstOrNull;
              // Seen: mark their texts read, once per new one.
              if (t != null && t.unread > 0 && _marked != msgs.length) {
                _marked = msgs.length;
                texts.markRead(t);
              }
              final optedOut = c != null && !c.smsOk;
              return Column(children: [
                PageBar(
                  c?.name ?? prettyPhone(widget.phone),
                  action: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: 'Call',
                      onPressed: e164(widget.phone).isEmpty ? null : () => softphone.call(widget.phone),
                      icon: const Icon(Icons.call_rounded, color: Color(0xFF0A7C66)),
                    ),
                    if (c != null)
                      IconButton(
                        tooltip: 'Open customer',
                        onPressed: () => Navigator.of(context)
                            .push(MaterialPageRoute<void>(builder: (_) => CustomerScreen(id: c.id))),
                        icon: const Icon(Icons.person_outline_rounded, color: C.blue),
                      ),
                  ]),
                ),
                if (c != null)
                  Text(prettyPhone(widget.phone), style: const TextStyle(color: C.muted, fontSize: 13)),
                Expanded(
                  child: msgs.isEmpty
                      ? ListView(children: const [EmptyState('No texts or calls with this number yet.')])
                      : ListView.builder(
                          reverse: true,
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                          itemCount: msgs.length,
                          itemBuilder: (_, i) => _bubble(msgs[msgs.length - 1 - i]),
                        ),
                ),
                if (optedOut)
                  const Padding(
                    padding: EdgeInsets.all(14),
                    child: Text('They opted out of texts (replied STOP). Call or email instead.',
                        style: TextStyle(color: C.red)),
                  )
                else
                  Container(
                    padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
                    decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
                    child: Row(children: [
                      Expanded(
                        child: TextField(
                          controller: ctl,
                          minLines: 1,
                          maxLines: 5,
                          maxLength: 600,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: const InputDecoration(hintText: 'Text from the company number', counterText: ''),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton.filled(
                        onPressed: busy ? null : _send,
                        style: IconButton.styleFrom(backgroundColor: C.blue),
                        icon: busy
                            ? const SizedBox(
                                width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : const Icon(Icons.send_rounded, color: Colors.white),
                      ),
                    ]),
                  ),
              ]);
            },
          ),
        ),
      );

  Widget _bubble(Msg m) => m.isCall ? CallTile(m, inThread: true) : Align(
        alignment: m.incoming ? Alignment.centerLeft : Alignment.centerRight,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          decoration: BoxDecoration(
            color: m.incoming ? C.field : C.blue,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: m.incoming ? CrossAxisAlignment.start : CrossAxisAlignment.end,
            children: [
              SelectableText(m.body,
                  style: TextStyle(color: m.incoming ? C.ink : Colors.white, fontSize: 15, height: 1.35)),
              const SizedBox(height: 3),
              Text(
                ['SMS', if (!m.incoming && m.byName.isNotEmpty) m.byName, _when(m.at!)].join(' · '),
                style: TextStyle(fontSize: 11, color: m.incoming ? C.muted : Colors.white70),
              ),
            ],
          ),
        ),
      );
}

/// Every email Porchlight sent one address, newest at the bottom, and a box
/// to send another. Their replies land in the company mailbox, not here.
class EmailThreadScreen extends StatefulWidget {
  final String email;
  const EmailThreadScreen({super.key, required this.email});
  @override
  State<EmailThreadScreen> createState() => _EmailThreadScreenState();
}

class _EmailThreadScreenState extends State<EmailThreadScreen> {
  final subjectC = TextEditingController(), bodyC = TextEditingController();
  bool busy = false;
  int _marked = -1;

  @override
  void dispose() {
    subjectC.dispose();
    bodyC.dispose();
    super.dispose();
  }

  Future<void> _send(String customerId) async {
    final subject = subjectC.text.trim(), body = bodyC.text.trim();
    final m = ScaffoldMessenger.of(context);
    if (subject.isEmpty || body.isEmpty) return snack(m, 'Add a subject and a message.');
    if (busy) return;
    setState(() => busy = true);
    final err = await texts.email(customerId, subject, body);
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      snack(m, err);
    } else {
      bodyC.clear();
      snack(m, 'Sent.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: ListenableBuilder(
            listenable: Listenable.merge([texts, crm]),
            builder: (context, _) {
              final t = texts.threadForEmail(widget.email);
              final msgs = t?.msgs ?? const <Msg>[];
              final c = t?.customer ??
                  crm.customers.values.where((x) => x.email.toLowerCase() == widget.email.toLowerCase()).firstOrNull;
              // Seen: mark their emails read, once per new one.
              if (t != null && t.unread > 0 && _marked != msgs.length) {
                _marked = msgs.length;
                texts.markRead(t);
              }
              if (subjectC.text.isEmpty && msgs.isNotEmpty) {
                final s = msgs.last.subject;
                subjectC.text = s.toLowerCase().startsWith('re:') ? s : 'Re: $s';
              }
              return Column(children: [
                PageBar(
                  c?.name ?? widget.email,
                  action: c == null
                      ? null
                      : IconButton(
                          tooltip: 'Open customer',
                          onPressed: () => Navigator.of(context)
                              .push(MaterialPageRoute<void>(builder: (_) => CustomerScreen(id: c.id))),
                          icon: const Icon(Icons.person_outline_rounded, color: C.blue),
                        ),
                ),
                if (c != null) Text(widget.email, style: const TextStyle(color: C.muted, fontSize: 13)),
                Expanded(
                  child: msgs.isEmpty
                      ? ListView(children: const [EmptyState('No emails with this address yet.')])
                      : ListView.builder(
                          reverse: true,
                          padding: const EdgeInsets.all(12),
                          itemCount: msgs.length,
                          itemBuilder: (_, i) => _card(msgs[msgs.length - 1 - i]),
                        ),
                ),
                if (c != null)
                  Container(
                    padding: const EdgeInsets.fromLTRB(12, 6, 8, 10),
                    decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
                    child: Column(children: [
                      TextField(
                        controller: subjectC,
                        maxLength: 200,
                        decoration: const InputDecoration(hintText: 'Subject', counterText: '', isDense: true),
                      ),
                      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Expanded(
                          child: TextField(
                            controller: bodyC,
                            minLines: 2,
                            maxLines: 8,
                            maxLength: 20000,
                            textCapitalization: TextCapitalization.sentences,
                            decoration: const InputDecoration(hintText: 'Email from the company address', counterText: ''),
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton.filled(
                          onPressed: busy ? null : () => _send(c.id),
                          style: IconButton.styleFrom(backgroundColor: C.blue),
                          icon: busy
                              ? const SizedBox(
                                  width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Icon(Icons.send_rounded, color: Colors.white),
                        ),
                      ]),
                    ]),
                  ),
              ]);
            },
          ),
        ),
      );

  Widget _card(Msg m) => Container(
        margin: EdgeInsets.fromLTRB(m.incoming ? 0 : 36, 5, m.incoming ? 36 : 0, 5),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: m.incoming ? C.field : C.blue2,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(m.subject.isEmpty ? '(no subject)' : m.subject,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
            ),
            Text(DateFormat(m.at!.year == DateTime.now().year ? 'MMM d, h:mm a' : 'MMM d, y').format(m.at!),
                style: const TextStyle(fontSize: 11.5, color: C.muted)),
          ]),
          Text(
              m.incoming
                  ? 'From ${m.byName.isEmpty ? m.email : m.byName}'
                  : (m.byName == 'Gmail' ? 'Sent from Gmail' : 'Sent by ${m.byName.isEmpty ? 'Porchlight' : m.byName}'),
              style: const TextStyle(fontSize: 12, color: C.ink2)),
          const SizedBox(height: 6),
          SelectableText(m.body, style: const TextStyle(fontSize: 14.5, height: 1.4)),
        ]),
      );
}
