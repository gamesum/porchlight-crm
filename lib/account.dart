import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';

import 'auth.dart';
import 'notify.dart';
import 'store.dart';
import 'team.dart';
import 'ui/shrink.dart';

/// Things a person does to their own account: profile picture and deletion.
class Account {
  Account._();

  static FirebaseFirestore get _db => FirebaseFirestore.instance;

  static Reference _avatarRef(String uid) => FirebaseStorage.instance.ref('users/$uid/avatar.jpg');

  /// Picks a photo, shrinks it on the phone, uploads it, and puts it on the
  /// profile and the roster. Null on success, '' if they backed out.
  static Future<String?> changePhoto(ImageSource source) async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return 'Not signed in.';
    final XFile? file;
    try {
      file = await ImagePicker().pickImage(
        source: source,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 82,
        preferredCameraDevice: CameraDevice.front,
      );
    } catch (e) {
      debugPrint('Porchlight: image pick failed $e');
      return source == ImageSource.camera
          ? 'Could not open the camera. Check Porchlight is allowed to use it in Settings.'
          : 'Could not open your photos.';
    }
    if (file == null) return '';
    try {
      final s = await shrinkPhoto(await file.readAsBytes(), maxSide: PhotoSize.avatar);
      final ref = _avatarRef(uid);
      await ref.putData(s.bytes, SettableMetadata(contentType: s.contentType, cacheControl: 'public, max-age=86400'));
      // A fresh URL each time, so phones holding the old picture in their
      // image cache fetch the new one.
      final url = await ref.getDownloadURL();
      return await team.setPhoto(url);
    } catch (e) {
      debugPrint('Porchlight: photo upload failed $e');
      return 'Could not upload that photo. Check your connection.';
    }
  }

  static Future<String?> removePhoto() async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return 'Not signed in.';
    try {
      await _avatarRef(uid).delete();
    } catch (_) {
      // Already gone is fine.
    }
    return team.setPhoto('');
  }

  /// Why this person cannot delete their account yet, or null if they can.
  /// An owner with teammates has to hand the company over first; the rules
  /// make ownership permanent, so that is a job for support.
  static String? blocker() {
    if (!team.isOwner) return null;
    final others = team.roster.where((m) => m.uid != Auth.instance.user?.uid && m.active).length;
    if (others == 0) return null;
    return 'You own ${team.orgName ?? 'this company'} and $others other '
        '${others == 1 ? 'person uses' : 'people use'} it. Deactivate everyone on the Team '
        'screen first, or email support to hand the company to someone else.';
  }

  /// Deletes the account. The caller must have re-authenticated in the last
  /// few minutes. [wipeDoors] also deletes the doors and leads they logged;
  /// otherwise those stay with the company, as business records.
  ///
  /// Order matters: everything that needs their permissions happens before
  /// the auth account goes, because after that they have none.
  static Future<String?> delete({required bool wipeDoors}) async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return 'Not signed in.';
    final block = blocker();
    if (block != null) return block;
    final org = team.orgId;

    try {
      if (org != null) {
        final orgRef = _db.collection('orgs').doc(org);
        if (wipeDoors || team.isOwner) {
          final mine = await orgRef.collection('houses').where('repId', isEqualTo: uid).get();
          await _deleteAll(mine.docs.map((d) => d.reference));
        }
        if (team.isOwner) {
          // Last one out closes the company.
          final code = team.joinCode;
          if (code != null) await _db.collection('joinCodes').doc(code).delete().catchError((_) {});
          await orgRef.delete();
        }
        await orgRef.collection('members').doc(uid).delete();
      }

      await notify.stop();
      final inbox = await _db.collection('users').doc(uid).collection('inbox').get();
      final tokens = await _db.collection('users').doc(uid).collection('tokens').get();
      await _deleteAll([...inbox.docs, ...tokens.docs].map((d) => d.reference));
      try {
        await _avatarRef(uid).delete();
      } catch (_) {}
      await _db.collection('users').doc(uid).delete();
    } catch (e) {
      debugPrint('Porchlight: account data delete failed $e');
      return 'Could not delete your data. Check your connection and try again.';
    }

    final err = await Auth.instance.deleteUser();
    if (err != null) return err.isEmpty ? 'Cancelled.' : err;
    await store.wipe(uid);
    return null;
  }

  static Future<void> _deleteAll(Iterable<DocumentReference> refs) async {
    final list = refs.toList();
    for (var i = 0; i < list.length; i += 400) {
      final b = _db.batch();
      for (final r in list.skip(i).take(400)) {
        b.delete(r);
      }
      await b.commit();
    }
  }
}
