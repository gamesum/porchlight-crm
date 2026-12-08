import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'auth.dart';
import 'legal.dart';

enum Role { setter, closer, installer, bookkeeper, marketing, manager, owner }

/// The roles a manager may hand out. Owner is not one of them: it belongs to
/// whoever started the company and cannot be granted, changed or taken away.
const assignableRoles = [Role.setter, Role.closer, Role.installer, Role.bookkeeper, Role.marketing, Role.manager];

Role roleOf(String? s) => switch (s) {
      'owner' => Role.owner,
      'manager' => Role.manager,
      'marketing' => Role.marketing,
      'closer' => Role.closer,
      'installer' => Role.installer,
      'bookkeeper' => Role.bookkeeper,
      _ => Role.setter,
    };

extension RoleX on Role {
  String get id => name;
  String get label => switch (this) {
        Role.owner => 'Owner',
        Role.manager => 'Manager',
        Role.marketing => 'Marketing',
        Role.closer => 'Closer',
        Role.installer => 'Installer',
        Role.bookkeeper => 'Bookkeeper',
        Role.setter => 'Setter',
      };
  String get blurb => switch (this) {
        Role.owner => 'Runs the company. Cannot be changed or removed',
        Role.manager => 'Sees every rep, assigns roles and territories',
        Role.marketing => 'Full CRM: pipeline, quotes, automations, email and texts. Cannot manage the team',
        Role.closer => 'Works appointments and leads',
        Role.installer => 'Clocks in and out, sees the installs they are on and their calendar',
        Role.bookkeeper => 'Clocks in and out, keeps the Books, sees timesheets and the money calendar',
        Role.setter => 'Knocks doors and books appointments',
      };

  /// Owner and manager both get the manager powers.
  bool get manages => this == Role.owner || this == Role.manager;

  /// Marketing gets every manager power over the CRM, none over people.
  bool get runsCrm => manages || this == Role.marketing;

  /// Installers and bookkeepers: no door map, no customers. Their app is a
  /// clock, a calendar and their own work.
  bool get backOffice => this == Role.installer || this == Role.bookkeeper;

  /// The whole Books: the owner and the bookkeeper.
  bool get keepsBooks => this == Role.owner || this == Role.bookkeeper;

  /// Everyone's timesheets (for payroll): managers and the bookkeeper.
  bool get seesTimesheets => manages || this == Role.bookkeeper;
}

/// An invite that has gone out and not been used yet (invites/{email}).
class SentInvite {
  final String email, name;
  final Role role;
  final DateTime? at;
  const SentInvite(this.email, this.name, this.role, this.at);
}

/// Who somebody is, collected once at sign-up. Private to them: it lives in
/// users/{uid}, which nobody else can read.
class Profile {
  final String first, last, email, phone;
  const Profile({this.first = '', this.last = '', this.email = '', this.phone = ''});

  String get name => [first, last].where((e) => e.isNotEmpty).join(' ');

  /// Everything the sign-up form asks for is filled in.
  bool get complete => first.isNotEmpty && last.isNotEmpty && email.isNotEmpty && phone.isNotEmpty;

  factory Profile.fromJson(Map<String, dynamic>? j) => Profile(
        first: (j?['first'] as String?) ?? '',
        last: (j?['last'] as String?) ?? '',
        email: (j?['email'] as String?) ?? '',
        phone: (j?['phone'] as String?) ?? '',
      );

  Map<String, dynamic> toJson() => {'first': first, 'last': last, 'email': email, 'phone': phone};
}

/// The kinds of push notification a person can switch off. Stored as
/// users/{uid}.notify; the Cloud Functions read it before sending. Missing
/// keys mean on.
enum NotifyKind { schedule, appointments, reminders, team, chat }

extension NotifyKindX on NotifyKind {
  String get label => switch (this) {
        NotifyKind.schedule => 'New appointment times',
        NotifyKind.appointments => 'Appointments',
        NotifyKind.reminders => 'Reminders',
        NotifyKind.team => 'Team updates',
        NotifyKind.chat => 'Team chat',
      };
  String get blurb => switch (this) {
        NotifyKind.schedule => 'When a manager opens times on the calendar',
        NotifyKind.appointments => 'Booked, cancelled, assigned, or closed',
        NotifyKind.reminders => 'Before an appointment, and when a call back is due',
        NotifyKind.team => 'People joining, role changes, zones handed to you',
        NotifyKind.chat => 'New messages in your chats (mute one chat from its info)',
      };
}

/// One person on the team.
class Member {
  final String uid, name, photoUrl;

  /// The main role: what they are listed as.
  final Role role;

  /// Extra roles on top of the main one (members.roles). Never owner.
  final List<Role> extra;
  final bool active;
  final DateTime? joinedAt;

  const Member({
    required this.uid,
    required this.name,
    required this.role,
    required this.active,
    this.extra = const [],
    this.photoUrl = '',
    this.joinedAt,
  });

  /// Every role they hold, main first.
  List<Role> get roles => [role, ...extra.where((r) => r != role)];
  bool has(Role r) => roles.contains(r);

  /// "Setter + Installer".
  String get rolesLabel => roles.map((r) => r.label).join(' + ');

  /// Installers and bookkeepers only: no field or sales role at all.
  bool get backOffice => roles.every((r) => r.backOffice);

  factory Member.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final j = d.data() ?? const {};
    return Member(
      uid: d.id,
      name: (j['name'] as String?) ?? '',
      role: roleOf(j['role'] as String?),
      extra: [
        for (final r in (j['roles'] as List? ?? const []))
          if (r is String && r != 'owner') roleOf(r),
      ],
      active: j['active'] != false,
      photoUrl: (j['photoUrl'] as String?) ?? '',
      joinedAt: (j['joinedAt'] as Timestamp?)?.toDate(),
    );
  }
}

/// Who the signed-in person is, which org they belong to, and what they may
/// do. Everything role-shaped hangs off this.
///
/// This is deliberately separate from [Store]: Store still owns the door data
/// on the phone. When the Firestore swap happens, Store reads `orgId` and
/// `viewingRepId` from here to know what to load.
class Team extends ChangeNotifier {
  Team._();
  static final Team instance = Team._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  String? orgId;
  String? orgName;
  /// When the company was made (frozen): starts its free trial (billing.dart).
  DateTime? orgCreatedAt;
  String? joinCode;
  String? inviteMessage; // the org's saved invite text, null = the default
  String logoUrl = ''; // company logo (a Storage download URL), or empty

  /// Brand colors, "#RRGGBB" or empty for the default. Customer quotes,
  /// invoices, the portal and emails are built from these.
  String brandPrimary = '', brandSecondary = '', brandAccent = '';
  Profile profile = const Profile();
  String? _profileFor; // uid the in-memory profile belongs to
  Member? me;

  /// Profile picture (a Storage download URL), or empty.
  String photoUrl = '';

  /// The Terms version this person last agreed to. Null until they do.
  String? acceptedTerms;

  /// Which pushes they want. Missing = on.
  Map<String, bool> notify = const {};

  bool get termsOk => acceptedTerms == termsVersion;
  bool wants(NotifyKind k) => notify[k.name] ?? true;

  bool loading = true;
  String? error;

  /// Manager only: whose pins the map is showing. Null means "my own".
  /// This is the rep-spy selection.
  String? viewingRepId;

  List<Member> roster = const [];

  // Everything any of their roles allows.
  bool _any(bool Function(Role) f) => me?.roles.any(f) ?? false;
  bool get isManager => _any((r) => r.manages);
  bool get runsCrm => _any((r) => r.runsCrm);
  bool get isOwner => me?.role == Role.owner;

  /// Roles this person may hand out. Bookkeeper opens the books (banks and
  /// every transaction), so only the owner grants it; the rules insist too.
  /// [keep]: a teammate's current roles, which a manager may leave as they are.
  List<Role> grantableRoles([Iterable<Role> keep = const []]) =>
      [for (final r in assignableRoles) if (r != Role.bookkeeper || isOwner || keep.contains(r)) r];
  bool get isCloser => me?.has(Role.closer) ?? false;
  bool get isMarketer => me?.has(Role.marketing) ?? false;
  bool get isInstaller => me?.has(Role.installer) ?? false;
  bool get isBookkeeper => me?.has(Role.bookkeeper) ?? false;
  bool get keepsBooks => _any((r) => r.keepsBooks);
  bool get backOffice => me?.backOffice ?? false;
  bool get seesTimesheets => _any((r) => r.seesTimesheets);

  /// Changes whenever any of their roles does, for listeners to key on.
  String get rolesKey => (me?.roles.map((r) => r.id).toList() ?? const <String>[]).join('+');
  bool get joined => orgId != null && me != null;

  /// What the owner shares with a new rep: the web app, where they can sign
  /// in from any browser. The code itself goes alongside it.
  String get joinLink => 'https://your-project-id.web.app/app/';

  String get shareBlurb => 'Join ${orgName ?? 'our team'} on Porchlight.\n\n'
      'Code: ${joinCode ?? ''}\n$joinLink\n\n'
      'Install Porchlight, create an account, then tap "Join a business" and '
      'enter the code.';

  /// The text that goes out with an invite. Placeholders: {name} {from}
  /// {company} {code} {link} {via}. The owner can reword it on the Team tab.
  /// Mirrored as DEFAULT_INVITE in functions/index.js, which emails it.
  static const defaultInviteMessage = 'Hi {name}, {from} added you to the {company} team on '
      'Porchlight, the CRM we use for our leads, customers and door knocking.\n\n'
      'Sign in at the link below (or in the Porchlight app) with this {via} and you will land '
      'on the team. Or tap "Join a business" and enter code {code}.\n\n{link}';

  String get inviteTemplate =>
      (inviteMessage ?? '').trim().isEmpty ? defaultInviteMessage : inviteMessage!;

  /// Fills the template for one person. The invite waits on their email, so
  /// {via} tells them to sign up with that address.
  String renderInvite(String name) => inviteTemplate
      .replaceAll('{name}', name.trim().isEmpty ? 'there' : name.trim().split(' ').first)
      .replaceAll('{from}', me?.name ?? 'Your manager')
      .replaceAll('{company}', orgName ?? 'our')
      .replaceAll('{code}', joinCode ?? '')
      .replaceAll('{link}', joinLink)
      .replaceAll('{via}', 'email address');

  /// Owner only: saves a reworded invite for everyone who sends invites.
  /// Blank goes back to the default.
  Future<String?> saveInviteMessage(String text) async {
    final org = orgId;
    if (org == null || !isOwner) return 'Only the owner can change the invite message.';
    try {
      final t = text.trim();
      await _db.collection('orgs').doc(org).update(
          {'inviteMessage': t.isEmpty || t == defaultInviteMessage ? FieldValue.delete() : t});
      inviteMessage = t.isEmpty ? null : t;
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('Porchlight: saveInviteMessage failed $e');
      return 'Could not save the message.';
    }
  }

  /// Owner only: the company name and logo customers see. Empty logo removes it.
  Future<String?> saveCompany({
    required String name,
    required String logo,
    String primary = '',
    String secondary = '',
    String accent = '',
  }) async {
    final org = orgId;
    if (org == null || !isOwner) return 'Only the owner can change the company profile.';
    final n = name.trim();
    if (n.isEmpty || n.length > 80) return 'Company name must be 1 to 80 characters.';
    try {
      Object hex(String v) => v.isEmpty ? FieldValue.delete() : v;
      await _db.collection('orgs').doc(org).update({
        'name': n,
        'logoUrl': hex(logo),
        'brandPrimary': hex(primary),
        'brandSecondary': hex(secondary),
        'brandAccent': hex(accent),
      });
      orgName = n;
      logoUrl = logo;
      brandPrimary = primary;
      brandSecondary = secondary;
      brandAccent = accent;
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('Porchlight: saveCompany failed $e');
      return 'Could not save the company profile.';
    }
  }

  /// Whose data the app should be showing right now.
  String? get activeRepId => (isManager && viewingRepId != null) ? viewingRepId : Auth.instance.user?.uid;

  bool get spying => isManager && viewingRepId != null && viewingRepId != Auth.instance.user?.uid;

  /// Sentinel for [viewingRepId]: the whole team at once (Home stats only).
  static const everyone = '*';

  String get spyName => viewingRepId == everyone
      ? 'the whole team'
      : roster.where((m) => m.uid == viewingRepId).map((m) => m.name).firstOrNull ?? 'rep';

  // ---------- lifecycle ----------

  /// Marks the team as loading without notifying, for the auth gate to call
  /// mid-build when the signed-in user changes. Stops one frame of the last
  /// person's team showing before [load] runs.
  void beginLoad() {
    loading = true;
    error = null;
  }

  /// Works out where the signed-in user belongs. Called after every sign-in.
  Future<void> load() async {
    final uid = Auth.instance.user?.uid;
    _set(loading: true, err: null);
    if (uid == null) {
      orgId = null;
      orgName = null;
      orgCreatedAt = null;
      logoUrl = '';
      brandPrimary = brandSecondary = brandAccent = '';
      me = null;
      roster = const [];
      profile = const Profile();
      _profileFor = null;
      viewingRepId = null;
      photoUrl = '';
      acceptedTerms = null;
      notify = const {};
      _set(loading: false);
      return;
    }
    try {
      // 1. Do we already know their org?
      final userDoc = await _db.collection('users').doc(uid).get();
      var org = userDoc.data()?['orgId'] as String?;
      // Sign-up writes the profile right as the auth state flips, so this read
      // can land first. Keep what sign-up just set rather than blank it.
      final p = Profile.fromJson(userDoc.data());
      final uj = userDoc.data() ?? const {};
      // Same race for the terms: keep an in-memory acceptance for this user
      // if the doc read beat the write.
      acceptedTerms = (uj['termsVersion'] as String?) ?? (_profileFor == uid ? acceptedTerms : null);
      photoUrl = (uj['photoUrl'] as String?) ?? '';
      notify = {
        for (final e in ((uj['notify'] as Map?) ?? const {}).entries)
          if (e.value is bool) '${e.key}': e.value as bool,
      };
      if (p.complete || _profileFor != uid) {
        profile = p;
        _profileFor = uid;
      }

      // 2. If not, is there an invite waiting for their email or phone?
      org ??= await _claimInvite(uid);

      orgId = org;
      if (org == null) {
        me = null;
        roster = const [];
        _set(loading: false);
        return;
      }

      // Independent reads, so fetch them together rather than one by one.
      final orgRef = _db.collection('orgs').doc(org);
      final (orgDoc, meDoc, _) = await (
        orgRef.get(),
        orgRef.collection('members').doc(uid).get(),
        refreshRoster(),
      ).wait;
      orgName = orgDoc.data()?['name'] as String?;
      orgCreatedAt = (orgDoc.data()?['createdAt'] as Timestamp?)?.toDate();
      joinCode = orgDoc.data()?['joinCode'] as String?;
      inviteMessage = orgDoc.data()?['inviteMessage'] as String?;
      logoUrl = orgDoc.data()?['logoUrl'] as String? ?? '';
      brandPrimary = orgDoc.data()?['brandPrimary'] as String? ?? '';
      brandSecondary = orgDoc.data()?['brandSecondary'] as String? ?? '';
      brandAccent = orgDoc.data()?['brandAccent'] as String? ?? '';
      me =meDoc.exists ? Member.fromDoc(meDoc) : null;
      _set(loading: false);
    } catch (e) {
      debugPrint('Porchlight: team load failed $e');
      _set(loading: false, err: 'Could not load your team.');
    }
  }

  /// True when [uid] already has an active row on [org]'s team. Someone not
  /// on the team cannot read it, which also means no.
  Future<bool> _alreadyOn(String org, String uid) async {
    try {
      final d = await _db.collection('orgs').doc(org).collection('members').doc(uid).get();
      return d.exists && d.data()?['active'] != false;
    } catch (_) {
      return false;
    }
  }

  /// Looks for an invite addressed to this person, and if there is one, writes
  /// the member row it describes. The role comes from the invite, never from
  /// anything typed here — the rules enforce that too.
  Future<String?> _claimInvite(String uid) async {
    final u = Auth.instance.user;
    // Only a verified email finds an invite (the rules insist): anyone can
    // sign up with an address that is not theirs.
    final key = ((u?.email?.isNotEmpty ?? false) && u!.emailVerified) ? u.email!.toLowerCase() : u?.phoneNumber;
    if (key == null || key.isEmpty) return null;
    try {
      final inv = await _db.collection('invites').doc(key).get();
      final j = inv.data();
      if (j == null) return null;
      final org = j['orgId'] as String;
      final role = (j['role'] as String?) ?? 'setter';
      final name = (j['name'] as String?) ?? Auth.instance.suggestedName;

      // Already added (an earlier try got this far, then failed to link the
      // account): only the link is left to do.
      if (!await _alreadyOn(org, uid)) {
        await _db.collection('orgs').doc(org).collection('members').doc(uid).set({
          'role': role,
          'name': name.isEmpty ? 'Rep' : name,
          'active': true,
          'joinedAt': FieldValue.serverTimestamp(),
        });
      }
      await _db.collection('users').doc(uid).set({
        'orgId': org,
        'displayName': name,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      await inv.reference.delete().catchError((_) {});
      return org;
    } catch (e) {
      debugPrint('Porchlight: claiming invite failed $e');
      return null;
    }
  }

  /// Saves the sign-up contact form (and later edits from Account). Called
  /// before the person has a company too, so the users doc may not carry an
  /// orgId yet. [acceptTerms] records that they ticked the Terms box on the
  /// same form.
  Future<String?> saveProfile(Profile p, {bool acceptTerms = false}) async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return 'Not signed in.';
    profile = p;
    _profileFor = uid;
    if (acceptTerms) acceptedTerms = termsVersion;
    notifyListeners();
    try {
      await Auth.instance.setName(p.name);
      await _db.collection('users').doc(uid).set({
        ...p.toJson(),
        'displayName': p.name,
        if (acceptTerms) 'termsVersion': termsVersion,
        if (acceptTerms) 'termsAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      // Keep the name teammates see in step.
      final org = orgId;
      if (org != null && me != null && p.name.isNotEmpty && p.name != me!.name) {
        await _db.collection('orgs').doc(org).collection('members').doc(uid).update({'name': p.name});
        await _reloadMe();
      }
      return null;
    } catch (e) {
      debugPrint('Porchlight: saveProfile failed $e');
      return 'Could not save your details.';
    }
  }

  /// Records agreement to the current Terms and Privacy Policy.
  Future<String?> acceptTerms() async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return 'Not signed in.';
    acceptedTerms = termsVersion;
    _profileFor ??= uid;
    notifyListeners();
    try {
      await _db.collection('users').doc(uid).set({
        'termsVersion': termsVersion,
        'termsAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      return null;
    } catch (e) {
      debugPrint('Porchlight: acceptTerms failed $e');
      acceptedTerms = null;
      notifyListeners();
      return 'Could not save that. Check your connection.';
    }
  }

  /// Saves the profile picture URL (empty removes it) on the private
  /// profile and on the roster row teammates see.
  Future<String?> setPhoto(String url) async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return 'Not signed in.';
    try {
      await _db.collection('users').doc(uid).set({
        'photoUrl': url,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      final org = orgId;
      if (org != null && me != null) {
        await _db.collection('orgs').doc(org).collection('members').doc(uid).update({'photoUrl': url});
      }
      photoUrl = url;
      await _reloadMe();
      return null;
    } catch (e) {
      debugPrint('Porchlight: setPhoto failed $e');
      return 'Could not save your photo.';
    }
  }

  Future<void> _reloadMe() async {
    await refreshRoster();
    final uid = Auth.instance.user?.uid;
    me = roster.where((m) => m.uid == uid).firstOrNull ?? me;
    notifyListeners();
  }

  Future<String?> setNotify(NotifyKind k, bool on) async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return 'Not signed in.';
    final before = notify;
    notify = {...notify, k.name: on};
    notifyListeners();
    try {
      await _db.collection('users').doc(uid).set({
        'notify': notify,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      return null;
    } catch (e) {
      debugPrint('Porchlight: setNotify failed $e');
      notify = before;
      notifyListeners();
      return 'Could not save that setting.';
    }
  }

  /// Creates a company. The caller becomes its owner - a tier above manager
  /// that nobody, including them, can change or revoke.
  Future<String?> createOrg(String name, String myName) async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return 'Not signed in.';
    if (name.trim().isEmpty) return 'Give the company a name.';
    try {
      final ref = _db.collection('orgs').doc();
      final code = _makeCode();
      final batch = _db.batch();
      batch.set(ref, {
        'name': name.trim(),
        'ownerUid': uid,
        'joinCode': code,
        'createdAt': FieldValue.serverTimestamp(),
      });
      // One company per install: claim it in the same write (firestore.rules).
      batch.set(_db.doc('instance/lock'), {'orgId': ref.id});
      await batch.commit();
      // code -> org, so a rep who types the code can be verified by the rules.
      await _db.collection('joinCodes').doc(code).set({'orgId': ref.id});
      await ref.collection('members').doc(uid).set({
        'role': 'owner',
        'name': myName.trim().isEmpty ? 'Owner' : myName.trim(),
        'active': true,
        'joinedAt': FieldValue.serverTimestamp(),
      });
      await _db.collection('users').doc(uid).set({
        'orgId': ref.id,
        'displayName': myName.trim(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      await load();
      return null;
    } catch (e) {
      debugPrint('Porchlight: createOrg failed $e');
      return 'Could not create the company. This install already has one: ask its owner for a join code.';
    }
  }

  /// Joins an existing company with a code, or a pasted join link. New
  /// joiners always land as setters; the owner promotes from there.
  Future<String?> joinWithCode(String raw, String myName) async {
    final uid = Auth.instance.user?.uid;
    if (uid == null) return 'Not signed in.';
    final code = parseCode(raw);
    if (code == null) return 'Enter the code your manager sent you.';
    try {
      // A joiner is not a member yet, so they cannot query orgs. The code doc
      // is the one thing they can fetch - by id, which is the code itself.
      final codeDoc = await _db.collection('joinCodes').doc(code).get();
      final org = codeDoc.data()?['orgId'] as String?;
      if (org == null) return 'That code did not match a company.';

      // Already on the team (an invite added them, then linking the account
      // failed): just finish linking, keeping the role they were given.
      if (!await _alreadyOn(org, uid)) {
        await _db.collection('orgs').doc(org).collection('members').doc(uid).set({
          'role': 'setter',
          'name': myName.trim().isEmpty ? Auth.instance.suggestedName : myName.trim(),
          'active': true,
          'joinedAt': FieldValue.serverTimestamp(),
          'viaCode': code,
        });
      }
      await _db.collection('users').doc(uid).set({
        'orgId': org,
        'displayName': myName.trim(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      await load();
      return null;
    } catch (e) {
      debugPrint('Porchlight: join failed $e');
      return 'Could not join with that code.';
    }
  }

  /// Rolls the join code, for when one has been shared too widely.
  Future<String?> rotateCode() async {
    final org = orgId;
    if (org == null || !isOwner) return 'Only the owner can change the code.';
    try {
      final old = joinCode;
      final code = _makeCode();
      await _db.collection('joinCodes').doc(code).set({'orgId': org});
      await _db.collection('orgs').doc(org).update({'joinCode': code});
      if (old != null) {
        await _db.collection('joinCodes').doc(old).delete().catchError((_) {});
      }
      joinCode = code;
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('Porchlight: rotateCode failed $e');
      return 'Could not change the code.';
    }
  }

  /// Accepts a bare code or a full join link. Ambiguous characters are left
  /// out of generated codes, so this does not try to guess between O and 0.
  static String? parseCode(String raw) {
    var v = raw.trim();
    final m = RegExp(r'[?&]code=([A-Za-z0-9]+)').firstMatch(v);
    if (m != null) v = m.group(1)!;
    v = v.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    return v.length >= 4 && v.length <= 12 ? v : null;
  }

  static String _makeCode() {
    // No O/0/I/1: these get read aloud and typed wrong.
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final r = Random.secure();
    return List.generate(6, (_) => alphabet[r.nextInt(alphabet.length)]).join();
  }

  Future<void> refreshRoster() async {
    final org = orgId;
    if (org == null) return;
    try {
      final q = await _db.collection('orgs').doc(org).collection('members').get();
      roster = q.docs.map(Member.fromDoc).toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      notifyListeners();
    } catch (e) {
      debugPrint('Porchlight: roster failed $e');
    }
  }

  // ---------- manager actions ----------

  /// Invites somebody by email. They get the role when they sign up with it.
  Future<String?> invite(String email, Role role, String name) async {
    final org = orgId;
    final uid = Auth.instance.user?.uid;
    if (org == null || uid == null) return 'Not signed in.';
    if (!isManager) return 'Only a manager can invite people.';
    if (role == Role.owner) return 'Owner cannot be handed out.';
    final key = _inviteKey(email);
    if (key == null) return 'Enter a valid email.';
    try {
      await _db.collection('invites').doc(key).set({
        'orgId': org,
        'role': role.id,
        'name': name.trim().isEmpty ? key : name.trim(),
        'createdBy': uid,
        'createdAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: invite failed $e');
      return 'Could not send that invite.';
    }
  }

  /// The main role. If it was one of their extras, it leaves the extras.
  /// Invites sent for this company that nobody has used yet. Managers only.
  Stream<List<SentInvite>> sentInvites() {
    final org = orgId;
    if (org == null || !isManager) return Stream.value(const []);
    return _db.collection('invites').where('orgId', isEqualTo: org).snapshots().map((q) => [
          for (final d in q.docs)
            SentInvite(d.id, (d.data()['name'] as String?) ?? d.id, roleOf(d.data()['role'] as String?),
                (d.data()['createdAt'] as Timestamp?)?.toDate()),
        ]..sort((a, b) => (b.at ?? DateTime(3000)).compareTo(a.at ?? DateTime(3000))));
  }

  /// Takes an invite back: the link and their sign-up no longer put them on the team.
  Future<String?> cancelInvite(SentInvite i) async {
    if (!isManager) return 'Only a manager can do that.';
    try {
      await _db.collection('invites').doc(i.email).delete();
      return null;
    } catch (e) {
      debugPrint('Porchlight: cancel invite failed $e');
      return 'Could not cancel that invite.';
    }
  }

  /// Takes someone off the team for good. Their doors, customers and hours
  /// stay in the company's records. Not the owner, not yourself.
  Future<String?> removeMember(Member m) async {
    final org = orgId;
    if (org == null) return 'Not signed in.';
    if (!isManager) return 'Only a manager can remove people.';
    if (m.role == Role.owner) return 'The owner cannot be removed.';
    if (m.uid == Auth.instance.user?.uid) return "You can't remove yourself here.";
    try {
      await _db.collection('orgs').doc(org).collection('members').doc(m.uid).delete();
      if (viewingRepId == m.uid) viewingRepId = null;
      await refreshRoster();
      return null;
    } catch (e) {
      debugPrint('Porchlight: remove member failed $e');
      return 'Could not remove them.';
    }
  }

  Future<String?> setRole(Member m, Role role) =>
      _updateMember(m, {'role': role.id, 'roles': [for (final r in m.extra) if (r != role) r.id]});

  /// Extra roles on top of the main one.
  Future<String?> setExtraRoles(Member m, List<Role> extra) => _updateMember(m, {
        'roles': [for (final r in extra) if (r != m.role && r != Role.owner) r.id],
      });

  Future<String?> setActive(Member m, bool active) => _updateMember(m, {'active': active});

  Future<String?> _updateMember(Member m, Map<String, dynamic> patch) async {
    final org = orgId;
    if (org == null) return 'Not signed in.';
    if (!isManager) return 'Only a manager can do that.';
    if (m.role == Role.owner) {
      return "The owner's role cannot be changed.";
    }
    if (m.uid == Auth.instance.user?.uid) {
      return "You can't change your own role. Ask another manager.";
    }
    try {
      // The rules demand the whole valid document, so send every field.
      await _db.collection('orgs').doc(org).collection('members').doc(m.uid).set({
        'role': m.role.id,
        'name': m.name,
        'active': m.active,
        if (m.photoUrl.isNotEmpty) 'photoUrl': m.photoUrl,
        if (m.extra.isNotEmpty) 'roles': [for (final r in m.extra) r.id],
        'joinedAt': m.joinedAt == null ? FieldValue.serverTimestamp() : Timestamp.fromDate(m.joinedAt!),
        ...patch,
      });
      await refreshRoster();
      return null;
    } catch (e) {
      debugPrint('Porchlight: member update failed $e');
      return 'Could not save that change.';
    }
  }

  /// Rep spy. Null goes back to the manager's own pins.
  void viewRep(String? uid) {
    viewingRepId = uid;
    notifyListeners();
  }

  // ---------- plumbing ----------

  /// Normalises to the key the rules expect: the lowercased email.
  static String? _inviteKey(String raw) {
    final v = raw.trim();
    return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(v) ? v.toLowerCase() : null;
  }

  /// Redraws everything listening to the team (after a change outside it,
  /// like a sign-in method linked on Account).
  void touch() => notifyListeners();

  void _set({bool? loading, String? err}) {
    if (loading != null) this.loading = loading;
    error = err;
    notifyListeners();
  }
}

final team = Team.instance;
