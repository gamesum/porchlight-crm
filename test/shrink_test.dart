import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:porchlight/ui/shrink.dart';

void main() {
  Uint8List noisyPng(int w, int h, {bool alpha = false}) {
    final rnd = Random(1);
    final im = img.Image(width: w, height: h, numChannels: alpha ? 4 : 3);
    for (final p in im) {
      // Smooth gradient plus grain, like a real photo.
      p
        ..r = (p.x * 255 ~/ w + rnd.nextInt(24)).clamp(0, 255)
        ..g = (p.y * 255 ~/ h + rnd.nextInt(24)).clamp(0, 255)
        ..b = (128 + rnd.nextInt(24)).clamp(0, 255);
      if (alpha) p.a = p.x < w / 2 ? 0 : 255;
    }
    return img.encodePng(im);
  }

  test('a big PNG screenshot comes out a smaller JPEG within the size', () {
    final png = noisyPng(3000, 1500);
    final out = shrinkSync(png, PhotoSize.standard, 80)!;
    expect(isJpeg(out), isTrue);
    expect(out.length, lessThan(png.length));
    final back = img.decodeJpg(out)!;
    expect(back.width, PhotoSize.standard);
    expect(back.height, 800);
  });

  test('tall photos are limited on their height', () {
    final back = img.decodeJpg(shrinkSync(noisyPng(600, 2400), 1000, 80)!)!;
    expect(back.height, 1000);
    expect(back.width, 250);
  });

  test('transparent parts turn white, not black', () {
    final back = img.decodeJpg(shrinkSync(noisyPng(200, 100, alpha: true), 1600, 90)!)!;
    final p = back.getPixel(10, 50);
    expect(p.r, greaterThan(240));
    expect(p.g, greaterThan(240));
  });

  test('not an image: null, so the caller keeps the original', () {
    expect(shrinkSync(Uint8List.fromList(List.filled(500, 7)), 1600, 80), isNull);
  });

  test('a small JPEG is left alone', () async {
    final small = img.encodeJpg(img.Image(width: 50, height: 50), quality: 70);
    final s = await shrinkPhoto(small);
    expect(identical(s.bytes, small) || s.bytes.length == small.length, isTrue);
    expect(s.contentType, 'image/jpeg');
  });
}
