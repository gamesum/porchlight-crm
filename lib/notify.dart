import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'auth.dart';

/// The app-wide messenger, so a push that lands while the app is open can
/// show a banner whatever screen is up.
final messengerKey = GlobalKey<ScaffoldMessengerState>();

/// One entry in the in-app inbox. The Cloud Functions write these alongside
/// every push, so nothing is lost if a push is missed or swiped away.
class InboxItem {
  final String id, title, body, kind;
  final Map<String, dynamic> data;
  final DateTime at;
  final bool read;
  const InboxItem(this.id, this.title, this.body, this.kind, this.data, this.at, this.read);

  factory InboxItem.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final j = d.data() ?? const {};
    return InboxItem(
      d.id,
      j['title'] as String? ?? '',
      j['body'] as String? ?? '',
      j['kind'] as String? ?? '',
      Map<String, dynamic>.from((j['data'] as Map?) ?? const {}),
      (j['at'] as Timestamp?)?.toDate() ?? DateTime.now(),
      j['read'] == true,
    );
  }
}

/// Push notifications and the inbox.
///
/// Sending happens server side (functions/index.js): a booking, a published
/// day, a role change and so on each fan out to the people who should hear
/// about it, filtered by their settings in users/{uid}.notify. This class
/// only registers the device, shows pushes that arrive in the foreground,
/// and routes a tap to the right screen.
class Notify extends ChangeNotifier {
  Notify._();
  static final Notify instance = Notify._();

  FirebaseMessaging get _fm => FirebaseMessaging.instance;

  AuthorizationStatus? permission;
  List<InboxItem> inbox = const [];
  int get unread => inbox.where((i) => !i.read).length;

  String? _uid, _token;
  final List<StreamSubscription<dynamic>> _subs = [];

  /// Set by the shell: what to do when a notification is tapped. Taps that
  /// arrive before it is set wait in [_pending].
  void Function(Map<String, dynamic> data)? _onOpen;
  Map<String, dynamic>? _pending;

  set onOpen(void Function(Map<String, dynamic> data)? f) {
    _onOpen = f;
    final p = _pending;
    if (f != null && p != null) {
      _pending = null;
      f(p);
    }
  }

  bool get allowed =>
      permission == AuthorizationStatus.authorized || permission == AuthorizationStatus.provisional;

  CollectionReference<Map<String, dynamic>> _userCol(String uid, String name) =>
      FirebaseFirestore.instance.collection('users').doc(uid).collection(name);

  /// Called once the person is on a team. Asks for permission the first
  /// time, registers this phone, and starts the inbox.
  Future<void> start() async {
    final uid = Auth.instance.user?.uid;
    if (uid == null || uid == _uid) return;
    await stop();
    _uid = uid;

    _subs.add(_userCol(uid, 'inbox').orderBy('at', descending: true).limit(60).snapshots().listen((q) {
      inbox = q.docs.map(InboxItem.fromDoc).toList();
      notifyListeners();
    }, onError: (Object e) => debugPrint('Porchlight: inbox failed $e')));

    // Web push needs a VAPID key and a service worker; the inbox covers it.
    if (kIsWeb) {
      notifyListeners();
      return;
    }
    try {
      final s = await _fm.requestPermission(alert: true, badge: true, sound: true);
      permission = s.authorizationStatus;
      // iOS shows the banner itself while the app is open; Android does not,
      // so _onForeground draws one there.
      await _fm.setForegroundNotificationPresentationOptions(alert: true, badge: true, sound: true);
      _subs.add(FirebaseMessaging.onMessage.listen(_onForeground));
      _subs.add(FirebaseMessaging.onMessageOpenedApp.listen((m) => _open(m.data)));
      _subs.add(_fm.onTokenRefresh.listen(_saveToken));
      final initial = await _fm.getInitialMessage();
      if (initial != null) _open(initial.data);
      final t = await _fm.getToken();
      if (t != null) await _saveToken(t);
    } catch (e) {
      // iOS without an APNs key configured lands here. The inbox still works.
      debugPrint('Porchlight: push setup failed $e');
    }
    notifyListeners();
  }

  /// Re-asks for permission (from the settings screen).
  Future<void> ask() async {
    try {
      final s = await _fm.requestPermission(alert: true, badge: true, sound: true);
      permission = s.authorizationStatus;
      if (allowed && _token == null) {
        final t = await _fm.getToken();
        if (t != null) await _saveToken(t);
      }
    } catch (e) {
      debugPrint('Porchlight: permission ask failed $e');
    }
    notifyListeners();
  }

  /// Unregisters this phone. Runs before sign-out and account deletion,
  /// while the person still has permission to remove their own token.
  Future<void> stop() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    final uid = _uid, token = _token;
    _uid = null;
    _token = null;
    inbox = const [];
    if (uid != null && token != null) {
      try {
        await _userCol(uid, 'tokens').doc(token).delete();
        await _fm.deleteToken();
      } catch (e) {
        debugPrint('Porchlight: token cleanup failed $e');
      }
    }
  }

  Future<void> _saveToken(String t) async {
    final uid = _uid;
    if (uid == null) return;
    _token = t;
    try {
      await _userCol(uid, 'tokens').doc(t).set({
        'platform': defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('Porchlight: token save failed $e');
    }
  }

  /// Set by the chat: true for a push about the chat already on screen.
  bool Function(Map<String, dynamic> data)? quiet;

  void _onForeground(RemoteMessage m) {
    if (defaultTargetPlatform == TargetPlatform.iOS) return;
    if (quiet?.call(m.data) ?? false) return;
    final n = m.notification;
    if (n == null) return;
    messengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(persist: false, showCloseIcon: true, 
        content: Text([n.title, n.body].whereType<String>().where((s) => s.isNotEmpty).join('\n')),
        duration: const Duration(seconds: 6),
        action: m.data.isEmpty ? null : SnackBarAction(label: 'View', onPressed: () => _open(m.data)),
      ));
  }

  void _open(Map<String, dynamic> data) {
    final f = _onOpen;
    if (f == null) {
      _pending = data;
    } else {
      f(data);
    }
  }

  /// Opens what an inbox entry points at, and marks it read.
  void openItem(InboxItem i) {
    markRead(i);
    _open({'kind': i.kind, ...i.data});
  }

  Future<void> markRead(InboxItem i) async {
    final uid = _uid;
    if (uid == null || i.read) return;
    try {
      await _userCol(uid, 'inbox').doc(i.id).update({'read': true});
    } catch (e) {
      debugPrint('Porchlight: markRead failed $e');
    }
  }

  Future<void> markAllRead() async {
    final uid = _uid;
    if (uid == null) return;
    final b = FirebaseFirestore.instance.batch();
    for (final i in inbox.where((i) => !i.read)) {
      b.update(_userCol(uid, 'inbox').doc(i.id), {'read': true});
    }
    try {
      await b.commit();
    } catch (e) {
      debugPrint('Porchlight: markAllRead failed $e');
    }
  }

  Future<void> clearInbox() async {
    final uid = _uid;
    if (uid == null) return;
    final b = FirebaseFirestore.instance.batch();
    for (final i in inbox) {
      b.delete(_userCol(uid, 'inbox').doc(i.id));
    }
    try {
      await b.commit();
    } catch (e) {
      debugPrint('Porchlight: clearInbox failed $e');
    }
  }
}

final notify = Notify.instance;
