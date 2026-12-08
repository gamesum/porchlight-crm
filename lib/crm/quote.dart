import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Money is whole cents everywhere, so totals never drift.
final _usd = NumberFormat.simpleCurrency(name: 'USD');
String money(int cents) => _usd.format(cents / 100);

/// "12.50" / "$1,200" -> cents. Null when it is not a number.
int? parseMoney(String s) {
  final v = double.tryParse(s.replaceAll(RegExp(r'[^0-9.\-]'), ''));
  return v == null ? null : (v * 100).round();
}

String fmtQty(double q) => q == q.roundToDouble() ? q.toInt().toString() : q.toStringAsFixed(2);

const units = ['ft', 'each', 'flat'];
String unitLabel(String u) => switch (u) { 'ft' => 'per ft', 'each' => 'each', _ => 'flat' };

/// A product or service on the price list, at orgs/{org}/priceBook/{id}.
class PriceItem {
  String id, name, description, unit;
  int rate; // cents per unit
  String image; // optional picture (Storage download URL), carried onto lines

  /// Hung and taken down every year (seasonal Christmas lights). Carried onto
  /// lines; approving a quote with one puts the customer on the seasonal list.
  bool seasonal;

  /// Place on the list, as dragged. Null until the list is first reordered;
  /// those come after, by name.
  int? order;
  PriceItem(
      {required this.id,
      this.name = '',
      this.description = '',
      this.unit = 'ft',
      this.rate = 0,
      this.image = '',
      this.seasonal = false,
      this.order});

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'unit': unit,
        'rate': rate,
        if (image.isNotEmpty) 'image': image,
        if (seasonal) 'seasonal': true,
        if (order != null) 'order': order,
      };
  factory PriceItem.fromJson(Map<String, dynamic> j) => PriceItem(
        id: j['id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        description: j['description'] as String? ?? '',
        unit: j['unit'] as String? ?? 'ft',
        rate: (j['rate'] as num? ?? 0).toInt(),
        image: j['image'] as String? ?? '',
        seasonal: j['seasonal'] == true,
        order: (j['order'] as num?)?.toInt(),
      );

  /// Dragged order first, then by name.
  static int compare(PriceItem a, PriceItem b) {
    final x = a.order, y = b.order;
    if (x != null && y != null && x != y) return x.compareTo(y);
    if ((x == null) != (y == null)) return x == null ? 1 : -1;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  }
}

class QuoteLine {
  String name, description, unit, image;
  double qty;
  int rate;
  bool seasonal; // see PriceItem.seasonal
  QuoteLine(
      {this.name = '',
      this.description = '',
      this.unit = 'ft',
      this.qty = 1,
      this.rate = 0,
      this.image = '',
      this.seasonal = false});

  int get total => (qty * rate).round();

  factory QuoteLine.from(PriceItem p, {double qty = 1}) => QuoteLine(
      name: p.name, description: p.description, unit: p.unit, rate: p.rate, qty: qty, image: p.image, seasonal: p.seasonal);

  Map<String, dynamic> toJson() => {
        'name': name,
        'description': description,
        'unit': unit,
        'qty': qty,
        'rate': rate,
        if (image.isNotEmpty) 'image': image,
        if (seasonal) 'seasonal': true,
      };
  factory QuoteLine.fromJson(Map<String, dynamic> j) => QuoteLine(
        name: j['name'] as String? ?? '',
        description: j['description'] as String? ?? '',
        unit: j['unit'] as String? ?? 'each',
        qty: (j['qty'] as num? ?? 1).toDouble(),
        rate: (j['rate'] as num? ?? 0).toInt(),
        image: j['image'] as String? ?? '',
        seasonal: j['seasonal'] == true,
      );

  QuoteLine copy() => QuoteLine.fromJson(toJson());
}

/// Most options on one quote (one per side of the house, the controller,
/// a tree...). Same cap as isValidQuote in firestore.rules.
const maxQuoteOptions = 20;

/// One option on a quote ("Front", "Garage", "Back patio"). On a list quote
/// the customer keeps any of them; on an older pick-one quote, exactly one.
class QuoteOption {
  String name, note;
  List<QuoteLine> lines;
  int discount; // cents off this option

  /// Parts of one area ("Front": "Front upper", "Front lower"): options with
  /// the same group show together under it. Each part is still its own
  /// option the customer keeps or not; '' = not split.
  String group;

  /// Download URLs of photos for this option (the house with the runs
  /// marked). Shown to the customer on the quote page.
  List<String> photos;

  /// The whole purchase (options combined by [Quote.combined]), so the
  /// quote's flat discount applies. Never saved.
  bool whole;
  QuoteOption(
      {this.name = '', this.note = '', List<QuoteLine>? lines, this.discount = 0, List<String>? photos, this.whole = false, this.group = ''})
      : lines = lines ?? [],
        photos = photos ?? [];

  int get subtotal => lines.fold(0, (s, l) => s + l.total);

  Map<String, dynamic> toJson() =>
      {'name': name, 'note': note, 'discount': discount, 'lines': [for (final l in lines) l.toJson()], 'photos': photos, if (group.isNotEmpty) 'group': group};
  factory QuoteOption.fromJson(Map<String, dynamic> j) => QuoteOption(
        name: j['name'] as String? ?? '',
        note: j['note'] as String? ?? '',
        discount: (j['discount'] as num? ?? 0).toInt(),
        lines: [for (final l in (j['lines'] as List? ?? const [])) QuoteLine.fromJson(Map<String, dynamic>.from(l as Map))],
        photos: [for (final p in (j['photos'] as List? ?? const [])) '$p'],
        group: j['group'] as String? ?? '',
      );

  /// The name without its group in front ("Front upper" under Front: "upper").
  String get partName {
    if (group.isEmpty || !name.toLowerCase().startsWith(group.toLowerCase())) return name;
    final rest = name.substring(group.length).replaceFirst(RegExp(r'^[\s:,\-–]+'), '');
    return rest.isEmpty ? name : '${rest[0].toUpperCase()}${rest.substring(1)}';
  }

  QuoteOption copy() => QuoteOption.fromJson(toJson());
}

enum QuoteStatus { draft, sent, approved, declined }

extension QuoteStatusX on QuoteStatus {
  String get label => switch (this) {
        QuoteStatus.draft => 'Draft',
        QuoteStatus.sent => 'Sent',
        QuoteStatus.approved => 'Approved',
        QuoteStatus.declined => 'Declined',
      };
  Color get color => switch (this) {
        QuoteStatus.draft => const Color(0xFF8E98A6),
        QuoteStatus.sent => const Color(0xFFF59E0B),
        QuoteStatus.approved => const Color(0xFF0A7C66),
        QuoteStatus.declined => const Color(0xFFE5484D),
      };
  static QuoteStatus parse(String? s) =>
      QuoteStatus.values.firstWhere((e) => e.name == s, orElse: () => QuoteStatus.draft);
}

/// Shared by quotes and invoices: the secret in a customer-facing link.
String newToken() {
  const chars = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  final r = Random.secure();
  return List.generate(24, (_) => chars[r.nextInt(chars.length)]).join();
}

/// Customer-facing pages live on Firebase Hosting.
const publicBase = 'https://your-project-id.web.app';

DateTime? _t(Object? v) => v is Timestamp ? v.toDate() : null;

/// An options quote, at orgs/{org}/quotes/{id}.
class Quote {
  String id, number, customerId, customerName, ownerId, ownerName, token, message;

  /// Optional picture of their home with the lights rendered on it (a
  /// Storage download URL), shown large at the top center of the quote.
  String coverUrl;
  QuoteStatus status;
  List<QuoteOption> options;

  /// Optional extras the customer may tick on top of any option (tree,
  /// warranty, controller upgrade). [picked] = the ones they ticked.
  List<QuoteLine> addons;
  List<int> picked;
  double taxPct;
  int depositPct;

  /// A fixed deposit in cents. When above 0 it is used instead of
  /// [depositPct] (never more than the total).
  int depositAmount;

  /// Off the whole quote, on top of each option's own discount: a percent
  /// off every option, and/or a flat amount off the purchase. [discountLabel]
  /// is what the customer sees ("Fall promo"); empty = "Discount".
  double discountPct;
  int discountAmount;
  String discountLabel;
  int chosen; // which option the customer picked, -1 = none yet

  /// 'list': the customer keeps any of the options ([kept]), no add-ons.
  /// 'pick': older quotes, one option plus optional add-ons.
  String mode;
  List<int> kept;
  String signedName;

  /// Sold in person at the customer's home (a door knock or a home visit).
  /// Only those sales carry the 3-day right to cancel (FTC Cooling-Off Rule,
  /// and state home solicitation laws). Missing on old quotes = true.
  bool homeSale;

  /// The track color for the install, asked before the quote is first sent.
  /// [trackItemId] is the inventory item picked ('' = a color typed in that
  /// is not in the catalog). [trackSkipped]: the rep chose Skip, so sending
  /// does not ask again. Short or unstocked colors show on Inventory > Reorder.
  String trackColor, trackItemId;
  bool trackSkipped;
  DateTime createdAt, updatedAt;
  DateTime? sentAt, approvedAt, validUntil;

  /// Times the customer opened the link, and the last time. Written only by
  /// the publicQuote function, so never sent back in [toJson].
  int views;
  DateTime? viewedAt;

  Quote({
    required this.id,
    required this.customerId,
    this.number = '',
    this.customerName = '',
    this.ownerId = '',
    this.ownerName = '',
    String? token,
    this.message = '',
    this.coverUrl = '',
    this.status = QuoteStatus.draft,
    List<QuoteOption>? options,
    List<QuoteLine>? addons,
    List<int>? picked,
    this.taxPct = 0,
    this.depositPct = 50,
    this.depositAmount = 0,
    this.discountPct = 0,
    this.discountAmount = 0,
    this.discountLabel = '',
    this.chosen = -1,
    this.mode = 'pick',
    List<int>? kept,
    this.signedName = '',
    this.homeSale = true,
    this.trackColor = '',
    this.trackItemId = '',
    this.trackSkipped = false,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.sentAt,
    this.approvedAt,
    this.validUntil,
    this.views = 0,
    this.viewedAt,
  })  : token = token ?? newToken(),
        options = options ?? [],
        addons = addons ?? [],
        picked = picked ?? [],
        kept = kept ?? [],
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  /// Ticked add-ons. Not discounted; taxed with the option. Same math as
  /// optionTotals() in functions/index.js.
  int get extras => {for (final i in picked) if (i >= 0 && i < addons.length) i}.fold(0, (s, i) => s + addons[i].total);

  /// Cents off [o]: its own discount, then [discountPct], then
  /// [discountAmount]. The flat amount comes off the whole purchase, so on a
  /// list quote only the kept options together carry it, never one option
  /// alone. Same as discountOf() in functions/index.js and hosting/q.html.
  int discountOf(QuoteOption o) {
    final after = max(0, o.subtotal - o.discount);
    final pct = (after * discountPct.clamp(0, 100) / 100).round();
    final flat = !isList || o.whole ? max(0, discountAmount) : 0;
    return o.discount + min(after, pct + flat);
  }

  /// The option's own discount that makes [total] of [o] come to [target]
  /// (a price agreed with the customer), the quote's percent and dollar
  /// discounts and the tax still applied on top. Tax rounding can skip a
  /// cent; then the nearest total at or under [target]. Null when [target]
  /// is above the price before any discount of its own, or under what the
  /// add-ons alone cost.
  int? discountForTotal(QuoteOption o, int target) {
    int at(int d) => total(QuoteOption(lines: o.lines, discount: d, whole: o.whole));
    if (target > at(0) || target < at(o.subtotal)) return null;
    // total falls as the discount grows: the smallest discount at or under target.
    var lo = 0, hi = o.subtotal;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (at(mid) <= target) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }

  /// Every option's own discount so ALL the options together come to
  /// [target] (a price agreed for the whole quote). The extra comes off each
  /// option in proportion to its price, so one the customer drops takes its
  /// share with it. Replaces the options' own discounts. Null when [target]
  /// is above the price before them or below what can be taken off.
  List<int>? discountsForTotal(int target) {
    if (options.isEmpty) return null;
    final all = combined(List.generate(options.length, (i) => i));
    final s = all.subtotal;
    int at(int r) => total(QuoteOption(lines: all.lines, discount: r, whole: true));
    if (s <= 0 || target > at(0) || target < at(s)) return null;
    var lo = 0, hi = s;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (at(mid) <= target) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    final out = [for (final o in options) (lo * o.subtotal) ~/ s];
    // The cents rounding leaves go on the biggest option.
    var big = 0;
    for (var i = 1; i < options.length; i++) {
      if (options[i].subtotal > options[big].subtotal) big = i;
    }
    out[big] += lo - out.fold(0, (a, b) => a + b);
    return out;
  }

  bool get hasQuoteDiscount => discountPct > 0 || discountAmount > 0;
  String get discountName => discountLabel.isEmpty ? 'Discount' : discountLabel;

  int discounted(QuoteOption o) => max(0, o.subtotal - discountOf(o)) + extras;
  int tax(QuoteOption o) => (discounted(o) * taxPct / 100).round();
  int total(QuoteOption o) => discounted(o) + tax(o);
  int deposit(QuoteOption o) =>
      depositAmount > 0 ? min(total(o), depositAmount) : (total(o) * depositPct / 100).round();

  bool get isList => mode == 'list';
  bool get hasDeposit => depositAmount > 0 || depositPct > 0;
  String get depositLabel => depositAmount > 0 ? 'Deposit' : 'Deposit ($depositPct%)';

  /// The options [ids] as one: their lines and discounts together, named
  /// "Front + Garage". Same as boughtOption() in functions/index.js.
  QuoteOption combined(Iterable<int> ids) {
    final keep = [for (final i in {...ids}) if (i >= 0 && i < options.length) i]..sort();
    return QuoteOption(
      name: keep.map((i) => options[i].name.isEmpty ? 'Option ${i + 1}' : options[i].name).join(' + '),
      discount: keep.fold(0, (s, i) => s + options[i].discount),
      lines: [for (final i in keep) ...options[i].lines],
      whole: true,
    );
  }

  /// What the customer bought: the kept options together on a list quote,
  /// else the one they picked. Null until approved.
  QuoteOption? get chosenOption {
    if (isList) return kept.isEmpty ? null : combined(kept);
    return chosen >= 0 && chosen < options.length ? options[chosen] : null;
  }

  /// Low to high, for "from $X" in lists. A list quote runs from its cheapest
  /// option to all of them together.
  (int, int) get range {
    if (options.isEmpty) return (0, 0);
    final ts = options.map(total).toList()..sort();
    if (isList) return (ts.first, total(combined(List.generate(options.length, (i) => i))));
    return (ts.first, ts.last);
  }

  String get rangeLabel {
    final c = chosenOption;
    if (c != null) return money(total(c));
    final (lo, hi) = range;
    return lo == hi ? money(lo) : '${money(lo)} – ${money(hi)}';
  }

  String get link => '$publicBase/q?o=__ORG__&id=$id&t=$token';
  String linkFor(String org) => link.replaceFirst('__ORG__', org);

  Map<String, dynamic> toJson() => {
        'id': id,
        'number': number,
        'customerId': customerId,
        'customerName': customerName,
        'ownerId': ownerId,
        'ownerName': ownerName,
        'token': token,
        'message': message,
        'status': status.name,
        'options': [for (final o in options) o.toJson()],
        'addons': [for (final l in addons) l.toJson()],
        'picked': picked,
        'taxPct': taxPct,
        'depositPct': depositPct,
        'depositAmount': depositAmount,
        'discountPct': discountPct,
        'discountAmount': discountAmount,
        'discountLabel': discountLabel,
        'chosen': chosen,
        'mode': mode,
        'kept': kept,
        'signedName': signedName,
        'homeSale': homeSale,
        if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
        // Always written: saves are updates, so a cleared value must be sent.
        'trackColor': trackColor,
        'trackItemId': trackItemId,
        'trackSkipped': trackSkipped,
        'sentAt': sentAt == null ? null : Timestamp.fromDate(sentAt!),
        'approvedAt': approvedAt == null ? null : Timestamp.fromDate(approvedAt!),
        'validUntil': validUntil == null ? null : Timestamp.fromDate(validUntil!),
      };

  factory Quote.fromJson(Map<String, dynamic> j) => Quote(
        id: j['id'] as String? ?? '',
        number: j['number'] as String? ?? '',
        customerId: j['customerId'] as String? ?? '',
        customerName: j['customerName'] as String? ?? '',
        ownerId: j['ownerId'] as String? ?? '',
        ownerName: j['ownerName'] as String? ?? '',
        token: j['token'] as String?,
        message: j['message'] as String? ?? '',
        status: QuoteStatusX.parse(j['status'] as String?),
        options: [
          for (final o in (j['options'] as List? ?? const [])) QuoteOption.fromJson(Map<String, dynamic>.from(o as Map))
        ],
        addons: [for (final l in (j['addons'] as List? ?? const [])) QuoteLine.fromJson(Map<String, dynamic>.from(l as Map))],
        picked: [for (final i in (j['picked'] as List? ?? const [])) (i as num).toInt()],
        taxPct: (j['taxPct'] as num? ?? 0).toDouble(),
        depositPct: (j['depositPct'] as num? ?? 50).toInt(),
        depositAmount: (j['depositAmount'] as num? ?? 0).toInt(),
        discountPct: (j['discountPct'] as num? ?? 0).toDouble(),
        discountAmount: (j['discountAmount'] as num? ?? 0).toInt(),
        discountLabel: j['discountLabel'] as String? ?? '',
        chosen: (j['chosen'] as num? ?? -1).toInt(),
        mode: j['mode'] == 'list' ? 'list' : 'pick',
        kept: [for (final i in (j['kept'] as List? ?? const [])) (i as num).toInt()],
        signedName: j['signedName'] as String? ?? '',
        homeSale: j['homeSale'] as bool? ?? true,
        coverUrl: j['coverUrl'] as String? ?? '',
        trackColor: j['trackColor'] as String? ?? '',
        trackItemId: j['trackItemId'] as String? ?? '',
        trackSkipped: j['trackSkipped'] == true,
        createdAt: _t(j['createdAt']),
        updatedAt: _t(j['updatedAt']),
        sentAt: _t(j['sentAt']),
        approvedAt: _t(j['approvedAt']),
        validUntil: _t(j['validUntil']),
        views: (j['views'] as num? ?? 0).toInt(),
        viewedAt: _t(j['viewedAt']),
      );

  Quote copy() => Quote.fromJson({...toJson(), 'createdAt': Timestamp.fromDate(createdAt)});

  /// Needs a track color (or a Skip) before it goes out.
  bool get needsTrackColor => trackColor.isEmpty && !trackSkipped;

  /// The lines it sold (approved) or could sell (still open: every option,
  /// so a list quote counts as if they keep it all), plus add-ons.
  List<QuoteLine> get planLines {
    if (status == QuoteStatus.approved) {
      final opts = isList ? [for (final i in kept) if (i >= 0 && i < options.length) options[i]] : [if (chosen >= 0 && chosen < options.length) options[chosen]];
      return [for (final o in opts) ...o.lines, for (final i in picked) if (i >= 0 && i < addons.length) addons[i]];
    }
    if (isList) return [for (final o in options) ...o.lines];
    // Pick-one: the biggest option, so the stock check covers any pick.
    QuoteOption? big;
    for (final o in options) {
      if (big == null || o.subtotal > big.subtotal) big = o;
    }
    return big?.lines ?? const [];
  }
}

/// Q-261009-4F2: date plus a short random tail, so two closers quoting at the
/// same minute never collide and nothing needs a shared counter.
String newNumber(String prefix) {
  final d = DateFormat('yyMMdd').format(DateTime.now());
  final tail = Random().nextInt(36 * 36 * 36).toRadixString(36).toUpperCase().padLeft(3, '0');
  return '$prefix-$d-$tail';
}

/// A saved starting point for quotes ("Front + garage", "Whole house
/// package"), at orgs/{org}/quoteTemplates/{id}. Options, add-ons and the
/// message carry over; feet are usually re-measured per house.
class QuoteTemplate {
  String id, name, message;
  List<QuoteOption> options;
  List<QuoteLine> addons;
  QuoteTemplate({required this.id, this.name = '', this.message = '', List<QuoteOption>? options, List<QuoteLine>? addons})
      : options = options ?? [],
        addons = addons ?? [];

  factory QuoteTemplate.of(Quote q, String name) => QuoteTemplate(
        id: '',
        name: name,
        message: q.message,
        // Photos come along as examples of the work. Removing one from a quote
        // never deletes the stored file, so sharing the link is safe.
        options: [for (final o in q.options) o.copy()],
        addons: [for (final l in q.addons) l.copy()],
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'message': message,
        'options': [for (final o in options) o.toJson()],
        'addons': [for (final l in addons) l.toJson()],
      };

  factory QuoteTemplate.fromJson(Map<String, dynamic> j) => QuoteTemplate(
        id: j['id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        message: j['message'] as String? ?? '',
        options: [
          for (final o in (j['options'] as List? ?? const [])) QuoteOption.fromJson(Map<String, dynamic>.from(o as Map))
        ],
        addons: [for (final l in (j['addons'] as List? ?? const [])) QuoteLine.fromJson(Map<String, dynamic>.from(l as Map))],
      );

  /// Fills [q] (a new, empty quote) from this template.
  void applyTo(Quote q) {
    q
      ..options = [for (final o in options) o.copy()]
      ..addons = [for (final l in addons) l.copy()]
      ..picked = [];
    if (message.isNotEmpty) q.message = message;
  }
}
