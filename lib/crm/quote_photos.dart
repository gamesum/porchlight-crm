import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../auth.dart';
import '../store.dart';
import '../team.dart';
import '../ui/shrink.dart';
import '../theme.dart';

/// Photos on quote options: picked on the phone or computer, shrunk, and
/// uploaded to orgs/{org}/quotePhotos/. Returns the download URL, '' when
/// they backed out, or throws a message to show.
Future<String> uploadQuotePhoto(ImageSource source) async {
  final org = team.orgId;
  if (org == null) throw 'Join a team first.';
  final XFile? file;
  try {
    file = await ImagePicker().pickImage(source: source, maxWidth: 1800, maxHeight: 1800, imageQuality: 80);
  } catch (e) {
    debugPrint('Porchlight: quote photo pick failed $e');
    throw source == ImageSource.camera ? 'Could not open the camera.' : 'Could not open your photos.';
  }
  if (file == null) return '';
  try {
    final ref = FirebaseStorage.instance.ref('orgs/$org/quotePhotos/${Store.newId()}.jpg');
    final s = await shrinkPhoto(await file.readAsBytes(), fallbackType: file.mimeType ?? 'image/jpeg');
    await ref.putData(s.bytes, SettableMetadata(contentType: s.contentType, cacheControl: 'public, max-age=31536000',
            customMetadata: {'by': Auth.instance.user?.uid ?? ''}));
    return await ref.getDownloadURL();
  } catch (e) {
    debugPrint('Porchlight: quote photo upload failed $e');
    throw 'Could not upload that photo. Check your connection.';
  }
}

/// Removes the stored file behind [url]; the quote keeps working if it fails.
Future<void> deleteQuotePhoto(String url) async {
  try {
    await FirebaseStorage.instance.refFromURL(url).delete();
  } catch (e) {
    debugPrint('Porchlight: quote photo delete failed $e');
  }
}

void showPhoto(BuildContext context, String url) => showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        clipBehavior: Clip.antiAlias,
        child: Stack(children: [
          InteractiveViewer(child: Image.network(url, fit: BoxFit.contain)),
          Positioned(
            right: 4,
            top: 4,
            child: IconButton.filled(
              onPressed: () => Navigator.pop(ctx),
              style: IconButton.styleFrom(backgroundColor: Colors.black54),
              icon: const Icon(Icons.close_rounded, color: Colors.white),
            ),
          ),
        ]),
      ),
    );

/// A row of thumbnails. [onRemove] adds an x on each; [onAdd] adds a tile.
class PhotoStrip extends StatelessWidget {
  final List<String> urls;
  final void Function(String)? onRemove;
  final VoidCallback? onAdd;
  final bool busy;
  const PhotoStrip({super.key, required this.urls, this.onRemove, this.onAdd, this.busy = false});

  @override
  Widget build(BuildContext context) {
    if (urls.isEmpty && onAdd == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        for (final u in urls)
          Stack(clipBehavior: Clip.none, children: [
            InkWell(
              onTap: () => showPhoto(context, u),
              borderRadius: BorderRadius.circular(10),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.network(
                  u,
                  cacheWidth: 276,
                  width: 92,
                  height: 92,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                    width: 92,
                    height: 92,
                    color: C.field,
                    child: const Icon(Icons.broken_image_outlined, color: C.muted),
                  ),
                ),
              ),
            ),
            if (onRemove != null)
              Positioned(
                right: -8,
                top: -8,
                child: InkWell(
                  onTap: () => onRemove!(u),
                  child: const CircleAvatar(
                    radius: 12,
                    backgroundColor: C.ink,
                    child: Icon(Icons.close_rounded, size: 15, color: Colors.white),
                  ),
                ),
              ),
          ]),
        if (onAdd != null)
          InkWell(
            onTap: busy ? null : onAdd,
            borderRadius: BorderRadius.circular(10),
            child: Container(
              width: 92,
              height: 92,
              decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(10)),
              child: busy
                  ? const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.2)))
                  : const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(Icons.add_a_photo_outlined, color: C.blue),
                      SizedBox(height: 4),
                      Text('Photo', style: TextStyle(fontSize: 12.5, color: C.blue, fontWeight: FontWeight.w600)),
                    ]),
            ),
          ),
      ]),
    );
  }
}

/// Camera or library on a phone; the browser only has a file picker.
Future<ImageSource?> pickPhotoSource(BuildContext context) async {
  if (kIsWeb) return ImageSource.gallery;
  return showSheet<ImageSource>(
    context,
    (ctx) => SafeArea(
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        grabHandle(),
        ListTile(
          leading: const Icon(Icons.photo_camera_outlined),
          title: const Text('Take a photo'),
          onTap: () => Navigator.pop(ctx, ImageSource.camera),
        ),
        ListTile(
          leading: const Icon(Icons.photo_library_outlined),
          title: const Text('Choose from photos'),
          onTap: () => Navigator.pop(ctx, ImageSource.gallery),
        ),
      ])),
    ),
  );
}
