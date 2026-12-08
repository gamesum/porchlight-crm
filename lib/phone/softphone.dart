import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../crm/crm.dart';
import '../team.dart';
import '../theme.dart';
import 'voice_js_stub.dart' if (dart.library.js_interop) 'voice_js_web.dart';

/// Calling customers from Porchlight on the web, through the company's
/// Twilio number (functions: voiceToken, twilioCall, twilioCallDone). The
/// customer sees the company number; the call is logged on their page.
/// On phones, or before Twilio is connected, Call opens the dialer as before.
enum CallState { idle, connecting, ringing, live, ended }

class Softphone extends ChangeNotifier {
  Softphone._();
  static final Softphone instance = Softphone._();

  CallState state = CallState.idle;
  String number = '', name = '', note = '';
  DateTime? liveAt;
  bool muted = false;
  VoiceCall? _call;
  String? _token;
  DateTime? _tokenAt;
  Timer? _tick, _clear;

  bool get busy => state != CallState.idle && state != CallState.ended;
  Duration get length => liveAt == null ? Duration.zero : DateTime.now().difference(liveAt!);

  static String _digits(String s) {
    final d = s.replaceAll(RegExp(r'\D'), '');
    return d.length == 11 && d.startsWith('1') ? d.substring(1) : d;
  }

  String _whoIs(String phone) {
    final d = _digits(phone);
    if (d.length != 10) return '';
    for (final c in crm.customers.values) {
      if (_digits(c.phone) == d) return c.name;
    }
    return '';
  }

  Future<String> _getToken() async {
    if (_token != null && _tokenAt != null && DateTime.now().difference(_tokenAt!) < const Duration(minutes: 50)) return _token!;
    final r = await FirebaseFunctions.instance.httpsCallable('voiceToken').call<Map<String, dynamic>>({'org': team.orgId});
    _token = r.data['token'] as String;
    _tokenAt = DateTime.now();
    return _token!;
  }

  /// Call [tel]. Web with Twilio connected: from the browser. Otherwise the dialer.
  Future<void> call(String tel) async {
    if (!kIsWeb || !voiceSupported) return _dialer(tel);
    if (busy) return;
    final d = _digits(tel);
    if (d.length != 10) return _dialer(tel);
    _clear?.cancel();
    number = '+1$d';
    name = _whoIs(tel);
    note = '';
    muted = false;
    liveAt = null;
    state = CallState.connecting;
    notifyListeners();
    try {
      final token = await _getToken();
      _call = await voiceDial(token, number, _event);
    } on FirebaseFunctionsException catch (e) {
      // Not set up: the dialer, like before.
      if ((e.message ?? '').contains('texting-not-set-up')) {
        _reset();
        return _dialer(tel);
      }
      _end(e.message ?? 'The call did not go through.');
    } catch (e) {
      _end(e is String ? e : 'The call did not go through. Allow the microphone and try again.');
    }
  }

  void _event(String ev, String detail) {
    switch (ev) {
      case 'ringing':
        state = CallState.ringing;
      case 'accept':
        // answerOnBridge: accepted means they picked up.
        state = CallState.live;
        liveAt = DateTime.now();
        _tick?.cancel();
        _tick = Timer.periodic(const Duration(seconds: 1), (_) => notifyListeners());
      case 'disconnect' || 'cancel' || 'reject':
        return _end(state == CallState.live ? 'Call ended' : 'No answer');
      case 'error':
        // A token past its time: get a new one next call.
        if (detail.toLowerCase().contains('token')) _token = null;
        return _end(detail);
    }
    notifyListeners();
  }

  void _end(String why) {
    _tick?.cancel();
    _call?.dispose();
    _call = null;
    state = CallState.ended;
    note = why;
    notifyListeners();
    _clear?.cancel();
    _clear = Timer(const Duration(seconds: 4), _reset);
  }

  void _reset() {
    _clear?.cancel();
    state = CallState.idle;
    note = '';
    notifyListeners();
  }

  void hangUp() {
    if (_call == null) return _end('Call ended');
    _call!.hangUp();
  }

  void toggleMute() {
    muted = !muted;
    _call?.mute(muted);
    notifyListeners();
  }

  void digit(String d) => _call?.digits(d);

  Future<void> _dialer(String tel) => launchUrl(Uri.parse('tel:$tel'));
}

final softphone = Softphone.instance;

/// The call in progress, bottom right, over every screen.
class CallBar extends StatefulWidget {
  final Widget child;
  const CallBar({super.key, required this.child});
  @override
  State<CallBar> createState() => _CallBarState();
}

class _CallBarState extends State<CallBar> {
  bool pad = false;

  String _len(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  String _pretty(String n) {
    final d = n.replaceAll(RegExp(r'\D'), '');
    final t = d.length == 11 ? d.substring(1) : d;
    return t.length == 10 ? '(${t.substring(0, 3)}) ${t.substring(3, 6)}-${t.substring(6)}' : n;
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        widget.child,
        ListenableBuilder(
          listenable: softphone,
          builder: (context, _) {
            final s = softphone;
            if (s.state == CallState.idle) return const SizedBox.shrink();
            final status = switch (s.state) {
              CallState.connecting => 'Connecting...',
              CallState.ringing => 'Ringing...',
              CallState.live => _len(s.length),
              _ => s.note,
            };
            return Positioned(
              right: 20,
              bottom: 20,
              child: Material(
                elevation: 10,
                borderRadius: BorderRadius.circular(16),
                color: const Color(0xFF14161A),
                child: Container(
                  width: 300,
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(children: [
                      Icon(s.state == CallState.live ? Icons.call_rounded : Icons.phone_forwarded_rounded,
                          color: s.state == CallState.live ? const Color(0xFF34D399) : Colors.white70, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(s.name.isEmpty ? _pretty(s.number) : s.name,
                              maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
                          Text(s.name.isEmpty ? status : '${_pretty(s.number)}  ·  $status',
                              maxLines: 2, style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
                        ]),
                      ),
                    ]),
                    if (s.busy) ...[
                      if (pad) ...[
                        const SizedBox(height: 10),
                        Wrap(spacing: 6, runSpacing: 6, alignment: WrapAlignment.center, children: [
                          for (final k in const ['1', '2', '3', '4', '5', '6', '7', '8', '9', '*', '0', '#'])
                            SizedBox(
                              width: 76,
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white24)),
                                onPressed: () => s.digit(k),
                                child: Text(k, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                              ),
                            ),
                        ]),
                      ],
                      const SizedBox(height: 12),
                      Row(children: [
                        IconButton(
                          tooltip: s.muted ? 'Unmute' : 'Mute',
                          onPressed: s.toggleMute,
                          icon: Icon(s.muted ? Icons.mic_off_rounded : Icons.mic_rounded, color: s.muted ? C.red : Colors.white),
                        ),
                        IconButton(
                          tooltip: 'Keypad',
                          onPressed: () => setState(() => pad = !pad),
                          icon: const Icon(Icons.dialpad_rounded, color: Colors.white),
                        ),
                        const Spacer(),
                        FilledButton.icon(
                          onPressed: s.hangUp,
                          style: FilledButton.styleFrom(backgroundColor: C.red),
                          icon: const Icon(Icons.call_end_rounded, size: 18),
                          label: const Text('Hang up'),
                        ),
                      ]),
                    ],
                  ]),
                ),
              ),
            );
          },
        ),
      ]);
}
