import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

// Every photo Porchlight uploads goes through [shrinkPhoto] first, so the
// app stays light: a phone photo (3-8 MB) or a PNG screenshot (1-4 MB)
// comes out as a JPEG around 150-400 KB. It also turns the camera's
// rotation flag into real pixels and drops the EXIF block (GPS included),
// unless the original was already a smaller JPEG.

/// Longest side, in pixels, for each kind of photo.
abstract final class PhotoSize {
  static const avatar = 512;
  static const thumb = 1000; // catalog items, tools, lesson pictures
  static const standard = 1600; // house, quote, chat photos
  static const document = 2200; // receipts and screenshots (text stays readable)
}

/// A photo ready to upload.
typedef ShrunkPhoto = ({Uint8List bytes, String contentType});

/// Already this small and a JPEG: sent as it is.
const _smallEnough = 180 * 1024;

bool isJpeg(Uint8List b) => b.length > 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF;

/// Resizes to at most [maxSide] on the long edge and re-encodes as JPEG.
/// Returns the original bytes if they can't be decoded (HEIC on the web,
/// say) or if they were already a small JPEG.
Future<ShrunkPhoto> shrinkPhoto(Uint8List bytes, {int maxSide = PhotoSize.standard, int quality = 80, String fallbackType = 'image/jpeg'}) async {
  if (bytes.length <= _smallEnough && isJpeg(bytes)) return (bytes: bytes, contentType: 'image/jpeg');
  try {
    final out = await compute(_shrink, (bytes, maxSide, quality));
    if (out != null) return (bytes: out, contentType: 'image/jpeg');
  } catch (e) {
    debugPrint('Porchlight: shrink failed $e');
  }
  return (bytes: bytes, contentType: isJpeg(bytes) ? 'image/jpeg' : fallbackType);
}

/// Pure, for tests and the isolate. Null when it can't decode.
Uint8List? shrinkSync(Uint8List bytes, int maxSide, int quality) => _shrink((bytes, maxSide, quality));

Uint8List? _shrink((Uint8List, int, int) a) {
  final (bytes, maxSide, quality) = a;
  var im = img.decodeImage(bytes);
  if (im == null) return null;
  im = img.bakeOrientation(im);
  if (im.width > maxSide || im.height > maxSide) {
    final wide = im.width >= im.height;
    im = img.copyResize(im,
        width: wide ? maxSide : null, height: wide ? null : maxSide, interpolation: img.Interpolation.average);
  }
  if (im.hasAlpha) {
    // JPEG has no transparency; put it on white, not black.
    final bg = img.Image(width: im.width, height: im.height);
    img.fill(bg, color: img.ColorRgb8(255, 255, 255));
    im = img.compositeImage(bg, im);
  }
  im.exif.clear();
  final out = img.encodeJpg(im, quality: quality, chroma: img.JpegChroma.yuv420);
  // A JPEG that was already tight can come out bigger; keep the smaller.
  if (isJpeg(bytes) && out.length >= bytes.length) return bytes;
  return out;
}
