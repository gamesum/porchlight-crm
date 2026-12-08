import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// One address suggestion, from Places or from the phone geocoder.
class Suggestion {
  final String label;
  final String? placeId; // Places prediction: needs resolving to coordinates
  final double? lat, lng; // geocoder hit: already located

  const Suggestion(this.label, {this.placeId, this.lat, this.lng});
}

/// Google Places autocomplete over the REST API.
///
/// SETUP: Google Maps keys from Google Cloud (same project as Firebase):
/// enable Maps SDK for Android and iOS, Maps JavaScript API and Places API
/// (New), make a restricted key per platform, then put them in
/// android/local.properties (MAPS_API_KEY), ios/Flutter/Secrets.xcconfig
/// and web/maps.key. About 20 minutes; a small company stays inside
/// Google's free monthly amount. SERVICES.md#google-maps.
///
/// The phone's own geocoder answers whole addresses, not partials, so it can
/// never behave like type-ahead. Places can.
///
/// This calls the REST endpoints rather than the native Places SDK because the
/// Flutter plugin for that SDK does not compile against current Places
/// versions. The same Android-restricted Maps key is reused: Google's web
/// services accept `X-Android-Package` and `X-Android-Cert` to satisfy an
/// "Android apps" key restriction, and both are read from the running app.
///
/// Speed matters more than anything here - a suggestion list that lands after
/// the next keystroke is useless. Three things keep it quick:
///   * one long-lived HTTP client, so TLS is negotiated once instead of per
///     keystroke (this is the single biggest win);
///   * an in-memory cache, so backspacing is instant;
///   * a warm-up call at startup that pays the handshake before the rep types.
class Places {
  Places._();
  static final Places instance = Places._();

  static const _channel = MethodChannel('org.porchlight.app/config');
  static const _host = 'places.googleapis.com';

  /// Kept open for the life of the app so each lookup reuses the connection.
  final http.Client _client = http.Client();

  String? _key, _pkg, _sha1;
  bool _tried = false;

  /// Places bills per *session*: all the keystrokes of one search plus the
  /// final details lookup count once, if they share a token. Rotated after
  /// each resolve.
  String? _session;

  /// query -> results. Small and short-lived; addresses do not change.
  final _cache = <String, List<Suggestion>>{};
  static const _cacheMax = 60;

  /// False when there is no key. The map falls back to the phone geocoder.
  bool get available => _key != null && _key!.isNotEmpty;

  Future<void> init() async {
    if (_tried) return;
    _tried = true;
    try {
      _key = await _channel.invokeMethod<String>('mapsApiKey');
      _pkg = await _channel.invokeMethod<String>('packageName');
      _sha1 = await _channel.invokeMethod<String>('signingSha1');
    } catch (_) {
      // Not on Android, or the channel is not up: stay unavailable.
    }
    if (available) unawaited(_warmUp());
  }

  /// Opens the TLS connection early so the first real keystroke is not the one
  /// paying for the handshake. The response is discarded.
  Future<void> _warmUp() async {
    try {
      await _client
          .post(Uri.https(_host, '/v1/places:autocomplete'),
              headers: _headers(), body: jsonEncode({'input': 'warmup'}))
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  String _newSession() {
    final r = Random();
    return List.generate(16, (_) => r.nextInt(16).toRadixString(16)).join();
  }

  Map<String, String> _headers([String? fieldMask]) => {
        'Content-Type': 'application/json',
        'X-Goog-Api-Key': _key ?? '',
        if (_pkg != null) 'X-Android-Package': _pkg!,
        if (_sha1 != null) 'X-Android-Cert': _sha1!,
        if (fieldMask != null) 'X-Goog-FieldMask': fieldMask,
      };

  /// Type-ahead predictions, biased to [lat]/[lng] so a bare house number
  /// resolves on the street the rep is standing on.
  Future<List<Suggestion>> autocomplete(String query, {double? lat, double? lng}) async {
    final q = query.trim();
    if (!available || q.isEmpty) return const [];

    final hit = _cache[q.toLowerCase()];
    if (hit != null) return hit;

    _session ??= _newSession();
    try {
      final body = <String, dynamic>{
        'input': q,
        'includedRegionCodes': ['us'],
        'sessionToken': _session,
        if (lat != null && lng != null)
          'locationBias': {
            'circle': {
              'center': {'latitude': lat, 'longitude': lng},
              'radius': 30000.0,
            },
          },
      };
      final r = await _client
          .post(Uri.https(_host, '/v1/places:autocomplete'),
              headers: _headers(), body: jsonEncode(body))
          .timeout(const Duration(seconds: 6));
      if (r.statusCode != 200) {
        debugPrint('Porchlight: Places autocomplete ${r.statusCode}: ${r.body}');
        return const [];
      }
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final out = <Suggestion>[];
      for (final s in (j['suggestions'] as List? ?? const [])) {
        final p = (s as Map)['placePrediction'] as Map?;
        if (p == null) continue;
        final text = (p['text'] as Map?)?['text'] as String?;
        final id = p['placeId'] as String?;
        if (text == null || id == null) continue;
        out.add(Suggestion(text, placeId: id));
      }
      if (_cache.length >= _cacheMax) _cache.remove(_cache.keys.first);
      _cache[q.toLowerCase()] = out;
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Turns a prediction into coordinates. Null if the lookup fails.
  /// Closes the billing session.
  Future<(double, double)?> resolve(String placeId) async {
    if (!available) return null;
    final token = _session;
    _session = null; // this search is done; the next one starts a new session
    try {
      final uri = Uri.https(_host, '/v1/places/$placeId',
          token == null ? null : {'sessionToken': token});
      final r = await _client
          .get(uri, headers: _headers('location'))
          .timeout(const Duration(seconds: 6));
      if (r.statusCode != 200) {
        debugPrint('Porchlight: Places details ${r.statusCode}: ${r.body}');
        return null;
      }
      final loc = (jsonDecode(r.body) as Map<String, dynamic>)['location'] as Map?;
      final lat = (loc?['latitude'] as num?)?.toDouble();
      final lng = (loc?['longitude'] as num?)?.toDouble();
      if (lat == null || lng == null) return null;
      return (lat, lng);
    } catch (_) {
      return null;
    }
  }
}
