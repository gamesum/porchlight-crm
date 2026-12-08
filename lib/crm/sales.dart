import 'dart:async';
import 'dart:math' show max;
import 'dart:ui' show Color;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';

import '../auth.dart';
import '../store.dart';
import '../team.dart';
import 'crm.dart';
import 'customer.dart';
import 'invoice.dart';
import 'quote.dart';

/// Company-wide sales settings, at orgs/{org}/settings/sales. Closers read
/// them; managers change them (Account → Business settings → Payments).
class SalesSettings {
  double cardFeePct; // 0..3, added on top when a customer pays by card
  int invoiceDueDays, quoteValidDays, depositPct;
  double taxPct;
  String invoiceNote; // printed at the bottom of every invoice

  /// Venmo username (no @). When set, invoices offer "Pay with Venmo"
  /// next to card and bank, with the amount and invoice number filled in.
  String venmo;

  SalesSettings({
    this.cardFeePct = 0,
    this.invoiceDueDays = 7,
    this.quoteValidDays = 30,
    this.depositPct = 50,
    this.taxPct = 0,
    this.invoiceNote = '',
    this.venmo = '',
  });

  factory SalesSettings.fromJson(Map<String, dynamic> j) => SalesSettings(
        cardFeePct: ((j['cardFeePct'] as num?) ?? 0).toDouble().clamp(0, 3),
        invoiceDueDays: ((j['invoiceDueDays'] as num?) ?? 7).toInt(),
        quoteValidDays: ((j['quoteValidDays'] as num?) ?? 30).toInt(),
        depositPct: ((j['depositPct'] as num?) ?? 50).toInt(),
        taxPct: ((j['taxPct'] as num?) ?? 0).toDouble(),
        invoiceNote: j['invoiceNote'] as String? ?? '',
        venmo: j['venmo'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
        'cardFeePct': cardFeePct,
        'invoiceDueDays': invoiceDueDays,
        'quoteValidDays': quoteValidDays,
        'depositPct': depositPct,
        'taxPct': taxPct,
        'invoiceNote': invoiceNote,
        'venmo': venmo,
      };
}

/// Quotes, invoices and the price list. Money is closer and manager
/// business: setters never load any of it (and the rules refuse them).
class Sales extends ChangeNotifier {
  Sales._();
  static final Sales instance = Sales._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  final Map<String, Quote> quotes = {};
  final Map<String, Invoice> invoices = {};
  final Map<String, PriceItem> priceBook = {};
  SalesSettings settings = SalesSettings();
  final Map<String, QuoteTemplate> templates = {};

  /// Online payments and where each stands (stripePayments), newest first.
  final Map<String, StripePay> stripePays = {};

  /// Payment problems for a manager (paymentAlerts). Managers and marketing only.
  final Map<String, PayAlert> payAlerts = {};
  bool ready = false;

  String? _for;
  final List<StreamSubscription<dynamic>> _subs = [];

  /// Who may see prices, quotes and invoices.
  bool get allowed => team.runsCrm || team.isCloser;

  /// The bookkeeper reads invoices (what is owed and when) and nothing else here.
  bool get invoicesOnly => !allowed && team.isBookkeeper;

  CollectionReference<Map<String, dynamic>>? _col(String name) {
    final org = team.orgId;
    return org == null ? null : _db.collection('orgs').doc(org).collection(name);
  }

  void attach() {
    final uid = Auth.instance.user?.uid;
    final me = team.me;
    final key = (team.orgId == null || uid == null || me == null || !me.active || !(allowed || invoicesOnly))
        ? null
        : '${team.orgId}|$uid|${team.rolesKey}';
    if (key == _for) return;
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    quotes.clear();
    invoices.clear();
    priceBook.clear();
    settings = SalesSettings();
    templates.clear();
    stripePays.clear();
    payAlerts.clear();
    ready = false;
    _for = key;
    if (key == null) {
      notifyListeners();
      return;
    }
    void onError(Object e) => debugPrint('Porchlight: sales listener failed $e');
    void listenStripe() => _subs.add(_col('stripePayments')!.snapshots().listen((q) {
          stripePays
            ..clear()
            ..addEntries(q.docs.map((d) => MapEntry(d.id, StripePay.fromJson({...d.data(), 'id': d.id}))));
          notifyListeners();
        }, onError: onError));
    if (invoicesOnly) {
      _subs.add(_col('invoices')!.snapshots().listen((q) {
        invoices
          ..clear()
          ..addEntries(q.docs.map((d) => MapEntry(d.id, Invoice.fromJson({...d.data(), 'id': d.id}))));
        ready = true;
        notifyListeners();
      }, onError: onError));
      // Bank payments clearing, so isOverdue is right for the bookkeeper too.
      listenStripe();
      return;
    }
    _subs.add(_col('quotes')!.snapshots().listen((q) {
      quotes
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, Quote.fromJson({...d.data(), 'id': d.id}))));
      ready = true;
      notifyListeners();
    }, onError: onError));
    _subs.add(_col('invoices')!.snapshots().listen((q) {
      invoices
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, Invoice.fromJson({...d.data(), 'id': d.id}))));
      notifyListeners();
    }, onError: onError));
    listenStripe();
    if (team.runsCrm) {
      _subs.add(_col('paymentAlerts')!.snapshots().listen((q) {
        payAlerts
          ..clear()
          ..addEntries(q.docs.map((d) => MapEntry(d.id, PayAlert.fromJson({...d.data(), 'id': d.id}))));
        notifyListeners();
      }, onError: onError));
    }
    _subs.add(_col('quoteTemplates')!.snapshots().listen((q) {
      templates
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, QuoteTemplate.fromJson({...d.data(), 'id': d.id}))));
      notifyListeners();
    }, onError: onError));
    _subs.add(_col('settings')!.doc('sales').snapshots().listen((d) {
      settings = SalesSettings.fromJson(d.data() ?? const {});
      notifyListeners();
    }, onError: onError));
    _subs.add(_col('priceBook')!.snapshots().listen((q) {
      priceBook
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, PriceItem.fromJson({...d.data(), 'id': d.id}))));
      notifyListeners();
    }, onError: onError));
  }

  List<QuoteTemplate> get templateList => templates.values.toList()..sort((a, b) => a.name.compareTo(b.name));

  Future<String?> saveTemplate(QuoteTemplate t) async {
    final isNew = t.id.isEmpty;
    if (isNew) t.id = Store.newId();
    templates[t.id] = t;
    notifyListeners();
    return _write('quoteTemplates', t.id, t.toJson(), isNew: isNew);
  }

  Future<void> deleteTemplate(QuoteTemplate t) async {
    templates.remove(t.id);
    notifyListeners();
    try {
      await _col('quoteTemplates')?.doc(t.id).delete();
    } catch (e) {
      debugPrint('Porchlight: delete template failed $e');
    }
  }

  Future<String?> saveSettings(SalesSettings s) async {
    try {
      await _col('settings')!.doc('sales').set({...s.toJson(), 'updatedAt': FieldValue.serverTimestamp()});
      settings = s;
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('Porchlight: save sales settings failed $e');
      return 'Could not save. Check your connection.';
    }
  }

  List<Quote> quotesFor(String customerId) =>
      quotes.values.where((q) => q.customerId == customerId).toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  List<Invoice> invoicesFor(String customerId) =>
      invoices.values.where((i) => i.customerId == customerId).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  /// What a quote's invoices already cover: each live one counts for what was
  /// paid on it, or its total if that is more (sent and not paid yet). A
  /// deposit paid twice counts twice. Null when it has none.
  int? billedOn(String quoteId) {
    final list = invoices.values.where((i) => i.quoteId == quoteId && i.status != InvoiceStatus.void_);
    if (list.isEmpty) return null;
    return list.fold<int>(0, (s, i) => s + (i.paid > i.total ? i.paid : i.total));
  }

  /// What is left to bill on an approved quote: its total less everything
  /// its invoices already cover. 0 when it is billed in full (or not approved).
  int unbilled(Quote q) {
    final o = q.status == QuoteStatus.approved ? q.chosenOption : null;
    if (o == null) return 0;
    return max(0, q.total(o) - (billedOn(q.id) ?? 0));
  }

  /// Approved quotes for a customer that still have money not invoiced
  /// (50 cents or more, the least a card can be charged).
  List<Quote> unbilledFor(String customerId) =>
      quotesFor(customerId).where((q) => unbilled(q) >= 50).toList();

  /// Makes the invoice for what is left on [q] (after the deposit and any
  /// other invoice), as a draft to review and send. Returns it, or an error.
  Future<(Invoice?, String?)> invoiceBalance(Quote q) async {
    if (unbilled(q) < 50) return (null, 'Nothing is left to bill on this quote.');
    final inv = Invoice.fromQuote(q, deposit: false, dueDays: settings.invoiceDueDays, billed: billedOn(q.id) ?? 0);
    final err = await saveInvoice(inv);
    return err == null ? (inv, null) : (null, err);
  }

  List<PriceItem> get prices => priceBook.values.toList()..sort(PriceItem.compare);

  String get _uid => Auth.instance.user?.uid ?? '';

  // ---------- writing ----------

  Future<String?> _write(String col, String id, Map<String, dynamic> body, {required bool isNew}) async {
    final c = _col(col);
    if (c == null) return 'Join a team first.';
    try {
      final b = {...body, 'updatedBy': _uid, 'updatedAt': FieldValue.serverTimestamp()};
      if (isNew) {
        await c.doc(id).set({...b, 'createdAt': FieldValue.serverTimestamp()});
      } else {
        b.remove('ownerId');
        b.remove('ownerName');
        await c.doc(id).update(b);
      }
      return null;
    } catch (e) {
      debugPrint('Porchlight: save $col/$id failed $e');
      return 'Could not save. Check your connection.';
    }
  }

  Future<String?> saveQuote(Quote q) async {
    final isNew = !quotes.containsKey(q.id);
    if (q.id.isEmpty) q.id = Store.newId();
    if (q.number.isEmpty) q.number = newNumber('Q');
    if (isNew) {
      q.ownerId = _uid;
      q.ownerName = team.me?.name ?? '';
    }
    quotes[q.id] = q;
    notifyListeners();
    final err = await _write('quotes', q.id, q.toJson(), isNew: isNew);
    if (err == null && isNew) await crm.log(q.customerId, ActKind.note, 'Quote ${q.number} started');
    return err;
  }

  /// After the link went out by text or email.
  /// [body]: the words, when we know them (a prefilled text).
  Future<void> markQuoteSent(Quote q, String how, {String body = ''}) async {
    if (q.status == QuoteStatus.draft) q.status = QuoteStatus.sent;
    q.sentAt = DateTime.now();
    await saveQuote(q);
    // An email logs itself ("Emailed: …", from emailCustomer) with the words
    // sent, so only a text or a copied link is logged here.
    if (how != 'email') {
      await crm.log(q.customerId, ActKind.text,
        'Sent quote ${q.number} (${q.rangeLabel})', body: body);
    }
    final c = crm.customers[q.customerId];
    if (c != null && c.stage.rank < Stage.quoted.rank) await crm.setStage(c, Stage.quoted);
  }

  /// The customer chose in person and signed on this device: [option] on a
  /// pick-one quote, or the options they kept ([kept]) on a list quote.
  Future<String?> approveQuote(Quote q, int option, String signedName,
      {List<int> picked = const [], List<int> kept = const []}) async {
    final keep = ({...kept}.toList()..sort());
    q
      ..status = QuoteStatus.approved
      ..chosen = q.isList ? (keep.isEmpty ? -1 : keep.first) : option
      ..kept = q.isList ? keep : []
      ..picked = q.isList ? [] : [...picked]
      ..signedName = signedName
      // Signed on the rep's device, so the rep is with them: an in-person sale.
      ..homeSale = true
      ..approvedAt = DateTime.now();
    final err = await saveQuote(q);
    if (err != null) return err;
    final o = q.chosenOption!;
    final extras = [for (final i in q.picked) if (i < q.addons.length) q.addons[i].name];
    await crm.log(q.customerId, ActKind.stage, 'Approved quote ${q.number}: ${o.name}'
        '${extras.isEmpty ? '' : ' + ${extras.join(', ')}'}, ${money(q.total(o))}'
        '${signedName.isEmpty ? '' : ' (signed by $signedName)'}');
    final c = crm.customers[q.customerId];
    if (c != null && c.stage.rank < Stage.sold.rank) await crm.setStage(c, Stage.sold);
    return null;
  }

  Future<void> declineQuote(Quote q) async {
    q.status = QuoteStatus.declined;
    await saveQuote(q);
    await crm.log(q.customerId, ActKind.stage, 'Quote ${q.number} declined');
  }

  Future<String?> deleteQuote(Quote q) async {
    try {
      await _col('quotes')?.doc(q.id).delete();
      quotes.remove(q.id);
      notifyListeners();
      return null;
    } catch (_) {
      return 'Could not delete.';
    }
  }

  Future<String?> saveInvoice(Invoice i) async {
    final isNew = !invoices.containsKey(i.id);
    if (i.id.isEmpty) i.id = Store.newId();
    if (i.number.isEmpty) i.number = newNumber('INV');
    if (isNew) {
      i.ownerId = _uid;
      i.ownerName = team.me?.name ?? '';
    }
    if (i.status != InvoiceStatus.void_) {
      final done = i.total > 0 && i.balance == 0;
      if (done && i.status != InvoiceStatus.paid) {
        i.status = InvoiceStatus.paid;
        i.paidAt = DateTime.now();
      } else if (!done && i.status == InvoiceStatus.paid) {
        i.status = InvoiceStatus.sent;
        i.paidAt = null;
      }
    }
    invoices[i.id] = i;
    notifyListeners();
    // Payments are server-only (invoicePayment); an edit never sends them, so
    // it cannot undo a payment that landed while the invoice was open.
    final body = i.toJson();
    if (!isNew) body..remove('payments')..remove('paid');
    final err = await _write('invoices', i.id, body, isNew: isNew);
    if (err == null && isNew) {
      await crm.log(i.customerId, ActKind.note, 'Invoice ${i.number} created (${money(i.total)})');
    }
    return err;
  }

  Future<void> markInvoiceSent(Invoice i, String how, {String body = ''}) async {
    if (i.status == InvoiceStatus.draft) i.status = InvoiceStatus.sent;
    // Texted or emailed again: a reminder, so the automatic one stays quiet.
    if (i.sentAt != null && how != 'copy') i.remindedAt = DateTime.now();
    i.sentAt = DateTime.now();
    await saveInvoice(i);
    // An email logs itself ("Emailed: …", from emailCustomer) with the words
    // sent, so only a text or a copied link is logged here.
    if (how != 'email') {
      await crm.log(i.customerId, ActKind.text,
        'Sent invoice ${i.number} (${money(i.balance)} due)', body: body);
    }
  }

  /// Payments go through the invoicePayment function, which stamps who
  /// recorded them and keeps an audit trail; the rules keep payments and paid
  /// off limits to the app.
  Future<String?> _payCall(Invoice i, Map<String, dynamic> body) async {
    final org = team.orgId;
    if (org == null) return 'Join a team first.';
    try {
      final r = await FirebaseFunctions.instance
          .httpsCallable('invoicePayment')
          .call<Map<String, dynamic>>({'org': org, 'id': i.id, ...body});
      final d = Map<String, dynamic>.from(r.data);
      i.payments = [
        for (final raw in (d['payments'] as List? ?? const []))
          Payment.fromJson({
            ...Map<String, dynamic>.from(raw as Map),
            'at': Timestamp.fromMillisecondsSinceEpoch(((raw)['at'] as num? ?? 0).toInt()),
          }),
      ];
      if (i.status != InvoiceStatus.void_) {
        final done = i.total > 0 && i.balance == 0;
        if (done && i.status != InvoiceStatus.paid) {
          i.status = InvoiceStatus.paid;
          i.paidAt = DateTime.now();
        } else if (!done && i.status == InvoiceStatus.paid) {
          i.status = InvoiceStatus.sent;
          i.paidAt = null;
        }
      }
      invoices[i.id] = i;
      notifyListeners();
      return null;
    } on FirebaseFunctionsException catch (e) {
      return e.message ?? 'Could not save the payment.';
    } catch (_) {
      return 'Could not save. Check your connection.';
    }
  }

  Future<String?> recordPayment(Invoice i, Payment p) async {
    final err = await _payCall(i, {'action': 'add', 'amount': p.amount, 'method': p.method, 'note': p.note});
    if (err != null) return err;
    await crm.log(i.customerId, ActKind.note,
        'Payment ${money(p.amount)} (${payMethodLabel(p.method)}) on ${i.number}'
        // A deposit invoice paid is not the job paid.
        '${i.balance == 0 ? (i.title.toLowerCase().startsWith('deposit') ? ', deposit paid' : ', invoice paid') : ', ${money(i.balance)} left'}');
    return null;
  }

  /// Bank (ACH) payments on invoice [id] still clearing, in cents.
  int clearingOn(String id) => stripePays.values
      .where((p) => p.invoiceId == id && p.status == PayStatus.processing)
      .fold(0, (s, p) => s + p.amount);

  /// Past due with money still owed once the payments clearing land. An
  /// invoice the customer has paid by bank, waiting to clear, is not overdue.
  bool isOverdue(Invoice i) => i.overdue && i.balance > clearingOn(i.id);

  /// The status every invoice list shows: Clearing, Overdue, or its own.
  (String, Color) invoicePill(Invoice i) => i.status == InvoiceStatus.sent && clearingOn(i.id) > 0
      ? ('Clearing', PayStatus.processing.color)
      : isOverdue(i)
          ? ('Overdue', InvoiceStatus.void_.color)
          : (i.status.label, i.status.color);

  /// Online payments on invoice [id], oldest first.
  List<StripePay> paysFor(String id) =>
      stripePays.values.where((p) => p.invoiceId == id).toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  List<PayAlert> get openAlerts =>
      payAlerts.values.where((a) => !a.resolved).toList()..sort((a, b) => b.at.compareTo(a.at));

  Future<String?> resolveAlert(PayAlert a) async {
    final org = team.orgId;
    if (org == null) return 'Join a team first.';
    try {
      await _db.collection('orgs').doc(org).collection('paymentAlerts').doc(a.id).update(
          {'resolved': true, 'resolvedBy': _uid, 'resolvedAt': FieldValue.serverTimestamp()});
      return null;
    } catch (_) {
      return 'That did not save. Check your connection.';
    }
  }

  /// Compares Stripe with Porchlight now (stripeCheck runs every 3 hours on
  /// its own). Returns (summary, error to show).
  Future<(String?, String?)> checkStripe() async {
    final org = team.orgId;
    if (org == null) return (null, 'Join a team first.');
    try {
      final r = await FirebaseFunctions.instance
          .httpsCallable('checkStripe', options: HttpsCallableOptions(timeout: const Duration(minutes: 5)))
          .call<Map<String, dynamic>>({'org': org});
      final d = Map<String, dynamic>.from(r.data);
      if (d['skipped'] != null) return (null, 'Stripe is not set up.');
      final n = (d['checked'] as num? ?? 0).toInt(), fixed = (d['recorded'] as num? ?? 0).toInt() + (d['updated'] as num? ?? 0).toInt();
      return ('Checked $n Stripe payment${n == 1 ? '' : 's'}. ${fixed == 0 ? 'Everything matches.' : '$fixed brought up to date.'}', null);
    } on FirebaseFunctionsException catch (e) {
      return (null, e.message ?? 'Could not reach Stripe.');
    } catch (_) {
      return (null, 'No connection. Try again.');
    }
  }

  /// Takes back a payment recorded by mistake. A paid invoice goes back to
  /// Sent (saveInvoice).
  Future<String?> removePayment(Invoice i, Payment p) async {
    final at = i.payments.indexOf(p);
    if (at < 0) return 'That payment is already gone.';
    final err = await _payCall(i, {'action': 'remove', 'index': at, 'at': p.at.millisecondsSinceEpoch, 'amount': p.amount});
    if (err != null) return err;
    await crm.log(i.customerId, ActKind.note,
        'Removed payment ${money(p.amount)} (${payMethodLabel(p.method)}) on ${i.number}, ${money(i.balance)} due');
    return null;
  }

  Future<String?> savePrice(PriceItem p) async {
    final isNew = p.id.isEmpty;
    if (isNew) {
      p.id = Store.newId();
      // A new item goes to the bottom of a list that has been put in order.
      final last = priceBook.values.map((x) => x.order).whereType<int>().fold<int>(-1, (a, b) => b > a ? b : a);
      if (last >= 0) p.order = last + 1;
    }
    priceBook[p.id] = p;
    notifyListeners();
    return _write('priceBook', p.id, p.toJson(), isNew: isNew);
  }

  /// The price list in a new order, as dragged. Only what moved is written.
  Future<String?> reorderPrices(List<PriceItem> list) async {
    final c = _col('priceBook');
    if (c == null) return 'Join a team first.';
    final b = _db.batch();
    for (var n = 0; n < list.length; n++) {
      final p = list[n];
      if (p.order == n) continue;
      p.order = n;
      b.update(c.doc(p.id), {'order': n, 'updatedBy': _uid, 'updatedAt': FieldValue.serverTimestamp()});
    }
    notifyListeners();
    try {
      await b.commit();
      return null;
    } catch (e) {
      debugPrint('Porchlight: reorder prices failed $e');
      return 'Could not save the new order. Check your connection.';
    }
  }

  Future<void> deletePrice(PriceItem p) async {
    priceBook.remove(p.id);
    notifyListeners();
    try {
      await _col('priceBook')?.doc(p.id).delete();
    } catch (e) {
      debugPrint('Porchlight: delete price failed $e');
    }
  }
}

final sales = Sales.instance;
