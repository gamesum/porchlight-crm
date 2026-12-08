import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../store.dart';
import '../team.dart';
import '../theme.dart';

/// Picks a logo, shrinks it, and uploads it to orgs/{org}/logo/. Returns the
/// download URL, '' when they backed out, or throws a message to show. The
/// org doc is not touched until the owner saves.
Future<String> uploadLogo() async {
  final org = team.orgId;
  if (org == null) throw 'Join a team first.';
  final XFile? file;
  try {
    file = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 800, maxHeight: 800, imageQuality: 90);
  } catch (e) {
    debugPrint('Porchlight: logo pick failed $e');
    throw 'Could not open your photos.';
  }
  if (file == null) return '';
  try {
    final type = file.mimeType ?? (file.name.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg');
    final ref = FirebaseStorage.instance.ref('orgs/$org/logo/${Store.newId()}.${type == 'image/png' ? 'png' : 'jpg'}');
    await ref.putData(await file.readAsBytes(), SettableMetadata(contentType: type, cacheControl: 'public, max-age=31536000'));
    return await ref.getDownloadURL();
  } catch (e) {
    debugPrint('Porchlight: logo upload failed $e');
    throw 'Could not upload that logo. Check your connection.';
  }
}

/// The company logo, or the company initials on a dark tile when there is none.
class CompanyLogo extends StatelessWidget {
  final String url, name;
  final double size;
  const CompanyLogo({super.key, required this.url, required this.name, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(size / 5);
    final initials = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: C.ink, borderRadius: r),
      alignment: Alignment.center,
      child: Text(
        name.trim().split(RegExp(r'\s+')).take(2).map((w) => w.isEmpty ? '' : w[0]).join().toUpperCase(),
        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: size * 0.37),
      ),
    );
    if (url.isEmpty) return initials;
    return ClipRRect(
      borderRadius: r,
      child: Container(
        width: size,
        height: size,
        color: Colors.white,
        child: Image.network(url, cacheWidth: 400, fit: BoxFit.contain, errorBuilder: (_, __, ___) => initials),
      ),
    );
  }
}

/// Primary, secondary, accent when the owner has not picked any. Same as the
/// defaults in functions/index.js (brandOf).
const brandDefaults = ('#0F2842', '#EEF2F8', '#0B5CFF');

final _hexRe = RegExp(r'^#[0-9A-Fa-f]{6}$');

/// "#RRGGBB" to a Color, or [fallback] when empty or malformed.
Color hexColor(String hex, String fallback) {
  final h = _hexRe.hasMatch(hex) ? hex : fallback;
  return Color(int.parse('FF${h.substring(1)}', radix: 16));
}

/// White or ink, whichever reads on [bg].
Color onColor(Color bg) => bg.computeLuminance() > 0.45 ? C.ink : Colors.white;

const _presets = [
  '#0F0F11', '#0F2842', '#1F2733', '#14532D', '#7C2D12', '#4C1D95',
  '#D4A43A', '#F0C04A', '#0B5CFF', '#16A34A', '#E5484D', '#EC4899',
  '#FFFFFF', '#F4EEDF', '#EEF2F8', '#F1F5F9', '#ECFDF5', '#FEF3C7',
];

/// One brand color: swatch, name, what it paints, and a picker.
class BrandColorField extends StatelessWidget {
  final String label, use, value, fallback;
  final bool enabled;
  final ValueChanged<String> onChanged;
  const BrandColorField(this.label, this.use, this.value, this.fallback,
      {super.key, required this.enabled, required this.onChanged});

  Future<void> _pick(BuildContext context) async {
    final hexC = TextEditingController(text: value.isEmpty ? fallback : value);
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          scrollable: true,
          title: Text('$label color'),
          content: SizedBox(
            width: 320,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final p in _presets)
                  InkWell(
                    onTap: () => set(() => hexC.text = p),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: hexColor(p, fallback),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: hexC.text.toUpperCase() == p ? C.blue : C.line,
                          width: hexC.text.toUpperCase() == p ? 3 : 1,
                        ),
                      ),
                    ),
                  ),
              ]),
              const SizedBox(height: 14),
              TextField(
                controller: hexC,
                onChanged: (_) => set(() {}),
                decoration: InputDecoration(
                  labelText: 'Hex, e.g. #D4A43A',
                  prefixIcon: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: hexColor(hexC.text.trim(), fallback),
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: C.line),
                      ),
                    ),
                  ),
                ),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, ''), child: const Text('Default')),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            TextButton(
              onPressed: () {
                var t = hexC.text.trim();
                if (!t.startsWith('#')) t = '#$t';
                if (_hexRe.hasMatch(t)) Navigator.pop(ctx, t.toUpperCase());
              },
              child: const Text('Use'),
            ),
          ],
        ),
      ),
    );
    hexC.dispose();
    if (r != null) onChanged(r);
  }

  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: EdgeInsets.zero,
        enabled: enabled,
        onTap: enabled ? () => _pick(context) : null,
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: hexColor(value, fallback),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: C.line),
          ),
        ),
        title: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(use, style: const TextStyle(fontSize: 13, color: C.muted)),
        trailing: Text(value.isEmpty ? 'Default' : value, style: const TextStyle(color: C.ink2)),
      );
}

/// A small invoice drawn in the brand colors, so the owner sees the result.
class BrandPreview extends StatelessWidget {
  final String name, logo;
  final Color primary, secondary, accent;
  const BrandPreview({
    super.key,
    required this.name,
    required this.logo,
    required this.primary,
    required this.secondary,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            color: primary,
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              CompanyLogo(url: logo, name: name, size: 36),
              const SizedBox(width: 10),
              Expanded(
                child: Text(name.isEmpty ? 'Your company' : name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: onColor(primary), fontWeight: FontWeight.w800, fontSize: 16)),
              ),
              Text('INVOICE', style: TextStyle(color: onColor(primary), fontWeight: FontWeight.w800, letterSpacing: 2)),
            ]),
          ),
          Container(
            color: secondary,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(children: [
              Expanded(
                  child: Text('ITEM', style: TextStyle(color: onColor(secondary), fontSize: 11, letterSpacing: 1))),
              Text('AMOUNT', style: TextStyle(color: onColor(secondary), fontSize: 11, letterSpacing: 1)),
            ]),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(14, 10, 14, 4),
            child: Row(children: [Expanded(child: Text('Front of house, permanent')), Text('\$2,700.00')]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
            child: Row(children: [
              Expanded(
                child: Text('Balance due \$2,700.00', style: TextStyle(color: accent, fontWeight: FontWeight.w800)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(10)),
                child: Text('Pay now', style: TextStyle(color: onColor(accent), fontWeight: FontWeight.w700)),
              ),
            ]),
          ),
        ]),
      );
}
