// The `geocoding` package has no web implementation. In the browser this
// registers one backed by the Maps JavaScript API's Geocoder (loaded by
// web/index.html; the key must allow the Geocoding API, SETUP.md §13).
import 'dart:js_interop';

import 'package:flutter/widgets.dart' show Locale;
import 'package:geocoding_platform_interface/geocoding_platform_interface.dart';

void setupGeocoding() => GeocodingPlatformFactory.instance = _Factory();

class _Factory extends GeocodingPlatformFactory {
  @override
  Geocoding createGeocoding(GeocodingCreationParams params) => _WebGeocoding(params);
}

class _WebGeocoding extends Geocoding {
  _WebGeocoding(super.params) : super.implementation();

  @override
  Future<bool> isPresent() async => true;

  @override
  Future<List<Location>> locationFromAddress(String address, {Locale? locale}) async => [
        for (final r in await _run(_Req(address: address)))
          Location(latitude: r.geometry.location.lat(), longitude: r.geometry.location.lng(), timestamp: DateTime.now()),
      ];

  @override
  Future<List<Placemark>> placemarkFromCoordinates(double latitude, double longitude, {Locale? locale}) async =>
      [for (final r in await _run(_Req(location: _LatLngLit(lat: latitude, lng: longitude)))) _placemark(r)];

  @override
  Future<List<Placemark>> placemarkFromAddress(String address, {Locale? locale}) async =>
      [for (final r in await _run(_Req(address: address))) _placemark(r)];

  /// No results comes back as a rejected promise; treat it as empty.
  static Future<List<_Result>> _run(_Req req) async {
    try {
      final resp = await _Geocoder().geocode(req).toDart;
      return resp.results.toDart;
    } catch (_) {
      return const [];
    }
  }

  static Placemark _placemark(_Result r) {
    String part(String type, {bool short = false}) {
      for (final c in r.components.toDart) {
        if (c.types.toDart.any((t) => t.toDart == type)) return short ? c.shortName : c.longName;
      }
      return '';
    }

    final number = part('street_number'), route = part('route');
    return Placemark(
      name: r.formattedAddress,
      street: [number, route].where((e) => e.isNotEmpty).join(' '),
      subThoroughfare: number,
      thoroughfare: route,
      locality: part('locality'),
      subLocality: part('sublocality'),
      administrativeArea: part('administrative_area_level_1', short: true),
      subAdministrativeArea: part('administrative_area_level_2'),
      postalCode: part('postal_code'),
      country: part('country'),
      isoCountryCode: part('country', short: true),
    );
  }
}

@JS('google.maps.Geocoder')
extension type _Geocoder._(JSObject _) implements JSObject {
  external _Geocoder();
  external JSPromise<_Resp> geocode(_Req request);
}

extension type _Req._(JSObject _) implements JSObject {
  external factory _Req({String? address, _LatLngLit? location});
}

extension type _LatLngLit._(JSObject _) implements JSObject {
  external factory _LatLngLit({double lat, double lng});
}

extension type _Resp._(JSObject _) implements JSObject {
  external JSArray<_Result> get results;
}

extension type _Result._(JSObject _) implements JSObject {
  @JS('formatted_address')
  external String get formattedAddress;
  external _Geometry get geometry;
  @JS('address_components')
  external JSArray<_Component> get components;
}

extension type _Geometry._(JSObject _) implements JSObject {
  external _LatLng get location;
}

extension type _LatLng._(JSObject _) implements JSObject {
  external double lat();
  external double lng();
}

extension type _Component._(JSObject _) implements JSObject {
  @JS('long_name')
  external String get longName;
  @JS('short_name')
  external String get shortName;
  external JSArray<JSString> get types;
}
