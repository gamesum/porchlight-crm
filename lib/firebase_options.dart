// Placeholder. Point Porchlight at your own Firebase project with:
//
//   dart pub global activate flutterfire_cli
//   flutterfire configure
//
// which overwrites this file. See SETUP.md.
// ignore_for_file: type=lint
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) return web;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
        return ios;
      default:
        throw UnsupportedError('Porchlight runs on Android, iOS and the web.');
    }
  }

  static const _todo = 'run flutterfire configure';

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: _todo, appId: _todo, messagingSenderId: _todo, projectId: _todo, storageBucket: _todo,
  );

  static const FirebaseOptions web = FirebaseOptions(
    apiKey: _todo, appId: _todo, messagingSenderId: _todo, projectId: _todo, authDomain: _todo, storageBucket: _todo,
  );

  static const FirebaseOptions ios = FirebaseOptions(
    apiKey: _todo, appId: _todo, messagingSenderId: _todo, projectId: _todo, storageBucket: _todo, iosBundleId: _todo,
  );
}
