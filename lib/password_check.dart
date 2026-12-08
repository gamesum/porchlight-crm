import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// New passwords: long enough, not about the person, not a known leaked one.
///
/// The leak check uses Have I Been Pwned's range API (k-anonymity): only the
/// first 5 hex characters of the password's SHA-1 leave the device, and the
/// answer is every leaked hash with that prefix, padded so its size says
/// nothing. If the service cannot be reached the check is skipped; the
/// length and content rules still apply.
class PasswordCheck {
  static const minLength = 10;

  /// Null = fine; else what to tell the person.
  static Future<String?> problem(String password, {String email = '', List<String> names = const []}) async {
    final local = rules(password, email: email, names: names);
    if (local != null) return local;
    final n = await timesLeaked(password);
    if (n > 0) {
      return 'That password has shown up in a data breach${n > 1 ? ' ${_count(n)} times' : ''}. Pick one you have not used anywhere else.';
    }
    return null;
  }

  /// The checks that need no network.
  static String? rules(String password, {String email = '', List<String> names = const []}) {
    final p = password;
    if (p.length < minLength) return 'Use at least $minLength characters. A few words together is easy to remember.';
    if (p.length > 128) return 'Use 128 characters or fewer.';
    if (RegExp(r'^(.)\1+$').hasMatch(p))
      return 'That password is one character repeated. Pick something harder to guess.';
    final low = p.toLowerCase();
    if (_sequence(low)) return 'That password is a simple sequence. Pick something harder to guess.';
    final user = email.split('@').first.toLowerCase();
    final words =
        [user, ...names.map((n) => n.toLowerCase().trim()), 'porchlight', 'password'].where((w) => w.length >= 4);
    for (final w in words) {
      if (low.contains(w) && low.length - w.length < 6) {
        return 'Keep your name, email and "password" out of it, or add more to it.';
      }
    }
    return null;
  }

  static bool _sequence(String s) {
    const runs = ['01234567890123456789', 'abcdefghijklmnopqrstuvwxyz', 'qwertyuiop', 'asdfghjkl', 'zxcvbnm'];
    for (final r in runs) {
      if (r.contains(s) || r.split('').reversed.join().contains(s)) return true;
    }
    return false;
  }

  static String _count(int n) => n >= 1000000
      ? '${(n / 1000000).toStringAsFixed(1)} million'
      : n >= 1000
          ? '${(n / 1000).round()} thousand'
          : '$n';

  /// How often the password appears in known breaches (0 = not found, or the
  /// service could not be reached).
  static Future<int> timesLeaked(String password, {http.Client? client}) async {
    final hash = sha1.convert(utf8.encode(password)).toString().toUpperCase();
    final prefix = hash.substring(0, 5), rest = hash.substring(5);
    final c = client ?? http.Client();
    try {
      final r = await c.get(Uri.parse('https://api.pwnedpasswords.com/range/$prefix'),
          headers: {'Add-Padding': 'true'}).timeout(const Duration(seconds: 6));
      if (r.statusCode != 200) return 0;
      return countIn(r.body, rest);
    } catch (e) {
      debugPrint('Porchlight: leaked-password check skipped $e');
      return 0;
    } finally {
      if (client == null) c.close();
    }
  }

  /// [body]: lines of "SUFFIX:COUNT" (padding lines have count 0).
  @visibleForTesting
  static int countIn(String body, String suffix) {
    for (final line in const LineSplitter().convert(body)) {
      final i = line.indexOf(':');
      if (i > 0 && line.substring(0, i).trim().toUpperCase() == suffix) {
        return int.tryParse(line.substring(i + 1).trim()) ?? 0;
      }
    }
    return 0;
  }
}
