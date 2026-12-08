import 'package:flutter/material.dart';

import '../auth.dart';
import '../team.dart';
import '../theme.dart';

/// Shown once somebody is signed in but belongs to no company. Two ways
/// forward: start a business (and own it), or join one with a code.
class OnboardScreen extends StatefulWidget {
  const OnboardScreen({super.key});
  @override
  State<OnboardScreen> createState() => _OnboardScreenState();
}

enum _Path { join, start }

class _OnboardScreenState extends State<OnboardScreen> {
  _Path path = _Path.join;
  bool busy = false;
  bool _sentVerify = false;
  String? error;

  final orgC = TextEditingController();
  final codeC = TextEditingController();
  // Contact form, for anyone who came in through Google or a text code and so
  // has not filled it in yet. Email sign-ups already did, on the way in.
  late final _u = Auth.instance.user;
  late final _first = (_u?.displayName ?? '').trim().split(' ').first;
  late final firstC = TextEditingController(
      text: team.profile.first.isNotEmpty ? team.profile.first : _first);
  late final lastC = TextEditingController(
      text: team.profile.last.isNotEmpty
          ? team.profile.last
          : (_u?.displayName ?? '').trim().split(' ').skip(1).join(' '));
  late final emailC = TextEditingController(
      text:
          team.profile.email.isNotEmpty ? team.profile.email : _u?.email ?? '');
  late final phoneC = TextEditingController(
      text: team.profile.phone.isNotEmpty
          ? team.profile.phone
          : _u?.phoneNumber ?? '');

  @override
  void dispose() {
    for (final c in [orgC, codeC, firstC, lastC, emailC, phoneC]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Validates and saves the contact form when it is showing. Null = fine.
  Future<String?> _saveContact() async {
    if (team.profile.complete) return null;
    final p = Profile(
      first: firstC.text.trim(),
      last: lastC.text.trim(),
      email: emailC.text.trim(),
      phone: phoneC.text.trim(),
    );
    if (p.first.isEmpty || p.last.isEmpty)
      return 'Enter your first and last name.';
    if (!p.email.contains('@')) return 'Enter your email.';
    if (p.phone.replaceAll(RegExp(r'[^0-9]'), '').length < 10)
      return 'Enter your mobile number.';
    return team.saveProfile(p);
  }

  Future<void> _go() async {
    setState(() {
      busy = true;
      error = null;
    });
    var err = await _saveContact();
    if (err == null) {
      final name = team.profile.name;
      err = path == _Path.start
          ? await team.createOrg(orgC.text, name)
          : await team.joinWithCode(codeC.text, name);
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      error = err;
    });
  }

  Future<void> _recheck() async {
    setState(() {
      busy = true;
      error = null;
    });
    final err = await _saveContact();
    if (err != null) {
      if (mounted) {
        setState(() {
          busy = false;
          error = err;
        });
      }
      return;
    }
    // An email invite needs a verified address first. Password sign-ups get
    // a link; a tap on it, then this button again, finds the invite.
    final u = Auth.instance.user;
    if (u != null && (u.email?.isNotEmpty ?? false) && !u.emailVerified) {
      try {
        await u.reload();
      } catch (_) {}
      final now = Auth.instance.user;
      if (now != null && !now.emailVerified) {
        String msg;
        try {
          if (!_sentVerify) await now.sendEmailVerification();
          _sentVerify = true;
          msg =
              'We sent a link to ${now.email}. Tap it, then tap Check for my invite again.';
        } catch (_) {
          msg = 'Could not send the email link. Try again in a minute.';
        }
        if (mounted) {
          setState(() {
            busy = false;
            error = msg;
          });
        }
        return;
      }
      // Verified now: get a fresh token so the rules see it.
      await now?.getIdToken(true);
    }
    await team.load();
    if (!mounted) return;
    setState(() {
      busy = false;
      if (!team.joined) error = 'No invite found for this account yet.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final who =
        Auth.instance.user?.email ?? Auth.instance.user?.phoneNumber ?? '';
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 26, 22, 26),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('One more step',
                        style: TextStyle(
                            fontSize: 26, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 6),
                    Text('Signed in as $who',
                        style: const TextStyle(fontSize: 15, color: C.ink2)),
                    if (!team.profile.complete) ..._contact(),
                    const SizedBox(height: 22),
                    Seg(
                      options: const ['Join a business', 'Start a business'],
                      selected: path.index,
                      onTap: (i) => setState(() {
                        path = _Path.values[i];
                        error = null;
                      }),
                    ),
                    const SizedBox(height: 20),
                    if (path == _Path.join) ..._join() else ..._start(),
                    if (error != null) ...[
                      const SizedBox(height: 14),
                      Text(error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: C.red, fontWeight: FontWeight.w600)),
                    ],
                    if (busy)
                      const Padding(
                        padding: EdgeInsets.only(top: 22),
                        child: Center(
                          child: SizedBox(
                              width: 22,
                              height: 22,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2.4)),
                        ),
                      ),
                    const SizedBox(height: 26),
                    TextButton(
                      onPressed: busy ? null : Auth.instance.signOut,
                      child: const Text('Sign out',
                          style: TextStyle(
                              fontWeight: FontWeight.w600, color: C.ink2)),
                    ),
                  ]),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _join() => [
        const Text('Your manager sends you a code or a link. Paste either one.',
            style: TextStyle(fontSize: 15, color: C.ink2)),
        const FieldLabel('Join code or link'),
        TextField(
          controller: codeC,
          autocorrect: false,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(hintText: 'ABC123'),
        ),
        const SizedBox(height: 16),
        PrimaryButton('Join', onTap: busy ? null : _go),
        const SizedBox(height: 14),
        const Text('Invited by email instead?',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: C.ink2)),
        TextButton(
          onPressed: busy ? null : _recheck,
          child: const Text('Check for my invite',
              style: TextStyle(fontWeight: FontWeight.w600)),
        ),
      ];

  List<Widget> _contact() => [
        const FieldLabel('Your details', top: 20),
        Row(children: [
          Expanded(
            child: TextField(
              controller: firstC,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(hintText: 'First name'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: lastC,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(hintText: 'Last name'),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        TextField(
          controller: emailC,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          decoration: const InputDecoration(hintText: 'Email'),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: phoneC,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(hintText: 'Mobile number'),
        ),
      ];

  List<Widget> _start() => [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: C.blue2,
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Text(
            'You become the owner. Only you can assign managers, and your own '
            'access can never be removed.',
            style: TextStyle(
                fontSize: 14, color: C.ink, fontWeight: FontWeight.w500),
          ),
        ),
        const FieldLabel('Company name'),
        TextField(
          controller: orgC,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'Your Company'),
        ),
        const SizedBox(height: 16),
        PrimaryButton('Create company', onTap: busy ? null : _go),
      ];
}
