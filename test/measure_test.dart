import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:porchlight/crm/measure_screen.dart';

void main() {
  test('one ten-thousandth of a degree of latitude is about 36.5 ft', () {
    expect(feetBetween(const LatLng(40.56, -111.93), const LatLng(40.5601, -111.93)), closeTo(36.48, 0.1));
  });

  test('longitude shrinks with latitude (cos 40.56 deg)', () {
    expect(feetBetween(const LatLng(40.56, -111.93), const LatLng(40.56, -111.9299)), closeTo(36.48 * 0.7598, 0.1));
  });

  test('a run sums its segments; one point is zero', () {
    const a = LatLng(40.56, -111.93), b = LatLng(40.5601, -111.93), c = LatLng(40.5601, -111.9299);
    expect(runFeet([a]), 0);
    expect(runFeet([a, b, c]), closeTo(feetBetween(a, b) + feetBetween(b, c), 1e-9));
  });
}
