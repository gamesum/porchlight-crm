/// Phones and tests: no browser calling (the dialer is used instead).
bool get voiceSupported => false;

class VoiceCall {
  void hangUp() {}
  void mute(bool on) {}
  void digits(String d) {}
  void dispose() {}
}

Future<VoiceCall> voiceDial(String token, String to, void Function(String event, String detail) on) =>
    throw UnsupportedError('Calling from the browser is only on the web.');
