import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../team.dart';
import '../theme.dart';
import '../ui/enter_to_send.dart';
import '../ui/polish.dart';
import '../ui/shrink.dart';
import '../utils.dart';
import '../ai_consent.dart';

// Ask Claude: a chat bubble in the corner of every screen, for managers.
// Claude looks things up across Porchlight (schedule, customers, pipeline,
// timesheets, inventory, tools, price list) with the manager's own view.
// Anything that would change something comes back as a proposal with a
// checkbox; nothing happens until they tap Approve. Backend:
// functions/assistant.js (askClaude), using the connector's tools (mcp.js).

class AskTurn {
  final bool mine;
  final String text;
  final List<ShrunkPhoto> photos;
  final List<AskProposal> proposals;
  final List<String> looked;
  bool applying = false, applied = false, dismissed = false;
  AskTurn.me(this.text, this.photos)
      : mine = true,
        proposals = const [],
        looked = const [];
  AskTurn.claude(this.text, this.proposals, this.looked)
      : mine = false,
        photos = const [];

  /// What Claude gets back next time: its words and what happened to its proposals.
  String get history {
    if (mine) return [text, if (photos.isNotEmpty) '(${photos.length} picture${photos.length == 1 ? '' : 's'} attached)'].where((x) => x.isNotEmpty).join('\n');
    if (proposals.isEmpty) return text;
    final lines = [
      for (final p in proposals)
        '- ${p.label}: ${p.done ? 'approved and done' : p.result != null ? 'failed (${p.result})' : applied || dismissed ? 'not approved' : 'waiting for approval'}',
    ];
    return '$text\n\nProposed:\n${lines.join('\n')}';
  }
}

class AskProposal {
  final Map<String, dynamic> raw;
  bool picked = true;
  String? result; // '' done, else why it failed
  AskProposal(this.raw);
  String get label => raw['label'] as String? ?? '';
  bool get done => result == '';
}

class AskClaude extends ChangeNotifier {
  AskClaude._();
  static final instance = AskClaude._();

  final List<AskTurn> turns = [];
  bool thinking = false, open = false;
  String? error;

  HttpsCallable get _fn => FirebaseFunctions.instance.httpsCallable('askClaude', options: HttpsCallableOptions(timeout: const Duration(seconds: 300)));

  void clear() {
    turns.clear();
    error = null;
    notifyListeners();
  }

  void setOpen(bool v) {
    open = v;
    notifyListeners();
  }

  List<Map<String, dynamic>> _payload() {
    final recent = turns.length > 24 ? turns.sublist(turns.length - 24) : turns;
    var room = 8;
    final pics = <AskTurn, List<ShrunkPhoto>>{};
    for (final t in recent.reversed) {
      if (!t.mine || t.photos.isEmpty || room <= 0) continue;
      pics[t] = t.photos.take(room).toList();
      room -= pics[t]!.length;
    }
    return [
      for (final t in recent)
        {
          'role': t.mine ? 'user' : 'assistant',
          'text': t.history,
          if (pics[t] != null) 'images': [for (final p in pics[t]!) {'type': p.contentType, 'data': base64Encode(p.bytes)}],
        },
    ];
  }

  Future<void> ask(String text, List<ShrunkPhoto> photos) async {
    if (team.orgId == null || thinking) return;
    turns.add(AskTurn.me(text, photos));
    thinking = true;
    error = null;
    notifyListeners();
    try {
      final r = await _fn.call<Map<String, dynamic>>({'org': team.orgId, 'op': 'ask', 'messages': _payload()});
      final d = Map<String, dynamic>.from(r.data);
      turns.add(AskTurn.claude(
        d['reply'] as String? ?? '',
        [for (final p in (d['proposals'] as List? ?? const [])) AskProposal(Map<String, dynamic>.from(p as Map))],
        [for (final x in (d['looked'] as List? ?? const [])) '$x'],
      ));
    } on FirebaseFunctionsException catch (e) {
      error = e.message ?? 'Claude did not answer. Try again.';
    } catch (e) {
      debugPrint('Porchlight: askClaude failed $e');
      error = 'Claude did not answer. Check your connection.';
    } finally {
      thinking = false;
      notifyListeners();
    }
  }

  Future<String> approve(AskTurn t) async {
    final go = t.proposals.where((p) => p.picked && !p.done).toList();
    if (go.isEmpty || t.applying || team.orgId == null) return 'Nothing ticked.';
    t.applying = true;
    notifyListeners();
    try {
      final r = await _fn.call<Map<String, dynamic>>({'org': team.orgId, 'op': 'apply', 'proposals': [for (final p in go) p.raw]});
      final res = (r.data['results'] as List? ?? const []);
      for (var i = 0; i < go.length && i < res.length; i++) {
        final x = Map<String, dynamic>.from(res[i] as Map);
        go[i].result = x['ok'] == true ? '' : (x['error'] as String? ?? 'Did not go through.');
      }
      t.applied = true;
      final done = go.where((p) => p.done).length;
      return done == go.length ? 'Done.' : '$done of ${go.length} went through.';
    } on FirebaseFunctionsException catch (e) {
      return e.message ?? 'That did not go through.';
    } catch (_) {
      return 'That did not go through. Check your connection.';
    } finally {
      t.applying = false;
      notifyListeners();
    }
  }

  void dismiss(AskTurn t) {
    t.dismissed = true;
    notifyListeners();
  }

  void toggle(AskProposal p, bool v) {
    p.picked = v;
    notifyListeners();
  }
}

final askClaude = AskClaude.instance;

/// The round button in the corner. Managers only; hidden while the chat is open.
class ClaudeBubble extends StatelessWidget {
  const ClaudeBubble({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([team, askClaude]),
        builder: (context, _) {
          if (!team.isManager || team.orgId == null || askClaude.open) return const SizedBox.shrink();
          return Semantics(
            button: true,
            label: 'Ask Claude',
            child: Material(
              color: C.blue,
              shape: const CircleBorder(),
              elevation: 6,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => openAskClaude(context),
                child: SizedBox(
                  width: 56,
                  height: 56,
                  child: Stack(alignment: Alignment.center, children: [
                    const Icon(Icons.auto_awesome_rounded, color: Colors.white, size: 26),
                    if (askClaude.thinking)
                      const SizedBox(width: 50, height: 50, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
                  ]),
                ),
              ),
            ),
          );
        },
      );
}

/// Phones: a tall sheet. Computers: a panel on the right, like a chat widget.
Future<void> openAskClaude(BuildContext context) async {
  askClaude.setOpen(true);
  final wide = MediaQuery.sizeOf(context).width >= 900;
  try {
    if (wide) {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Close Ask Claude',
        barrierColor: Colors.black12,
        pageBuilder: (ctx, _, __) => Align(
          alignment: Alignment.bottomRight,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Material(
              elevation: 12,
              borderRadius: BorderRadius.circular(18),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(width: 440, height: (MediaQuery.sizeOf(ctx).height - 32).clamp(420, 760).toDouble(), child: const AskClaudeChat()),
            ),
          ),
        ),
      );
    } else {
      await showSheet<void>(context, (ctx) => SizedBox(height: MediaQuery.sizeOf(ctx).height * 0.86, child: const AskClaudeChat()));
    }
  } finally {
    askClaude.setOpen(false);
  }
}

class AskClaudeChat extends StatefulWidget {
  const AskClaudeChat({super.key});
  @override
  State<AskClaudeChat> createState() => _AskClaudeChatState();
}

class _AskClaudeChatState extends State<AskClaudeChat> {
  final text = TextEditingController();
  final scroll = ScrollController();
  final List<ShrunkPhoto> photos = [];
  final speech = SpeechToText();
  bool speechReady = false, listening = false, shrinking = false;
  String _before = '';

  static const examples = [
    'How many hours did everyone work the last 60 days?',
    "What's on the schedule this week?",
    'Which quotes are waiting on an answer?',
    "What's running low in inventory?",
    "Who has the ladder?",
  ];

  @override
  void initState() {
    super.initState();
    askClaude.addListener(_toBottom);
  }

  @override
  void dispose() {
    askClaude.removeListener(_toBottom);
    speech.cancel();
    text.dispose();
    scroll.dispose();
    super.dispose();
  }

  void _toBottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scroll.hasClients) scroll.animateTo(scroll.position.maxScrollExtent, duration: motion(context, 250), curve: Curves.easeOut);
      });

  Future<void> _mic() async {
    final m = ScaffoldMessenger.of(context);
    if (listening) {
      await speech.stop();
      if (mounted) setState(() => listening = false);
      return;
    }
    if (!speechReady) {
      try {
        speechReady = await speech.initialize(
          onStatus: (s) {
            if ((s == 'done' || s == 'notListening') && mounted) setState(() => listening = false);
          },
          onError: (_) {
            if (mounted) setState(() => listening = false);
          },
        );
      } catch (_) {
        speechReady = false;
      }
      if (!speechReady) {
        return snack(m, kIsWeb ? 'This browser can\'t do voice. Try Chrome, Edge or Safari, or type it.' : 'Allow the microphone for Porchlight in Settings to talk to Claude.');
      }
    }
    _before = text.text.trim();
    setState(() => listening = true);
    await speech.listen(
      onResult: (r) {
        text.text = [if (_before.isNotEmpty) _before, r.recognizedWords].join(' ');
        text.selection = TextSelection.collapsed(offset: text.text.length);
      },
      listenOptions: SpeechListenOptions(partialResults: true, listenMode: ListenMode.dictation, cancelOnError: true, listenFor: const Duration(minutes: 2), pauseFor: const Duration(seconds: 6)),
    );
  }

  Future<void> _attach() async {
    final m = ScaffoldMessenger.of(context);
    final room = 4 - photos.length;
    if (room <= 0) return snack(m, 'Up to 4 pictures at a time.');
    List<XFile> files;
    try {
      files = await ImagePicker().pickMultiImage(maxWidth: 2600, maxHeight: 2600, imageQuality: 90, limit: room);
    } catch (_) {
      return snack(m, 'Could not open your photos.');
    }
    if (files.isEmpty) return;
    setState(() => shrinking = true);
    try {
      for (final f in files.take(room)) {
        final s = await shrinkPhoto(await f.readAsBytes(), maxSide: PhotoSize.document, fallbackType: f.mimeType ?? 'image/jpeg');
        if (const ['image/jpeg', 'image/png', 'image/webp', 'image/gif'].contains(s.contentType)) photos.add(s);
      }
    } finally {
      if (mounted) setState(() => shrinking = false);
    }
  }

  Future<void> _send() async {
    if (listening) {
      await speech.stop();
      setState(() => listening = false);
    }
    final t = text.text.trim();
    if ((t.isEmpty && photos.isEmpty) || askClaude.thinking || shrinking) return;
    if (!mounted || !await ensureAiConsent(context) || !mounted) return;
    final pics = List.of(photos);
    text.clear();
    setState(photos.clear);
    await askClaude.ask(t.isEmpty ? 'What do you see here?' : t, pics);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: askClaude,
        builder: (context, _) {
          final turns = askClaude.turns;
          return Column(children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 6, 10),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
              child: Row(children: [
                const Icon(Icons.auto_awesome_rounded, color: C.blue, size: 20),
                const SizedBox(width: 8),
                const Expanded(child: Text('Ask Claude', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
                if (turns.isNotEmpty)
                  TextButton(onPressed: askClaude.thinking ? null : askClaude.clear, child: const Text('New')),
                IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.of(context).maybePop()),
              ]),
            ),
            Expanded(
              child: turns.isEmpty && !askClaude.thinking
                  ? ListView(padding: const EdgeInsets.all(18), children: [
                      const Text('Ask anything about Porchlight: schedule, customers, quotes, hours, inventory, tools.', style: TextStyle(color: C.ink2)),
                      const SizedBox(height: 6),
                      const Text('Claude only looks things up. Anything that would change something (a stock move, a draft quote) waits for you to approve.',
                          style: TextStyle(color: C.ink2, fontSize: 12.5)),
                      const SizedBox(height: 14),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        for (final e in examples) ActionChip(label: Text(e), onPressed: () => setState(() => text.text = e)),
                      ]),
                    ])
                  : ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(12, 10, 12, 10), children: [
                      for (final t in turns) t.mine ? _mine(t) : _AskAnswer(t),
                      if (askClaude.thinking)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 10),
                          child: Row(children: [
                            SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                            SizedBox(width: 10),
                            Text('Claude is looking…', style: TextStyle(color: C.ink2)),
                          ]),
                        ),
                      if (askClaude.error != null)
                        Padding(padding: const EdgeInsets.only(top: 8), child: Text(askClaude.error!, style: const TextStyle(color: C.red, fontWeight: FontWeight.w600))),
                    ]),
            ),
            _composer(),
          ]);
        },
      );

  Widget _mine(AskTurn t) => Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(top: 8, bottom: 4, left: 40),
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(color: C.blue2, borderRadius: BorderRadius.circular(14)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            if (t.photos.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Wrap(spacing: 6, children: [
                  for (final p in t.photos) ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.memory(p.bytes, width: 64, height: 64, fit: BoxFit.cover, cacheWidth: 192)),
                ]),
              ),
            SelectableText(t.text),
          ]),
        ),
      );

  Widget _composer() => SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(6, 6, 8, 8),
          decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (photos.isNotEmpty || shrinking)
              SizedBox(
                height: 64,
                child: ListView(scrollDirection: Axis.horizontal, children: [
                  for (final (i, p) in photos.indexed)
                    Padding(
                      padding: const EdgeInsets.only(right: 6, bottom: 4),
                      child: InkWell(
                        onTap: () => setState(() => photos.removeAt(i)),
                        child: Semantics(
                          button: true,
                          label: 'Remove picture',
                          child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.memory(p.bytes, width: 58, height: 58, fit: BoxFit.cover, cacheWidth: 174)),
                        ),
                      ),
                    ),
                  if (shrinking) const Padding(padding: EdgeInsets.all(18), child: CircularProgressIndicator()),
                ]),
              ),
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              IconButton(tooltip: 'Add a screenshot or photo', onPressed: askClaude.thinking || shrinking ? null : _attach, icon: const Icon(Icons.add_photo_alternate_outlined)),
              Expanded(
                child: EnterToSend(
                  controller: text,
                  onSend: askClaude.thinking || shrinking ? null : _send,
                  child: TextField(
                    controller: text,
                    minLines: 1,
                    maxLines: 5,
                    maxLength: 3000,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(hintText: listening ? 'Listening…' : 'Ask about anything in Porchlight', counterText: '', isDense: true),
                  ),
                ),
              ),
              IconButton(
                tooltip: listening ? 'Stop listening' : 'Talk',
                onPressed: askClaude.thinking ? null : _mic,
                icon: Icon(listening ? Icons.stop_circle_rounded : Icons.mic_none_rounded, color: listening ? C.red : null),
              ),
              IconButton.filled(tooltip: 'Send', onPressed: askClaude.thinking || shrinking ? null : _send, icon: const Icon(Icons.arrow_upward_rounded)),
            ]),
          ]),
        ),
      );
}

class _AskAnswer extends StatelessWidget {
  final AskTurn t;
  const _AskAnswer(this.t);
  @override
  Widget build(BuildContext context) {
    final open = !t.applied && !t.dismissed;
    final ticked = t.proposals.where((p) => p.picked && !p.done).length;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(top: 8, bottom: 4, right: 16),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Plain text; strip any stray markdown emphasis.
          SelectableText(t.text.isEmpty ? '(no answer)' : t.text.replaceAll(RegExp(r'\*\*|__'), '').replaceAll(RegExp(r'^#+\s*', multiLine: true), '')),
          if (t.looked.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Looked at: ${t.looked.join(', ')}', style: const TextStyle(color: C.muted, fontSize: 11.5)),
            ),
          if (t.proposals.isNotEmpty) ...[
            const SizedBox(height: 10),
            const Text('TO APPROVE', style: TextStyle(color: C.ink2, fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: .4)),
            for (final p in t.proposals)
              Row(children: [
                SizedBox(
                  width: 40,
                  height: 40,
                  child: Center(
                    child: p.done
                        ? const Icon(Icons.check_circle_rounded, color: Color(0xFF16A34A))
                        : p.result != null
                            ? const Icon(Icons.error_outline_rounded, color: C.red)
                            : Checkbox(value: p.picked, onChanged: open ? (v) => askClaude.toggle(p, v ?? false) : null),
                  ),
                ),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(p.label, style: const TextStyle(fontWeight: FontWeight.w700)),
                    if (p.result != null && p.result!.isNotEmpty) Text(p.result!, style: const TextStyle(color: C.red, fontSize: 12.5)),
                  ]),
                ),
              ]),
            const SizedBox(height: 6),
            if (open)
              Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton.icon(
                  onPressed: ticked == 0 || t.applying
                      ? null
                      : () async {
                          final m = ScaffoldMessenger.of(context);
                          snack(m, await askClaude.approve(t));
                        },
                  icon: t.applying
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.check_rounded, size: 18),
                  label: Text(ticked == 0 ? 'Tick what to approve' : 'Approve $ticked'),
                ),
                OutlinedButton(onPressed: t.applying ? null : () => askClaude.dismiss(t), child: const Text('Not now')),
              ]),
            if (t.dismissed) const Text('Not approved. Nothing changed.', style: TextStyle(color: C.ink2, fontSize: 12.5)),
          ],
        ]),
      ),
    );
  }
}
