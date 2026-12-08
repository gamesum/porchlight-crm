import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

/// The web app shows, prints and downloads PDFs with the browser's own PDF
/// viewer. (The printing package's web preview loads pdf.js from a CDN and
/// can fail with "Unable to display the document".)
class BrowserPdf {
  BrowserPdf(Uint8List bytes)
      : url = web.URL.createObjectURL(web.Blob(
          // A copy, so nothing that takes over the buffer can empty ours.
          [Uint8List.fromList(bytes).toJS].toJS,
          web.BlobPropertyBag(type: 'application/pdf'),
        ));

  final String url;
  web.HTMLIFrameElement? _frame;
  static int _n = 0;

  /// The PDF in an embedded browser viewer, filling the space it is given.
  Widget view() {
    final type = 'porchlight-pdf-${_n++}';
    ui_web.platformViewRegistry.registerViewFactory(type, (int _) {
      final f = web.HTMLIFrameElement()
        ..src = '$url#toolbar=1&view=Fit'
        ..title = 'Label preview';
      f.style
        ..border = '0'
        ..width = '100%'
        ..height = '100%';
      return _frame = f;
    });
    return HtmlElementView(viewType: type);
  }

  /// Prints it from the embedded viewer; if the browser will not, opens it
  /// in a new tab where Print works.
  void print() {
    try {
      final w = _frame?.contentWindow;
      if (w == null) throw StateError('no frame');
      w.focus();
      w.print();
    } catch (_) {
      web.window.open(url, '_blank');
    }
  }

  /// Saves it as [filename].
  void download(String filename) {
    final a = web.HTMLAnchorElement()
      ..href = url
      ..download = filename;
    web.document.body!.append(a);
    a.click();
    a.remove();
  }

  void dispose() => web.URL.revokeObjectURL(url);
}
