// Turns the bundled legal Markdown (assets/legal/*.md) into the public web
// pages under hosting/, so the app and the website never disagree.
//
//   dart run tool/build_legal.dart
//   firebase deploy --only hosting
//
// Handles the same small Markdown subset as the in-app viewer
// (lib/legal.dart): # headings, paragraphs, "- " bullets, "1. " steps, and
// **bold**.
import 'dart:io';

const pages = {
  'privacy': 'Privacy Policy',
  'terms': 'Terms of Use',
  'delete-account': 'Delete your account',
  'sms': 'Text Messages',
  'sale-terms': 'Terms of Sale',
};

void main() {
  Directory('hosting').createSync(recursive: true);
  for (final e in pages.entries) {
    final md = File('assets/legal/${e.key}.md').readAsStringSync();
    File('hosting/${e.key}.html').writeAsStringSync(_page(e.value, _html(md)));
    stdout.writeln('hosting/${e.key}.html');
  }
  File('hosting/index.html').writeAsStringSync(_page(
    'Porchlight',
    '<h1>Porchlight: Door Knocking</h1>'
        '<p>A map-first door knocking tracker for sales teams, by Your Company.</p>'
        '<ul><li><a href="/privacy">Privacy Policy</a></li>'
        '<li><a href="/terms">Terms of Use</a> (team members)</li>'
        '<li><a href="/sale-terms">Terms of Sale</a> (customers)</li>'
        '<li><a href="/delete-account">Delete your account</a></li>'
        '<li><a href="/sms">Appointment text messages</a></li></ul>'
        '<p>Questions: <a href="mailto:support@example.com">support@example.com</a>'
        ' or <a href="tel:+15550100000">(555) 010-0000</a></p>',
  ));
  stdout.writeln('hosting/index.html');
}

String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

String _inline(String s) {
  final parts = _esc(s).split('**');
  final b = StringBuffer();
  for (var i = 0; i < parts.length; i++) {
    b.write(i.isOdd ? '<strong>${parts[i]}</strong>' : parts[i]);
  }
  return b.toString();
}

String _html(String md) {
  final out = StringBuffer();
  final para = <String>[];
  String? list; // 'ul' or 'ol' while inside one

  void flushPara() {
    if (para.isEmpty) return;
    out.writeln('<p>${_inline(para.join(' '))}</p>');
    para.clear();
  }

  void closeList() {
    if (list != null) out.writeln('</$list>');
    list = null;
  }

  for (final raw in md.split('\n')) {
    final line = raw.trimRight();
    final t = line.trimLeft();
    final ordered = RegExp(r'^\d+\. ').firstMatch(t);
    if (t.isEmpty) {
      flushPara();
      closeList();
    } else if (t.startsWith('#')) {
      flushPara();
      closeList();
      final level = t.indexOf(' ');
      out.writeln('<h$level>${_inline(t.substring(level + 1))}</h$level>');
    } else if (t.startsWith('- ') || ordered != null) {
      flushPara();
      final want = ordered != null ? 'ol' : 'ul';
      if (list != want) {
        closeList();
        out.writeln('<$want>');
        list = want;
      }
      out.writeln('<li>${_inline(ordered != null ? t.substring(ordered.end) : t.substring(2))}</li>');
    } else {
      closeList();
      para.add(t);
    }
  }
  flushPara();
  closeList();
  return out.toString();
}

String _page(String title, String body) => '''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$title · Porchlight</title>
<style>
  :root { color-scheme: light dark; --ink:#1F2733; --ink2:#4B5563; --bg:#fff; --line:#E6E8EC; --link:#0B5CFF; }
  @media (prefers-color-scheme: dark) { :root { --ink:#E8EAED; --ink2:#AAB2BD; --bg:#12161C; --line:#2A313B; --link:#8FB4FF; } }
  body { margin:0; background:var(--bg); color:var(--ink); font:16px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", Inter, Roboto, sans-serif; }
  main { max-width:760px; margin:0 auto; padding:32px 16px 64px; }
  h1 { font-size:1.9rem; line-height:1.2; margin:0 0 12px; }
  h2 { font-size:1.3rem; margin:32px 0 8px; padding-top:16px; border-top:1px solid var(--line); }
  h3 { font-size:1.05rem; margin:24px 0 6px; }
  p, li { color:var(--ink2); }
  strong { color:var(--ink); }
  a { color:var(--link); }
  li { margin:4px 0; }
</style>
</head>
<body><main>
$body
</main></body>
</html>
''';
