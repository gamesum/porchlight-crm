import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:intl/intl.dart';

import '../legal.dart';
import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'customer.dart';
import 'jobs.dart';
import 'measure_screen.dart' show runFeet;

/// The install handoff: after the deposit, the sales rep marks on satellite
/// imagery which edges of the house get lights and where the controller
/// goes, with install notes, so the install crew knows the plan. Or skips
/// it. One per customer, at orgs/{org}/handoffs/{customerId}:
///   { status: done|skipped, runs: [{points: [GeoPoint]}], controller:
///     GeoPoint?, controllerNote, notes, feet, skipReason, by, byName, at }
/// Sellers write it; the crew on one of the customer's jobs reads it
/// (crewAccess, like photos).
class Handoff {
  final String customerId, status, notes, controllerNote, skipReason, byName;
  final List<List<LatLng>> runs;
  final LatLng? controller;
  final int feet;
  final DateTime? at;
  const Handoff({
    required this.customerId,
    this.status = '',
    this.notes = '',
    this.controllerNote = '',
    this.skipReason = '',
    this.byName = '',
    this.runs = const [],
    this.controller,
    this.feet = 0,
    this.at,
  });

  bool get done => status == 'done';
  bool get skipped => status == 'skipped';

  factory Handoff.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final j = d.data() ?? const {};
    LatLng ll(GeoPoint g) => LatLng(g.latitude, g.longitude);
    return Handoff(
      customerId: d.id,
      status: j['status'] as String? ?? '',
      notes: j['notes'] as String? ?? '',
      controllerNote: j['controllerNote'] as String? ?? '',
      skipReason: j['skipReason'] as String? ?? '',
      byName: j['byName'] as String? ?? '',
      runs: [
        for (final r in (j['runs'] as List? ?? const []))
          if (r is Map) [for (final p in (r['points'] as List? ?? const [])) if (p is GeoPoint) ll(p)],
      ],
      controller: j['controller'] is GeoPoint ? ll(j['controller'] as GeoPoint) : null,
      feet: (j['feet'] as num? ?? 0).toInt(),
      at: (j['at'] as Timestamp?)?.toDate(),
    );
  }
}

DocumentReference<Map<String, dynamic>> _doc(String customerId) =>
    FirebaseFirestore.instance.doc('orgs/${team.orgId}/handoffs/$customerId');

Stream<Handoff?> handoffOf(String customerId) =>
    _doc(customerId).snapshots().map((d) => d.exists ? Handoff.fromDoc(d) : null);

/// Every handoff on the team (sellers), for the task list: who still owes one.
class Handoffs extends ChangeNotifier {
  Handoffs._();
  static final Handoffs instance = Handoffs._();
  final Map<String, Handoff> byCustomer = {};
  String? _org;
  StreamSubscription<dynamic>? _sub;

  void attach() {
    final org = team.orgId;
    if (org == _org) return;
    _sub?.cancel();
    byCustomer.clear();
    _org = org;
    if (org == null) return;
    _sub = FirebaseFirestore.instance.collection('orgs/$org/handoffs').snapshots().listen((q) {
      byCustomer
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, Handoff.fromDoc(d))));
      notifyListeners();
    }, onError: (Object e) => debugPrint('Porchlight: handoffs listener failed $e'));
  }
}

final handoffs = Handoffs.instance;

/// Customers sold before this step existed are not asked for one.
final handoffSince = DateTime(2026, 11, 18);

const _gold = Color(0xFFF59E0B);
const _runColors = [_gold, Color(0xFF22D3EE), Color(0xFFA3E635), Color(0xFFF472B6), Color(0xFFFFFFFF)];

Future<(double, double)?> _locate(Customer? c, String address) async {
  if (c?.lat != null && c?.lng != null) return (c!.lat!, c.lng!);
  if (address.trim().isEmpty) return null;
  try {
    final hits = await Geocoding().locationFromAddress(address);
    if (hits.isNotEmpty) return (hits.first.latitude, hits.first.longitude);
  } catch (_) {}
  return null;
}

/// The rep's screen: trace the edges, drop the controller pin, notes. Save or Skip.
Future<void> openHandoff(BuildContext context, Customer c) =>
    Navigator.of(context).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => HandoffScreen(customer: c)));

class HandoffScreen extends StatefulWidget {
  final Customer customer;
  const HandoffScreen({super.key, required this.customer});
  @override
  State<HandoffScreen> createState() => _HandoffScreenState();
}

class _HandoffScreenState extends State<HandoffScreen> {
  static const _fallback = LatLng(homeLat, homeLng);
  LatLng? _center;
  final runs = <List<LatLng>>[[]];
  LatLng? controller;
  bool placingController = false, saving = false;
  final notes = TextEditingController(), ctrlNote = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = await _doc(widget.customer.id).get();
    if (d.exists) {
      final h = Handoff.fromDoc(d);
      if (h.runs.isNotEmpty) {
        runs
          ..clear()
          ..addAll(h.runs.map((r) => [...r]))
          ..add([]);
      }
      controller = h.controller;
      notes.text = h.notes;
      ctrlNote.text = h.controllerNote;
    }
    final at = await _locate(widget.customer, widget.customer.fullAddress);
    if (!mounted) return;
    setState(() => _center = controller ?? (runs.first.isNotEmpty ? runs.first.first : null) ?? (at == null ? _fallback : LatLng(at.$1, at.$2)));
  }

  @override
  void dispose() {
    notes.dispose();
    ctrlNote.dispose();
    super.dispose();
  }

  List<List<LatLng>> get _done => runs.where((r) => r.length >= 2).toList();
  int get feet => _done.fold(0.0, (s, r) => s + runFeet(r)).round();

  void _tap(LatLng p) => setState(() {
        if (placingController) {
          controller = p;
          placingController = false;
        } else {
          runs.last.add(p);
        }
      });

  void _undo() => setState(() {
        if (runs.last.isNotEmpty) {
          runs.last.removeLast();
        } else if (runs.length > 1) {
          runs.removeLast();
          if (runs.last.isNotEmpty) runs.last.removeLast();
        }
      });

  Future<void> _save({bool skip = false}) async {
    final m = ScaffoldMessenger.of(context);
    var reason = '';
    if (skip) {
      final r = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Skip the handoff?'),
          content: TextField(controller: r, decoration: const InputDecoration(labelText: 'Why (optional)', hintText: 'Simple job, crew already walked it')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Skip')),
          ],
        ),
      );
      reason = r.text.trim();
      r.dispose();
      if (ok != true) return;
    } else if (_done.isEmpty && controller == null && notes.text.trim().isEmpty) {
      return snack(m, 'Trace the edges, place the controller, or add notes first (or Skip).');
    }
    setState(() => saving = true);
    GeoPoint gp(LatLng p) => GeoPoint(p.latitude, p.longitude);
    try {
      await _doc(widget.customer.id).set({
        'status': skip ? 'skipped' : 'done',
        'runs': skip ? [] : [for (final r in _done) {'points': [for (final p in r) gp(p)]}],
        'controller': skip || controller == null ? null : gp(controller!),
        'controllerNote': skip ? '' : ctrlNote.text.trim(),
        'notes': skip ? '' : notes.text.trim(),
        'feet': skip ? 0 : feet,
        'skipReason': skip ? reason : '',
        'by': team.me?.uid ?? '',
        'byName': team.me?.name ?? '',
        'at': FieldValue.serverTimestamp(),
      });
      if (!mounted) return;
      Navigator.pop(context);
      snack(m, skip ? 'Handoff skipped.' : 'Handoff saved. The install crew sees it on their job.');
    } catch (_) {
      if (mounted) setState(() => saving = false);
      snack(m, 'Could not save. Check your connection.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final lines = <Polyline>{
      for (var r = 0; r < runs.length; r++)
        Polyline(polylineId: PolylineId('r$r'), points: runs[r], color: _runColors[r % _runColors.length], width: 5),
    };
    final dots = <Circle>{
      for (var r = 0; r < runs.length; r++)
        for (var i = 0; i < runs[r].length; i++)
          Circle(
            circleId: CircleId('r$r-$i'),
            center: runs[r][i],
            radius: .35,
            fillColor: Colors.white,
            strokeColor: _runColors[r % _runColors.length],
            strokeWidth: 3,
          ),
    };
    final pins = <Marker>{
      if (controller != null)
        Marker(markerId: const MarkerId('ctrl'), position: controller!, infoWindow: const InfoWindow(title: 'Controller')),
    };
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final map = _center == null
        ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
        // The hint and the tools sit above and below the map, never on it: on
        // the web a tap on a button drawn over the map also lands on the map.
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(
              color: Colors.white,
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Text(
                placingController
                    ? 'Tap the map where the controller goes.'
                    : 'Tap along each edge that gets lights. New run for a separate section. $feet ft marked.',
                style: TextStyle(fontWeight: FontWeight.w600, color: placingController ? _gold : C.ink),
              ),
            ),
            Expanded(
              child: GoogleMap(
                initialCameraPosition: CameraPosition(target: _center!, zoom: 20),
                mapType: MapType.hybrid,
                onTap: _tap,
                polylines: lines,
                circles: dots,
                markers: pins,
                rotateGesturesEnabled: false,
                tiltGesturesEnabled: false,
                myLocationButtonEnabled: false,
              ),
            ),
            Container(
              color: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                IconButton(onPressed: runs.every((r) => r.isEmpty) ? null : _undo, tooltip: 'Undo point', icon: const Icon(Icons.undo_rounded)),
                TextButton.icon(
                  onPressed: runs.last.length >= 2 ? () => setState(() => runs.add([])) : null,
                  icon: const Icon(Icons.add_road_rounded),
                  label: const Text('New run'),
                ),
                FilledButton.icon(
                  onPressed: () => setState(() => placingController = !placingController),
                  style: FilledButton.styleFrom(backgroundColor: placingController ? _gold : C.blue),
                  icon: const Icon(Icons.memory_rounded, size: 18),
                  label: Text(placingController ? 'Cancel placing' : (controller == null ? 'Place controller' : 'Move controller')),
                ),
                TextButton(
                  onPressed: runs.every((r) => r.isEmpty) && controller == null
                      ? null
                      : () async {
                          if (!await confirm(context, 'Clear the map?', 'Every line and the controller pin come off.', yes: 'Clear')) return;
                          setState(() {
                            runs
                              ..clear()
                              ..add([]);
                            controller = null;
                          });
                        },
                  child: const Text('Clear'),
                ),
              ]),
            ),
          ]);
    final form = ListView(padding: const EdgeInsets.all(16), children: [
      Text(widget.customer.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
      if (widget.customer.fullAddress.isNotEmpty) Text(widget.customer.fullAddress, style: const TextStyle(color: C.ink2)),
      const SizedBox(height: 12),
      const FieldLabel('Install notes for the crew'),
      TextField(
        controller: notes,
        minLines: 4,
        maxLines: 10,
        decoration: const InputDecoration(hintText: 'Front and garage only. Skip the back. Customer wants warm white default. Dog in yard.'),
      ),
      const FieldLabel('Where the controller goes'),
      TextField(
        controller: ctrlNote,
        minLines: 2,
        maxLines: 4,
        decoration: const InputDecoration(hintText: 'Inside the garage, left of the panel, outlet on that wall.'),
      ),
      const SizedBox(height: 18),
      PrimaryButton(saving ? 'Saving...' : 'Save handoff', onTap: saving ? null : () => _save()),
      const SizedBox(height: 8),
      OutlinedButton(onPressed: saving ? null : () => _save(skip: true), child: const Text('Skip this step')),
    ]);
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(title: const Text('Install handoff'), backgroundColor: Colors.white, surfaceTintColor: Colors.transparent),
      body: wide
          ? Row(children: [Expanded(flex: 3, child: map), SizedBox(width: 400, child: form)])
          : Column(children: [SizedBox(height: MediaQuery.sizeOf(context).height * .5, child: map), Expanded(child: form)]),
    );
  }
}

/// The crew's view (and the office's): the marked edges and controller on
/// satellite, the notes. Read only.
class HandoffView extends StatelessWidget {
  final Handoff h;
  final String address;
  const HandoffView({super.key, required this.h, this.address = ''});

  @override
  Widget build(BuildContext context) {
    if (h.skipped) {
      return Text('The sales rep skipped the handoff${h.skipReason.isEmpty ? '' : ': ${h.skipReason}'}.',
          style: const TextStyle(color: C.ink2));
    }
    final first = h.controller ?? (h.runs.isNotEmpty && h.runs.first.isNotEmpty ? h.runs.first.first : null);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (first != null)
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            height: 320,
            child: GoogleMap(
              initialCameraPosition: CameraPosition(target: first, zoom: 20),
              mapType: MapType.hybrid,
              polylines: {
                for (var r = 0; r < h.runs.length; r++)
                  Polyline(polylineId: PolylineId('r$r'), points: h.runs[r], color: _runColors[r % _runColors.length], width: 5),
              },
              markers: {
                if (h.controller != null)
                  Marker(markerId: const MarkerId('ctrl'), position: h.controller!, infoWindow: const InfoWindow(title: 'Controller')),
              },
              rotateGesturesEnabled: false,
              tiltGesturesEnabled: false,
              myLocationButtonEnabled: false,
            ),
          ),
        ),
      const SizedBox(height: 8),
      Text('${h.feet} ft marked across ${h.runs.length} run${h.runs.length == 1 ? '' : 's'}. The pin is the controller.',
          style: const TextStyle(color: C.ink2, fontSize: 13)),
      if (h.notes.isNotEmpty) ...[
        const FieldLabel('Install notes'),
        Text(h.notes),
      ],
      if (h.controllerNote.isNotEmpty) ...[
        const FieldLabel('Controller'),
        Text(h.controllerNote),
      ],
      if (h.byName.isNotEmpty || h.at != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('From ${h.byName.isEmpty ? 'the sales rep' : h.byName}${h.at == null ? '' : ', ${DateFormat('MMM d').format(h.at!)}'}',
              style: const TextStyle(color: C.muted, fontSize: 12.5)),
        ),
    ]);
  }
}

/// On the customer page: the handoff, or a prompt to do it once they are sold.
class HandoffCard extends StatelessWidget {
  final Customer customer;
  const HandoffCard({super.key, required this.customer});
  @override
  Widget build(BuildContext context) => StreamBuilder<Handoff?>(
        stream: handoffOf(customer.id),
        builder: (context, snap) {
          final h = snap.data;
          final due = h == null && (customer.stage == Stage.sold);
          if (h == null && !due) return const SizedBox.shrink();
          return Container(
            margin: const EdgeInsets.only(top: 16),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: due ? const Color(0xFFFFF7E6) : Colors.white,
              border: Border.all(color: due ? _gold : C.line),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                const Icon(Icons.assignment_turned_in_outlined, color: _gold),
                const SizedBox(width: 8),
                const Expanded(child: Text('Install handoff', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
                TextButton(onPressed: () => openHandoff(context, customer), child: Text(h == null ? 'Start' : 'Edit')),
              ]),
              if (due)
                const Text('Deposit paid. Mark which edges get lights and where the controller goes, so the crew has the plan. Or skip it.',
                    style: TextStyle(color: Color(0xFF92400E))),
              if (h != null) HandoffView(h: h, address: customer.fullAddress),
            ]),
          );
        },
      );
}

/// Installers: the plan for the customer on [job] (rules: crew only).
Future<void> showJobHandoff(BuildContext context, Job job, Future<void> Function(Job) ensureAccess) async {
  await ensureAccess(job);
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: .85,
      maxChildSize: .95,
      builder: (ctx, scroll) => ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 30), children: [
        Text('${job.customerName}: install plan', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
        if (job.address.isNotEmpty) Text(job.address, style: const TextStyle(color: C.ink2)),
        const SizedBox(height: 10),
        StreamBuilder<Handoff?>(
          stream: handoffOf(job.customerId),
          builder: (ctx, snap) {
            if (snap.hasError) return const Text('Could not load the plan.', style: TextStyle(color: C.red));
            if (snap.connectionState == ConnectionState.waiting) return const LinearProgressIndicator();
            final h = snap.data;
            if (h == null) return const Text('The sales rep has not done the handoff yet.', style: TextStyle(color: C.ink2));
            return HandoffView(h: h, address: job.address);
          },
        ),
      ]),
    ),
  );
}
