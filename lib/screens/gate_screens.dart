import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_config.dart';
import '../auth.dart';
import '../legal.dart';
import '../team.dart';
import '../theme.dart';

/// Full-screen stops the auth gate can put in front of the app.

/// Shown until the person agrees to the current Terms and Privacy Policy:
/// Google and Apple sign-ins that skipped the sign-up form, and everyone
/// after the terms change.
class TermsGate extends StatefulWidget {
  const TermsGate({super.key});
  @override
  State<TermsGate> createState() => _TermsGateState();
}

class _TermsGateState extends State<TermsGate> {
  bool agreed = false, busy = false;
  String? error;

  Future<void> _go() async {
    setState(() {
      busy = true;
      error = null;
    });
    final err = await team.acceptTerms();
    if (!mounted) return;
    setState(() {
      busy = false;
      error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final returning = team.acceptedTerms != null;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Image.asset('assets/brand/porchlight_mark.png', height: 52),
                const SizedBox(height: 18),
                Text(returning ? 'We updated our terms' : 'Before you start',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                Text(
                  returning
                      ? 'Please read the updated Terms of Use and Privacy Policy and agree to keep using Porchlight.'
                      : 'Porchlight stores the doors you knock and the people you meet, and your '
                          'managers can see that work. Please read how that works.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 15, color: C.ink2, height: 1.4),
                ),
                const SizedBox(height: 20),
                _docTile(context, LegalDoc.terms),
                const SizedBox(height: 8),
                _docTile(context, LegalDoc.privacy),
                const SizedBox(height: 16),
                InkWell(
                  onTap: () => setState(() => agreed = !agreed),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Checkbox(
                      value: agreed,
                      onChanged: (v) => setState(() => agreed = v ?? false),
                      activeColor: C.blue,
                    ),
                    const Expanded(
                      child: Padding(padding: EdgeInsets.only(top: 12), child: TermsLine()),
                    ),
                  ]),
                ),
                const SizedBox(height: 12),
                PrimaryButton('Agree and continue', onTap: agreed && !busy ? _go : null),
                if (error != null) ...[
                  const SizedBox(height: 12),
                  Text(error!,
                      textAlign: TextAlign.center, style: const TextStyle(color: C.red, fontWeight: FontWeight.w600)),
                ],
                const SizedBox(height: 10),
                TextButton(
                  onPressed: busy ? null : Auth.instance.signOut,
                  child: const Text('Sign out', style: TextStyle(fontWeight: FontWeight.w600, color: C.ink2)),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _docTile(BuildContext context, LegalDoc d) => OutlinedButton(
        onPressed: () => openLegal(context, d),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          side: const BorderSide(color: C.line),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: Row(children: [
          Icon(d == LegalDoc.terms ? Icons.gavel_rounded : Icons.privacy_tip_outlined, color: C.blue),
          const SizedBox(width: 12),
          Expanded(child: Text(d.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: C.ink))),
          const Icon(Icons.chevron_right_rounded, color: C.muted),
        ]),
      );
}

/// The team could not be loaded (usually no signal on a first launch).
/// Better than dropping someone who already has a team into onboarding.
class RetryScreen extends StatelessWidget {
  final String message;
  const RetryScreen({super.key, required this.message});

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.cloud_off_rounded, size: 48, color: C.muted),
              const SizedBox(height: 14),
              Text(message,
                  textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              const Text('Check your connection and try again.',
                  textAlign: TextAlign.center, style: TextStyle(color: C.ink2)),
              const SizedBox(height: 20),
              SizedBox(width: 220, child: PrimaryButton('Try again', onTap: team.load)),
              TextButton(
                onPressed: Auth.instance.signOut,
                child: const Text('Sign out', style: TextStyle(fontWeight: FontWeight.w600, color: C.ink2)),
              ),
            ]),
          ),
        ),
      );
}

/// This build is older than config/app.minBuild.
class UpdateScreen extends StatelessWidget {
  const UpdateScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Image.asset('assets/brand/porchlight_mark.png', height: 52),
              const SizedBox(height: 16),
              const Text('Time to update',
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              Text(
                AppConfig.message.isNotEmpty
                    ? AppConfig.message
                    : 'This version of Porchlight is out of date. Update to keep knocking.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 15, color: C.ink2, height: 1.4),
              ),
              const SizedBox(height: 20),
              if (AppConfig.storeUrl.isNotEmpty)
                SizedBox(
                  width: 220,
                  child: PrimaryButton('Update',
                      onTap: () => launchUrl(Uri.parse(AppConfig.storeUrl), mode: LaunchMode.externalApplication)),
                ),
            ]),
          ),
        ),
      );
}
