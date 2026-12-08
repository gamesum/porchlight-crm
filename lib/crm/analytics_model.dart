// Business analytics: unit economics, acquisition cost and lifetime value,
// worked out from plain records so it can be tested without Firestore. The
// screen (analytics_screen.dart) turns customers, quotes, jobs, Books and
// payments into these records. Money is in cents throughout.

import 'dart:math';

/// The numbers the app can't know: material prices, pay, ad budgets and what
/// a customer is worth after the first job. Editable on the Analytics page
/// (orgs/{org}/analyticsSettings/main); defaults come from the 2026 season
/// spreadsheet.
class AnSettings {
  double trackPerFt, lightsPerFt, controllerCost, miscPerJob;
  double commissionPct, workersCompPerJob, laborRate, hrsPer100Ft;
  double facebookPerDay, googlePerDay;
  DateTime? facebookStart, facebookEnd, googleStart, googleEnd;

  /// After the first job: add-on revenue (more trim, a second building) and
  /// referred customers each one brings, and warranty service per customer.
  double addOnPerCustomer, referralsPerCustomer, warrantyPerCustomer;

  AnSettings({
    this.trackPerFt = 3.21,
    this.lightsPerFt = 1.50,
    this.controllerCost = 130.12,
    this.miscPerJob = 0,
    this.commissionPct = 10,
    this.workersCompPerJob = 75,
    this.laborRate = 20.36,
    this.hrsPer100Ft = 20.7,
    this.facebookPerDay = 50,
    this.googlePerDay = 0,
    this.facebookStart,
    this.facebookEnd,
    this.googleStart,
    this.googleEnd,
    this.addOnPerCustomer = 0,
    this.referralsPerCustomer = 0,
    this.warrantyPerCustomer = 0,
  });

  static AnSettings defaults() => AnSettings(facebookStart: DateTime(2026, 10, 22));

  static const numberKeys = [
    'trackPerFt',
    'lightsPerFt',
    'controllerCost',
    'miscPerJob',
    'commissionPct',
    'workersCompPerJob',
    'laborRate',
    'hrsPer100Ft',
    'facebookPerDay',
    'googlePerDay',
    'addOnPerCustomer',
    'referralsPerCustomer',
    'warrantyPerCustomer',
  ];
  static const dateKeys = ['facebookStart', 'facebookEnd', 'googleStart', 'googleEnd'];

  Map<String, double> get numbers => {
        'trackPerFt': trackPerFt,
        'lightsPerFt': lightsPerFt,
        'controllerCost': controllerCost,
        'miscPerJob': miscPerJob,
        'commissionPct': commissionPct,
        'workersCompPerJob': workersCompPerJob,
        'laborRate': laborRate,
        'hrsPer100Ft': hrsPer100Ft,
        'facebookPerDay': facebookPerDay,
        'googlePerDay': googlePerDay,
        'addOnPerCustomer': addOnPerCustomer,
        'referralsPerCustomer': referralsPerCustomer,
        'warrantyPerCustomer': warrantyPerCustomer,
      };

  Map<String, DateTime?> get dates => {
        'facebookStart': facebookStart,
        'facebookEnd': facebookEnd,
        'googleStart': googleStart,
        'googleEnd': googleEnd,
      };

  void setNumber(String k, double v) {
    switch (k) {
      case 'trackPerFt':
        trackPerFt = v;
      case 'lightsPerFt':
        lightsPerFt = v;
      case 'controllerCost':
        controllerCost = v;
      case 'miscPerJob':
        miscPerJob = v;
      case 'commissionPct':
        commissionPct = v;
      case 'workersCompPerJob':
        workersCompPerJob = v;
      case 'laborRate':
        laborRate = v;
      case 'hrsPer100Ft':
        hrsPer100Ft = v;
      case 'facebookPerDay':
        facebookPerDay = v;
      case 'googlePerDay':
        googlePerDay = v;
      case 'addOnPerCustomer':
        addOnPerCustomer = v;
      case 'referralsPerCustomer':
        referralsPerCustomer = v;
      case 'warrantyPerCustomer':
        warrantyPerCustomer = v;
    }
  }

  void setDate(String k, DateTime? d) {
    switch (k) {
      case 'facebookStart':
        facebookStart = d;
      case 'facebookEnd':
        facebookEnd = d;
      case 'googleStart':
        googleStart = d;
      case 'googleEnd':
        googleEnd = d;
    }
  }

  AnSettings copy() {
    final c = AnSettings();
    numbers.forEach(c.setNumber);
    dates.forEach(c.setDate);
    return c;
  }
}

/// A customer, as analytics sees them.
class AnLead {
  final String id, name, channel, stage;
  final DateTime createdAt;
  final bool qualified;
  final DateTime? qualifiedAt;

  /// What marketing is paid for this lead, in dollars.
  final int qualifiedAmount;
  const AnLead({
    required this.id,
    this.name = '',
    this.channel = 'other',
    this.stage = 'lead',
    required this.createdAt,
    this.qualified = false,
    this.qualifiedAt,
    this.qualifiedAmount = 0,
  });
}

/// A quote: 'draft', 'sent', 'approved' or 'declined'. [total] is the
/// bought option once approved, else the largest option. [feet] and
/// [controllers] are counted from that option's lines.
class AnQuote {
  final String id, customerId, status;
  final DateTime? sentAt, approvedAt, decidedAt;
  final int total;
  final double feet;
  final int controllers;
  const AnQuote({
    required this.id,
    required this.customerId,
    required this.status,
    this.sentAt,
    this.approvedAt,
    this.decidedAt,
    this.total = 0,
    this.feet = 0,
    this.controllers = 1,
  });
}

/// A Books transaction; spending is negative.
class AnTxn {
  final DateTime date;
  final int amount;
  final String category, group;
  final bool marketing;
  const AnTxn({required this.date, required this.amount, this.category = '', this.group = 'expense', this.marketing = false});
}

class AnPayment {
  final DateTime at;
  final int amount;
  const AnPayment(this.at, this.amount);
}

/// One sold job, priced out.
class JobEcon {
  final String customerId, name;
  final DateTime soldAt;
  final int revenue, materials, labor, commission, workersComp, misc;
  final double feet, laborHours;
  final bool laborEstimated;
  const JobEcon({
    required this.customerId,
    required this.name,
    required this.soldAt,
    required this.revenue,
    required this.materials,
    required this.labor,
    required this.commission,
    required this.workersComp,
    required this.misc,
    required this.feet,
    required this.laborHours,
    required this.laborEstimated,
  });

  int get directCost => materials + labor + commission + workersComp + misc;

  /// Revenue less everything it took to do the job (before advertising).
  int get grossProfit => revenue - directCost;
  double get margin => revenue == 0 ? 0 : grossProfit / revenue;
}

class ChannelRow {
  final String channel;
  int leads = 0, won = 0, revenue = 0;
  ChannelRow(this.channel);
  double? get closeRate => leads == 0 ? null : won / leads;
}

class WeekRow {
  final DateTime start;
  int revenue = 0, grossProfit = 0, adSpend = 0;
  WeekRow(this.start);
}

class Analytics {
  final DateTime from, to;
  final List<JobEcon> jobs;
  final int revenue, collected, outstanding, openPipeline;
  final int conversionLab, facebook, google, booksAdvertising, booksMaterials, overhead;
  final Map<String, int> overheadByCategory;
  final int newLeads, appointments, quotesSent, decided, won;
  final Map<String, ChannelRow> channels;
  final List<WeekRow> weeks;
  final AnSettings s;

  /// Average man-hours per 100 ft over jobs with real clocked hours (null
  /// when there are none yet).
  final double? actualHrsPer100Ft;

  Analytics._({
    required this.from,
    required this.to,
    required this.jobs,
    required this.revenue,
    required this.collected,
    required this.outstanding,
    required this.openPipeline,
    required this.conversionLab,
    required this.facebook,
    required this.google,
    required this.booksAdvertising,
    required this.booksMaterials,
    required this.overhead,
    required this.overheadByCategory,
    required this.newLeads,
    required this.appointments,
    required this.quotesSent,
    required this.decided,
    required this.won,
    required this.channels,
    required this.weeks,
    required this.s,
    required this.actualHrsPer100Ft,
  });

  // ---------- totals

  int get materials => jobs.fold(0, (t, j) => t + j.materials);
  int get labor => jobs.fold(0, (t, j) => t + j.labor);
  int get commission => jobs.fold(0, (t, j) => t + j.commission);
  int get workersComp => jobs.fold(0, (t, j) => t + j.workersComp);
  int get misc => jobs.fold(0, (t, j) => t + j.misc);
  int get grossProfit => jobs.fold(0, (t, j) => t + j.grossProfit);
  double get grossMargin => revenue == 0 ? 0 : grossProfit / revenue;
  double get feet => jobs.fold(0.0, (t, j) => t + j.feet);
  double get laborHours => jobs.fold(0.0, (t, j) => t + j.laborHours);

  /// What it cost to find customers: lead payments plus ad budgets.
  int get adSpend => conversionLab + facebook + google;

  /// Gross profit less advertising.
  int get contribution => grossProfit - adSpend;

  /// Contribution less the rest of the Books (rent, software, fuel...).
  int get netProfit => contribution - overhead;

  int? get avgJob => won == 0 ? null : (revenue / won).round();
  int? get avgGrossProfit => won == 0 ? null : (grossProfit / won).round();
  double? get closeRate => decided == 0 ? null : won / decided;
  int? get costPerLead => newLeads == 0 ? null : (adSpend / newLeads).round();
  int? get costPerAppointment => appointments == 0 ? null : (adSpend / appointments).round();

  /// Customer acquisition cost: advertising per job won.
  int? get cac => won == 0 ? null : (adSpend / won).round();

  /// Advertising plus sales commission per job won.
  int? get fullyLoadedCac => won == 0 ? null : ((adSpend + commission) / won).round();

  /// Lifetime gross profit of a customer: the first job, then add-ons at the
  /// same margin, referred customers worth another first job each, less
  /// warranty service.
  int? get ltv {
    final first = avgGrossProfit;
    if (first == null) return null;
    final addOn = s.addOnPerCustomer * 100 * grossMargin;
    final referrals = s.referralsPerCustomer * first;
    return (first + addOn + referrals - s.warrantyPerCustomer * 100).round();
  }

  double? get ltvToCac {
    final l = ltv, c = cac;
    if (l == null || c == null || c <= 0) return null;
    return l / c;
  }

  /// Share of the first job's gross profit the acquisition cost eats.
  double? get paybackShare {
    final g = avgGrossProfit, c = cac;
    if (g == null || c == null || g <= 0) return null;
    return c / g;
  }

  double? get pricePerFt => feet <= 0 ? null : revenue / feet;
  double? get profitPerFt => feet <= 0 ? null : grossProfit / feet;
  double? get revenuePerLaborHour => laborHours <= 0 ? null : revenue / laborHours;

  /// Open quotes times the close rate: what the pipeline is likely worth.
  int get weightedPipeline => (openPipeline * (closeRate ?? 0)).round();

  // ---------- build

  static Analytics compute({
    required DateTime from,
    required DateTime to,
    required List<AnLead> leads,
    required List<AnQuote> quotes,
    Map<String, int> jobMinutes = const {},
    List<AnTxn> txns = const [],
    List<AnPayment> payments = const [],
    int outstanding = 0,
    required AnSettings settings,
  }) {
    final s = settings;
    bool inRange(DateTime? d) => d != null && !d.isBefore(from) && d.isBefore(to);
    final byId = {for (final l in leads) l.id: l};

    // Labor rate per 100 ft from jobs with real hours: their footage and
    // man-hours (any date, so the estimate improves all season).
    final approved = quotes.where((q) => q.status == 'approved' && q.approvedAt != null).toList();
    var hFeet = 0.0, hHours = 0.0;
    final seenFeet = <String>{};
    for (final q in approved) {
      final m = jobMinutes[q.customerId] ?? 0;
      if (m <= 0 || q.feet <= 0 || !seenFeet.add(q.customerId)) continue;
      hFeet += q.feet;
      hHours += m / 60;
    }
    final actualPer100 = hFeet > 0 ? hHours / hFeet * 100 : null;
    final per100 = actualPer100 ?? s.hrsPer100Ft;

    // One customer can approve two quotes: hours go on the first one only.
    final hoursUsed = <String>{};
    final jobs = <JobEcon>[];
    for (final q in approved..sort((a, b) => a.approvedAt!.compareTo(b.approvedAt!))) {
      if (!inRange(q.approvedAt)) continue;
      final minutes = hoursUsed.add(q.customerId) ? (jobMinutes[q.customerId] ?? 0) : 0;
      final estimated = minutes <= 0;
      final hours = estimated ? q.feet * per100 / 100 : minutes / 60;
      jobs.add(JobEcon(
        customerId: q.customerId,
        name: byId[q.customerId]?.name ?? '',
        soldAt: q.approvedAt!,
        revenue: q.total,
        materials: (q.feet * (s.trackPerFt + s.lightsPerFt) * 100 + q.controllers * s.controllerCost * 100).round(),
        labor: (hours * s.laborRate * 100).round(),
        commission: (q.total * s.commissionPct / 100).round(),
        workersComp: (s.workersCompPerJob * 100).round(),
        misc: (s.miscPerJob * 100).round(),
        feet: q.feet,
        laborHours: hours,
        laborEstimated: estimated,
      ));
    }

    var sent = 0, decided = 0, open = 0;
    for (final q in quotes) {
      if (inRange(q.sentAt)) sent++;
      if (q.status == 'approved' && inRange(q.approvedAt)) decided++;
      if (q.status == 'declined' && inRange(q.decidedAt)) decided++;
      if (q.status == 'sent') open += q.total;
    }

    // Advertising: lead payments by when the lead was qualified, budgets by
    // the days they ran inside the window.
    var lab = 0, appts = 0;
    for (final l in leads) {
      if (l.qualified && inRange(l.qualifiedAt)) {
        lab += l.qualifiedAmount * 100;
        appts++;
      }
    }
    int budget(double perDay, DateTime? start, DateTime? end) {
      if (perDay <= 0 || start == null) return 0;
      final a = start.isAfter(from) ? start : from;
      final stop = end == null ? to : end.add(const Duration(days: 1));
      final b = stop.isBefore(to) ? stop : to;
      final days = wallDays(a, b);
      return days <= 0 ? 0 : (perDay * days * 100).round();
    }

    final fb = budget(s.facebookPerDay, s.facebookStart, s.facebookEnd);
    final gg = budget(s.googlePerDay, s.googleStart, s.googleEnd);

    var booksAds = 0, booksMat = 0, overhead = 0;
    final byCat = <String, int>{};
    for (final t in txns) {
      if (!inRange(t.date) || t.amount >= 0) continue;
      final spend = -t.amount;
      if (t.marketing) {
        booksAds += spend;
      } else if (t.group == 'cogs') {
        booksMat += spend;
      } else if (t.group == 'expense' && t.category != 'Payroll - Wages') {
        // Wages are already in job labor (from the clock).
        overhead += spend;
        final k = t.category.isEmpty ? 'Uncategorized' : t.category;
        byCat[k] = (byCat[k] ?? 0) + spend;
      }
    }

    final channels = <String, ChannelRow>{};
    final wonIds = {for (final j in jobs) j.customerId};
    var fresh = 0;
    for (final l in leads) {
      if (!inRange(l.createdAt)) continue;
      fresh++;
      final r = channels.putIfAbsent(l.channel, () => ChannelRow(l.channel));
      r.leads++;
      if (wonIds.contains(l.id)) {
        r.won++;
        r.revenue += jobs.where((j) => j.customerId == l.id).fold(0, (t, j) => t + j.revenue);
      }
    }

    // Weeks, Monday to Sunday.
    DateTime monday(DateTime d) => DateTime(d.year, d.month, d.day).subtract(Duration(days: d.weekday - 1));
    final weeks = <DateTime, WeekRow>{};
    WeekRow wk(DateTime d) => weeks.putIfAbsent(monday(d), () => WeekRow(monday(d)));
    for (final j in jobs) {
      wk(j.soldAt)
        ..revenue += j.revenue
        ..grossProfit += j.grossProfit;
    }
    for (final l in leads) {
      if (l.qualified && inRange(l.qualifiedAt)) wk(l.qualifiedAt!).adSpend += l.qualifiedAmount * 100;
    }
    // Daily budgets, spread over each week they ran.
    for (var d = monday(from); d.isBefore(to); d = d.add(const Duration(days: 7))) {
      final end = d.add(const Duration(days: 7));
      final a = d.isBefore(from) ? from : d, b = end.isAfter(to) ? to : end;
      int part(double perDay, DateTime? st, DateTime? en) {
        if (perDay <= 0 || st == null) return 0;
        final x = st.isAfter(a) ? st : a;
        final stop = en == null ? b : en.add(const Duration(days: 1));
        final y = stop.isBefore(b) ? stop : b;
        final days = wallDays(x, y);
        return days <= 0 ? 0 : (perDay * days * 100).round();
      }

      final spend = part(s.facebookPerDay, s.facebookStart, s.facebookEnd) + part(s.googlePerDay, s.googleStart, s.googleEnd);
      if (spend > 0 || weeks.containsKey(d)) wk(d).adSpend += spend;
    }

    return Analytics._(
      from: from,
      to: to,
      jobs: jobs,
      revenue: jobs.fold(0, (t, j) => t + j.revenue),
      collected: payments.where((p) => inRange(p.at)).fold(0, (t, p) => t + p.amount),
      outstanding: outstanding,
      openPipeline: open,
      conversionLab: lab,
      facebook: fb,
      google: gg,
      booksAdvertising: booksAds,
      booksMaterials: booksMat,
      overhead: overhead,
      overheadByCategory: byCat,
      newLeads: fresh,
      appointments: appts,
      quotesSent: sent,
      decided: decided,
      won: jobs.length,
      channels: channels,
      weeks: weeks.values.toList()..sort((a, b) => a.start.compareTo(b.start)),
      s: s,
      actualHrsPer100Ft: actualPer100,
    );
  }
}

/// "3.4:1", or "-" when it can't be worked out.
String ratioLabel(double? r) => r == null ? '-' : '${r >= 10 ? r.round() : (r * 10).round() / 10}:1';

/// Health of an LTV:CAC ratio, by the usual rule of thumb: under 1 loses
/// money on every customer, 3 or more is healthy.
enum Health { poor, fair, good }

Health ltvHealth(double r) => r < 1 ? Health.poor : (r < 3 ? Health.fair : Health.good);

/// Days between two local times by the calendar, so a daylight-saving
/// change doesn't add or lose an hour.
double wallDays(DateTime a, DateTime b) {
  DateTime w(DateTime d) => DateTime.utc(d.year, d.month, d.day, d.hour, d.minute);
  return w(b).difference(w(a)).inMinutes / 1440;
}

double clampD(double v, double lo, double hi) => max(lo, min(hi, v));
