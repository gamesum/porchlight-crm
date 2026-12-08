import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../auth.dart';
import '../crm/quote_photos.dart' show showPhoto;
import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'chat.dart';

String _uid() => Auth.instance.user?.uid ?? '';

/// "3:04 PM" today, "Tue 3:04 PM" this week, else "Oct 3".
String _when(DateTime d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  if (!d.isBefore(today)) return DateFormat('h:mm a').format(d);
  if (d.isAfter(today.subtract(const Duration(days: 6)))) return DateFormat('EEE h:mm a').format(d);
  return DateFormat(d.year == now.year ? 'MMM d' : 'MMM d, y').format(d);
}

String _size(int b) => b >= 1024 * 1024
    ? '${(b / (1024 * 1024)).toStringAsFixed(1)} MB'
    : b >= 1024
        ? '${(b / 1024).round()} KB'
        : '$b B';

void _open(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

// ======================================================================
// The list of chats (a tab on the phone, a page in the sidebar)
// ======================================================================

class ChatsScreen extends StatelessWidget {
  const ChatsScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: ListenableBuilder(
          listenable: Listenable.merge([chats, team]),
          builder: (context, _) {
            final list = chats.list;
            return Column(children: [
              TabHeader('Team chat', actions: [
                PopupMenuButton<String>(
                  icon: Badge(
                    isLabelVisible: chats.openReports > 0,
                    label: Text('${chats.openReports}'),
                    child: const Icon(Icons.more_horiz_rounded, color: C.ink2),
                  ),
                  onSelected: (v) => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => v == 'reports' ? const ChatReportsScreen() : const BlockedScreen(),
                  )),
                  itemBuilder: (_) => [
                    if (team.isManager)
                      PopupMenuItem(
                        value: 'reports',
                        child: Text(chats.openReports > 0 ? 'Reported messages (${chats.openReports})' : 'Reported messages'),
                      ),
                    PopupMenuItem(
                      value: 'blocked',
                      child: Text(chats.blocked.isEmpty ? 'Blocked people' : 'Blocked people (${chats.blocked.length})'),
                    ),
                  ],
                ),
                IconButton(
                  tooltip: 'New chat',
                  onPressed: () => _newChat(context),
                  icon: const Icon(Icons.add_comment_outlined, color: C.blue),
                ),
              ]),
              Expanded(
                child: list.isEmpty
                    ? _empty(context)
                    : ListView.separated(
                        padding: const EdgeInsets.only(bottom: 90),
                        itemCount: list.length,
                        separatorBuilder: (_, __) => const Divider(height: 1, indent: 76, color: C.line),
                        itemBuilder: (_, i) => _ChatRow(chat: list[i]),
                      ),
              ),
            ]);
          },
        ),
        floatingActionButton: FloatingActionButton.extended(
          heroTag: 'newChat',
          onPressed: () => _newChat(context),
          backgroundColor: C.blue,
          foregroundColor: Colors.white,
          icon: const Icon(Icons.add_rounded),
          label: const Text('New chat', style: TextStyle(fontWeight: FontWeight.w700)),
        ),
      );

  Widget _empty(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 64,
              height: 64,
              decoration: const BoxDecoration(color: C.blue2, shape: BoxShape.circle),
              child: const Icon(Icons.forum_outlined, color: C.blue, size: 30),
            ),
            const SizedBox(height: 14),
            const Text('No chats yet', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            const Text(
              'Post announcements, meetings, what is coming up and extra jobs where the whole team sees them. '
              'Or start a chat with just a few people.',
              textAlign: TextAlign.center,
              style: TextStyle(color: C.ink2, height: 1.35),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: () => _startTeamChat(context),
              icon: const Icon(Icons.groups_outlined),
              label: const Text('Start a whole-team chat'),
            ),
          ]),
        ),
      );

  Future<void> _startTeamChat(BuildContext context) async {
    final m = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final (id, err) = await chats.create(
        name: team.orgName == null ? 'Everyone' : '${team.orgName} team', about: 'Everyone on the team', everyone: true);
    if (err != null) return snack(m, err);
    nav.push(MaterialPageRoute<void>(builder: (_) => ChatThreadScreen(chatId: id!)));
  }

  Future<void> _newChat(BuildContext context) async {
    final nav = Navigator.of(context);
    final id = await nav.push(MaterialPageRoute<String>(builder: (_) => const ChatEditScreen()));
    if (id != null) nav.push(MaterialPageRoute<void>(builder: (_) => ChatThreadScreen(chatId: id)));
  }
}

class _ChatRow extends StatelessWidget {
  final Chat chat;
  const _ChatRow({required this.chat});

  @override
  Widget build(BuildContext context) {
    final c = chat;
    final unread = chats.unread(c);
    final mute = chats.muted.contains(c.id);
    final hidden = chats.isBlocked(c.lastBy);
    final last = c.lastAt == null
        ? (c.about.isNotEmpty ? c.about : 'No messages yet')
        : hidden
            ? 'Message from someone you blocked'
            : '${c.lastBy == _uid() ? 'You' : c.lastName.split(' ').first}: ${c.lastText}';
    return InkWell(
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ChatThreadScreen(chatId: c.id))),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(color: c.everyone ? C.blue2 : const Color(0xFFEFF7EA), shape: BoxShape.circle),
            child: Icon(c.everyone ? Icons.groups_rounded : Icons.forum_rounded,
                color: c.everyone ? C.blue : const Color(0xFF4E8A2A), size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text(c.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 16, fontWeight: unread ? FontWeight.w800 : FontWeight.w600)),
                ),
                if (mute) const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.notifications_off_outlined, size: 16, color: C.muted)),
                if (c.lastAt != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(_when(c.lastAt!),
                        style: TextStyle(fontSize: 12.5, color: unread ? C.blue : C.muted, fontWeight: FontWeight.w600)),
                  ),
              ]),
              const SizedBox(height: 3),
              Row(children: [
                Expanded(
                  child: Text(last,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, color: unread ? C.ink : C.ink2, fontWeight: unread ? FontWeight.w600 : FontWeight.w400)),
                ),
                if (unread)
                  Container(
                    margin: const EdgeInsets.only(left: 8),
                    width: 10,
                    height: 10,
                    decoration: const BoxDecoration(color: C.blue, shape: BoxShape.circle),
                  ),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

// ======================================================================
// Start or change a chat
// ======================================================================

class ChatEditScreen extends StatefulWidget {
  final Chat? chat;
  const ChatEditScreen({super.key, this.chat});
  @override
  State<ChatEditScreen> createState() => _ChatEditScreenState();
}

class _ChatEditScreenState extends State<ChatEditScreen> {
  late final nameC = TextEditingController(text: widget.chat?.name ?? '');
  late final aboutC = TextEditingController(text: widget.chat?.about ?? '');
  late bool everyone = widget.chat?.everyone ?? false;
  late final picked = <String>{...?widget.chat?.members};
  bool busy = false;

  @override
  void dispose() {
    nameC.dispose();
    aboutC.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final m = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    setState(() => busy = true);
    final c = widget.chat;
    String? err, id;
    if (c == null) {
      (id, err) = await chats.create(name: nameC.text, about: aboutC.text, everyone: everyone, members: picked.toList());
    } else {
      err = await chats.update(c, name: nameC.text, about: aboutC.text, everyone: everyone, members: picked.toList());
      id = c.id;
    }
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) return snack(m, err);
    nav.pop(id);
  }

  @override
  Widget build(BuildContext context) {
    final me = _uid();
    final people = team.roster.where((p) => p.active && p.uid != me).toList();
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(widget.chat == null ? 'New chat' : 'Edit chat'),
        actions: [
          TextButton(
            onPressed: busy ? null : _save,
            child: Text(widget.chat == null ? 'Start' : 'Save',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: C.blue)),
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 40), children: [
        const FieldLabel('Name'),
        TextField(
          controller: nameC,
          maxLength: 60,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'e.g. Setters, Install crew, Saturday blitz', counterText: ''),
        ),
        const SizedBox(height: 14),
        const FieldLabel('What it is for (optional)'),
        TextField(
          controller: aboutC,
          maxLength: 300,
          maxLines: 2,
          minLines: 1,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Shown under the name', counterText: ''),
        ),
        const SizedBox(height: 14),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: everyone,
          onChanged: (v) => setState(() => everyone = v),
          title: const Text('Whole team', style: TextStyle(fontWeight: FontWeight.w600)),
          subtitle: const Text('Everyone on the team is in it, including people who join later.'),
        ),
        if (!everyone) ...[
          const SizedBox(height: 6),
          Row(children: [
            Expanded(child: FieldLabel('People (${picked.where((u) => u != me).length})')),
            TextButton(
              onPressed: () => setState(() => picked.length > people.length / 2
                  ? picked.removeWhere((u) => u != me)
                  : picked.addAll(people.map((p) => p.uid))),
              child: Text(picked.length > people.length / 2 ? 'Clear' : 'Pick all'),
            ),
          ]),
          if (people.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('Nobody else is on the team yet.', style: TextStyle(color: C.muted)),
            ),
          for (final p in people)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: picked.contains(p.uid),
              onChanged: (v) => setState(() => v == true ? picked.add(p.uid) : picked.remove(p.uid)),
              secondary: Avatar(name: p.name, url: p.photoUrl, size: 36),
              title: Text(p.name),
              subtitle: Text(p.rolesLabel),
            ),
        ],
      ]),
    );
  }
}

// ======================================================================
// One chat
// ======================================================================

class ChatThreadScreen extends StatefulWidget {
  final String chatId;
  const ChatThreadScreen({super.key, required this.chatId});
  @override
  State<ChatThreadScreen> createState() => _ChatThreadScreenState();
}

class _ChatThreadScreenState extends State<ChatThreadScreen> {
  final textC = TextEditingController();
  final focus = FocusNode();
  late final Stream<List<Post>> _posts = chats.posts(widget.chatId);
  PostTag tag = PostTag.none;

  /// Attachments uploaded and waiting to go with the next message.
  final files = <ChatFile>[];
  int uploading = 0;
  bool sending = false;

  /// Blocked people's messages tapped open on purpose.
  final shown = <String>{};
  DateTime? _seen;

  @override
  void initState() {
    super.initState();
    chats.openChatId = widget.chatId;
  }

  @override
  void dispose() {
    if (chats.openChatId == widget.chatId) chats.openChatId = null;
    textC.dispose();
    focus.dispose();
    super.dispose();
  }

  Chat? get chat => chats.byId(widget.chatId);

  /// Keeps the chat marked read while it is open.
  void _seenUpTo(List<Post> posts) {
    final c = chat;
    if (c == null || posts.isEmpty) return;
    final newest = posts.first.at;
    if (_seen != null && !newest.isAfter(_seen!)) return;
    _seen = newest;
    WidgetsBinding.instance.addPostFrameCallback((_) => chats.markRead(c));
  }

  Future<void> _send() async {
    final c = chat;
    if (c == null || sending || uploading > 0) return;
    final text = textC.text;
    if (text.trim().isEmpty && files.isEmpty) return;
    final m = ScaffoldMessenger.of(context);
    setState(() => sending = true);
    final err = await chats.send(c, text: text, tag: tag, files: List.of(files));
    if (!mounted) return;
    setState(() => sending = false);
    if (err != null) return snack(m, err);
    textC.clear();
    setState(() {
      files.clear();
      tag = PostTag.none;
    });
  }

  // ---------- attachments ----------

  static const _imageExt = {'jpg', 'jpeg', 'png', 'webp', 'heic', 'heif', 'gif'};

  static String _mime(String name) {
    final ext = name.split('.').last.toLowerCase();
    return switch (ext) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'heic' || 'heif' => 'image/heic',
      'pdf' => 'application/pdf',
      'doc' => 'application/msword',
      'docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'xls' => 'application/vnd.ms-excel',
      'xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      'ppt' => 'application/vnd.ms-powerpoint',
      'pptx' => 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      'csv' => 'text/csv',
      'txt' => 'text/plain',
      'mp4' => 'video/mp4',
      'mov' => 'video/quicktime',
      'zip' => 'application/zip',
      _ => 'application/octet-stream',
    };
  }

  Future<void> _add(Uint8List bytes, String name, {String? kind}) async {
    final c = chat;
    if (c == null) return;
    final m = ScaffoldMessenger.of(context);
    final ext = name.split('.').last.toLowerCase();
    final k = kind ?? (ext == 'gif' ? 'gif' : (_imageExt.contains(ext) ? 'image' : 'file'));
    setState(() => uploading++);
    try {
      final f = await chats.upload(c, bytes, name: name, mime: _mime(name), kind: k);
      if (mounted) setState(() => files.add(f));
    } catch (e) {
      snack(m, '$e');
    } finally {
      if (mounted) setState(() => uploading--);
    }
  }

  Future<void> _photos({bool camera = false}) async {
    final m = ScaffoldMessenger.of(context);
    try {
      final picker = ImagePicker();
      final shot = camera
          ? await picker.pickImage(source: ImageSource.camera, maxWidth: 2000, maxHeight: 2000, imageQuality: 85)
          : null;
      final list = camera
          ? [if (shot != null) shot]
          : await picker.pickMultiImage(maxWidth: 2000, maxHeight: 2000, imageQuality: 85, limit: 10);
      for (final x in list) {
        await _add(await x.readAsBytes(), x.name.contains('.') ? x.name : '${x.name}.jpg', kind: 'image');
      }
    } catch (e) {
      debugPrint('Porchlight: chat photo pick failed $e');
      snack(m, camera ? 'Could not open the camera.' : 'Could not open your photos.');
    }
  }

  /// Any file, untouched (a GIF from the phone stays animated).
  Future<void> _file({bool gifOnly = false}) async {
    final m = ScaffoldMessenger.of(context);
    try {
      final r = await FilePicker.pickFiles(
        allowMultiple: !gifOnly,
        withData: true,
        type: gifOnly ? FileType.custom : FileType.any,
        allowedExtensions: gifOnly ? const ['gif'] : null,
      );
      for (final f in r?.files ?? const <PlatformFile>[]) {
        final b = f.bytes;
        if (b != null) await _add(b, f.name);
      }
    } catch (e) {
      debugPrint('Porchlight: chat file pick failed $e');
      snack(m, 'Could not open your files.');
    }
  }

  Future<void> _gif() async {
    final g = await showSheet<Object>(context, (ctx) => const _GifSheet());
    if (!mounted) return;
    if (g is Gif) {
      setState(() => files.add(ChatFile(url: g.url, name: 'GIF', kind: 'gif', mime: 'image/gif')));
    } else if (g == 'phone') {
      await _file(gifOnly: true);
    }
  }

  void _attach() => showSheet<void>(
        context,
        (ctx) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              grabHandle(),
              ListTile(
                leading: const Icon(Icons.gif_box_outlined, color: C.blue),
                title: const Text('GIF'),
                onTap: () {
                  Navigator.pop(ctx);
                  _gif();
                },
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined, color: C.blue),
                title: const Text('Photos'),
                onTap: () {
                  Navigator.pop(ctx);
                  _photos();
                },
              ),
              if (!kIsWeb)
                ListTile(
                  leading: const Icon(Icons.photo_camera_outlined, color: C.blue),
                  title: const Text('Camera'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _photos(camera: true);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.attach_file_rounded, color: C.blue),
                title: const Text('File'),
                subtitle: const Text('PDFs, documents, spreadsheets, videos. Up to 25 MB.'),
                onTap: () {
                  Navigator.pop(ctx);
                  _file();
                },
              ),
            ]),
          ),
        ),
      );

  void _pickTag() => showSheet<void>(
        context,
        (ctx) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              grabHandle(),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text('What is this about?', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              ),
              for (final t in PostTag.values)
                ListTile(
                  leading: Icon(t.icon, color: t.color),
                  title: Text(t.label),
                  trailing: t == tag ? const Icon(Icons.check_rounded, color: C.blue) : null,
                  onTap: () {
                    Navigator.pop(ctx);
                    setState(() => tag = t);
                  },
                ),
            ]),
          ),
        ),
      );

  // ---------- message actions ----------

  void _actions(Chat c, Post p) {
    final mine = p.uid == _uid();
    final m = ScaffoldMessenger.of(context);
    showSheet<void>(
      context,
      (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            grabHandle(),
            if (p.text.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('Copy text'),
                onTap: () {
                  Navigator.pop(ctx);
                  Clipboard.setData(ClipboardData(text: p.text));
                  snack(m, 'Copied.');
                },
              ),
            if (mine || chats.runs(c))
              ListTile(
                leading: Icon(p.pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded),
                title: Text(p.pinned ? 'Unpin' : 'Pin to the top'),
                onTap: () async {
                  Navigator.pop(ctx);
                  final err = await chats.pin(c, p, !p.pinned);
                  if (err != null) snack(m, err);
                },
              ),
            if (mine || chats.runs(c))
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded, color: C.red),
                title: const Text('Delete message', style: TextStyle(color: C.red)),
                onTap: () async {
                  Navigator.pop(ctx);
                  final err = await chats.deletePost(c, p);
                  snack(m, err ?? 'Deleted.');
                },
              ),
            if (!mine) ...[
              ListTile(
                leading: const Icon(Icons.flag_outlined, color: C.red),
                title: const Text('Report message'),
                subtitle: const Text('Your managers see it and decide what to do'),
                onTap: () {
                  Navigator.pop(ctx);
                  _report(c, p);
                },
              ),
              ListTile(
                leading: const Icon(Icons.block_rounded, color: C.red),
                title: Text(chats.isBlocked(p.uid) ? 'Unblock ${p.name}' : 'Block ${p.name}'),
                subtitle: chats.isBlocked(p.uid) ? null : const Text('Hide their messages and stop their notifications'),
                onTap: () async {
                  Navigator.pop(ctx);
                  if (chats.isBlocked(p.uid)) {
                    final err = await chats.unblock(p.uid);
                    snack(m, err ?? 'Unblocked ${p.name}.');
                  } else {
                    _block(p.uid, p.name);
                  }
                },
              ),
            ],
          ]),
        ),
      ),
    );
  }

  Future<void> _report(Chat c, Post p) async {
    final m = ScaffoldMessenger.of(context);
    final reason = await showSheet<String>(
      context,
      (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            grabHandle(),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text('Why are you reporting it?', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            ),
            for (final r in reportReasons) ListTile(title: Text(r), onTap: () => Navigator.pop(ctx, r)),
          ]),
        ),
      ),
    );
    if (reason == null || !mounted) return;
    final err = await chats.report(c, p, reason);
    if (err != null) return snack(m, err);
    if (!mounted) return;
    // Offer the block right away: most people who report want them gone.
    final block = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reported'),
        content: Text('Thanks. Your managers will look at it. Do you also want to block ${p.name}? '
            'You will stop seeing their messages.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Block ${p.name.split(' ').first}')),
        ],
      ),
    );
    if (block == true) await _block(p.uid, p.name, ask: false);
  }

  Future<void> _block(String uid, String name, {bool ask = true}) async {
    final m = ScaffoldMessenger.of(context);
    if (ask) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Block $name?'),
          content: const Text('Their messages are hidden for you in every chat and you get no notifications from them. '
              'They are not told. Unblock them any time from Team chat > ... > Blocked people.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Block', style: TextStyle(color: C.red))),
          ],
        ),
      );
      if (ok != true) return;
    }
    final err = await chats.block(uid, name);
    snack(m, err ?? 'Blocked $name.');
  }

  void _showPinned(Chat c, List<Post> pinned) => showSheet<void>(
        context,
        (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 10),
            grabHandle(),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: Text('Pinned', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                children: [
                  for (final p in pinned)
                    _PostTile(post: p, head: true, onLongPress: () => _actions(c, p)),
                ],
              ),
            ),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: chats,
        builder: (context, _) {
          final c = chat;
          if (c == null) {
            return Scaffold(
              appBar: AppBar(),
              body: const Center(child: Text('This chat is gone, or you are no longer in it.', style: TextStyle(color: C.muted))),
            );
          }
          return Scaffold(
            backgroundColor: Colors.white,
            appBar: AppBar(
              titleSpacing: 0,
              title: InkWell(
                onTap: () => _info(c),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  Text(c.everyone ? 'Whole team · ${c.people.length}' : '${c.people.length} people',
                      style: const TextStyle(fontSize: 12.5, color: C.ink2)),
                ]),
              ),
              actions: [
                if (chats.muted.contains(c.id)) const Icon(Icons.notifications_off_outlined, size: 20, color: C.muted),
                IconButton(onPressed: () => _info(c), icon: const Icon(Icons.info_outline_rounded)),
              ],
            ),
            body: Column(children: [
              Expanded(
                child: StreamBuilder<List<Post>>(
                  stream: _posts,
                  builder: (context, snap) {
                    final posts = snap.data ?? const <Post>[];
                    _seenUpTo(posts);
                    if (!snap.hasData) return const Center(child: CircularProgressIndicator(strokeWidth: 2.4));
                    final pinned = posts.where((p) => p.pinned && !chats.isBlocked(p.uid)).toList();
                    return Column(children: [
                      if (pinned.isNotEmpty)
                        Material(
                          color: const Color(0xFFFFF7E8),
                          child: InkWell(
                            onTap: () => _showPinned(c, pinned),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                              child: Row(children: [
                                const Icon(Icons.push_pin_rounded, size: 18, color: Color(0xFFB7791F)),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    pinned.first.text.isNotEmpty ? pinned.first.text : 'Pinned attachment',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                ),
                                if (pinned.length > 1)
                                  Text('+${pinned.length - 1} more', style: const TextStyle(fontSize: 13, color: C.ink2)),
                              ]),
                            ),
                          ),
                        ),
                      Expanded(
                        child: posts.isEmpty
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(28),
                                  child: Text(
                                    c.about.isNotEmpty ? '${c.about}\n\nSay something to get it going.' : 'Say something to get it going.',
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(color: C.muted, height: 1.4),
                                  ),
                                ),
                              )
                            : ListView.builder(
                                reverse: true,
                                padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                                itemCount: posts.length,
                                itemBuilder: (_, i) {
                                  final p = posts[i];
                                  final older = i + 1 < posts.length ? posts[i + 1] : null;
                                  // A run of messages from one person reads as one block.
                                  final head = older == null ||
                                      older.uid != p.uid ||
                                      p.at.difference(older.at).inMinutes >= 5 ||
                                      p.tag != PostTag.none;
                                  final day = older == null || !DateUtils.isSameDay(older.at, p.at);
                                  return Column(children: [
                                    if (day) _DayLine(p.at),
                                    if (chats.isBlocked(p.uid) && !shown.contains(p.id))
                                      _BlockedLine(onTap: () => setState(() => shown.add(p.id)))
                                    else
                                      _PostTile(post: p, head: head || day, onLongPress: () => _actions(c, p)),
                                  ]);
                                },
                              ),
                      ),
                    ]);
                  },
                ),
              ),
              _composer(),
            ]),
          );
        },
      );

  Widget _composer() => Container(
        decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: C.line))),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (tag != PostTag.none || files.isNotEmpty || uploading > 0)
                SizedBox(
                  height: 64,
                  child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 6), children: [
                    if (tag != PostTag.none)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Center(
                          child: InputChip(
                            avatar: Icon(tag.icon, size: 18, color: tag.color),
                            label: Text(tag.label),
                            onDeleted: () => setState(() => tag = PostTag.none),
                          ),
                        ),
                      ),
                    for (final f in files)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Stack(clipBehavior: Clip.none, children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: f.isImage
                                ? Image.network(f.url, cacheWidth: 168, width: 56, height: 56, fit: BoxFit.cover)
                                : Container(
                                    width: 120,
                                    height: 56,
                                    color: C.field,
                                    padding: const EdgeInsets.all(6),
                                    child: Row(children: [
                                      const Icon(Icons.description_outlined, size: 20, color: C.ink2),
                                      const SizedBox(width: 4),
                                      Expanded(child: Text(f.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12))),
                                    ]),
                                  ),
                          ),
                          Positioned(
                            right: -6,
                            top: -6,
                            child: InkWell(
                              onTap: () => setState(() => files.remove(f)),
                              child: const CircleAvatar(radius: 10, backgroundColor: C.ink, child: Icon(Icons.close_rounded, size: 14, color: Colors.white)),
                            ),
                          ),
                        ]),
                      ),
                    if (uploading > 0)
                      const SizedBox(width: 56, child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.2)))),
                  ]),
                ),
              Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                IconButton(tooltip: 'Photo, GIF or file', onPressed: _attach, icon: const Icon(Icons.add_circle_outline_rounded, color: C.ink2)),
                IconButton(
                  tooltip: 'Announcement, meeting, coming up, extra job',
                  onPressed: _pickTag,
                  icon: Icon(tag == PostTag.none ? Icons.label_outline_rounded : tag.icon, color: tag == PostTag.none ? C.ink2 : tag.color),
                ),
                Expanded(
                  child: TextField(
                    controller: textC,
                    focusNode: focus,
                    minLines: 1,
                    maxLines: 6,
                    maxLength: 4000,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      hintText: 'Message',
                      counterText: '',
                      isDense: true,
                      filled: true,
                      fillColor: C.field,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Send',
                  onPressed: sending || uploading > 0 ? null : _send,
                  icon: const Icon(Icons.send_rounded, color: C.blue),
                ),
              ]),
            ]),
          ),
        ),
      );

  void _info(Chat c) => showSheet<void>(context, (ctx) => _ChatInfo(chat: c));
}

class _DayLine extends StatelessWidget {
  final DateTime at;
  const _DayLine(this.at);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(children: [
          const Expanded(child: Divider(color: C.line)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Text(
              DateUtils.isSameDay(at, DateTime.now()) ? 'Today' : DateFormat('EEEE, MMM d').format(at),
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: C.muted),
            ),
          ),
          const Expanded(child: Divider(color: C.line)),
        ]),
      );
}

class _BlockedLine extends StatelessWidget {
  final VoidCallback onTap;
  const _BlockedLine({required this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: const Padding(
          padding: EdgeInsets.fromLTRB(52, 6, 8, 6),
          child: Row(children: [
            Icon(Icons.block_rounded, size: 16, color: C.muted),
            SizedBox(width: 6),
            Expanded(
              child: Text('Message from someone you blocked. Tap to show.',
                  style: TextStyle(fontSize: 13.5, color: C.muted, fontStyle: FontStyle.italic)),
            ),
          ]),
        ),
      );
}

/// One message: who, when, what it is about, the words and the attachments.
class _PostTile extends StatelessWidget {
  final Post post;
  final bool head;
  final VoidCallback onLongPress;
  const _PostTile({required this.post, required this.head, required this.onLongPress});

  @override
  Widget build(BuildContext context) {
    final p = post;
    final member = team.roster.where((m) => m.uid == p.uid).firstOrNull;
    final photo = member?.photoUrl.isNotEmpty == true ? member!.photoUrl : p.photoUrl;
    return InkWell(
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: EdgeInsets.fromLTRB(6, head ? 8 : 2, 6, 2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 40, child: head ? Avatar(name: p.name, url: photo, size: 36) : null),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (head)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Row(children: [
                    Flexible(
                      child: Text(member?.name ?? p.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                    ),
                    const SizedBox(width: 8),
                    Text(DateFormat('h:mm a').format(p.at), style: const TextStyle(fontSize: 12, color: C.muted)),
                    if (p.pinned) ...[
                      const SizedBox(width: 6),
                      const Icon(Icons.push_pin_rounded, size: 14, color: Color(0xFFB7791F)),
                    ],
                  ]),
                ),
              if (p.tag != PostTag.none)
                Container(
                  margin: const EdgeInsets.only(top: 2, bottom: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(color: p.tag.color.withValues(alpha: .12), borderRadius: BorderRadius.circular(20)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(p.tag.icon, size: 14, color: p.tag.color),
                    const SizedBox(width: 4),
                    Text(p.tag.label.toUpperCase(),
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: .4, color: p.tag.color)),
                  ]),
                ),
              if (p.text.isNotEmpty) _Linked(p.text, bold: p.tag == PostTag.announcement),
              for (final f in p.files) _FileView(f),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Message text with web links you can tap.
class _Linked extends StatelessWidget {
  final String text;
  final bool bold;
  const _Linked(this.text, {this.bold = false});

  static final _url = RegExp(r'https?://[^\s<>]+', caseSensitive: false);

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: 15, height: 1.35, color: C.ink, fontWeight: bold ? FontWeight.w600 : FontWeight.w400);
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in _url.allMatches(text)) {
      if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
      final link = m.group(0)!.replaceFirst(RegExp(r'[.,!?)]+$'), '');
      spans.add(WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: GestureDetector(
          onTap: () => _open(link),
          child: Text(link, style: style.copyWith(color: C.blue, decoration: TextDecoration.underline)),
        ),
      ));
      at = m.start + link.length;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return Text.rich(TextSpan(style: style, children: spans));
  }
}

class _FileView extends StatelessWidget {
  final ChatFile f;
  const _FileView(this.f);

  @override
  Widget build(BuildContext context) {
    if (f.isImage) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: GestureDetector(
          onTap: () => showPhoto(context, f.url),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280, maxWidth: 320),
              child: Image.network(
                f.url,
                cacheWidth: 960,
                fit: BoxFit.cover,
                loadingBuilder: (_, child, prog) => prog == null
                    ? child
                    : Container(width: 200, height: 150, color: C.field, alignment: Alignment.center,
                        child: const CircularProgressIndicator(strokeWidth: 2)),
                errorBuilder: (_, __, ___) => Container(
                  width: 200,
                  height: 80,
                  color: C.field,
                  alignment: Alignment.center,
                  child: const Text('Picture did not load', style: TextStyle(color: C.muted)),
                ),
              ),
            ),
          ),
        ),
      );
    }
    final ext = f.name.split('.').last.toLowerCase();
    final icon = switch (ext) {
      'pdf' => Icons.picture_as_pdf_outlined,
      'mp4' || 'mov' => Icons.movie_outlined,
      'xls' || 'xlsx' || 'csv' => Icons.table_chart_outlined,
      _ => Icons.description_outlined,
    };
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Material(
        color: C.field,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _open(f.url),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 320),
            padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, color: C.blue, size: 28),
              const SizedBox(width: 10),
              Flexible(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(f.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (f.size > 0) Text(_size(f.size), style: const TextStyle(fontSize: 12.5, color: C.muted)),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

// ======================================================================
// Chat details: who is in it, mute, edit, leave, delete
// ======================================================================

class _ChatInfo extends StatelessWidget {
  final Chat chat;
  const _ChatInfo({required this.chat});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: chats,
        builder: (context, _) {
          final c = chats.byId(chat.id) ?? chat;
          final m = ScaffoldMessenger.of(context);
          final people = c.people;
          return SafeArea(
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 10, 16, 16), children: [
              grabHandle(),
              const SizedBox(height: 10),
              Text(c.name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              if (c.about.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(c.about, style: const TextStyle(color: C.ink2)),
              ],
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: chats.muted.contains(c.id),
                onChanged: (v) => chats.setMuted(c, v),
                title: const Text('Mute notifications'),
                subtitle: const Text('It still shows new messages in the list.'),
              ),
              if (chats.runs(c))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('Edit name and people'),
                  onTap: () {
                    final nav = Navigator.of(context);
                    nav.pop();
                    nav.push(MaterialPageRoute<String>(builder: (_) => ChatEditScreen(chat: c)));
                  },
                ),
              const SizedBox(height: 8),
              Text(c.everyone ? 'Everyone on the team (${people.length})' : 'People (${people.length})',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: C.muted)),
              for (final p in people)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: Avatar(name: p.name, url: p.photoUrl, size: 34),
                  title: Text(p.name + (p.uid == c.createdBy ? '  ·  started it' : '')),
                  subtitle: Text(p.rolesLabel),
                  trailing: chats.isBlocked(p.uid) ? const Text('Blocked', style: TextStyle(color: C.red)) : null,
                ),
              const SizedBox(height: 8),
              if (!c.everyone)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.logout_rounded, color: C.red),
                  title: const Text('Leave chat', style: TextStyle(color: C.red)),
                  onTap: () async {
                    final nav = Navigator.of(context);
                    final err = await chats.leave(c);
                    if (err != null) return snack(m, err);
                    nav.popUntil((r) => r.isFirst);
                    snack(m, 'You left ${c.name}.');
                  },
                ),
              if (chats.runs(c))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.delete_outline_rounded, color: C.red),
                  title: const Text('Delete chat', style: TextStyle(color: C.red)),
                  subtitle: const Text('Every message and file in it is deleted for everyone.'),
                  onTap: () async {
                    final nav = Navigator.of(context);
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text('Delete ${c.name}?'),
                        content: const Text('Every message and file in it is deleted for everyone. This cannot be undone.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete', style: TextStyle(color: C.red))),
                        ],
                      ),
                    );
                    if (ok != true) return;
                    final err = await chats.delete(c);
                    if (err != null) return snack(m, err);
                    nav.popUntil((r) => r.isFirst);
                    snack(m, 'Deleted ${c.name}.');
                  },
                ),
            ]),
          );
        },
      );
}

// ======================================================================
// GIF search
// ======================================================================

/// Pops a [Gif], or 'phone' to pick a GIF file from the device instead.
class _GifSheet extends StatefulWidget {
  const _GifSheet();
  @override
  State<_GifSheet> createState() => _GifSheetState();
}

class _GifSheetState extends State<_GifSheet> {
  final q = TextEditingController();
  Timer? _debounce;
  List<Gif> gifs = const [];
  String? error;
  bool loading = true;
  int _ask = 0;

  @override
  void initState() {
    super.initState();
    _search('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    q.dispose();
    super.dispose();
  }

  Future<void> _search(String s) async {
    final ask = ++_ask;
    setState(() => loading = true);
    try {
      final r = await chats.gifs(s);
      if (!mounted || ask != _ask) return;
      setState(() {
        gifs = r;
        error = null;
        loading = false;
      });
    } catch (e) {
      if (!mounted || ask != _ask) return;
      setState(() {
        error = '$e';
        loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.75,
        child: Column(children: [
          const SizedBox(height: 10),
          grabHandle(),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Row(children: [
              Expanded(
                child: SearchField(
                  controller: q,
                  autofocus: false,
                  textInputAction: TextInputAction.search,
                  onChanged: (v) {
                    _debounce?.cancel();
                    _debounce = Timer(const Duration(milliseconds: 400), () => _search(v));
                  },
                  onSubmitted: _search,
                  decoration: InputDecoration(
                    hintText: 'Search GIFs',
                    isDense: true,
                    filled: true,
                    fillColor: C.field,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
                  ),
                ),
              ),
              TextButton(onPressed: () => Navigator.pop(context, 'phone'), child: const Text('From phone')),
            ]),
          ),
          Expanded(
            child: error == 'gifs-not-set-up'
                ? _note('GIF search is not set up yet. A manager adds a free GIPHY key once (SETUP.md, Team chat). '
                    'Until then, tap From phone to send a GIF you have saved.')
                : error != null
                    ? _note(error!)
                    : loading && gifs.isEmpty
                        ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
                        : gifs.isEmpty
                            ? _note('No GIFs for that.')
                            : GridView.builder(
                                padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                                    maxCrossAxisExtent: 180, mainAxisSpacing: 6, crossAxisSpacing: 6),
                                itemCount: gifs.length,
                                itemBuilder: (_, i) => InkWell(
                                  onTap: () => Navigator.pop(context, gifs[i]),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Image.network(gifs[i].preview, cacheWidth: 300, fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) => Container(color: C.field)),
                                  ),
                                ),
                              ),
          ),
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('Powered by GIPHY', style: TextStyle(fontSize: 11.5, color: C.muted)),
          ),
        ]),
      );

  Widget _note(String t) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(t, textAlign: TextAlign.center, style: const TextStyle(color: C.ink2, height: 1.4)),
        ),
      );
}

// ======================================================================
// Reports (managers) and blocked people
// ======================================================================

class ChatReportsScreen extends StatelessWidget {
  const ChatReportsScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(title: const Text('Reported messages')),
        body: StreamBuilder<List<ChatReport>>(
          stream: chats.reports(),
          builder: (context, snap) {
            final list = snap.data ?? const <ChatReport>[];
            if (!snap.hasData) return const Center(child: CircularProgressIndicator(strokeWidth: 2.4));
            if (list.isEmpty) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(28),
                  child: Text('Nothing reported. When someone reports a message, it shows up here and you get a notification.',
                      textAlign: TextAlign.center, style: TextStyle(color: C.muted, height: 1.4)),
                ),
              );
            }
            return ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: list.length,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (context, i) => _ReportCard(r: list[i]),
            );
          },
        ),
      );
}

class _ReportCard extends StatelessWidget {
  final ChatReport r;
  const _ReportCard({required this.r});

  @override
  Widget build(BuildContext context) {
    final m = ScaffoldMessenger.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${r.postName} in ${r.chatName}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 2),
        Text('${r.reason} · reported by ${r.byName.isEmpty ? 'a teammate' : r.byName} · ${fmtWhen(r.at)}',
            style: const TextStyle(fontSize: 13, color: C.ink2)),
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(10)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (r.text.isNotEmpty) SelectableText(r.text, style: const TextStyle(height: 1.35)),
            if (r.urls.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final u in r.urls)
                    InkWell(
                      onTap: () => showPhoto(context, u),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image.network(u, cacheWidth: 192, width: 64, height: 64, fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => Container(
                                width: 64, height: 64, color: Colors.white, child: const Icon(Icons.description_outlined))),
                      ),
                    ),
                ]),
              ),
          ]),
        ),
        const SizedBox(height: 4),
        Text('To take away their access, deactivate ${r.postName.split(' ').first} on the Team screen.',
            style: const TextStyle(fontSize: 12.5, color: C.muted)),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(
            onPressed: () async {
              final err = await chats.resolve(r, remove: false);
              snack(m, err ?? 'Kept. The report is closed.');
            },
            child: const Text('Keep it'),
          ),
          TextButton(
            onPressed: () async {
              final err = await chats.resolve(r, remove: true);
              snack(m, err ?? 'Message removed.');
            },
            child: const Text('Remove message', style: TextStyle(color: C.red, fontWeight: FontWeight.w700)),
          ),
        ]),
      ]),
    );
  }
}

class BlockedScreen extends StatelessWidget {
  const BlockedScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(title: const Text('Blocked people')),
        body: ListenableBuilder(
          listenable: chats,
          builder: (context, _) {
            final list = chats.blocked.entries.toList();
            if (list.isEmpty) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(28),
                  child: Text('Nobody. To block someone, press and hold one of their messages.',
                      textAlign: TextAlign.center, style: TextStyle(color: C.muted, height: 1.4)),
                ),
              );
            }
            return ListView(children: [
              for (final e in list)
                ListTile(
                  leading: Avatar(name: e.value, size: 38),
                  title: Text(e.value),
                  trailing: TextButton(
                    onPressed: () async {
                      final m = ScaffoldMessenger.of(context);
                      final err = await chats.unblock(e.key);
                      snack(m, err ?? 'Unblocked ${e.value}.');
                    },
                    child: const Text('Unblock'),
                  ),
                ),
            ]);
          },
        ),
      );
}
