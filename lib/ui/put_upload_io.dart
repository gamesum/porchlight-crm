import 'dart:io';

import 'package:http/http.dart' as http;

/// PUTs the file at [path] to a Cloud Storage upload session in one streamed
/// request, reporting bytes sent. Read from disk as it goes.
Future<void> putToUrl(String uri, {required String path, required int size, required String type, void Function(int sent)? onSent}) async {
  final req = http.StreamedRequest('PUT', Uri.parse(uri))
    ..contentLength = size
    ..headers['Content-Type'] = type;
  final client = http.Client();
  try {
    final res = client.send(req);
    var sent = 0;
    await for (final chunk in File(path).openRead()) {
      req.sink.add(chunk);
      sent += chunk.length;
      onSent?.call(sent);
    }
    await req.sink.close();
    final r = await res;
    if (r.statusCode < 200 || r.statusCode >= 300) throw 'Upload failed (HTTP ${r.statusCode}).';
  } finally {
    client.close();
  }
}
