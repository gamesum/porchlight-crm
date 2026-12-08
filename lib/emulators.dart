import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';

/// Local testing: `flutter run --dart-define=EMULATORS=true` points the app at
/// the Firebase emulators on this computer, so nothing touches the live
/// project. Off (and compiled out) everywhere else. Ports are the ones in
/// firebase.json; `EMULATOR_HOST` overrides the host (an Android emulator
/// reaches this computer at 10.0.2.2, which is the default there).
const useEmulators = bool.fromEnvironment('EMULATORS');
const _host = String.fromEnvironment('EMULATOR_HOST');

Future<void> connectEmulators() async {
  final host = _host.isNotEmpty
      ? _host
      : (!kIsWeb && defaultTargetPlatform == TargetPlatform.android ? '10.0.2.2' : 'localhost');
  debugPrint('Porchlight: USING THE FIREBASE EMULATORS at $host. Nothing here is live data.');
  FirebaseFirestore.instance.useFirestoreEmulator(host, 8080);
  await FirebaseAuth.instance.useAuthEmulator(host, 9099);
  FirebaseFunctions.instance.useFunctionsEmulator(host, 5001);
  await FirebaseStorage.instance.useStorageEmulator(host, 9199);
}
