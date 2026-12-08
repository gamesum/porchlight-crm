import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../auth.dart';
import '../store.dart';
import '../team.dart';
import '../ui/shrink.dart';

// Team chat: Slack-style group chats for the whole company or a few people.
//
//   orgs/{org}/chats/{chatId}                 name, about, everyone, members
//   orgs/{org}/chats/{chatId}/posts/{postId}  one message (text, tag, files)
//   orgs/{org}/chatReports/{reportId}         a message someone reported
//   users/{uid}/chatState/{chatId}            when they last read it, muted
//   users/{uid}/blocks/{otherUid}             people whose messages they hide
//   Storage orgs/{org}/chat/{chatId}/{uid}/   photos, GIFs and files
//
// Anyone on the team can start a chat. The chat's last message and every
// push are written by functions/index.js (chatPosted), so members never need
// to write the chat itself.

/// What a message is about. Plain messages have none.
enum PostTag { none, announcement, meeting, upcoming, job }

extension PostTagX on PostTag {
  String get id => this == PostTag.none ? '' : name;
  String get label => switch (this) {
        PostTag.none => 'Message',
        PostTag.announcement => 'Announcement',
        PostTag.meeting => 'Meeting',
        PostTag.upcoming => 'Coming up',
        PostTag.job => 'Extra job',
      };
  IconData get icon => switch (this) {
        PostTag.none => Icons.chat_bubble_outline_rounded,
        PostTag.announcement => Icons.campaign_outlined,
        PostTag.meeting => Icons.groups_outlined,
        PostTag.upcoming => Icons.event_outlined,
        PostTag.job => Icons.construction_outlined,
      };
  Color get color => switch (this) {
        PostTag.none => const Color(0xFF4B5563),
        PostTag.announcement => const Color(0xFFE5484D),
        PostTag.meeting => const Color(0xFF8B5CF6),
        PostTag.upcoming => const Color(0xFF0B5CFF),
        PostTag.job => const Color(0xFF0A7C66),
      };
  static PostTag parse(String? s) => PostTag.values.firstWhere((t) => t.id == s, orElse: () => PostTag.none);
}

class Chat {
  final String id, name, about, createdBy;
  final bool everyone;
  final List<String> members;
  final DateTime? createdAt, lastAt;
  final String lastText, lastBy, lastName;
  const Chat({
    required this.id,
    required this.name,
    this.about = '',
    this.createdBy = '',
    this.everyone = false,
    this.members = const [],
    this.createdAt,
    this.lastAt,
    this.lastText = '',
    this.lastBy = '',
    this.lastName = '',
  });

  factory Chat.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final j = d.data() ?? const {};
    return Chat(
      id: d.id,
      name: j['name'] as String? ?? 'Chat',
      about: j['about'] as String? ?? '',
      createdBy: j['createdBy'] as String? ?? '',
      everyone: j['everyone'] == true,
      members: [for (final m in (j['members'] as List? ?? const [])) if (m is String) m],
      createdAt: (j['createdAt'] as Timestamp?)?.toDate(),
      lastAt: (j['lastAt'] as Timestamp?)?.toDate(),
      lastText: j['lastText'] as String? ?? '',
      lastBy: j['lastBy'] as String? ?? '',
      lastName: j['lastName'] as String? ?? '',
    );
  }

  DateTime get sortAt => lastAt ?? createdAt ?? DateTime.now();

  /// Who is in it: everyone active on the team, or the people picked.
  List<Member> get people => everyone
      ? team.roster.where((m) => m.active).toList()
      : team.roster.where((m) => members.contains(m.uid)).toList();
}

/// A photo, GIF or file on a message.
class ChatFile {
  final String url, name, kind, mime;
  final int size;
  const ChatFile({required this.url, this.name = '', this.kind = 'file', this.mime = '', this.size = 0});

  bool get isImage => kind == 'image' || kind == 'gif';

  factory ChatFile.fromJson(Map<String, dynamic> j) => ChatFile(
        url: j['url'] as String? ?? '',
        name: j['name'] as String? ?? '',
        kind: j['kind'] as String? ?? 'file',
        mime: j['mime'] as String? ?? '',
        size: (j['size'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {'url': url, 'name': name, 'kind': kind, 'mime': mime, 'size': size};
}

class Post {
  final String id, uid, name, photoUrl, text;
  final PostTag tag;
  final List<ChatFile> files;
  final DateTime at;
  final bool pinned;
  const Post({
    required this.id,
    required this.uid,
    required this.name,
    required this.text,
    required this.at,
    this.photoUrl = '',
    this.tag = PostTag.none,
    this.files = const [],
    this.pinned = false,
  });

  factory Post.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final j = d.data() ?? const {};
    return Post(
      id: d.id,
      uid: j['uid'] as String? ?? '',
      name: j['name'] as String? ?? '',
      photoUrl: j['photoUrl'] as String? ?? '',
      text: j['text'] as String? ?? '',
      tag: PostTagX.parse(j['tag'] as String?),
      files: [
        for (final f in (j['files'] as List? ?? const []))
          if (f is Map) ChatFile.fromJson(Map<String, dynamic>.from(f)),
      ],
      // A message still on its way to the server has no time yet: it is now.
      at: (j['at'] as Timestamp?)?.toDate() ?? DateTime.now(),
      pinned: j['pinned'] == true,
    );
  }
}

/// A message someone reported, for the managers.
class ChatReport {
  final String id, chatId, chatName, postId, postUid, postName, text, reason, by, byName;
  final List<String> urls;
  final DateTime at;
  const ChatReport({
    required this.id,
    required this.chatId,
    required this.chatName,
    required this.postId,
    required this.postUid,
    required this.postName,
    required this.text,
    required this.reason,
    required this.by,
    required this.byName,
    required this.urls,
    required this.at,
  });

  factory ChatReport.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final j = d.data() ?? const {};
    String s(String k) => j[k] as String? ?? '';
    return ChatReport(
      id: d.id,
      chatId: s('chatId'),
      chatName: s('chatName'),
      postId: s('postId'),
      postUid: s('postUid'),
      postName: s('postName'),
      text: s('text'),
      reason: s('reason'),
      by: s('by'),
      byName: s('byName'),
      urls: [for (final u in (j['urls'] as List? ?? const [])) if (u is String) u],
      at: (j['at'] as Timestamp?)?.toDate() ?? DateTime.now(),
    );
  }
}

/// One GIF from the search.
class Gif {
  final String url, preview;
  final int width, height;
  const Gif(this.url, this.preview, this.width, this.height);
}

/// The reasons offered when reporting a message.
const reportReasons = ['Harassment or bullying', 'Hate or discrimination', 'Sexual content', 'Spam', 'Something else'];

class Chats extends ChangeNotifier {
  Chats._();
  static final Chats instance = Chats._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  final Map<String, Chat> _team = {}, _mine = {};
  final Map<String, DateTime> _readAt = {};
  final Set<String> muted = {};

  /// Blocked people: uid -> the name they had when blocked.
  final Map<String, String> blocked = {};
  int openReports = 0;

  /// The chat on screen right now, so its pushes stay quiet.
  String? openChatId;

  String? _for;
  final List<StreamSubscription<dynamic>> _subs = [];

  String get _uid => Auth.instance.user?.uid ?? '';

  CollectionReference<Map<String, dynamic>>? get _chats {
    final org = team.orgId;
    return org == null ? null : _db.collection('orgs/$org/chats');
  }

  /// Follows whoever is signed in and on which team (wired in main.dart).
  void attach() {
    final org = team.orgId, uid = Auth.instance.user?.uid;
    final key = org == null || uid == null || !team.joined ? null : '$org/$uid/${team.isManager}';
    if (key == _for) return;
    _for = key;
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    _team.clear();
    _mine.clear();
    _readAt.clear();
    muted.clear();
    blocked.clear();
    openReports = 0;
    notifyListeners();
    if (key == null) return;

    void err(Object e) => debugPrint('Porchlight: chats failed $e');
    final col = _db.collection('orgs/$org/chats');
    // Two queries: the rules only let each person list chats they are in.
    _subs.add(col.where('everyone', isEqualTo: true).snapshots().listen((q) {
      _team
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, Chat.fromDoc(d))));
      notifyListeners();
    }, onError: err));
    _subs.add(col.where('members', arrayContains: uid).snapshots().listen((q) {
      _mine
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, Chat.fromDoc(d))));
      notifyListeners();
    }, onError: err));
    final me = _db.collection('users').doc(uid);
    _subs.add(me.collection('chatState').snapshots().listen((q) {
      _readAt.clear();
      muted.clear();
      for (final d in q.docs) {
        final t = (d.data()['readAt'] as Timestamp?)?.toDate();
        if (t != null) _readAt[d.id] = t;
        if (d.data()['muted'] == true) muted.add(d.id);
      }
      notifyListeners();
    }, onError: err));
    _subs.add(me.collection('blocks').snapshots().listen((q) {
      blocked
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, d.data()['name'] as String? ?? 'Someone')));
      notifyListeners();
    }, onError: err));
    if (team.isManager) {
      _subs.add(_db
          .collection('orgs/$org/chatReports')
          .where('status', isEqualTo: 'open')
          .snapshots()
          .listen((q) {
        openReports = q.size;
        notifyListeners();
      }, onError: err));
    }
  }

  /// Every chat this person is in, newest message first.
  List<Chat> get list => {..._team, ..._mine}.values.toList()..sort((a, b) => b.sortAt.compareTo(a.sortAt));

  Chat? byId(String id) => _mine[id] ?? _team[id];

  bool isBlocked(String uid) => blocked.containsKey(uid);

  bool unread(Chat c) {
    final last = c.lastAt;
    if (last == null || c.lastBy == _uid || isBlocked(c.lastBy)) return false;
    final read = _readAt[c.id];
    return read == null || last.isAfter(read);
  }

  /// Chats with something new, not counting muted ones. For the tab badge.
  int get unreadCount => list.where((c) => !muted.contains(c.id) && unread(c)).length;

  /// The creator and the managers run a chat: rename it, change who is in
  /// it, pin, take down messages, delete it.
  bool runs(Chat c) => c.createdBy == _uid || team.isManager;

  Stream<List<Post>> posts(String chatId, {int limit = 150}) {
    final col = _chats;
    if (col == null) return Stream.value(const []);
    return col
        .doc(chatId)
        .collection('posts')
        .orderBy('at', descending: true)
        .limit(limit)
        .snapshots()
        .map((q) => q.docs.map(Post.fromDoc).toList());
  }

  // ---------- chats ----------

  /// Starts a chat. [everyone] makes it the whole team's, now and later;
  /// otherwise [members] (the creator is always in).
  Future<(String?, String?)> create({
    required String name,
    String about = '',
    required bool everyone,
    List<String> members = const [],
  }) async {
    final col = _chats;
    if (col == null) return (null, 'Join a team first.');
    final n = name.trim();
    if (n.isEmpty) return (null, 'Give the chat a name.');
    if (!everyone && members.where((m) => m != _uid).isEmpty) return (null, 'Pick at least one person.');
    try {
      final ref = col.doc();
      await ref.set({
        'name': n.length > 60 ? n.substring(0, 60) : n,
        'about': about.trim(),
        'everyone': everyone,
        'members': everyone ? [_uid] : {...members, _uid}.toList(),
        'createdBy': _uid,
        'createdAt': FieldValue.serverTimestamp(),
      });
      return (ref.id, null);
    } catch (e) {
      debugPrint('Porchlight: create chat failed $e');
      return (null, 'Could not start the chat. Check your connection.');
    }
  }

  Future<String?> update(Chat c, {required String name, String about = '', required bool everyone, List<String> members = const []}) async {
    final col = _chats;
    if (col == null) return 'Join a team first.';
    if (!runs(c)) return 'Only whoever started the chat or a manager can change it.';
    final n = name.trim();
    if (n.isEmpty) return 'Give the chat a name.';
    try {
      await col.doc(c.id).update({
        'name': n.length > 60 ? n.substring(0, 60) : n,
        'about': about.trim(),
        'everyone': everyone,
        // The creator stays in, so they can still find it.
        'members': everyone ? c.members : {...members, c.createdBy}.toList(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: update chat failed $e');
      return 'Could not save that. Check your connection.';
    }
  }

  /// Takes this person out of a chat with picked members.
  Future<String?> leave(Chat c) async {
    final col = _chats;
    if (col == null) return 'Join a team first.';
    if (c.everyone) return 'This chat is the whole team. Mute it instead.';
    try {
      await col.doc(c.id).update({'members': FieldValue.arrayRemove([_uid])});
      return null;
    } catch (e) {
      debugPrint('Porchlight: leave chat failed $e');
      return 'Could not leave. Check your connection.';
    }
  }

  /// Deletes the chat; its messages and files go with it (chatDeleted).
  Future<String?> delete(Chat c) async {
    final col = _chats;
    if (col == null) return 'Join a team first.';
    if (!runs(c)) return 'Only whoever started the chat or a manager can delete it.';
    try {
      await col.doc(c.id).delete();
      return null;
    } catch (e) {
      debugPrint('Porchlight: delete chat failed $e');
      return 'Could not delete the chat.';
    }
  }

  // ---------- messages ----------

  Future<String?> send(Chat c, {required String text, PostTag tag = PostTag.none, List<ChatFile> files = const []}) async {
    final col = _chats;
    if (col == null) return 'Join a team first.';
    final t = text.trim();
    if (t.isEmpty && files.isEmpty) return null;
    try {
      await col.doc(c.id).collection('posts').add({
        'uid': _uid,
        'name': team.me?.name ?? 'Someone',
        if (team.photoUrl.isNotEmpty) 'photoUrl': team.photoUrl,
        'text': t.length > 4000 ? t.substring(0, 4000) : t,
        'tag': tag.id,
        'files': [for (final f in files) f.toJson()],
        'pinned': false,
        'at': FieldValue.serverTimestamp(),
      });
      unawaited(markRead(c));
      return null;
    } catch (e) {
      debugPrint('Porchlight: send post failed $e');
      return 'Could not send. Check your connection.';
    }
  }

  /// Uploads one attachment and returns it, ready to send. [kind] is
  /// 'image', 'gif' or 'file'.
  Future<ChatFile> upload(Chat c, Uint8List bytes, {required String name, required String mime, required String kind}) async {
    final org = team.orgId;
    if (org == null) throw 'Join a team first.';
    // Photos (picked or attached as a file) go up as a light JPEG. GIFs,
    // SVGs and everything else go up untouched.
    final still = kind == 'image' || (kind == 'file' && RegExp(r'^image/(jpe?g|png|webp|heic|heif|bmp)$').hasMatch(mime.toLowerCase()));
    if (still) {
      final s = await shrinkPhoto(bytes, maxSide: PhotoSize.standard, fallbackType: mime.isEmpty ? 'image/jpeg' : mime);
      if (s.contentType == 'image/jpeg' && !isJpeg(bytes)) name = '${name.replaceFirst(RegExp(r'\.[^.]*$'), '')}.jpg';
      bytes = s.bytes;
      mime = s.contentType;
      kind = 'image';
    }
    if (bytes.length > 25 * 1024 * 1024) throw '$name is over 25 MB.';
    final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    try {
      final ref = FirebaseStorage.instance.ref('orgs/$org/chat/${c.id}/$_uid/${Store.newId()}_$safe');
      await ref.putData(bytes, SettableMetadata(contentType: mime.isEmpty ? 'application/octet-stream' : mime));
      return ChatFile(url: await ref.getDownloadURL(), name: name, kind: kind, mime: mime, size: bytes.length);
    } catch (e) {
      debugPrint('Porchlight: chat upload failed $e');
      throw 'Could not upload $name. Check your connection.';
    }
  }

  /// The author, the chat's creator or a manager. Uploaded files go too.
  Future<String?> deletePost(Chat c, Post p) async {
    final col = _chats;
    if (col == null) return 'Join a team first.';
    if (p.uid != _uid && !runs(c)) return 'You can only delete your own messages.';
    try {
      await col.doc(c.id).collection('posts').doc(p.id).delete();
      for (final f in p.files.where((f) => f.url.contains('firebasestorage'))) {
        unawaited(FirebaseStorage.instance.refFromURL(f.url).delete().catchError((Object _) {}));
      }
      return null;
    } catch (e) {
      debugPrint('Porchlight: delete post failed $e');
      return 'Could not delete that message.';
    }
  }

  Future<String?> pin(Chat c, Post p, bool on) async {
    final col = _chats;
    if (col == null) return 'Join a team first.';
    try {
      await col.doc(c.id).collection('posts').doc(p.id).update({'pinned': on});
      return null;
    } catch (e) {
      debugPrint('Porchlight: pin failed $e');
      return 'Only whoever posted it, the chat starter or a manager can pin it.';
    }
  }

  /// Everything up to now has been seen.
  Future<void> markRead(Chat c) async {
    final uid = _uid;
    if (uid.isEmpty) return;
    _readAt[c.id] = DateTime.now();
    notifyListeners();
    try {
      await _db.collection('users').doc(uid).collection('chatState').doc(c.id).set(
          {'readAt': FieldValue.serverTimestamp(), 'muted': muted.contains(c.id)}, SetOptions(merge: true));
    } catch (e) {
      debugPrint('Porchlight: mark chat read failed $e');
    }
  }

  /// No pushes for this chat (it still shows as unread in the list).
  Future<void> setMuted(Chat c, bool on) async {
    final uid = _uid;
    if (uid.isEmpty) return;
    on ? muted.add(c.id) : muted.remove(c.id);
    notifyListeners();
    try {
      await _db.collection('users').doc(uid).collection('chatState').doc(c.id).set({'muted': on}, SetOptions(merge: true));
    } catch (e) {
      debugPrint('Porchlight: mute failed $e');
    }
  }

  // ---------- safety ----------

  /// Sends a message to the managers to look at. They see what it said even
  /// if it is deleted after.
  Future<String?> report(Chat c, Post p, String reason) async {
    final org = team.orgId;
    if (org == null) return 'Join a team first.';
    try {
      await _db.collection('orgs/$org/chatReports').add({
        'chatId': c.id,
        'chatName': c.name,
        'postId': p.id,
        'postUid': p.uid,
        'postName': p.name,
        'text': p.text.length > 4000 ? p.text.substring(0, 4000) : p.text,
        'urls': [for (final f in p.files.take(10)) f.url],
        'reason': reason,
        'by': _uid,
        'byName': team.me?.name ?? '',
        'status': 'open',
        'at': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: report failed $e');
      return 'Could not send the report. Check your connection.';
    }
  }

  /// Their messages are hidden for this person, and they get no pushes from them.
  Future<String?> block(String uid, String name) async {
    final me = _uid;
    if (me.isEmpty || uid == me) return 'You cannot block yourself.';
    try {
      await _db.collection('users').doc(me).collection('blocks').doc(uid).set({
        'name': name.length > 80 ? name.substring(0, 80) : name,
        'at': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: block failed $e');
      return 'Could not block them. Check your connection.';
    }
  }

  Future<String?> unblock(String uid) async {
    final me = _uid;
    if (me.isEmpty) return 'Not signed in.';
    try {
      await _db.collection('users').doc(me).collection('blocks').doc(uid).delete();
      return null;
    } catch (e) {
      debugPrint('Porchlight: unblock failed $e');
      return 'Could not unblock them.';
    }
  }

  /// Managers: reports waiting for a decision, newest first.
  Stream<List<ChatReport>> reports() {
    final org = team.orgId;
    if (org == null || !team.isManager) return Stream.value(const []);
    return _db
        .collection('orgs/$org/chatReports')
        .where('status', isEqualTo: 'open')
        .snapshots()
        .map((q) => q.docs.map(ChatReport.fromDoc).toList()..sort((a, b) => b.at.compareTo(a.at)));
  }

  /// Managers: closes a report, taking the message down when [remove].
  Future<String?> resolve(ChatReport r, {required bool remove}) async {
    final org = team.orgId;
    if (org == null) return 'Join a team first.';
    try {
      if (remove) {
        await _db.doc('orgs/$org/chats/${r.chatId}/posts/${r.postId}').delete();
        for (final u in r.urls.where((u) => u.contains('firebasestorage'))) {
          unawaited(FirebaseStorage.instance.refFromURL(u).delete().catchError((Object _) {}));
        }
      }
      await _db.doc('orgs/$org/chatReports/${r.id}').update({
        'status': remove ? 'removed' : 'dismissed',
        'decidedBy': _uid,
        'decidedAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: resolve report failed $e');
      return 'Could not save that. Check your connection.';
    }
  }

  // ---------- GIFs ----------

  /// GIPHY search through the gifSearch function (the key stays on the
  /// server). Empty [q] is what is trending. Throws a message to show.
  Future<List<Gif>> gifs(String q) async {
    final org = team.orgId;
    if (org == null) throw 'Join a team first.';
    try {
      final res = await FirebaseFunctions.instance.httpsCallable('gifSearch').call<Map<String, dynamic>>({'org': org, 'q': q.trim()});
      return [
        for (final g in (res.data['gifs'] as List? ?? const []))
          if (g is Map)
            Gif(g['url'] as String? ?? '', g['preview'] as String? ?? '', (g['w'] as num?)?.toInt() ?? 200,
                (g['h'] as num?)?.toInt() ?? 200),
      ];
    } on FirebaseFunctionsException catch (e) {
      if (e.message == 'gifs-not-set-up') throw 'gifs-not-set-up';
      throw e.message ?? 'GIF search did not answer.';
    } catch (_) {
      throw 'GIF search did not answer. Check your connection.';
    }
  }
}

final chats = Chats.instance;
