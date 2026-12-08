import 'package:flutter/material.dart';

enum KnockStatus {
  notHome,
  notInterested,
  conversation,
  callback,
  interested,
  noSoliciting,
  appointment,
  customer,
}

/// The six results a rep can tap at the door.
const knockable = [
  KnockStatus.notHome,
  KnockStatus.notInterested,
  KnockStatus.conversation,
  KnockStatus.callback,
  KnockStatus.interested,
  KnockStatus.noSoliciting,
];

extension KnockStatusX on KnockStatus {
  String get label => switch (this) {
        KnockStatus.notHome => 'Not Home',
        KnockStatus.notInterested => 'Not Interested',
        KnockStatus.conversation => 'Conversation',
        KnockStatus.callback => 'Call Back',
        KnockStatus.interested => 'Interested',
        KnockStatus.noSoliciting => 'No Soliciting',
        KnockStatus.appointment => 'Appointment',
        KnockStatus.customer => 'Customer',
      };

  Color get color => switch (this) {
        KnockStatus.notHome => const Color(0xFF8E98A6),
        KnockStatus.notInterested => const Color(0xFFE5484D),
        KnockStatus.conversation => const Color(0xFFF59E0B),
        KnockStatus.callback => const Color(0xFF8B5CF6),
        KnockStatus.interested => const Color(0xFF16A34A),
        KnockStatus.noSoliciting => const Color(0xFF1F2733),
        KnockStatus.appointment => const Color(0xFF0B5CFF),
        KnockStatus.customer => const Color(0xFF0A7C66),
      };

  IconData get icon => switch (this) {
        KnockStatus.notHome => Icons.door_front_door_outlined,
        KnockStatus.notInterested => Icons.cancel_outlined,
        KnockStatus.conversation => Icons.chat_bubble_outline_rounded,
        KnockStatus.callback => Icons.phone_callback_outlined,
        KnockStatus.interested => Icons.thumb_up_alt_outlined,
        KnockStatus.noSoliciting => Icons.block_rounded,
        KnockStatus.appointment => Icons.event_outlined,
        KnockStatus.customer => Icons.check_circle_outline_rounded,
      };

  /// Counts as talking to someone at the door.
  bool get isTalk => this != KnockStatus.notHome && this != KnockStatus.noSoliciting;

  static KnockStatus parse(String? s) =>
      KnockStatus.values.firstWhere((e) => e.name == s, orElse: () => KnockStatus.notHome);
}

class Knock {
  final KnockStatus status;
  final DateTime at;
  final bool atDoor; // false when the status changed without a new knock (e.g. editing a lead)
  Knock(this.status, this.at, this.atDoor);

  Map<String, dynamic> toJson() => {'s': status.name, 'at': at.millisecondsSinceEpoch, 'd': atDoor};
  factory Knock.fromJson(Map<String, dynamic> j) => Knock(
        KnockStatusX.parse(j['s'] as String?),
        DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt()),
        j['d'] != false,
      );
}

class Lead {
  String type; // 'lead' or 'customer'
  String first, last, phone, email, deciders, notes;
  DateTime? apptAt;

  /// The calendar booking behind [apptAt], when it came from a published
  /// slot. Empty for older leads that were given a free-typed time.
  String apptId;

  Lead({
    this.type = 'lead',
    this.first = '',
    this.last = '',
    this.phone = '',
    this.email = '',
    this.apptAt,
    this.deciders = '',
    this.notes = '',
    this.apptId = '',
  });

  String get name => [first, last].where((e) => e.isNotEmpty).join(' ');
  String get telDigits => phone.replaceAll(RegExp(r'[^0-9+]'), '');

  Map<String, dynamic> toJson() => {
        'type': type,
        'first': first,
        'last': last,
        'phone': phone,
        'email': email,
        'apptAt': apptAt?.millisecondsSinceEpoch,
        'deciders': deciders,
        'notes': notes,
        if (apptId.isNotEmpty) 'apptId': apptId,
      };

  factory Lead.fromJson(Map<String, dynamic> j) => Lead(
        type: j['type'] as String? ?? 'lead',
        first: j['first'] as String? ?? '',
        last: j['last'] as String? ?? '',
        phone: j['phone'] as String? ?? '',
        email: j['email'] as String? ?? '',
        apptAt: j['apptAt'] == null ? null : DateTime.fromMillisecondsSinceEpoch((j['apptAt'] as num).toInt()),
        deciders: j['deciders'] as String? ?? '',
        notes: j['notes'] as String? ?? '',
        apptId: j['apptId'] as String? ?? '',
      );
}

class House {
  String id;
  double lat, lng;
  String number, street, city, note, callbackNote;
  KnockStatus status;
  DateTime createdAt, updatedAt;
  DateTime? callbackAt;
  List<Knock> knocks;
  Lead? lead;

  // Transient, not saved.
  bool pending = false;
  String? numGuess;

  House({
    this.id = '',
    required this.lat,
    required this.lng,
    this.number = '',
    this.street = '',
    this.city = '',
    this.note = '',
    this.callbackNote = '',
    this.status = KnockStatus.notHome,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.callbackAt,
    List<Knock>? knocks,
    this.lead,
  })  : createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now(),
        knocks = knocks ?? [];

  bool get isLogged => knocks.isNotEmpty;

  String get address {
    if (number.isEmpty && street.isEmpty) return 'Dropped pin';
    return [number, street].where((e) => e.isNotEmpty).join(' ');
  }

  String get fullAddress => [
        if (number.isNotEmpty || street.isNotEmpty) address,
        if (city.isNotEmpty) city,
      ].join(', ');

  int get doorKnocks => knocks.where((k) => k.atDoor).length;

  Map<String, dynamic> toJson() => {
        'id': id,
        'lat': lat,
        'lng': lng,
        'num': number,
        'street': street,
        'city': city,
        'note': note,
        'status': status.name,
        'createdAt': createdAt.millisecondsSinceEpoch,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
        'callbackAt': callbackAt?.millisecondsSinceEpoch,
        'callbackNote': callbackNote,
        'knocks': knocks.map((k) => k.toJson()).toList(),
        'lead': lead?.toJson(),
      };

  factory House.fromJson(Map<String, dynamic> j) => House(
        id: j['id'] as String,
        lat: (j['lat'] as num).toDouble(),
        lng: (j['lng'] as num).toDouble(),
        number: j['num'] as String? ?? '',
        street: j['street'] as String? ?? '',
        city: j['city'] as String? ?? '',
        note: j['note'] as String? ?? '',
        status: KnockStatusX.parse(j['status'] as String?),
        createdAt: DateTime.fromMillisecondsSinceEpoch((j['createdAt'] as num).toInt()),
        updatedAt: DateTime.fromMillisecondsSinceEpoch((j['updatedAt'] as num).toInt()),
        callbackAt: j['callbackAt'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch((j['callbackAt'] as num).toInt()),
        callbackNote: j['callbackNote'] as String? ?? '',
        knocks: ((j['knocks'] as List?) ?? [])
            .map((k) => Knock.fromJson(Map<String, dynamic>.from(k as Map)))
            .toList(),
        lead: j['lead'] == null ? null : Lead.fromJson(Map<String, dynamic>.from(j['lead'] as Map)),
      );

  House copy() => House.fromJson(toJson());
}

/// A zone a manager draws on the map and hands to a rep. Soft boundary: it is
/// shown, never enforced, so a rep can still knock a door outside it.
class Territory {
  String id, name, assignedTo, assignedName;
  int color;
  List<(double, double)> points; // (lat, lng) corners, in drawing order

  Territory({
    required this.id,
    required this.name,
    required this.color,
    required this.points,
    this.assignedTo = '',
    this.assignedName = '',
  });

  /// Colors that stay clear of the pin status colors.
  static const palette = [0xFF0EA5E9, 0xFFEC4899, 0xFF14B8A6, 0xFFF97316, 0xFF6366F1, 0xFF84CC16];

  // Firestore has no nested arrays, so corners go out as small maps.
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'color': color,
        'points': [for (final p in points) {'a': p.$1, 'o': p.$2}],
        'assignedTo': assignedTo,
        'assignedName': assignedName,
      };

  factory Territory.fromJson(Map<String, dynamic> j) => Territory(
        id: j['id'] as String,
        name: j['name'] as String? ?? 'Zone',
        color: (j['color'] as num? ?? palette.first).toInt(),
        points: [
          for (final p in (j['points'] as List? ?? const []))
            ((p['a'] as num).toDouble(), (p['o'] as num).toDouble())
        ],
        assignedTo: j['assignedTo'] as String? ?? '',
        assignedName: j['assignedName'] as String? ?? '',
      );
}
