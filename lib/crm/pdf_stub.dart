import 'dart:typed_data';

import 'package:flutter/widgets.dart';

/// Phones use the printing package instead; see pdf_web.dart.
class BrowserPdf {
  BrowserPdf(Uint8List bytes);
  Widget view() => const SizedBox.shrink();
  void print() {}
  void download(String filename) {}
  void dispose() {}
}
