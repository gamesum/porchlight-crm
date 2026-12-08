import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../models.dart';

/// Where a customer sits in the sale, from first contact to paid install.
/// [backburner]: parked, not now but not lost; the pipeline shows it last.
/// Kept after [lost] so "further along" comparisons by index never move a
/// parked customer by accident.
enum Stage { lead, contacted, appointment, quoted, sold, installed, lost, backburner }

extension StageX on Stage {
  String get label => switch (this) {
        Stage.lead => 'Lead',
        Stage.contacted => 'Contacted',
        Stage.appointment => 'Appointment',
        Stage.quoted => 'Quoted',
        Stage.sold => 'Sold',
        Stage.installed => 'Installed',
        Stage.lost => 'Lost',
        Stage.backburner => 'Backburner',
      };

  Color get color => switch (this) {
        Stage.lead => const Color(0xFF16A34A),
        Stage.contacted => const Color(0xFF0891B2),
        Stage.appointment => const Color(0xFF0B5CFF),
        Stage.quoted => const Color(0xFFF59E0B),
        Stage.sold => const Color(0xFF8B5CF6),
        Stage.installed => const Color(0xFF0A7C66),
        Stage.lost => const Color(0xFF8E98A6),
        Stage.backburner => const Color(0xFFB45309),
      };

  /// How far along, for "move them forward" checks (a quote sent moves them
  /// to Quoted). The Backburner counts as the start again; Lost is past
  /// everything, so nothing moves a lost customer on its own.
  int get rank => this == Stage.backburner ? 0 : index;

  /// Still worth following up on.
  bool get open => this != Stage.installed && this != Stage.lost;

  /// Given up on, for now or for good: left out of the customer list until
  /// its own filter is picked.
  bool get shelved => this == Stage.lost || this == Stage.backburner;

  static Stage parse(String? s) => Stage.values.firstWhere((e) => e.name == s, orElse: () => Stage.lead);
}

/// What a qualified lead pays marketing unless a manager types another amount.
const kQualifiedDefault = 147;

/// How a customer first reached us.
const sources = ['door', 'referral', 'phone', 'meta', 'google', 'web', 'other'];

String sourceLabel(String s) => switch (s) {
      'door' => 'Door knock',
      'referral' => 'Referral',
      'phone' => 'Phone call',
      'meta' => 'Meta ads',
      'google' => 'Google ads',
      'web' => 'Website',
      _ => 'Other',
    };

/// Came in online (the site's forms or an ad), not from a door or a call.
bool onlineSource(String s) => s == 'web' || s == 'meta' || s == 'google';

/// Where an online lead really came from. Leads saved before ads were told
/// apart all say 'web'; their notes still carry the form and ad they came
/// through. HighLevel leads come from the Meta ads, and so does the landing
/// page (it is the ads' destination); the site's other forms stay 'web'.
String adChannel(String source, String notes, List<String> tags) {
  if (source != 'web') return source;
  final n = notes.toLowerCase();
  final ad = RegExp(r'^ad: (.*)$', multiLine: true).firstMatch(n)?.group(1) ?? '';
  final form = RegExp(r'^form: (.*)$', multiLine: true).firstMatch(n)?.group(1) ?? '';
  if (ad.contains('google') || form.contains('google')) return 'google';
  if (RegExp(r'facebook|instagram|meta|\bfb\b|\big\b').hasMatch(ad)) return 'meta';
  if (tags.any((t) => t.trim().toLowerCase() == 'highlevel')) return 'meta';
  if (form.contains('landing')) return 'meta';
  return 'web';
}

/// A person we sell to. Lives at orgs/{org}/customers/{id}. A customer who
/// came from a door shares the door's id, so converting the same door twice
/// never makes two customers.
class Customer {
  String id;
  String first, last, phone, email, address, city, notes, source;
  double? lat, lng;
  String houseId; // the door this came from, '' for one added by hand
  Stage stage;
  List<String> tags;
  bool emailOk, smsOk; // marketing email ok / texts not turned off (texts also need a website checkbox consent record, server side)

  /// Do not disturb: no automatic texts or emails (follow-ups, reminders,
  /// reviews, blasts). Ones someone types still go (functions textFilter
  /// and emailCustomer).
  bool paused;
  DateTime? apptAt;
  DateTime? lastContactAt;

  /// When [stage] last changed (set here and by the stageStamp function).
  /// Sold and Installed customers drop off the pipeline 2 months after it.
  DateTime? stageAt;

  /// Archived by hand: out of the customer list and the pipeline until the
  /// Archived filter is picked (a search still finds them). Stored as 'archived'.
  bool isArchived;

  /// Sold or Installed more than [archiveAfter] ago: off the pipeline board.
  static const archiveAfter = Duration(days: 61);
  bool archived([DateTime? now]) =>
      isArchived ||
      (stage == Stage.sold || stage == Stage.installed) &&
          (stageAt ?? updatedAt).isBefore((now ?? DateTime.now()).subtract(archiveAfter));

  /// The follow-up task: what to do next and when. The rep gets a push at
  /// [followUpAt] (functions/index.js reminders).
  String nextStep;
  DateTime? followUpAt;

  /// Who the follow-up is for. '' means the rep who brought them in.
  String assignedTo, assignedName;

  /// The person the follow-up is for.
  String get assignee => assignedTo.isEmpty ? ownerId : assignedTo;
  String get assigneeName => assignedTo.isEmpty ? ownerName : assignedName;

  /// Key for the customer's own page (/c, publicCustomer). Made the first
  /// time someone copies the link; '' until then.
  String portalToken;

  /// A manager ticked "Qualified lead" (how marketing gets paid). Read
  /// only here: [CrmStore.setQualified] writes it, never [toJson], so an
  /// edit can't change it.
  bool qualified;
  DateTime? qualifiedAt;
  String qualifiedByName;

  /// What marketing is paid for this qualified lead, in whole dollars.
  /// Written only by [CrmStore.setQualified] / [CrmStore.setQualifiedAmount].
  int qualifiedAmount;

  /// The rep who brought them in. Frozen after creation (rules).
  String ownerId, ownerName;
  DateTime createdAt, updatedAt;

  Customer({
    required this.id,
    this.first = '',
    this.last = '',
    this.phone = '',
    this.email = '',
    this.address = '',
    this.city = '',
    this.notes = '',
    this.source = 'door',
    this.lat,
    this.lng,
    this.houseId = '',
    this.stage = Stage.lead,
    List<String>? tags,
    this.emailOk = true,
    this.smsOk = true,
    this.paused = false,
    this.isArchived = false,
    this.apptAt,
    this.lastContactAt,
    this.stageAt,
    this.nextStep = '',
    this.followUpAt,
    this.assignedTo = '',
    this.assignedName = '',
    this.portalToken = '',
    this.qualified = false,
    this.qualifiedAt,
    this.qualifiedByName = '',
    this.qualifiedAmount = kQualifiedDefault,
    this.ownerId = '',
    this.ownerName = '',
    DateTime? createdAt,
    DateTime? updatedAt,
  })  : tags = tags ?? [],
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  String get name {
    final n = [first, last].where((e) => e.isNotEmpty).join(' ');
    return n.isEmpty ? (address.isEmpty ? 'No name' : address) : n;
  }

  /// [source], with old 'web' leads sorted into the ad they came from.
  String get channel => adChannel(source, notes, tags);

  String get fullAddress => [address, city].where((e) => e.isNotEmpty).join(', ');

  /// [city] holds city, state and zip together ("Sandy, UT 84070"), the way
  /// web leads arrive; the form edits them apart.
  static (String, String, String) splitCity(String s) {
    var rest = s.trim();
    var zip = '', state = '';
    final z = RegExp(r'[\s,]*(\d{5}(?:-\d{4})?)$').firstMatch(rest);
    if (z != null) {
      zip = z.group(1)!;
      rest = rest.substring(0, z.start);
    }
    final st = RegExp(r'(?:^|[\s,]+)([A-Za-z]{2})$').firstMatch(rest);
    if (st != null && (st.start > 0 || zip.isNotEmpty)) {
      state = st.group(1)!.toUpperCase();
      rest = rest.substring(0, st.start);
    }
    return (rest.replaceAll(RegExp(r'[\s,]+$'), ''), state, zip);
  }

  static String joinCity(String city, String state, String zip) => [
        city.trim(),
        [state.trim().toUpperCase(), zip.trim()].where((e) => e.isNotEmpty).join(' '),
      ].where((e) => e.isNotEmpty).join(', ');
  String get telDigits => phone.replaceAll(RegExp(r'[^0-9+]'), '');
  bool get hasEmail => email.contains('@');

  /// Fields the app writes. Timestamps are added by the caller because a
  /// create and an update need different ones.
  Map<String, dynamic> toJson() => {
        'id': id,
        'first': first,
        'last': last,
        'phone': phone,
        'email': email.trim().toLowerCase(),
        'address': address,
        'city': city,
        'notes': notes,
        'source': source,
        'lat': lat,
        'lng': lng,
        'houseId': houseId,
        'stage': stage.name,
        'tags': tags,
        'emailOk': emailOk,
        'smsOk': smsOk,
        'paused': paused,
        'archived': isArchived,
        'apptAt': apptAt == null ? null : Timestamp.fromDate(apptAt!),
        'lastContactAt': lastContactAt == null ? null : Timestamp.fromDate(lastContactAt!),
        if (stageAt != null) 'stageAt': Timestamp.fromDate(stageAt!),
        'nextStep': nextStep,
        'followUpAt': followUpAt == null ? null : Timestamp.fromDate(followUpAt!),
        'assignedTo': assignedTo,
        'assignedName': assignedName,
        if (portalToken.isNotEmpty) 'portalToken': portalToken,
        'ownerId': ownerId,
        'ownerName': ownerName,
      };

  static DateTime? _t(Object? v) => switch (v) {
        Timestamp t => t.toDate(),
        num n => DateTime.fromMillisecondsSinceEpoch(n.toInt()),
        _ => null,
      };

  factory Customer.fromJson(Map<String, dynamic> j) => Customer(
        id: j['id'] as String? ?? '',
        first: j['first'] as String? ?? '',
        last: j['last'] as String? ?? '',
        phone: j['phone'] as String? ?? '',
        email: j['email'] as String? ?? '',
        address: j['address'] as String? ?? '',
        city: j['city'] as String? ?? '',
        notes: j['notes'] as String? ?? '',
        source: j['source'] as String? ?? 'door',
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
        houseId: j['houseId'] as String? ?? '',
        stage: StageX.parse(j['stage'] as String?),
        tags: [for (final t in (j['tags'] as List? ?? const [])) t as String],
        emailOk: j['emailOk'] != false,
        smsOk: j['smsOk'] != false,
        paused: j['paused'] == true,
        isArchived: j['archived'] == true,
        apptAt: _t(j['apptAt']),
        lastContactAt: _t(j['lastContactAt']),
        stageAt: _t(j['stageAt']),
        nextStep: j['nextStep'] as String? ?? '',
        followUpAt: _t(j['followUpAt']),
        assignedTo: j['assignedTo'] as String? ?? '',
        assignedName: j['assignedName'] as String? ?? '',
        portalToken: j['portalToken'] as String? ?? '',
        qualified: j['qualified'] == true,
        qualifiedAt: _t(j['qualifiedAt']),
        qualifiedByName: j['qualifiedByName'] as String? ?? '',
        qualifiedAmount: (j['qualifiedAmount'] as num?)?.toInt() ?? kQualifiedDefault,
        ownerId: j['ownerId'] as String? ?? '',
        ownerName: j['ownerName'] as String? ?? '',
        createdAt: _t(j['createdAt']),
        updatedAt: _t(j['updatedAt']),
      );

  /// The customer a converted door stands for. [into] keeps what only the
  /// CRM knows (tags, stage past Appointment, opt-outs) when re-syncing.
  static Customer fromHouse(House h, {Customer? into, String ownerId = '', String ownerName = ''}) {
    final l = h.lead!;
    final c = into ?? Customer(id: h.id, houseId: h.id, source: 'door', ownerId: ownerId, ownerName: ownerName);
    c
      ..first = l.first
      ..last = l.last
      ..phone = l.phone
      ..email = l.email
      ..address = h.address == 'Dropped pin' ? '' : h.address
      ..city = h.city
      ..lat = h.lat
      ..lng = h.lng
      ..apptAt = l.apptAt;
    if (l.notes.isNotEmpty) c.notes = l.notes;
    // The door only knows the early stages; never drag a sold job backwards.
    final doorStage = l.type == 'customer'
        ? Stage.sold
        : (l.apptAt != null ? Stage.appointment : Stage.lead);
    if (doorStage.rank > c.stage.rank && c.stage != Stage.lost) c.stage = doorStage;
    return c;
  }
}

/// One thing that happened with a customer: a note, a call, a text, an
/// email, a stage change. Append-only, at customers/{id}/activity/{actId}.
enum ActKind { note, call, text, email, stage, appt, knock }

extension ActKindX on ActKind {
  IconData get icon => switch (this) {
        ActKind.note => Icons.sticky_note_2_outlined,
        ActKind.call => Icons.call_outlined,
        ActKind.text => Icons.sms_outlined,
        ActKind.email => Icons.mail_outline_rounded,
        ActKind.stage => Icons.flag_outlined,
        ActKind.appt => Icons.event_outlined,
        ActKind.knock => Icons.door_front_door_outlined,
      };

  String get label => switch (this) {
        ActKind.note => 'Note',
        ActKind.call => 'Call',
        ActKind.text => 'Text',
        ActKind.email => 'Email',
        ActKind.stage => 'Stage',
        ActKind.appt => 'Appointment',
        ActKind.knock => 'Door',
      };

  static ActKind parse(String? s) => ActKind.values.firstWhere((e) => e.name == s, orElse: () => ActKind.note);
}

class Activity {
  final String id;
  final ActKind kind;
  final String text, by, byName;

  /// The words that went to the customer, for an email or text. Empty on
  /// older entries and on everything that is not a message.
  final String body;
  final DateTime at;
  const Activity({
    required this.id,
    required this.kind,
    required this.text,
    required this.at,
    this.by = '',
    this.byName = '',
    this.body = '',
  });

  factory Activity.fromJson(String id, Map<String, dynamic> j) => Activity(
        id: id,
        kind: ActKindX.parse(j['kind'] as String?),
        text: j['text'] as String? ?? '',
        by: j['by'] as String? ?? '',
        byName: j['byName'] as String? ?? '',
        body: j['body'] as String? ?? '',
        // A write still waiting on the server has no time yet: it just happened.
        at: (j['at'] as Timestamp?)?.toDate() ?? DateTime.now(),
      );

  /// The door's own history, shown on the timeline without being copied.
  factory Activity.fromKnock(Knock k) => Activity(
        id: 'k${k.at.millisecondsSinceEpoch}',
        kind: ActKind.knock,
        text: k.atDoor ? 'Knocked: ${k.status.label}' : 'Marked ${k.status.label}',
        at: k.at,
      );
}

/// "SMS" or "Email" on a message, so it is clear inside the app how a
/// message went out (2026-11-18).
class ChannelTag extends StatelessWidget {
  final bool email;
  const ChannelTag({super.key, required this.email});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: (email ? const Color(0xFF7C3AED) : const Color(0xFF0D9488)).withValues(alpha: .12),
          borderRadius: BorderRadius.circular(99),
        ),
        child: Text(email ? 'Email' : 'SMS',
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: email ? const Color(0xFF7C3AED) : const Color(0xFF0D9488))),
      );
}
