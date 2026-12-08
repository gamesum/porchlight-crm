import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import '../crm/crm.dart';
import '../crm/customer.dart';
import '../legal.dart';
import '../crm/sales.dart';
import '../team.dart';
import '../theme.dart';

/// Banner across the top of the dashboard: greeting, the weather in the
/// valley, and Customize.
class DashHero extends StatefulWidget {
  final String greeting;
  final bool night;
  final VoidCallback onCustomize;
  const DashHero({super.key, required this.greeting, required this.night, required this.onCustomize});
  @override
  State<DashHero> createState() => _DashHeroState();
}

class _DashHeroState extends State<DashHero> {
  (int, int)? weather; // temperature F, WMO weather code

  @override
  void initState() {
    super.initState();
    _weather();
  }

  /// SETUP: none. Open-Meteo needs no key or account. It's for homeLat and
  /// homeLng in lib/legal.dart (your service area). Skipped quietly offline.
  Future<void> _weather() async {
    try {
      final r = await http
          .get(Uri.parse('https://api.open-meteo.com/v1/forecast?latitude=$homeLat&longitude=$homeLng'
              '&current=temperature_2m,weather_code&temperature_unit=fahrenheit'))
          .timeout(const Duration(seconds: 6));
      final c = (jsonDecode(r.body) as Map<String, dynamic>)['current'] as Map<String, dynamic>;
      if (mounted) setState(() => weather = ((c['temperature_2m'] as num).round(), (c['weather_code'] as num).toInt()));
    } catch (_) {}
  }

  IconData _icon(int code) => switch (code) {
        0 || 1 => widget.night ? Icons.nightlight_round : Icons.wb_sunny_rounded,
        2 || 3 => Icons.cloud_rounded,
        45 || 48 => Icons.foggy,
        (>= 71 && <= 77) || 85 || 86 => Icons.ac_unit_rounded,
        >= 95 => Icons.thunderstorm_rounded,
        _ => Icons.water_drop_rounded,
      };

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.fromLTRB(28, 20, 28, 18),
        padding: const EdgeInsets.fromLTRB(26, 22, 22, 22),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: widget.night
                ? const [Color(0xFF141B33), Color(0xFF2B3A67)]
                : const [Color(0xFF0B5CFF), Color(0xFF4F8DFF)],
          ),
        ),
        child: Row(children: [
          // Phone: the account, top left (nothing on a computer).
          const AccountButton(color: Colors.white),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Entrance(
                delay: 0,
                child: Text(widget.greeting,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: Colors.white)),
              ),
              const SizedBox(height: 4),
              Text('${DateFormat('EEEE, MMMM d').format(DateTime.now())} · how the company is doing',
                  maxLines: 2, style: const TextStyle(fontSize: 14.5, color: Color(0xCCFFFFFF))),
            ]),
          ),
          if (weather != null) ...[
            Entrance(
              delay: 2,
              child: Row(children: [
                Icon(_icon(weather!.$2), color: const Color(0xFFFFD66B), size: 30),
                const SizedBox(width: 6),
                Text('${weather!.$1}°',
                    style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700, color: Colors.white)),
              ]),
            ),
            const SizedBox(width: 18),
          ],
          // On a phone the word does not fit beside the weather: icon only.
          if (MediaQuery.sizeOf(context).width < 480)
            IconButton(
              tooltip: 'Customize',
              onPressed: widget.onCustomize,
              color: Colors.white,
              icon: const Icon(Icons.dashboard_customize_outlined),
            )
          else
          OutlinedButton.icon(
            onPressed: widget.onCustomize,
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: const BorderSide(color: Color(0x88FFFFFF)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              minimumSize: const Size(0, 42),
            ),
            icon: const Icon(Icons.dashboard_customize_outlined, size: 18),
            label: const Text('Customize', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ]),
      );
}

/// Fades and lifts its child in, staggered by [delay] (tile position).
class Entrance extends StatelessWidget {
  final int delay;
  final Widget child;
  const Entrance({super.key, required this.delay, required this.child});

  @override
  Widget build(BuildContext context) {
    final lead = (delay * 60).clamp(0, 600);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 380 + lead),
      curve: Interval(lead / (380 + lead), 1, curve: Curves.easeOutCubic),
      builder: (_, t, c) => Opacity(opacity: t, child: Transform.translate(offset: Offset(0, 14 * (1 - t)), child: c)),
      child: child,
    );
  }
}

/// Satellite map with a pin per customer, colored by stage. Customers
/// without coordinates (CSV imports, website leads) are looked up and saved,
/// twenty at a time.
class CustomerMap extends StatefulWidget {
  final void Function(Customer) onOpen;
  const CustomerMap({super.key, required this.onOpen});
  @override
  State<CustomerMap> createState() => _CustomerMapState();
}

class _CustomerMapState extends State<CustomerMap> {
  static bool _filling = false;

  /// Addresses already looked up this session, found or not, so a bad one
  /// is not retried on every change.
  static final Set<String> _tried = {};

  @override
  void initState() {
    super.initState();
    // Customers usually arrive after the first frame (the dashboard is the
    // first page on the web), so look up whenever the list changes.
    crm.addListener(_fill);
    WidgetsBinding.instance.addPostFrameCallback((_) => _fill());
  }

  @override
  void dispose() {
    crm.removeListener(_fill);
    super.dispose();
  }

  static bool _needs(Customer c) => c.lat == null && c.address.trim().isNotEmpty;

  Future<void> _fill() async {
    if (_filling || !crm.ready || !(sales.allowed || team.runsCrm)) return;
    _filling = true;
    try {
      final todo = crm.customers.values.where((c) => _needs(c) && !_tried.contains(c.id)).take(20).toList();
      for (final c in todo) {
        _tried.add(c.id);
        try {
          final hits = await Geocoding().locationFromAddress([c.address, c.city].where((e) => e.isNotEmpty).join(', '));
          if (hits.isEmpty) {
            debugPrint('Porchlight: no map location for "${c.fullAddress}"');
            continue;
          }
          c
            ..lat = hits.first.latitude
            ..lng = hits.first.longitude;
          await crm.save(c);
        } catch (e) {
          debugPrint('Porchlight: geocode failed for ${c.id}: $e');
        }
      }
    } finally {
      _filling = false;
      if (mounted) setState(() {});
    }
  }

  static double _hue(Stage s) => switch (s) {
        Stage.lead => BitmapDescriptor.hueGreen,
        Stage.contacted => BitmapDescriptor.hueYellow,
        Stage.appointment => BitmapDescriptor.hueAzure,
        Stage.quoted => BitmapDescriptor.hueOrange,
        Stage.sold => BitmapDescriptor.hueViolet,
        Stage.installed => BitmapDescriptor.hueCyan,
        Stage.lost => BitmapDescriptor.hueRose,
        Stage.backburner => BitmapDescriptor.hueMagenta,
      };

  @override
  Widget build(BuildContext context) {
    final live = crm.customers.values.where((c) => c.stage != Stage.lost);
    final pins = live.where((c) => c.lat != null && c.lng != null).toList();
    final off = live.length - pins.length;
    final center = pins.isEmpty
        ? const LatLng(homeLat, homeLng)
        : LatLng(pins.map((c) => c.lat!).reduce((a, b) => a + b) / pins.length,
            pins.map((c) => c.lng!).reduce((a, b) => a + b) / pins.length);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          height: 300,
          child: GoogleMap(
            initialCameraPosition: CameraPosition(target: center, zoom: pins.length > 1 ? 10 : 12),
            mapType: MapType.hybrid,
            myLocationButtonEnabled: false,
            markers: {
              for (final c in pins)
                Marker(
                  markerId: MarkerId(c.id),
                  position: LatLng(c.lat!, c.lng!),
                  icon: BitmapDescriptor.defaultMarkerWithHue(_hue(c.stage)),
                  infoWindow: InfoWindow(title: c.name, snippet: '${c.stage.label} · open', onTap: () => widget.onOpen(c)),
                ),
            },
          ),
        ),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 14, runSpacing: 4, children: [
        for (final s in Stage.values.where((s) => s != Stage.lost))
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 10, height: 10, decoration: BoxDecoration(color: s.color, shape: BoxShape.circle)),
            const SizedBox(width: 5),
            Text('${s.label} ${pins.where((c) => c.stage == s).length}',
                style: const TextStyle(fontSize: 12.5, color: C.ink2)),
          ]),
        if (off > 0)
          Text(
            '· $off not on the map (${_filling ? 'looking up addresses…' : 'no address, or the address was not found'})',
            style: const TextStyle(fontSize: 12.5, color: C.muted),
          ),
      ]),
    ]);
  }
}
