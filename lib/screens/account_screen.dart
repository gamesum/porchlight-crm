import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';

import 'addons_screen.dart';
import '../feedback.dart';
import '../password_check.dart';
import '../account.dart';
import '../crm/connections_screen.dart';
import '../crm/email_screens.dart';
import '../crm/mailing_list_screen.dart';
import '../crm/price_book_screen.dart';
import '../crm/sales.dart';
import '../crm/settings_screen.dart';
import '../crm/team_pages.dart';
import '../crm/texts.dart';
import '../crm/texts_screen.dart';
import '../app_config.dart';
import '../auth.dart';
import '../legal.dart';
import '../notify.dart';
import '../store.dart';
import '../nav_tabs.dart';
import '../team.dart';
import '../theme.dart';
import '../utils.dart';
import 'claude_connect.dart';
import 'feature_search.dart';
import 'team_screen.dart';
import '../ai_consent.dart';

/// Account tab: who you are, your team, settings, legal, sign out, delete.
class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([team, notify]),
        builder: (context, _) {
          final p = team.profile;
          final u = Auth.instance.user;
          final name = p.name.isNotEmpty ? p.name : (team.me?.name ?? Auth.instance.suggestedName);
          final email = u?.email ?? p.email;
          return Column(children: [
            TabHeader('Account', subtitle: team.orgName),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 18, 16, 30), children: [
                const FeatureSearchBox(),
                Row(children: [
                  GestureDetector(
                    onTap: () => _photoSheet(context),
                    child: Stack(children: [
                      Avatar(name: name, url: team.photoUrl, size: 76),
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: C.blue,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                          child: const Icon(Icons.photo_camera_rounded, size: 14, color: Colors.white),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(name.isEmpty ? 'Your name' : name,
                          style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
                      if (email.isNotEmpty)
                        Text(email, style: const TextStyle(fontSize: 14, color: C.ink2), overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 2),
                      Text(
                        [team.me?.rolesLabel, team.orgName].whereType<String>().join(' at '),
                        style: const TextStyle(fontSize: 14, color: C.muted, fontWeight: FontWeight.w600),
                      ),
                    ]),
                  ),
                ]),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: () => _push(context, const ProfileScreen()),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(46),
                    side: const BorderSide(color: C.line),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Edit profile', style: TextStyle(fontWeight: FontWeight.w700, color: C.blue)),
                ),
                _section('Team'),
                _group([
                  _tile(Icons.groups_outlined, 'Team', team.isManager ? 'Roster, invites, roles' : 'Who you work with',
                      () => _push(context, const TeamScreen(pushed: true)),
                      trailing: '${team.roster.where((m) => m.active).length}'),
                  _tile(Icons.auto_awesome_outlined, 'Connect Claude', 'Ask Claude about your schedule, hours, inventory and customers',
                      () => showClaudeConnect(context)),
                  _tile(Icons.block_outlined, 'Stop sending to Claude', 'Ask again before anything goes to Anthropic',
                      () async {
                        final m = ScaffoldMessenger.of(context);
                        await forgetAiConsent();
                        snack(m, 'Done. Porchlight will ask before sending anything to Claude. A connector link stays on until you turn it off in Connect Claude.');
                      }),
                  if (!team.backOffice)
                    _tile(Icons.task_alt_rounded, 'Tasks', 'Every follow-up: overdue, today, coming up',
                        () => _push(context, const Scaffold(body: TasksScreen()))),
                  if (team.isManager)
                    _tile(Icons.badge_outlined, 'Employees', 'Who is on the clock, hours, doors and sales',
                        () => _push(context, const EmployeesScreen(pushed: true))),
                  if (team.runsCrm)
                    _tile(Icons.tune_rounded, 'Business settings', 'Payments, card fee, quote defaults, automations, data',
                        () => _push(context, const SettingsScreen())),
                  if (texts.allowed)
                    ListenableBuilder(
                      listenable: texts,
                      builder: (context, _) => _tile(
                        Icons.forum_outlined,
                        'Inbox',
                        texts.unread > 0
                            ? '${texts.unread} unread repl${texts.unread == 1 ? 'y' : 'ies'}'
                            : 'Every text and email with customers, sent and received',
                        () => _push(context, const TextsScreen()),
                        color: texts.unread > 0 ? C.blue : null,
                      ),
                    ),
                  if (sales.allowed)
                    _tile(Icons.sell_outlined, 'Price list', team.runsCrm ? 'What quotes are built from' : 'Prices for quotes',
                        () => _push(context, const PriceBookScreen())),
                  if (team.runsCrm) ...[
                    _tile(Icons.campaign_outlined, 'Email blasts', 'Marketing email to a stage, a tag or the mailing list',
                        () => _push(context, const CampaignsScreen())),
                    _tile(Icons.mail_outline_rounded, 'Mailing list', 'Email signups from the website',
                        () => _push(context, const MailingListScreen())),
                    _tile(Icons.bolt_outlined, 'Automations', 'Follow-ups, reminders, review requests',
                        () => _push(context, const AutomationsScreen())),
                    _tile(Icons.hub_outlined, 'Connections', 'API keys and webhooks for outside tools',
                        () => _push(context, const ConnectionsScreen())),
                  ],
                ]),
                _section('Settings'),
                _group([
                  _tile(Icons.extension_outlined, 'Add-ons',
                      'Paid sections for your company',
                      () => _push(context, const AddonsScreen())),
                  _tile(Icons.feedback_outlined, 'Send feedback', 'Ideas and problems, straight to the Porchlight team',
                      () => showFeedback(context, page: 'account')),
                  if (navPrefs.canCustomize)
                    _tile(Icons.view_week_outlined, 'Bottom tabs', 'Pick and order the tabs along the bottom of the app',
                        () => showNavCustomize(context)),
                  _tile(Icons.notifications_none_rounded, 'Notifications',
                      notify.allowed || notify.permission == null ? 'Choose what you hear about' : 'Off on this phone',
                      () => _push(context, const NotificationSettingsScreen())),
                  _tile(Icons.inbox_outlined, 'Inbox', 'Recent notifications', () => _push(context, const InboxScreen()),
                      trailing: notify.unread > 0 ? '${notify.unread}' : null),
                  if (Auth.instance.hasPassword)
                    _tile(Icons.lock_outline_rounded, 'Change password', null, () => _changePassword(context)),
                ]),
                _section('Ways to sign in'),
                _group([
                  for (final (id, icon, label, link) in [
                    ('password', Icons.alternate_email_rounded, 'Email and password', null),
                    ('google.com', Icons.g_mobiledata_rounded, 'Google', Auth.instance.linkGoogle),
                    ('apple.com', Icons.apple_rounded, 'Apple', Auth.instance.linkApple),
                  ])
                    if (Auth.instance.providers.contains(id))
                      _tile(icon, label, 'You can sign in with this', () {}, trailing: 'On')
                    else if (link != null)
                      _tile(icon, 'Link $label sign-in', 'Then $label opens this same account', () async {
                        final m = ScaffoldMessenger.of(context);
                        final err = await link();
                        if (err == null) {
                          snack(m, '$label linked. You can sign in with it from now on.');
                          team.touch();
                        } else if (err.isNotEmpty) {
                          snack(m, err);
                        }
                      }),
                ]),
                _section('Help and legal'),
                _group([
                  _tile(Icons.mail_outline_rounded, 'Contact support', supportEmail, () {
                    openEmail(supportEmail, 'Porchlight help',
                        '\n\n---\nPorchlight ${AppConfig.version} (${AppConfig.build})\n${Auth.instance.user?.uid ?? ''}');
                  }),
                  _tile(Icons.phone_outlined, 'Call support', supportPhone, () => openTel(supportTel)),
                  _tile(Icons.privacy_tip_outlined, 'Privacy Policy', null, () => openLegal(context, LegalDoc.privacy)),
                  _tile(Icons.gavel_rounded, 'Terms of Use', null, () => openLegal(context, LegalDoc.terms)),
                  _tile(Icons.description_outlined, 'Open-source licenses', null, () {
                    showLicensePage(
                      context: context,
                      applicationName: 'Porchlight',
                      applicationVersion: '${AppConfig.version} (${AppConfig.build})',
                      applicationLegalese: '© ${DateTime.now().year} $companyLegalName, dba $companyDba\n$porchlightCredit',
                    );
                  }),
                ]),
                const SizedBox(height: 22),
                _group([
                  _tile(Icons.logout_rounded, 'Sign out', null, () => _signOut(context)),
                  _tile(Icons.delete_outline_rounded, 'Delete account', null,
                      () => _push(context, const DeleteAccountScreen()),
                      color: C.red),
                ]),
                const SizedBox(height: 22),
                Text(
                  'Porchlight ${AppConfig.version}${AppConfig.build > 0 ? ' (${AppConfig.build})' : ''}\n'
                  '© ${DateTime.now().year} $companyLegalName, dba $companyDba\n'
                  '$porchlightCredit',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, color: C.muted, height: 1.5),
                ),
              ]),
            ),
          ]);
        },
      );

  static void _push(BuildContext context, Widget w) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => w));

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 8, left: 4),
        child: Text(t.toUpperCase(),
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: C.muted, letterSpacing: 0.6)),
      );

  Widget _group(List<Widget> tiles) => Container(
        decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
        child: Column(children: [
          for (var i = 0; i < tiles.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 52, color: C.line),
            tiles[i],
          ],
        ]),
      );

  Widget _tile(IconData icon, String title, String? sub, VoidCallback onTap, {String? trailing, Color? color}) =>
      ListTile(
        onTap: onTap,
        leading: Icon(icon, color: color ?? const Color(0xFF3D4B5F)),
        title: Text(title, style: TextStyle(fontWeight: FontWeight.w600, color: color ?? C.ink)),
        subtitle: sub == null ? null : Text(sub, style: const TextStyle(fontSize: 13, color: C.ink2)),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (trailing != null)
            Text(trailing, style: const TextStyle(fontWeight: FontWeight.w700, color: C.ink2)),
          const Icon(Icons.chevron_right_rounded, color: C.muted),
        ]),
      );

  Future<void> _photoSheet(BuildContext context) async {
    final m = ScaffoldMessenger.of(context);
    final pick = await showSheet<String>(
      context,
      (ctx) => SafeArea(
        child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 12),
          grabHandle(),
          ListTile(
            leading: const Icon(Icons.photo_camera_outlined),
            title: const Text('Take a photo', style: TextStyle(fontWeight: FontWeight.w600)),
            onTap: () => Navigator.pop(ctx, 'camera'),
          ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Choose from library', style: TextStyle(fontWeight: FontWeight.w600)),
            onTap: () => Navigator.pop(ctx, 'gallery'),
          ),
          if (team.photoUrl.isNotEmpty)
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded, color: C.red),
              title: const Text('Remove photo', style: TextStyle(fontWeight: FontWeight.w600, color: C.red)),
              onTap: () => Navigator.pop(ctx, 'remove'),
            ),
          const SizedBox(height: 8),
        ])),
      ),
    );
    if (pick == null) return;
    if (pick == 'remove') {
      final err = await Account.removePhoto();
      snack(m, err ?? 'Photo removed.');
      return;
    }
    snack(m, 'Uploading…');
    final err = await Account.changePhoto(pick == 'camera' ? ImageSource.camera : ImageSource.gallery);
    if (err == '') {
      m.hideCurrentSnackBar();
      return;
    }
    snack(m, err ?? 'Photo updated.');
  }

  Future<void> _signOut(BuildContext context) async {
    final clocked = store.session != null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        title: const Text('Sign out?'),
        content: Text(clocked
            ? 'You are still clocked in. Your shift keeps running until you sign back in and stop it.'
            : 'Your doors are saved to your account and come back when you sign in.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sign out')),
        ],
      ),
    );
    if (ok == true) await Auth.instance.signOut();
  }

  Future<void> _changePassword(BuildContext context) async {
    final m = ScaffoldMessenger.of(context);
    final res = await showSheet<String>(context, (ctx) => const _PasswordSheet());
    if (res != null) snack(m, res);
  }
}

class _PasswordSheet extends StatefulWidget {
  const _PasswordSheet();
  @override
  State<_PasswordSheet> createState() => _PasswordSheetState();
}

class _PasswordSheetState extends State<_PasswordSheet> {
  final cur = TextEditingController(), next = TextEditingController(), again = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void dispose() {
    for (final c in [cur, next, again]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _go() async {
    if (next.text != again.text) {
      setState(() => error = 'The new passwords do not match.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final nav = Navigator.of(context);
    final weak = await PasswordCheck.problem(next.text,
        email: Auth.instance.user?.email ?? '', names: [team.profile.first, team.profile.last]);
    if (!mounted) return;
    if (weak != null) {
      setState(() {
        busy = false;
        error = weak;
      });
      return;
    }
    final err = await Auth.instance.changePassword(cur.text, next.text);
    if (!mounted) return;
    if (err == null) {
      nav.pop('Password changed.');
    } else {
      setState(() {
        busy = false;
        error = err.isEmpty ? null : err;
      });
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), children: [
          grabHandle(),
          const Text('Change password', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
          const FieldLabel('Current password'),
          TextField(controller: cur, obscureText: true, autofillHints: const [AutofillHints.password]),
          const FieldLabel('New password'),
          TextField(
            controller: next,
            obscureText: true,
            autofillHints: const [AutofillHints.newPassword],
            decoration: const InputDecoration(hintText: 'At least ${PasswordCheck.minLength} characters'),
          ),
          const FieldLabel('New password again'),
          TextField(controller: again, obscureText: true, onSubmitted: (_) => busy ? null : _go()),
          if (error != null) ...[
            const SizedBox(height: 10),
            Text(error!, style: const TextStyle(color: C.red, fontWeight: FontWeight.w600)),
          ],
          const SizedBox(height: 16),
          PrimaryButton(busy ? 'Saving…' : 'Change password', onTap: busy ? null : _go),
        ]),
      );
}

// -------------------------------------------------------------------------

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});
  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late final firstC = TextEditingController(text: team.profile.first);
  late final lastC = TextEditingController(text: team.profile.last);
  late final phoneC = TextEditingController(text: team.profile.phone);
  bool busy = false;
  String? error;

  @override
  void dispose() {
    for (final c in [firstC, lastC, phoneC]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final p = Profile(
      first: firstC.text.trim(),
      last: lastC.text.trim(),
      email: team.profile.email.isNotEmpty ? team.profile.email : (Auth.instance.user?.email ?? ''),
      phone: phoneC.text.trim(),
    );
    if (p.first.isEmpty || p.last.isEmpty) {
      setState(() => error = 'Enter your first and last name.');
      return;
    }
    if (p.phone.replaceAll(RegExp(r'[^0-9]'), '').length < 10) {
      setState(() => error = 'Enter your mobile number.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final nav = Navigator.of(context);
    final m = ScaffoldMessenger.of(context);
    final err = await team.saveProfile(p);
    if (!mounted) return;
    if (err == null) {
      nav.pop();
      snack(m, 'Profile saved.');
    } else {
      setState(() {
        busy = false;
        error = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Edit profile', style: TextStyle(fontWeight: FontWeight.w700)),
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          actions: [
            TextButton(
              onPressed: busy ? null : _save,
              child: const Text('Save', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
        body: ListView(padding: const EdgeInsets.fromLTRB(18, 4, 18, 30), children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const FieldLabel('First name'),
                TextField(controller: firstC, textCapitalization: TextCapitalization.words),
              ]),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const FieldLabel('Last name'),
                TextField(controller: lastC, textCapitalization: TextCapitalization.words),
              ]),
            ),
          ]),
          const FieldLabel('Mobile number'),
          TextField(controller: phoneC, keyboardType: TextInputType.phone),
          const FieldLabel('Email'),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
            decoration: BoxDecoration(color: C.field, borderRadius: BorderRadius.circular(10)),
            child: Text(Auth.instance.user?.email ?? team.profile.email,
                style: const TextStyle(fontSize: 16, color: C.ink2)),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Your email is how you sign in. Email support to change it.',
                style: TextStyle(fontSize: 13, color: C.muted)),
          ),
          const SizedBox(height: 10),
          const Text('Teammates see your name and photo. Only you see your email and phone number.',
              style: TextStyle(fontSize: 13, color: C.muted)),
          if (error != null) ...[
            const SizedBox(height: 14),
            Text(error!, style: const TextStyle(color: C.red, fontWeight: FontWeight.w600)),
          ],
          const SizedBox(height: 20),
          PrimaryButton(busy ? 'Saving…' : 'Save', onTap: busy ? null : _save),
        ]),
      );
}

// -------------------------------------------------------------------------

class NotificationSettingsScreen extends StatelessWidget {
  const NotificationSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Notifications', style: TextStyle(fontWeight: FontWeight.w700)),
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
        ),
        body: ListenableBuilder(
          listenable: Listenable.merge([team, notify]),
          builder: (context, _) => ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 30), children: [
            if (!notify.allowed && notify.permission != null)
              Container(
                padding: const EdgeInsets.all(14),
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(color: const Color(0xFFFFF7E6), borderRadius: BorderRadius.circular(12)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Notifications are off for Porchlight on this phone.',
                      style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF92400E))),
                  const SizedBox(height: 4),
                  const Text('The switches below only work once they are allowed.',
                      style: TextStyle(fontSize: 14, color: Color(0xFF92400E))),
                  const SizedBox(height: 8),
                  Row(children: [
                    TextButton(onPressed: notify.ask, child: const Text('Allow', style: TextStyle(fontWeight: FontWeight.w700))),
                    const TextButton(
                      onPressed: Geolocator.openAppSettings,
                      child: Text('Open phone settings', style: TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ]),
                ]),
              ),
            const _TestPush(),
            const SizedBox(height: 16),
            const Text('Tell me about', style: TextStyle(fontSize: 15, color: C.label, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Container(
              decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
              child: Column(children: [
                for (final k in NotifyKind.values) ...[
                  if (k != NotifyKind.values.first) const Divider(height: 1, color: C.line),
                  SwitchListTile(
                    value: team.wants(k),
                    activeThumbColor: C.blue,
                    onChanged: (v) async {
                      final m = ScaffoldMessenger.of(context);
                      final err = await team.setNotify(k, v);
                      if (err != null) snack(m, err);
                    },
                    title: Text(k.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(k.blurb, style: const TextStyle(fontSize: 13, color: C.ink2)),
                  ),
                ],
              ]),
            ),
            const SizedBox(height: 12),
            const Text(
              'Everything also lands in your Inbox, so you can turn pushes off and still catch up there.',
              style: TextStyle(fontSize: 13, color: C.muted),
            ),
          ]),
        ),
      );
}

// -------------------------------------------------------------------------

class InboxScreen extends StatelessWidget {
  const InboxScreen({super.key});

  IconData _icon(String kind) => switch (kind) {
        'appt' => Icons.event_available_outlined,
        'day' => Icons.calendar_month_outlined,
        'callback' => Icons.phone_callback_outlined,
        'team' => Icons.groups_outlined,
        _ => Icons.notifications_none_rounded,
      };

  String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'now';
    if (d.inHours < 1) return '${d.inMinutes}m';
    if (d.inDays < 1) return '${d.inHours}h';
    if (d.inDays < 7) return '${d.inDays}d';
    return fmtDay(t);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: notify,
        builder: (context, _) => Scaffold(
          appBar: AppBar(
            title: const Text('Inbox', style: TextStyle(fontWeight: FontWeight.w700)),
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            actions: [
              if (notify.unread > 0)
                TextButton(
                  onPressed: notify.markAllRead,
                  child: const Text('Mark all read', style: TextStyle(fontWeight: FontWeight.w700)),
                ),
              if (notify.inbox.isNotEmpty)
                IconButton(
                  tooltip: 'Clear',
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: const Text('Clear your inbox?'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Clear')),
                        ],
                      ),
                    );
                    if (ok == true) await notify.clearInbox();
                  },
                  icon: const Icon(Icons.delete_sweep_outlined),
                ),
            ],
          ),
          body: notify.inbox.isEmpty
              ? ListView(children: const [EmptyState('Nothing here yet.\nBookings, new times and reminders show up here.')])
              : ListView.separated(
                  itemCount: notify.inbox.length,
                  separatorBuilder: (_, __) => const Divider(height: 1, indent: 64, color: C.line),
                  itemBuilder: (_, i) {
                    final it = notify.inbox[i];
                    return ListTile(
                      onTap: () {
                        Navigator.of(context).popUntil((r) => r.isFirst);
                        notify.openItem(it);
                      },
                      leading: CircleAvatar(
                        backgroundColor: it.read ? C.field : C.blue2,
                        child: Icon(_icon(it.kind), color: it.read ? C.muted : C.blue, size: 20),
                      ),
                      title: Text(it.title,
                          style: TextStyle(fontWeight: it.read ? FontWeight.w500 : FontWeight.w700)),
                      subtitle: Text(it.body, style: const TextStyle(fontSize: 13, color: C.ink2)),
                      trailing: Text(_ago(it.at), style: const TextStyle(fontSize: 12, color: C.muted)),
                    );
                  },
                ),
        ),
      );
}

// -------------------------------------------------------------------------

class DeleteAccountScreen extends StatefulWidget {
  const DeleteAccountScreen({super.key});
  @override
  State<DeleteAccountScreen> createState() => _DeleteAccountScreenState();
}

class _DeleteAccountScreenState extends State<DeleteAccountScreen> {
  final passC = TextEditingController();
  bool wipeDoors = false, sure = false, busy = false;
  String? error;

  @override
  void dispose() {
    passC.dispose();
    super.dispose();
  }

  String get _via => Auth.instance.providers.contains('apple.com') ? 'Apple' : 'Google';

  Future<void> _go() async {
    setState(() {
      busy = true;
      error = null;
    });
    final nav = Navigator.of(context);
    // Prove it is them, right before the destructive part.
    var err = await Auth.instance.reauthenticate(password: passC.text);
    err ??= await Account.delete(wipeDoors: wipeDoors || team.isOwner);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        busy = false;
        error = err!.isEmpty ? null : err;
      });
      return;
    }
    nav.popUntil((r) => r.isFirst);
    messengerKey.currentState?.showSnackBar(const SnackBar(content: Text('Your account has been deleted.')));
  }

  @override
  Widget build(BuildContext context) {
    final block = Account.blocker();
    final owner = team.isOwner;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Delete account', style: TextStyle(fontWeight: FontWeight.w700)),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(18, 8, 18, 30), children: [
        const Text('This permanently deletes:', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        ...[
          'Your login and profile (name, email, phone, photo)',
          'Your notification settings and inbox',
          'Your place on ${team.orgName ?? 'your team'}',
          if (owner) 'The company itself, its join code, and your doors and leads',
        ].map(_bullet),
        if (!owner) ...[
          const SizedBox(height: 14),
          const Text('Kept by your company:', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          ...[
            'Appointments you booked, so closers can still run them',
            'Your timesheet, which employers may have to keep',
            if (!wipeDoors) 'The doors and leads you logged, unless you tick the box below',
          ].map(_bullet),
        ],
        const SizedBox(height: 16),
        if (block != null) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: const Color(0xFFFFF1F1), borderRadius: BorderRadius.circular(12)),
            child: Text(block, style: const TextStyle(color: Color(0xFF9F1239), fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 12),
          PrimaryButton('Email support', onTap: () => openEmail(supportEmail, 'Transfer my Porchlight company', '')),
        ] else ...[
          if (!owner)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              activeColor: C.red,
              value: wipeDoors,
              onChanged: busy ? null : (v) => setState(() => wipeDoors = v ?? false),
              title: const Text('Also delete the doors and leads I logged',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('Your manager loses them too. This cannot be undone.',
                  style: TextStyle(fontSize: 13)),
            ),
          if (Auth.instance.hasPassword) ...[
            const FieldLabel('Enter your password to confirm'),
            TextField(
              controller: passC,
              obscureText: true,
              enabled: !busy,
              autofillHints: const [AutofillHints.password],
              onChanged: (_) => setState(() {}),
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('You will confirm by signing in with $_via again.',
                  style: const TextStyle(fontSize: 14, color: C.ink2)),
            ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: C.red,
            value: sure,
            onChanged: busy ? null : (v) => setState(() => sure = v ?? false),
            title: const Text('I understand this cannot be undone', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
          if (error != null) ...[
            const SizedBox(height: 6),
            Text(error!, style: const TextStyle(color: C.red, fontWeight: FontWeight.w600)),
          ],
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: sure && !busy && (!Auth.instance.hasPassword || passC.text.isNotEmpty) ? _go : null,
              style: FilledButton.styleFrom(
                backgroundColor: C.red,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
              ),
              child: Text(busy ? 'Deleting…' : 'Delete my account'),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _bullet(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('•  ', style: TextStyle(fontSize: 15, color: C.ink2)),
          Expanded(child: Text(t, style: const TextStyle(fontSize: 15, color: C.ink2))),
        ]),
      );
}

/// "Send me a test": a push to every phone signed in as me, and what Apple or
/// Google said about each one (functions: testPush). An iPhone failing with
/// an auth error means the APNs key is not in Firebase yet.
class _TestPush extends StatefulWidget {
  const _TestPush();
  @override
  State<_TestPush> createState() => _TestPushState();
}

class _TestPushState extends State<_TestPush> {
  bool busy = false;
  List<Map<String, dynamic>>? results;
  String? error;

  Future<void> _send() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final r = await FirebaseFunctions.instance.httpsCallable('testPush').call<Map<String, dynamic>>({});
      results = [for (final x in (r.data['devices'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
    } on FirebaseFunctionsException catch (e) {
      error = e.message ?? 'The test did not go through.';
    } catch (_) {
      error = 'The test did not go through. Check your connection.';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        OutlinedButton.icon(
          onPressed: busy ? null : _send,
          icon: const Icon(Icons.notifications_active_outlined, size: 18),
          label: Text(busy ? 'Sending...' : 'Send me a test notification'),
        ),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: const TextStyle(color: C.red))),
        if (results != null && results!.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('No phone is signed up for notifications on this account. Open Porchlight on your phone and allow notifications.',
                style: TextStyle(color: C.ink2)),
          ),
        for (final d in results ?? const <Map<String, dynamic>>[])
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(d['ok'] == true ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                  size: 18, color: d['ok'] == true ? const Color(0xFF0A7C66) : C.red),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${d['platform'] == 'ios' ? 'iPhone' : d['platform'] == 'android' ? 'Android' : 'A phone'}: '
                  '${d['ok'] == true ? 'sent. It should show up in a few seconds.' : d['why']}',
                  style: const TextStyle(fontSize: 13.5),
                ),
              ),
            ]),
          ),
      ]);
}
