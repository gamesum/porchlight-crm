import 'package:flutter/material.dart';

import '../auth.dart';
import '../legal.dart';
import '../password_check.dart';
import '../team.dart';
import '../theme.dart';

/// Way in to the app: one email + password form (sign in, or create an
/// account with name and mobile), plus Google and Apple.
class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key});
  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  bool creating = false; // sign in vs create account
  bool busy = false;
  bool agreed = false; // Terms + Privacy box on the create form
  String? error;

  final firstC = TextEditingController();
  final lastC = TextEditingController();
  final mobileC = TextEditingController();
  final emailC = TextEditingController();
  final passC = TextEditingController();

  @override
  void dispose() {
    for (final c in [firstC, lastC, mobileC, emailC, passC]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<String?> Function() op) async {
    setState(() {
      busy = true;
      error = null;
    });
    final err = await op();
    if (!mounted) return;
    setState(() {
      busy = false;
      // An empty string means the rep cancelled; not worth shouting about.
      error = (err == null || err.isEmpty) ? null : err;
    });
  }

  Future<void> _emailGo() => _run(() async {
        final e = emailC.text.trim(), p = passC.text;
        if (!creating) {
          if (e.isEmpty || p.isEmpty) return 'Enter an email and password.';
          return Auth.instance.signInEmail(e, p);
        }
        // One form, everything at once: who they are and how to reach them.
        final profile = Profile(
          first: firstC.text.trim(),
          last: lastC.text.trim(),
          email: e,
          phone: mobileC.text.trim(),
        );
        if (profile.first.isEmpty || profile.last.isEmpty) return 'Enter your first and last name.';
        if (!e.contains('@')) return 'Enter your email.';
        if (profile.phone.replaceAll(RegExp(r'[^0-9]'), '').length < 10) return 'Enter your mobile number.';
        if (!agreed) return 'Tick the box to agree to the Terms and Privacy Policy.';
        final weak = await PasswordCheck.problem(p, email: e, names: [profile.first, profile.last]);
        if (weak != null) return weak;
        final err = await Auth.instance.createEmail(e, p);
        if (err != null) return err;
        // This screen is gone by now (the auth gate moved on), but the
        // profile save does not need it.
        await team.saveProfile(profile, acceptTerms: true);
        return null;
      });

  Future<void> _forgot() => _run(() async {
        final e = emailC.text.trim();
        if (e.isEmpty) return 'Type your email first, then tap this again.';
        final err = await Auth.instance.resetPassword(e);
        if (err == null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Reset link sent.')));
        }
        return err;
      });

  @override
  Widget build(BuildContext context) => Scaffold(
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(22, 24, 22, 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Image.asset('assets/brand/porchlight_mark.png', height: 42),
                    const SizedBox(width: 10),
                    Image.asset('assets/brand/porchlight_wordmark.png', height: 28),
                  ]),
                  const SizedBox(height: 14),
                  Text(creating ? 'Create your account' : 'Sign in to start knocking',
                      style: const TextStyle(fontSize: 15, color: C.ink2, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 22),
                  ..._emailForm(),
                  if (error != null) ...[
                    const SizedBox(height: 12),
                    Text(error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: C.red, fontWeight: FontWeight.w600)),
                  ],
                  const SizedBox(height: 18),
                  const Row(children: [
                    Expanded(child: Divider(color: C.line)),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: 10),
                      child: Text('or', style: TextStyle(color: C.muted, fontWeight: FontWeight.w600)),
                    ),
                    Expanded(child: Divider(color: C.line)),
                  ]),
                  const SizedBox(height: 14),
                  OutlinedButton(
                    onPressed: busy ? null : () => _run(Auth.instance.signInGoogle),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                      side: const BorderSide(color: Color(0xFFBFC4CC)),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    child: const Text('Continue with Google',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: C.ink)),
                  ),
                  const SizedBox(height: 10),
                  // Apple's guidelines: black, Apple logo, "Sign in with Apple"
                  // wording, and at least as prominent as the other providers.
                  FilledButton.icon(
                    onPressed: busy ? null : () => _run(Auth.instance.signInApple),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.black,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(52),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    icon: const Icon(Icons.apple, size: 24),
                    label: const Text('Sign in with Apple',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
                  if (busy)
                    const Padding(
                      padding: EdgeInsets.only(top: 20),
                      child:
                          SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4)),
                    ),
                ]),
              ),
            ),
          ),
        ),
      );

  List<Widget> _emailForm() => [
        if (creating) ...[
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const FieldLabel('First name', top: 0),
                TextField(
                  controller: firstC,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.givenName],
                ),
              ]),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const FieldLabel('Last name', top: 0),
                TextField(
                  controller: lastC,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.familyName],
                ),
              ]),
            ),
          ]),
          const FieldLabel('Mobile number'),
          TextField(
            controller: mobileC,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.telephoneNumber],
            decoration: const InputDecoration(hintText: '(801) 555-0134'),
          ),
        ],
        FieldLabel('Email', top: creating ? 16 : 0),
        TextField(
          controller: emailC,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(hintText: 'you@example.com'),
        ),
        const FieldLabel('Password'),
        TextField(
          controller: passC,
          obscureText: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => busy ? null : _emailGo(),
          decoration: InputDecoration(hintText: creating ? 'At least ${PasswordCheck.minLength} characters' : 'Your password'),
        ),
        if (creating)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: InkWell(
              onTap: () => setState(() => agreed = !agreed),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Checkbox(
                  value: agreed,
                  activeColor: C.blue,
                  onChanged: (v) => setState(() => agreed = v ?? false),
                ),
                const Expanded(
                  child: Padding(padding: EdgeInsets.only(top: 12), child: TermsLine()),
                ),
              ]),
            ),
          ),
        const SizedBox(height: 16),
        PrimaryButton(creating ? 'Create account' : 'Sign in',
            onTap: busy || (creating && !agreed) ? null : _emailGo),
        const SizedBox(height: 4),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          TextButton(
            onPressed: busy
                ? null
                : () => setState(() {
                      creating = !creating;
                      error = null;
                    }),
            child: Text(creating ? 'I already have an account' : 'Create an account',
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          if (!creating)
            TextButton(
              onPressed: busy ? null : _forgot,
              child: const Text('Forgot?', style: TextStyle(fontWeight: FontWeight.w600, color: C.ink2)),
            ),
        ]),
      ];
}
