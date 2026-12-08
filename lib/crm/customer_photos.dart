import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../auth.dart';
import '../store.dart';
import '../team.dart';
import '../theme.dart';
import '../ui/shrink.dart';
import '../utils.dart';
import 'jobs.dart';

/// One photo on a customer page: orgs/{org}/customers/{id}/photos/{photoId}
/// { url, path, note, by, byName, at }. The file is in Storage at [path].
class CustomerPhoto {
  final String id, url, path, note, by, byName;
  final DateTime? at;
  CustomerPhoto.fromJson(this.id, Map<String, dynamic> j)
      : url = j['url'] as String? ?? '',
        path = j['path'] as String? ?? '',
        note = j['note'] as String? ?? '',
        by = j['by'] as String? ?? '',
        byName = j['byName'] as String? ?? '',
        at = (j['at'] as Timestamp?)?.toDate();
}

CollectionReference<Map<String, dynamic>> _col(String cid) =>
    FirebaseFirestore.instance.collection('orgs/${team.orgId}/customers/$cid/photos');

/// The Photos section of a customer page: their house, the runs, anything worth
/// remembering, each with a note. Team only; customers never see these.
/// Installers reach it from their job (they can't open customer pages), to
/// plan the install and add their own pictures.
class CustomerPhotosSection extends StatefulWidget {
  const CustomerPhotosSection({super.key, required this.customerId});
  final String customerId;
  @override
  State<CustomerPhotosSection> createState() => _CustomerPhotosSectionState();
}

class _CustomerPhotosSectionState extends State<CustomerPhotosSection> {
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _stream =
      _col(widget.customerId).orderBy('at', descending: true).snapshots();
  int uploading = 0;

  Future<void> _add() async {
    final m = ScaffoldMessenger.of(context);
    final src = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (!kIsWeb)
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Take a photo'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Choose photos'),
            onTap: () => Navigator.pop(ctx, ImageSource.gallery),
          ),
        ]),
      ),
    );
    if (src == null) return;
    final List<XFile> files;
    try {
      final picker = ImagePicker();
      files = src == ImageSource.camera
          ? [if (await picker.pickImage(source: src, maxWidth: 2000, maxHeight: 2000, imageQuality: 80) case final f?) f]
          : await picker.pickMultiImage(maxWidth: 2000, maxHeight: 2000, imageQuality: 80, limit: 20);
    } catch (e) {
      debugPrint('Porchlight: customer photo pick failed $e');
      return snack(m, src == ImageSource.camera ? 'Could not open the camera.' : 'Could not open your photos.');
    }
    if (files.isEmpty || !mounted) return;
    final note = await _askNote(context, files.length == 1 ? 'Note for this photo' : 'Note for these ${files.length} photos');
    if (note == null) return;
    setState(() => uploading += files.length);
    var failed = 0;
    for (final f in files) {
      try {
        final path = 'orgs/${team.orgId}/customerPhotos/${widget.customerId}/${Store.newId()}.jpg';
        final ref = FirebaseStorage.instance.ref(path);
        final s = await shrinkPhoto(await f.readAsBytes(), fallbackType: f.mimeType ?? 'image/jpeg');
        await ref.putData(s.bytes, SettableMetadata(contentType: s.contentType, cacheControl: 'private, max-age=31536000',
            customMetadata: {'by': Auth.instance.user?.uid ?? ''}));
        await _col(widget.customerId).add({
          'url': await ref.getDownloadURL(), 'path': path, 'note': note,
          'by': Auth.instance.user?.uid ?? '', 'byName': team.me?.name ?? '', 'at': FieldValue.serverTimestamp(),
        });
      } catch (e) {
        debugPrint('Porchlight: customer photo upload failed $e');
        failed++;
      }
      if (mounted) setState(() => uploading--);
    }
    if (failed > 0) snack(m, failed == files.length ? 'Could not upload. Check your connection.' : '$failed did not upload.');
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _stream,
        builder: (context, snap) {
          final photos = (snap.data?.docs ?? const []).map((d) => CustomerPhoto.fromJson(d.id, d.data())).toList();
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 18, bottom: 6),
              child: Row(children: [
                Expanded(
                  child: Text(photos.isEmpty ? 'Photos' : 'Photos · ${photos.length}',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                ),
                TextButton.icon(
                  onPressed: _add,
                  icon: const Icon(Icons.add_a_photo_outlined, size: 20),
                  label: const Text('Add photos'),
                ),
              ]),
            ),
            if (photos.isEmpty && uploading == 0)
              const Text('Their house, the runs, anything worth remembering. Only your team sees these.',
                  style: TextStyle(color: C.muted)),
            if (photos.isNotEmpty || uploading > 0)
              GridView.count(
                crossAxisCount: 3,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
                children: [
                  for (var i = 0; i < uploading; i++)
                    Container(
                      decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(10)),
                      child: const Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
                    ),
                  for (final p in photos) _tile(context, p, photos),
                ],
              ),
          ]);
        },
      );

  Widget _tile(BuildContext context, CustomerPhoto p, List<CustomerPhoto> all) => GestureDetector(
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => _PhotoViewer(customerId: widget.customerId, photos: all, start: all.indexOf(p)))),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Stack(fit: StackFit.expand, children: [
            // Small decode size: a grid of full photos is what makes scrolling stutter.
            Image.network(p.url, fit: BoxFit.cover, cacheWidth: 360,
                errorBuilder: (_, __, ___) => Container(color: C.field, child: const Icon(Icons.broken_image_outlined))),
            if (p.note.isNotEmpty)
              Positioned(
                left: 0, right: 0, bottom: 0,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(6, 10, 6, 4),
                  decoration: const BoxDecoration(
                      gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black54])),
                  child: Text(p.note, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 11.5, height: 1.2)),
                ),
              ),
          ]),
        ),
      );
}

Future<String?> _askNote(BuildContext context, String title, {String initial = ''}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        maxLines: 4,
        minLines: 2,
        maxLength: 2000,
        decoration: const InputDecoration(hintText: 'e.g. Front roofline, outlet behind the garage bush'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Save')),
      ],
    ),
  );
}

/// Full-screen photos: swipe between them, edit the note, delete.
class _PhotoViewer extends StatefulWidget {
  const _PhotoViewer({required this.customerId, required this.photos, required this.start});
  final String customerId;
  final List<CustomerPhoto> photos;
  final int start;
  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  late final ctl = PageController(initialPage: widget.start);
  late int i = widget.start;
  late final notes = {for (final p in widget.photos) p.id: p.note};

  CustomerPhoto get p => widget.photos[i];

  Future<void> _edit() async {
    final n = await _askNote(context, 'Note', initial: notes[p.id] ?? '');
    if (n == null) return;
    setState(() => notes[p.id] = n);
    await _col(widget.customerId).doc(p.id).update({'note': n});
  }

  Future<void> _delete() async {
    final nav = Navigator.of(context), m = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this photo?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete', style: TextStyle(color: C.red))),
        ],
      ),
    );
    if (ok != true) return;
    final photo = p;
    try {
      await _col(widget.customerId).doc(photo.id).delete();
      if (photo.path.isNotEmpty) await FirebaseStorage.instance.ref(photo.path).delete().catchError((_) {});
      nav.pop();
    } catch (_) {
      snack(m, 'Only whoever added it, or a manager, can delete it.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final mine = p.by == Auth.instance.user?.uid;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text('${i + 1} of ${widget.photos.length}'),
        actions: [
          IconButton(tooltip: 'Edit note', icon: const Icon(Icons.edit_note_rounded), onPressed: _edit),
          IconButton(tooltip: mine ? 'Delete' : 'Delete (managers)', icon: const Icon(Icons.delete_outline_rounded), onPressed: _delete),
        ],
      ),
      body: Column(children: [
        Expanded(
          child: PageView.builder(
            controller: ctl,
            itemCount: widget.photos.length,
            onPageChanged: (n) => setState(() => i = n),
            itemBuilder: (_, n) => InteractiveViewer(
              maxScale: 5,
              child: Center(child: Image.network(widget.photos[n].url, fit: BoxFit.contain)),
            ),
          ),
        ),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          color: Colors.black,
          child: SafeArea(
            top: false,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if ((notes[p.id] ?? '').isNotEmpty)
                Text(notes[p.id]!, style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.35)),
              Text(
                [if (p.byName.isNotEmpty) p.byName, if (p.at != null) fmtDay(p.at!)].join(' · '),
                style: const TextStyle(color: Colors.white60, fontSize: 13),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// Installers: the photos of the customer on [job], from the job card. The
/// rules let them in only while they are on the job's crew: this writes the
/// pointer (crewAccess/{customerId}_{uid} -> the job) the rules check.
Future<void> showJobPhotos(BuildContext context, Job job) async {
  await ensureCrewAccess(job);
  if (!context.mounted) return;
  await _photosSheet(context, job);
}

/// The crew's pass to a customer's photos and install handoff: points at
/// [job]; the rules check they are still on its crew every read.
Future<void> ensureCrewAccess(Job job) async {
  final uid = team.me?.uid ?? '';
  if (!team.runsCrm && job.crew.contains(uid)) {
    try {
      await FirebaseFirestore.instance.doc('orgs/${team.orgId}/crewAccess/${job.customerId}_$uid').set({
        'customerId': job.customerId,
        'uid': uid,
        'jobId': job.id,
      });
    } catch (e) {
      debugPrint('Porchlight: crew photo access failed $e');
    }
  }
}

Future<void> _photosSheet(BuildContext context, Job job) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: .8,
      maxChildSize: .95,
      builder: (ctx, scroll) => ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 30), children: [
        Text('${job.customerName}: photos', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
        if (job.address.isNotEmpty) Text(job.address, style: const TextStyle(color: C.ink2)),
        const SizedBox(height: 4),
        const Text('Plan the install from these. Add your own: the roofline, power, where the controller goes.',
            style: TextStyle(color: C.ink2, fontSize: 13)),
        const SizedBox(height: 10),
        CustomerPhotosSection(customerId: job.customerId),
      ]),
    ),
  );
}
