import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// The Twilio Voice JS SDK, loaded the first time someone calls (it is 330 KB,
/// so nobody downloads it until then). Pinned: a new SDK version is a code
/// change, not a surprise.
const _sdk = 'https://cdn.jsdelivr.net/npm/@twilio/voice-sdk@2.19.0/dist/twilio.min.js';
Future<void>? _loading;

Future<void> _load() {
  if (globalContext.has('Twilio')) return Future.value();
  return _loading ??= () {
    final c = Completer<void>();
    final s = web.HTMLScriptElement()
      ..src = _sdk
      ..crossOrigin = 'anonymous';
    s.onload = ((web.Event _) => c.complete()).toJS;
    s.onerror = ((web.Event _) {
      _loading = null;
      c.completeError('The calling software did not load. Check your connection.');
    }).toJS;
    web.document.head!.append(s);
    return c.future;
  }();
}

bool get voiceSupported => true;

/// One call in progress.
class VoiceCall {
  final JSObject _call, _device;
  VoiceCall(this._call, this._device);
  void hangUp() {
    _call.callMethod('disconnect'.toJS);
  }

  void mute(bool on) {
    _call.callMethod('mute'.toJS, on.toJS);
  }

  void digits(String d) {
    _call.callMethod('sendDigits'.toJS, d.toJS);
  }

  /// After the call: the device holds the microphone and a socket open.
  void dispose() {
    try {
      _device.callMethod('destroy'.toJS);
    } catch (_) {}
  }
}

/// Places the call. [on] hears 'ringing', 'accept', 'disconnect', 'cancel',
/// 'reject' and 'error' (with the message).
Future<VoiceCall> voiceDial(String token, String to, void Function(String event, String detail) on) async {
  await _load();
  final twilio = globalContext['Twilio'] as JSObject;
  final opts = JSObject()..['closeProtection'] = true.toJS;
  final device = (twilio['Device'] as JSFunction).callAsConstructor<JSObject>(token.toJS, opts);
  device.callMethod('on'.toJS, 'error'.toJS, ((JSAny? e) => on('error', _msg(e))).toJS);
  final params = JSObject()..['params'] = (JSObject()..['To'] = to.toJS);
  final JSObject call;
  try {
    call = await device.callMethod<JSPromise<JSObject>>('connect'.toJS, params).toDart;
  } catch (e) {
    try {
      device.callMethod('destroy'.toJS);
    } catch (_) {}
    rethrow;
  }
  for (final ev in const ['ringing', 'accept', 'disconnect', 'cancel', 'reject', 'error']) {
    call.callMethod('on'.toJS, ev.toJS, ((JSAny? a) => on(ev, ev == 'error' ? _msg(a) : '')).toJS);
  }
  return VoiceCall(call, device);
}

String _msg(JSAny? e) {
  try {
    final o = e as JSObject?;
    final m = o?['message'];
    return m == null ? 'The call failed.' : (m as JSString).toDart;
  } catch (_) {
    return 'The call failed.';
  }
}
