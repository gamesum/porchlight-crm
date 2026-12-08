import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'theme.dart';

/// Bump when the Terms or Privacy Policy change in a way people must agree
/// to again. Everyone whose users/{uid}.termsVersion differs sees the
/// agreement screen on their next launch.
const termsVersion = '2026-12-08';

/// Who is behind the app. Used in the legal text and on the Account tab.
const companyLegalName = 'Your Company LLC';
const companyDba = 'Your Company';

/// Porchlight is open source (AGPL-3.0). This credit stays on the Account
/// tab of every copy and every hosted version: NOTICE, under section 7(b)
/// of the license.
const porchlightCredit = 'Built on Porchlight by Shane Ward. Open source (AGPL-3.0): github.com/gamesum/porchlight-crm'; // @credit

/// Where the privacy policy, the store listings and the Account tab send
/// people. Keep assets/legal/*.md in step if these change.
const supportEmail = 'support@example.com';
const supportPhone = '(555) 010-0000';
const supportTel = '+15550100000';

/// SETUP: put your own here (a minute: right-click your town in Google
/// Maps to copy its numbers).
/// The middle of your service area. Maps open here before there are
/// customers to center on, and the weather on Home is for this spot.
const homeLat = 39.8283; // the middle of the US: put in your own
const homeLng = -98.5795;

/// Public copies, served by Firebase Hosting from hosting/ (see SETUP.md).
/// App Store Connect and Play Console both ask for these URLs.
const legalBase = 'https://your-project-id.web.app';
const privacyUrl = '$legalBase/privacy';
const termsUrl = '$legalBase/terms';
const deleteAccountUrl = '$legalBase/delete-account';

enum LegalDoc { privacy, terms }

extension LegalDocX on LegalDoc {
  String get title => switch (this) {
        LegalDoc.privacy => 'Privacy Policy',
        LegalDoc.terms => 'Terms of Use',
      };
  String get asset => switch (this) {
        LegalDoc.privacy => 'assets/legal/privacy.md',
        LegalDoc.terms => 'assets/legal/terms.md',
      };
  String get url => switch (this) {
        LegalDoc.privacy => privacyUrl,
        LegalDoc.terms => termsUrl,
      };
}

void openLegal(BuildContext context, LegalDoc doc) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => LegalScreen(doc: doc)));

/// "I agree to the Terms of Use and Privacy Policy", with both names as
/// links. Shared by sign-up and the agreement screen.
class TermsLine extends StatefulWidget {
  final String lead;
  const TermsLine({super.key, this.lead = 'I agree to the '});
  @override
  State<TermsLine> createState() => _TermsLineState();
}

class _TermsLineState extends State<TermsLine> {
  late final _terms = TapGestureRecognizer()..onTap = () => openLegal(context, LegalDoc.terms);
  late final _privacy = TapGestureRecognizer()..onTap = () => openLegal(context, LegalDoc.privacy);

  @override
  void dispose() {
    _terms.dispose();
    _privacy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const link = TextStyle(color: C.blue, fontWeight: FontWeight.w600);
    return Text.rich(
      TextSpan(style: const TextStyle(fontSize: 14, color: C.ink2, height: 1.35), children: [
        TextSpan(text: widget.lead),
        TextSpan(text: 'Terms of Use', style: link, recognizer: _terms),
        const TextSpan(text: ' and '),
        TextSpan(text: 'Privacy Policy', style: link, recognizer: _privacy),
        const TextSpan(text: '.'),
      ]),
    );
  }
}

/// Shows a bundled legal document. Bundled rather than fetched so it opens
/// with no signal, which is where reps usually are.
class LegalScreen extends StatelessWidget {
  final LegalDoc doc;
  const LegalScreen({super.key, required this.doc});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(doc.title, style: const TextStyle(fontWeight: FontWeight.w700)),
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          actions: [
            IconButton(
              tooltip: 'Open in browser',
              onPressed: () => launchUrl(Uri.parse(doc.url), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.open_in_new_rounded),
            ),
          ],
        ),
        body: FutureBuilder<String>(
          future: rootBundle.loadString(doc.asset),
          builder: (context, snap) {
            if (!snap.hasData) return const Center(child: CircularProgressIndicator(strokeWidth: 2.4));
            return SelectionArea(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 40),
                children: markdownBlocks(snap.data!),
              ),
            );
          },
        ),
      );
}

/// Just enough Markdown for the legal files: #/##/### headings, paragraphs,
/// "- " bullets, and **bold**. Anything fancier belongs on the web copy.
List<Widget> markdownBlocks(String src) {
  final out = <Widget>[];
  final para = <String>[];

  void flush() {
    if (para.isEmpty) return;
    out.add(Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text.rich(_inline(para.join(' ')), style: const TextStyle(fontSize: 15, height: 1.45, color: C.ink)),
    ));
    para.clear();
  }

  for (final raw in src.split('\n')) {
    final line = raw.trimRight();
    if (line.trim().isEmpty) {
      flush();
    } else if (line.startsWith('#')) {
      flush();
      final level = line.indexOf(' ');
      final text = line.substring(level + 1);
      out.add(Padding(
        padding: EdgeInsets.only(top: level == 1 ? 8 : 16, bottom: 8),
        child: Text(text,
            style: TextStyle(
                fontSize: level == 1 ? 24 : (level == 2 ? 19 : 16),
                fontWeight: FontWeight.w700,
                height: 1.25)),
      ));
    } else if (line.trimLeft().startsWith('- ')) {
      flush();
      out.add(Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Padding(
            padding: EdgeInsets.only(top: 1, right: 8),
            child: Text('•', style: TextStyle(fontSize: 15, height: 1.45)),
          ),
          Expanded(
            child: Text.rich(_inline(line.trimLeft().substring(2)),
                style: const TextStyle(fontSize: 15, height: 1.45, color: C.ink)),
          ),
        ]),
      ));
    } else {
      para.add(line.trim());
    }
  }
  flush();
  return out;
}

TextSpan _inline(String s) {
  final parts = s.split('**');
  return TextSpan(children: [
    for (var i = 0; i < parts.length; i++)
      TextSpan(text: parts[i], style: i.isOdd ? const TextStyle(fontWeight: FontWeight.w700) : null),
  ]);
}
