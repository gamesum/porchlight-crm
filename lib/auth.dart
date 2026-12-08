import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';

import 'notify.dart';

/// Thin wrapper over Firebase Auth.
///
/// Three ways in: email + password, Google, or Apple. All land on the same
/// uid namespace, so a rep's pins follow whichever they used.
class Auth {
  Auth._();
  static final Auth instance = Auth._();

  final FirebaseAuth _fb = FirebaseAuth.instance;

  User? get user => _fb.currentUser;
  bool get signedIn => _fb.currentUser != null;
  Stream<User?> get changes => _fb.authStateChanges();

  /// A display name to seed the roster with, best effort.
  String get suggestedName {
    final u = _fb.currentUser;
    if (u == null) return '';
    if ((u.displayName ?? '').isNotEmpty) return u.displayName!;
    final email = u.email ?? '';
    if (email.contains('@')) return email.split('@').first;
    return u.phoneNumber ?? '';
  }

  // ---------- email + password ----------

  /// Signs in with email and password. If they had just tried Google or
  /// Apple with this same email (see [_pending]), that sign-in is linked to
  /// the account now, so next time either one works.
  Future<String?> signInEmail(String email, String password) => _guard(() async {
        final r = await _fb.signInWithEmailAndPassword(email: email.trim(), password: password);
        final p = _pending;
        if (p != null && _pendingEmail == email.trim().toLowerCase()) {
          _pending = null;
          try {
            await r.user?.linkWithCredential(p);
            linkedNote = 'Linked. You can sign in with ${_providerName(p.providerId)} from now on.';
          } catch (e) {
            debugPrint('Porchlight: linking after sign-in failed $e');
          }
        }
      });

  // ---------- one person, several ways in ----------
  //
  // Firebase keeps one account per email. Someone who made a password login
  // and later taps Google or Apple gets account-exists-with-different-
  // credential; the Google/Apple credential is kept here, they sign in with
  // their password, and signInEmail links it. From Account they can also link
  // Google or Apple themselves while signed in (linkGoogle / linkApple).

  AuthCredential? _pending;
  String? _pendingEmail;

  /// Said once after a link, for the sign-in screen or Account to show.
  String? linkedNote;

  static String _providerName(String id) => switch (id) {
        'google.com' => 'Google',
        'apple.com' => 'Apple',
        'password' => 'email and password',
        _ => id,
      };

  /// Remembers the Google/Apple sign-in an existing password account
  /// blocked, and says what to do.
  Never _keepPending(FirebaseAuthException e) {
    _pending = e.credential;
    _pendingEmail = e.email?.toLowerCase();
    throw FirebaseAuthException(
      code: 'account-exists-with-different-credential',
      message: '${e.email ?? 'That email'} already has a Porchlight login with a password. '
          'Sign in with your email and password once, and ${_providerName(e.credential?.providerId ?? '')} '
          'is linked to it so it works next time.',
    );
  }

  /// Adds Google sign-in to the account signed in now.
  Future<String?> linkGoogle() => _guard(() async {
        final u = _fb.currentUser;
        if (u == null) throw FirebaseAuthException(code: 'no-current-user');
        if (kIsWeb) {
          await u.linkWithPopup(GoogleAuthProvider());
          return;
        }
        final google = GoogleSignIn.instance;
        await google.initialize();
        final account = await google.authenticate();
        final idToken = account.authentication.idToken;
        if (idToken == null) throw FirebaseAuthException(code: 'no-id-token');
        await u.linkWithCredential(GoogleAuthProvider.credential(idToken: idToken));
      });

  /// Adds Sign in with Apple to the account signed in now.
  Future<String?> linkApple() => _guard(() async {
        final u = _fb.currentUser;
        if (u == null) throw FirebaseAuthException(code: 'no-current-user');
        if (kIsWeb) {
          await u.linkWithPopup(_appleProvider());
        } else {
          final r = await u.linkWithProvider(_appleProvider());
          _appleCode = r.additionalUserInfo?.authorizationCode ?? _appleCode;
        }
      });

  Future<String?> createEmail(String email, String password) =>
      _guard(() => _fb.createUserWithEmailAndPassword(email: email.trim(), password: password));

  /// Puts the sign-up name on the auth account too, so it follows the rep.
  Future<void> setName(String name) async {
    final u = _fb.currentUser;
    if (u == null || name.trim().isEmpty) return;
    try {
      await u.updateDisplayName(name.trim());
    } catch (_) {}
  }

  Future<String?> resetPassword(String email) =>
      _guard(() => _fb.sendPasswordResetEmail(email: email.trim()));

  // ---------- Google ----------

  Future<String?> signInGoogle() => _guard(() async {
        // google_sign_in 7 cannot authenticate() on the web (it only renders
        // its own button), so the browser uses Firebase's popup instead.
        try {
          if (kIsWeb) {
            await _fb.signInWithPopup(GoogleAuthProvider());
            return;
          }
          final google = GoogleSignIn.instance;
          // On Android the client ids come from google-services.json.
          await google.initialize();
          final account = await google.authenticate();
          final idToken = account.authentication.idToken;
          if (idToken == null) throw FirebaseAuthException(code: 'no-id-token');
          await _fb.signInWithCredential(GoogleAuthProvider.credential(idToken: idToken));
        } on FirebaseAuthException catch (e) {
          if (e.code == 'account-exists-with-different-credential') _keepPending(e);
          rethrow;
        }
      });

  // ---------- Apple ----------
  //
  // Firebase drives the whole flow: native sheet on iOS, a web page on
  // Android. Needs the Apple provider switched on in the Firebase console
  // (Services ID, Team ID, key) and the Sign in with Apple capability on the
  // iOS target. See SETUP.md.

  /// Apple hands out an authorization code at sign-in. Apple requires apps
  /// to revoke it when the account is deleted, so the latest one is kept.
  String? _appleCode;

  Future<String?> signInApple() => _guard(() async {
        try {
          final r = kIsWeb ? await _fb.signInWithPopup(_appleProvider()) : await _fb.signInWithProvider(_appleProvider());
          _appleCode = r.additionalUserInfo?.authorizationCode ?? _appleCode;
        } on FirebaseAuthException catch (e) {
          if (e.code == 'account-exists-with-different-credential') _keepPending(e);
          rethrow;
        }
      });

  AppleAuthProvider _appleProvider() => AppleAuthProvider()
    ..addScope('email')
    ..addScope('name');

  // ---------- account ----------

  /// The sign-in methods on this account: 'password', 'google.com',
  /// 'apple.com'.
  List<String> get providers => [for (final p in _fb.currentUser?.providerData ?? const <UserInfo>[]) p.providerId];

  bool get hasPassword => providers.contains('password');

  /// Proves it is really them before something destructive. Password
  /// accounts type their password; Google and Apple accounts go through
  /// that provider again.
  Future<String?> reauthenticate({String password = ''}) => _guard(() async {
        final u = _fb.currentUser;
        if (u == null) throw FirebaseAuthException(code: 'no-current-user');
        if (hasPassword) {
          if (password.isEmpty) throw FirebaseAuthException(code: 'missing-password');
          await u.reauthenticateWithCredential(
              EmailAuthProvider.credential(email: u.email ?? '', password: password));
        } else if (providers.contains('apple.com')) {
          final r = await u.reauthenticateWithProvider(_appleProvider());
          _appleCode = r.additionalUserInfo?.authorizationCode ?? _appleCode;
        } else if (providers.contains('google.com') && kIsWeb) {
          await u.reauthenticateWithPopup(GoogleAuthProvider());
        } else if (providers.contains('google.com')) {
          final google = GoogleSignIn.instance;
          await google.initialize();
          final account = await google.authenticate();
          final idToken = account.authentication.idToken;
          if (idToken == null) throw FirebaseAuthException(code: 'no-id-token');
          await u.reauthenticateWithCredential(GoogleAuthProvider.credential(idToken: idToken));
        }
      });

  Future<String?> changePassword(String current, String next) => _guard(() async {
        final u = _fb.currentUser;
        if (u == null) throw FirebaseAuthException(code: 'no-current-user');
        if (next.length < 10) throw FirebaseAuthException(code: 'weak-password');
        await u.reauthenticateWithCredential(EmailAuthProvider.credential(email: u.email ?? '', password: current));
        await u.updatePassword(next);
      });

  /// Deletes the Firebase account itself. The caller removes their data
  /// first, while they still have permission to. Apple sign-ins also get
  /// their token revoked, which Apple requires.
  Future<String?> deleteUser() => _guard(() async {
        final u = _fb.currentUser;
        if (u == null) throw FirebaseAuthException(code: 'no-current-user');
        final code = _appleCode;
        if (providers.contains('apple.com') && code != null && !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
          try {
            await _fb.revokeTokenWithAuthorizationCode(code);
          } catch (e) {
            debugPrint('Porchlight: Apple token revoke failed $e');
          }
        }
        await u.delete();
        _appleCode = null;
        try {
          await GoogleSignIn.instance.signOut();
        } catch (_) {}
      });

  // ---------- out ----------

  Future<void> signOut() async {
    // Stop pushes to this phone first, while the token doc is still ours to
    // delete.
    await notify.stop();
    try {
      await GoogleSignIn.instance.signOut();
    } catch (_) {}
    await _fb.signOut();
  }

  // ---------- plumbing ----------

  /// Runs [op] and turns any failure into a sentence worth showing. Returns
  /// null on success.
  Future<String?> _guard(Future<void> Function() op) async {
    try {
      await op();
      return null;
    } catch (e) {
      return _message(e);
    }
  }

  static String _message(Object e) {
    if (e is FirebaseAuthException) {
      return switch (e.code) {
        'invalid-email' => 'That email does not look right.',
        'user-disabled' => 'That account has been turned off.',
        'user-not-found' || 'wrong-password' || 'invalid-credential' => 'Wrong email or password.',
        'email-already-in-use' => 'That email already has an account. Sign in instead.',
        'weak-password' => 'Use a longer, harder to guess password.',
        'operation-not-allowed' => 'That sign-in method is not enabled in Firebase.',
        'too-many-requests' => 'Too many tries. Wait a minute.',
        'invalid-phone-number' => 'That phone number does not look right.',
        'invalid-verification-code' => 'That code is not right.',
        'session-expired' => 'That code expired. Send a new one.',
        'network-request-failed' => 'No connection.',
        'no-id-token' => 'Google sign-in did not complete.',
        'missing-password' => 'Enter your password.',
        'requires-recent-login' => 'For safety, sign in again and retry.',
        'web-context-canceled' || 'web-context-cancelled' || 'canceled' || 'cancelled' ||
            'popup-closed-by-user' || 'cancelled-popup-request' => '',
        'popup-blocked' => 'The browser blocked the Google window. Allow pop-ups and try again.',
        'user-mismatch' => 'That is a different account from the one signed in.',
        'account-exists-with-different-credential' =>
          e.message ?? 'That email already has a Porchlight login. Sign in the way you did before.',
        'credential-already-in-use' =>
          'That account already has its own Porchlight login. Sign in with it and delete that login first, or ask support.',
        'provider-already-linked' => 'That is already linked to your account.',
        'no-current-user' => 'Not signed in.',
        _ => e.message ?? 'Something went wrong (${e.code}).',
      };
    }
    if (e is GoogleSignInException) {
      if (e.code == GoogleSignInExceptionCode.canceled) return '';
      return 'Google sign-in failed.';
    }
    debugPrint('Porchlight: auth error $e');
    return 'Something went wrong.';
  }
}
