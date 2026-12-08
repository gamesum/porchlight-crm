import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// App-wide switches read from Firestore config/app at launch:
///
///   minBuild:   int     builds below this must update before continuing
///   message:    string  optional, shown on the update screen
///   androidUrl: string  Play listing
///   iosUrl:     string  App Store listing
///
/// Written from the console only (the rules refuse client writes). Lets a
/// breaking data change ship without old installs writing the old shape.
class AppConfig {
  AppConfig._();

  static String version = '';
  static int build = 0;
  static int minBuild = 0;
  static String message = '';
  static String storeUrl = '';

  static bool get mustUpdate => minBuild > 0 && build > 0 && build < minBuild;

  /// Flips to true if the check (run in the background) finds this build too
  /// old. The auth gate listens, so launch never waits on the network.
  static final needsUpdate = ValueNotifier<bool>(false);

  static Future<void> load() async {
    // The web build is always the latest one: nothing to force.
    if (kIsWeb) return;
    try {
      final info = await PackageInfo.fromPlatform();
      version = info.version;
      build = int.tryParse(info.buildNumber) ?? 0;
    } catch (e) {
      debugPrint('Porchlight: package info failed $e');
    }
    try {
      // Never hold up launch for this: a slow network just skips the check.
      final d = await FirebaseFirestore.instance
          .collection('config')
          .doc('app')
          .get()
          .timeout(const Duration(seconds: 4));
      final j = d.data() ?? const {};
      minBuild = (j['minBuild'] as num?)?.toInt() ?? 0;
      message = j['message'] as String? ?? '';
      storeUrl = (defaultTargetPlatform == TargetPlatform.iOS ? j['iosUrl'] : j['androidUrl']) as String? ?? '';
      needsUpdate.value = mustUpdate;
    } catch (e) {
      debugPrint('Porchlight: config read skipped $e');
    }
  }
}

/// App Check's reCAPTCHA Enterprise site key for the web app (Google Cloud >
/// Fraud Defense > "Porchlight web"). Public by design: every browser gets it.
/// SETUP: optional. Empty = no App Check on the web. SETUP.md, App Check.
const appCheckSiteKey = '';
