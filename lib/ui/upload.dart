import 'dart:io' show File;

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_compress/video_compress.dart';

import '../store.dart';
import '../team.dart';
import 'shrink.dart';
import 'put_upload_io.dart' if (dart.library.js_interop) 'put_upload_web.dart';

/// Picks a photo and puts it under orgs/{org}/{folder}/ (training or
/// inventory; managers only, see storage.rules). Returns the download URL,
/// '' if they backed out, or throws a message to show.
Future<String> pickAndUpload(String folder, {ImageSource source = ImageSource.gallery, double maxSide = 1600}) async {
  final org = team.orgId;
  if (org == null) throw 'Join a team first.';
  final XFile? file;
  try {
    file = await ImagePicker().pickImage(source: source, maxWidth: maxSide, maxHeight: maxSide, imageQuality: 84);
  } catch (e) {
    debugPrint('Porchlight: image pick failed $e');
    throw source == ImageSource.camera ? 'Could not open the camera.' : 'Could not open your photos.';
  }
  if (file == null) return '';
  try {
    final s = await shrinkPhoto(await file.readAsBytes(), maxSide: maxSide.round());
    final ref = FirebaseStorage.instance.ref('orgs/$org/$folder/${Store.newId()}.jpg');
    // Each upload gets a new name, so phones can keep it for a year.
    await ref.putData(s.bytes, SettableMetadata(contentType: s.contentType, cacheControl: 'public, max-age=31536000'));
    return await ref.getDownloadURL();
  } catch (e) {
    debugPrint('Porchlight: upload failed $e');
    throw 'Could not upload that photo. Check your connection.';
  }
}

/// Where a video upload is: compressing first (phones), then sending.
class VideoUploadState {
  final bool compressing;
  final double progress; // 0..1 of the current step
  final int sentBytes, totalBytes;
  final Duration? left;
  const VideoUploadState({this.compressing = false, this.progress = 0, this.sentBytes = 0, this.totalBytes = 0, this.left});

  String get label {
    if (compressing) return 'Making it smaller for upload… ${(progress * 100).round()}%';
    String mb(int b) => (b / 1048576).toStringAsFixed(b < 10485760 ? 1 : 0);
    final t = left == null ? '' : left!.inSeconds < 60 ? ' · under a minute left' : ' · about ${left!.inMinutes + 1} min left';
    return totalBytes == 0 ? 'Starting upload…' : 'Uploading ${mb(sentBytes)} of ${mb(totalBytes)} MB$t';
  }
}

/// Picks a video and puts it under orgs/{org}/trainingVideos/ (managers only,
/// up to 1 GB, see storage.rules). On a phone it is first re-encoded to 720p,
/// which usually cuts a phone video by 80-90% (a 111 MB clip took minutes to
/// send on a home connection). Returns the download URL, '' if they backed
/// out, or throws a message to show.
Future<String> pickAndUploadVideo({void Function(VideoUploadState)? onProgress}) async {
  final org = team.orgId;
  if (org == null) throw 'Join a team first.';
  final XFile? file;
  try {
    file = await ImagePicker().pickVideo(source: ImageSource.gallery);
  } catch (e) {
    debugPrint('Porchlight: video pick failed $e');
    throw 'Could not open your videos.';
  }
  if (file == null) return '';
  var path = file.path;
  var type = file.mimeType ?? 'video/mp4';
  var ext = RegExp(r'\.(mp4|mov|m4v|webm)$').firstMatch(file.name.toLowerCase())?.group(1) ?? 'mp4';
  if (!kIsWeb) {
    // Re-encode to 720p H.264. If it fails, send the original.
    Subscription? sub;
    try {
      onProgress?.call(const VideoUploadState(compressing: true));
      sub = VideoCompress.compressProgress$.subscribe((p) => onProgress?.call(VideoUploadState(compressing: true, progress: p / 100)));
      final out = await VideoCompress.compressVideo(path, quality: VideoQuality.Res1280x720Quality, includeAudio: true, deleteOrigin: false);
      final small = out?.path;
      if (small != null && await File(small).length() < await File(path).length()) {
        path = small;
        type = 'video/mp4';
        ext = 'mp4';
      }
    } catch (e) {
      debugPrint('Porchlight: video compress failed, sending the original $e');
    } finally {
      sub?.unsubscribe();
    }
  }
  final size = kIsWeb ? await file.length() : await File(path).length();
  if (size > 1024 * 1024 * 1024) throw 'That video is over 1 GB. Trim it or upload it to YouTube and paste the link.';
  // One streamed PUT to a Cloud Storage upload session the server opens (like
  // Drive); the Firebase SDK's small acknowledged chunks took most of an hour
  // for 111 MB. A dropped connection tries again from the start, twice.
  final start = DateTime.now();
  void sent(int n) {
    final secs = DateTime.now().difference(start).inMilliseconds / 1000;
    final rate = secs > 2 && n > 0 ? n / secs : 0;
    onProgress?.call(VideoUploadState(
      progress: size == 0 ? 0 : n / size, sentBytes: n, totalBytes: size,
      left: rate > 0 ? Duration(seconds: ((size - n) / rate).round()) : null,
    ));
  }

  Object? last;
  for (var attempt = 0; attempt < 3; attempt++) {
    try {
      final r = await FirebaseFunctions.instance.httpsCallable('videoUpload').call<Map<String, dynamic>>(
          {'org': org, 'op': 'start', 'size': size, 'contentType': type, 'ext': ext});
      final d = Map<String, dynamic>.from(r.data);
      await putToUrl(d['uri'] as String, path: kIsWeb ? file.path : path, size: size, type: type, onSent: sent);
      if (!kIsWeb) VideoCompress.deleteAllCache().catchError((_) => null);
      return d['url'] as String;
    } on FirebaseFunctionsException catch (e) {
      throw e.message ?? 'Could not start the upload.';
    } catch (e) {
      debugPrint('Porchlight: video upload attempt ${attempt + 1} failed $e');
      last = e;
    }
  }
  debugPrint('Porchlight: video upload failed $last');
  throw 'Could not upload that video. Check your connection and try again.';
}

/// True for a video uploaded with [pickAndUploadVideo] (played in the app).
bool isUploadedVideo(String url) => url.startsWith('https://firebasestorage.googleapis.com/') && url.contains('trainingVideos');
