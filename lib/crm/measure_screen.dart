import 'dart:math';

import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../legal.dart';
import '../theme.dart';

/// Measure a roofline on satellite imagery: tap along the eaves, start a new
/// run for each separate section, and the feet go back into the quote line.
/// Returns whole feet, or null when cancelled.
Future<int?> measureFeet(BuildContext context, {(double, double)? near, String address = ''}) =>
    Navigator.of(context).push(MaterialPageRoute<int>(
      fullscreenDialog: true,
      builder: (_) => MeasureScreen(near: near, address: address),
    ));

/// Great-circle distance in feet.
double feetBetween(LatLng a, LatLng b) {
  const r = 20902231.0; // earth radius in feet
  double rad(double d) => d * pi / 180;
  final dLat = rad(b.latitude - a.latitude), dLng = rad(b.longitude - a.longitude);
  final h = sin(dLat / 2) * sin(dLat / 2) + cos(rad(a.latitude)) * cos(rad(b.latitude)) * sin(dLng / 2) * sin(dLng / 2);
  return 2 * r * asin(min(1, sqrt(h)));
}

double runFeet(List<LatLng> run) {
  var t = 0.0;
  for (var i = 1; i < run.length; i++) {
    t += feetBetween(run[i - 1], run[i]);
  }
  return t;
}

class MeasureScreen extends StatefulWidget {
  final (double, double)? near;
  final String address;
  const MeasureScreen({super.key, this.near, this.address = ''});
  @override
  State<MeasureScreen> createState() => _MeasureScreenState();
}

class _MeasureScreenState extends State<MeasureScreen> {
  static const _fallback = LatLng(homeLat, homeLng); // lib/legal.dart
  static const _colors = [C.blue, Color(0xFFF59E0B), Color(0xFF0A7C66), Color(0xFF8B5CF6), Color(0xFFE5484D)];

  GoogleMapController? _map;
  LatLng? _center;
  final runs = <List<LatLng>>[[]];

  @override
  void initState() {
    super.initState();
    _locate();
  }

  Future<void> _locate() async {
    final n = widget.near;
    if (n != null) return setState(() => _center = LatLng(n.$1, n.$2));
    if (widget.address.trim().isNotEmpty) {
      try {
        final hits = await Geocoding().locationFromAddress(widget.address);
        if (hits.isNotEmpty && mounted) {
          return setState(() => _center = LatLng(hits.first.latitude, hits.first.longitude));
        }
      } catch (_) {}
    }
    if (mounted) setState(() => _center = _fallback);
  }

  double get total => runs.fold(0.0, (s, r) => s + runFeet(r));

  void _tap(LatLng p) => setState(() => runs.last.add(p));

  void _undo() => setState(() {
        if (runs.last.isNotEmpty) {
          runs.last.removeLast();
        } else if (runs.length > 1) {
          runs.removeLast();
          if (runs.last.isNotEmpty) runs.last.removeLast();
        }
      });

  void _newRun() => setState(() {
        if (runs.last.length >= 2) runs.add([]);
      });

  void _clear() => setState(() => runs
    ..clear()
    ..add([]));

  @override
  Widget build(BuildContext context) {
    final lines = <Polyline>{};
    final dots = <Circle>{};
    for (var r = 0; r < runs.length; r++) {
      final color = _colors[r % _colors.length];
      lines.add(Polyline(polylineId: PolylineId('r$r'), points: runs[r], color: color, width: 4));
      for (var i = 0; i < runs[r].length; i++) {
        dots.add(Circle(
          circleId: CircleId('r$r-$i'),
          center: runs[r][i],
          radius: 0.35,
          fillColor: Colors.white,
          strokeColor: color,
          strokeWidth: 3,
        ));
      }
    }
    final feet = total.round();
    final points = runs.fold(0, (s, r) => s + r.length);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Measure the roofline'),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
      ),
      body: _center == null
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
          : Stack(children: [
              GoogleMap(
                initialCameraPosition: CameraPosition(target: _center!, zoom: widget.near == null && widget.address.isEmpty ? 12 : 20),
                mapType: MapType.hybrid,
                onMapCreated: (c) => _map = c,
                onTap: _tap,
                polylines: lines,
                circles: dots,
                rotateGesturesEnabled: false,
                tiltGesturesEnabled: false,
                zoomControlsEnabled: true,
                myLocationButtonEnabled: false,
              ),
              Positioned(
                left: 12,
                right: 12,
                top: 12,
                child: _card(Text(
                  points == 0
                      ? 'Tap each corner along the eaves. Use New run for a separate section (garage, porch).'
                      : runs.length > 1
                          ? [
                              for (var r = 0; r < runs.length; r++)
                                if (runs[r].length >= 2) 'Run ${r + 1}: ${runFeet(runs[r]).round()} ft',
                            ].join('   ·   ')
                          : 'Keep tapping corners. Pinch or scroll to zoom.',
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                )),
              ),
              Positioned(
                left: 12,
                right: 12,
                bottom: 16,
                child: SafeArea(
                  child: _card(Column(mainAxisSize: MainAxisSize.min, children: [
                    Row(children: [
                      Text('$feet ft', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
                      const Spacer(),
                      IconButton(onPressed: points == 0 ? null : _undo, tooltip: 'Undo point', icon: const Icon(Icons.undo_rounded)),
                      TextButton.icon(
                        onPressed: runs.last.length >= 2 ? _newRun : null,
                        icon: const Icon(Icons.add_road_rounded),
                        label: const Text('New run'),
                      ),
                      TextButton(onPressed: points == 0 ? null : _clear, child: const Text('Clear')),
                    ]),
                    const SizedBox(height: 8),
                    PrimaryButton(
                      feet == 0 ? 'Tap the map to start' : 'Use $feet ft',
                      onTap: feet == 0 ? null : () => Navigator.pop(context, feet),
                    ),
                  ])),
                ),
              ),
            ]),
    );
  }

  Widget _card(Widget child) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 12, offset: Offset(0, 3))],
        ),
        child: child,
      );

  @override
  void dispose() {
    _map?.dispose();
    super.dispose();
  }
}
