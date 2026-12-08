import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// PUTs a picked file (its blob URL in [path]) to a Cloud Storage upload
/// session in one streamed request, reporting bytes sent. The browser sends
/// the Blob itself, so a big video is never copied into Dart memory.
Future<void> putToUrl(String uri, {required String path, required int size, required String type, void Function(int sent)? onSent}) async {
  final blob = await (await web.window.fetch(path.toJS).toDart).blob().toDart;
  final done = Completer<void>();
  final x = web.XMLHttpRequest();
  x.open('PUT', uri);
  x.upload.onprogress = ((web.ProgressEvent e) => onSent?.call(e.loaded)).toJS;
  x.onload = ((web.Event _) {
    if (x.status >= 200 && x.status < 300) {
      done.complete();
    } else {
      done.completeError('Upload failed (HTTP ${x.status}).');
    }
  }).toJS;
  x.onerror = ((web.Event _) => done.completeError('Upload interrupted.')).toJS;
  x.send(blob);
  return done.future;
}
