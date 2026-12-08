import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';

import '../auth.dart';
import '../team.dart';
import '../utils.dart';
import 'crm.dart';
import 'customer.dart';
import 'texts.dart' show prettyPhone;

/// An email blast, at orgs/{org}/campaigns/{id}. The app writes drafts; the
/// sendCampaign function sends them and fills in the counts.
class Campaign {
  String id, subject, body, status, sentByName;

  /// 'customers' (default), 'subscribers' (the mailing list) or 'both'.
  String list;
  List<String> stages, tags;
  int sent, failed;
  DateTime? sentAt, createdAt;

  Campaign({
    required this.id,
    this.subject = '',
    this.body = '',
    this.status = 'draft',
    this.sentByName = '',
    this.list = 'customers',
    List<String>? stages,
    List<String>? tags,
    this.sent = 0,
    this.failed = 0,
    this.sentAt,
    this.createdAt,
  })  : stages = stages ?? [],
        tags = tags ?? [];

  bool get draft => status == 'draft';

  factory Campaign.fromJson(String id, Map<String, dynamic> j) {
    final a = Map<String, dynamic>.from(j['audience'] as Map? ?? const {});
    return Campaign(
      id: id,
      subject: j['subject'] as String? ?? '',
      body: j['body'] as String? ?? '',
      status: j['status'] as String? ?? 'draft',
      sentByName: j['sentByName'] as String? ?? '',
      list: const ['subscribers', 'both'].contains(a['list']) ? a['list'] as String : 'customers',
      stages: [for (final s in (a['stages'] as List? ?? const [])) s as String],
      tags: [for (final t in (a['tags'] as List? ?? const [])) t as String],
      sent: (j['sent'] as num? ?? 0).toInt(),
      failed: (j['failed'] as num? ?? 0).toInt(),
      sentAt: (j['sentAt'] as Timestamp?)?.toDate(),
      createdAt: (j['createdAt'] as Timestamp?)?.toDate(),
    );
  }

  /// Same test as inAudience in functions/index.js.
  bool reaches(Customer c) =>
      c.hasEmail &&
      c.emailOk &&
      (stages.isEmpty || stages.contains(c.stage.name)) &&
      (tags.isEmpty || c.tags.any(tags.contains));

  /// How many addresses it goes to. Same as campaignTargets in
  /// functions/index.js: one per address, and an address unsubscribed on
  /// either list is skipped.
  int count(Iterable<Customer> customers, Iterable<Subscriber> subs) {
    String low(String e) => e.trim().toLowerCase();
    final blocked = {
      for (final c in customers)
        if (!c.emailOk && c.hasEmail) low(c.email),
      for (final x in subs)
        if (!x.subscribed) x.email,
    };
    final seen = <String>{};
    if (list != 'subscribers') {
      for (final c in customers) {
        if (reaches(c) && !blocked.contains(low(c.email))) seen.add(low(c.email));
      }
    }
    if (list != 'customers') {
      for (final x in subs) {
        if (x.subscribed && !blocked.contains(x.email)) seen.add(x.email);
      }
    }
    return seen.length;
  }
}

/// One mailing list address, at orgs/{org}/subscribers/{id}: an email-only
/// signup from the website, kept out of the pipeline. Written by the
/// webSubscribe function; managers can add, unsubscribe, note and delete.
class Subscriber {
  final String id, email, source, code, customerId;
  final String status, note;
  final DateTime? createdAt, unsubscribedAt, welcomeSentAt, lastEmailAt;
  final int emails;

  Subscriber({
    required this.id,
    required this.email,
    this.source = '',
    this.code = '',
    this.customerId = '',
    this.status = 'subscribed',
    this.note = '',
    this.createdAt,
    this.unsubscribedAt,
    this.welcomeSentAt,
    this.lastEmailAt,
    this.emails = 0,
  });

  bool get subscribed => status != 'unsubscribed';

  String get sourceLabel => switch (source) {
        'homepage' => 'Homepage pop-up',
        'visualizer' => 'Visualizer download',
        'by hand' => 'Added by hand',
        'mailchimp' => 'Mailchimp import',
        '' => 'Website',
        _ => source,
      };

  static DateTime? _t(Object? v) => v is Timestamp ? v.toDate() : null;

  factory Subscriber.fromJson(String id, Map<String, dynamic> j) => Subscriber(
        id: id,
        email: (j['email'] as String? ?? '').trim().toLowerCase(),
        source: j['source'] as String? ?? '',
        code: j['code'] as String? ?? '',
        customerId: j['customerId'] as String? ?? '',
        status: j['status'] as String? ?? 'subscribed',
        note: j['note'] as String? ?? '',
        createdAt: _t(j['createdAt']),
        unsubscribedAt: _t(j['unsubscribedAt']),
        welcomeSentAt: _t(j['welcomeSentAt']),
        lastEmailAt: _t(j['lastEmailAt']),
        emails: (j['emails'] as num? ?? 0).toInt(),
      );
}

/// One automatic email (or nudge). Defaults match AUTOMATION_DEFAULTS in
/// functions/index.js; only what a manager changed is stored.
class Rule {
  final String key, title, help;
  final bool emails; // false = a reminder to the rep, no customer email

  /// A text version (review request, missed call). Null: no text.
  String? text;

  /// 'email', 'text' or 'both' for rules that can go either way. Null: email only.
  String? channel;
  bool on;
  int days;

  /// Hours until the call back (noAnswer). Null: not used.
  int? hours;
  String subject, body;
  Rule(this.key, this.title, this.help,
      {this.emails = true,
      this.on = false,
      required this.days,
      this.subject = '',
      this.body = '',
      this.text,
      this.channel,
      this.hours});

  Map<String, dynamic> toJson() => {
        'on': on,
        'days': days,
        if (emails) 'subject': subject,
        if (emails) 'body': body,
        if (text != null) 'text': text,
        if (channel != null) 'channel': channel,
        if (hours != null) 'hours': hours,
      };
}

/// One step of the new lead follow-up (automations/settings.leadFollowUp).
/// Same shape and defaults as DEFAULT_FOLLOW_UP in functions/index.js.
class FollowStep {
  String id, channel, subject, body;
  int day;
  bool on;
  FollowStep({required this.id, this.channel = 'text', this.subject = '', this.body = '', this.day = 0, this.on = true});

  bool get isText => channel == 'text';

  Map<String, dynamic> toJson() =>
      {'id': id, 'day': day, 'channel': channel, 'on': on, 'subject': isText ? '' : subject, 'body': body};

  factory FollowStep.fromJson(Map<dynamic, dynamic> j) => FollowStep(
        id: j['id'] as String? ?? 'step',
        channel: j['channel'] == 'email' ? 'email' : 'text',
        subject: j['subject'] as String? ?? '',
        body: j['body'] as String? ?? '',
        day: (j['day'] as num? ?? 0).toInt(),
        on: j['on'] != false,
      );
}

List<FollowStep> defaultFollowUp() => [
      FollowStep(
          id: 'leadText0',
          day: 0,
          body: "Hi {first}, this is {company}. Thanks for your quote request! We'll call you shortly to set up your "
              'free quote. Questions? Just reply to this text.'),
      FollowStep(
          id: 'leadEmail0',
          day: 0,
          channel: 'email',
          subject: 'Your free quote from {company}',
          body: "Hi {first},\n\nThanks for requesting a free quote from {company}! We'll call you shortly to set up a "
              'time to come by, take a look, and give you an exact price. No obligation.\n\n'
              'Questions before then? Just reply to this email or call {office}.\n\n{company}'),
      FollowStep(
          id: 'leadText1',
          day: 1,
          channel: 'email',
          subject: 'When can we come by?',
          body: 'Hi {first},\n\nFollowing up on your quote request. When is a good day for us to come by and '
              'take a look? It takes about 20 minutes and you get an exact price on the spot.\n\n'
              'Just reply with a day and time that works, or call {office}.\n\n{company}'),
      FollowStep(
          id: 'leadText2',
          day: 3,
          channel: 'email',
          subject: 'Pricing for your project',
          body: 'Hi {first},\n\nEvery home is different, so we give you an exact price after a quick look.\n\n'
              'Reply to this email or call {office} and we will get you an exact '
              'price for your home.\n\n{company}'),
      FollowStep(
          id: 'leadEmail1',
          day: 4,
          channel: 'email',
          subject: 'What your home could look like',
          body: "Hi {first},\n\nHere is some of our recent work:\n\n[link to your photos]\n\n"
              'Want your exact price? Reply to this email or call '
              '{office}.\n\n{company}'),
      FollowStep(
          id: 'leadText3',
          day: 7,
          channel: 'email',
          subject: 'Whenever you are ready',
          body: "Hi {first},\n\nLast note from us about your quote request. If now isn't the right time, no problem "
              "at all.\n\nWhenever you're ready, just reply to this email or call {office}.\n\n{company}"),
    ];

/// The whole follow-up: on, texts on (once Twilio approves the number), steps.
class FollowUp {
  bool on, textsOn;
  List<FollowStep> steps;
  FollowUp({this.on = true, this.textsOn = false, List<FollowStep>? steps}) : steps = steps ?? defaultFollowUp();
}

List<Rule> defaultRules() => [
      Rule('quoteFollowUp', 'Quote follow-up', 'Emails the customer when a sent quote is not approved after',
          days: 3,
          subject: 'Any questions about your quote?',
          body: "Hi {first},\n\nJust checking in on the options we sent over. Your quote is here "
              "whenever you're ready:\n\n{link}\n\nHappy to answer any questions or adjust the design.\n\n{rep}\n{company}"),
      Rule('quoteThanks', 'Thank you on approval', 'Emails the customer right after they approve a quote',
          days: 0,
          subject: "You're all set with {company}!",
          body: "Hi {first},\n\nThank you for choosing {company}! We'll be in touch to schedule your install.\n\n{rep}"),
      Rule('invoiceReminder', 'Invoice reminder', 'Emails the customer when an invoice is past due by',
          days: 3,
          subject: 'Reminder: invoice {number} from {company}',
          body: 'Hi {first},\n\nA friendly reminder that {amount} is due on invoice {number}. You can view it here:'
              '\n\n{link}\n\nThank you!\n{company}'),
      Rule('installBooked', 'Install date booked',
          'Tells the customer their install date as soon as it is booked (and again if it moves)',
          on: true,
          days: 0,
          subject: 'Your {company} install is booked for {date}',
          body: 'Hi {first},\n\nYour install is booked for {date}.\n\nIf that date does not work for you, just reply or call {phone} and we '
              'will find another. Otherwise, no reply needed.\n\nThank you!\n{company}',
          channel: 'both',
          text: "Hi {first}, your {company} install is booked for {date}. If the date doesn't work, reply "
              "or call {phone}; otherwise no reply needed."),
      Rule('reviewRequest', 'Review request',
          'Texts a review link once the job is marked Installed (emails anyone who did not agree to texts), after',
          on: true,
          days: 0,
          subject: 'How did we do?',
          body: "Hi {first},\n\nWe hope you're happy with the work! If you have a minute, a review helps "
              'our small team a ton:\n\n{reviewUrl}\n\nThank you!\n{company}',
          channel: 'text',
          text: "Hi {first}, it's {company}. We hope you're happy with the work! If you have a minute, a quick "
              'review helps our small team a ton: {reviewUrl}'),
      Rule('missedCall', 'Missed call text',
          'Texts anyone who calls the company number and nobody answers. Calls ring the office line first.',
          emails: false,
          on: true,
          days: 0,
          text: "Hi, this is {company}. Sorry we missed your call! What can we help you with? Reply here and we'll "
              'get right back to you.'),
      Rule('noAnswer', 'No answer text',
          'When a rep marks a call "No answer", texts the customer right away and puts a call back on the list.',
          emails: false,
          on: true,
          days: 0,
          hours: 2,
          text: "Hi {first}, this is {rep} with {company}. Sorry we missed you just now! We'll try you again later "
              'today, or reply here with a better time to call.'),
      Rule('staleLead', 'Stale lead nudge', "Reminds the rep when a customer hasn't been contacted in",
          emails: false, days: 5),
      Rule('subscriberWelcome', 'Mailing list welcome',
          'Emails each new website signup their offer code right away. {code} is the code they were shown.',
          on: true,
          days: 0,
          subject: r'Your $100 off code from {company}',
          body: "Hi there,\n\nThanks for joining the {company} list! Here's your code for \$100 off your install:\n\n{code}\n\n"
              "Mention it when we come out to quote. It can't be combined with other offers.\n\n"
              'Ready for a free quote? https://example.com/contact\n\n{company}'),
      // Same defaults as AUTOMATION_DEFAULTS in functions/index.js.
      Rule('balanceInvoice', 'Balance invoice after install',
          'Sends the invoice for what is left on the quote when an install is marked done',
          on: true,
          days: 0,
          channel: 'both',
          subject: 'Your invoice from {company}',
          body: "Hi {first},\n\nYour job is done! Thank you for choosing {company}. Your invoice for the "
              'remaining {amount} is here:\n\n{link}\n\nThank you!\n{company}',
          text: 'Hi {first}, your job is done! Your {company} invoice for the remaining {amount} is here: {link}'),
      // Seasonal. Same defaults as AUTOMATION_DEFAULTS in functions/index.js.
      Rule('seasonInvoice', 'Invoice after a seasonal install',
          'Sends the invoice when a seasonal install is marked done',
          on: true,
          days: 0,
          channel: 'both',
          subject: 'Your invoice from {company}',
          body: "Hi {first},\n\nYour seasonal service is done! Thank you for choosing {company}. Your invoice "
              'for {amount} is here:\n\n{link}\n\nThank you!\n{company}',
          text: 'Hi {first}, your seasonal service is done! Your {company} invoice for {amount} is here: {link}'),
      Rule('binsOut', 'Night before: install', 'The evening before a seasonal install',
          on: true,
          days: 0,
          channel: 'text',
          subject: 'Your {company} visit is tomorrow',
          body: "Hi {first},\n\nWe'll be there tomorrow, {day}, around {time} for your seasonal install.\n\nThank you!\n{company}",
          text: "Hi {first}, {company} here! We'll be there tomorrow ({day}) around {time} for your seasonal install. Thank you!"),
      Rule('binsOutTakedown', 'Night before: take-down', 'The evening before a take-down',
          on: true,
          days: 0,
          channel: 'text',
          subject: 'Your {company} take-down is tomorrow',
          body: "Hi {first},\n\nWe'll be there tomorrow, {day}, around {time} for the take-down.\n\nThank you!\n{company}",
          text: "Hi {first}, {company} here! We'll be there tomorrow ({day}) around {time} for the take-down. Thank you!"),
    ];

class Comms extends ChangeNotifier {
  Comms._();
  static final Comms instance = Comms._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;
  FirebaseFunctions get _fn => FirebaseFunctions.instance;

  final Map<String, Campaign> campaigns = {};
  final Map<String, Subscriber> subscribers = {};
  String? _for;
  StreamSubscription<dynamic>? _sub, _subsSub;

  CollectionReference<Map<String, dynamic>>? _col(String name) {
    final org = team.orgId;
    return org == null ? null : _db.collection('orgs').doc(org).collection(name);
  }

  /// Only managers see blasts and automations.
  void attach() {
    final uid = Auth.instance.user?.uid;
    final key = (team.orgId == null || uid == null || !team.runsCrm) ? null : '${team.orgId}|$uid';
    if (key == _for) return;
    _sub?.cancel();
    _subsSub?.cancel();
    campaigns.clear();
    subscribers.clear();
    _for = key;
    if (key != null) {
      _sub = _col('campaigns')!.snapshots().listen((q) {
        campaigns
          ..clear()
          ..addEntries(q.docs.map((d) => MapEntry(d.id, Campaign.fromJson(d.id, d.data()))));
        notifyListeners();
      }, onError: (Object e) => debugPrint('Porchlight: campaigns failed $e'));
      _subsSub = _col('subscribers')!.snapshots().listen((q) {
        subscribers
          ..clear()
          ..addEntries(q.docs.map((d) => MapEntry(d.id, Subscriber.fromJson(d.id, d.data()))));
        notifyListeners();
      }, onError: (Object e) => debugPrint('Porchlight: subscribers failed $e'));
    }
    notifyListeners();
  }

  List<Campaign> get all => campaigns.values.toList()
    ..sort((a, b) => (b.sentAt ?? b.createdAt ?? DateTime(3000)).compareTo(a.sentAt ?? a.createdAt ?? DateTime(3000)));

  static String _why(FirebaseFunctionsException e) => switch (e.message) {
        'email-not-set-up' => 'Company email is not set up yet (SETUP.md §15).',
        'postal-address-missing' =>
          'Marketing emails need the company mailing address (the law requires it). Add it in Account > Automations.',
        _ => e.message ?? 'That did not go through.',
      };

  /// Sends from the company account through the sendEmail function. If that
  /// is not set up (or no signal), opens the phone's mail app with the same
  /// words and logs it. Returns the message to show.
  Future<String> emailCustomer(Customer c, String subject, String body) async {
    final org = team.orgId;
    if (org == null) return 'Join a team first.';
    Future<String> fallback() async {
      await crm.log(c.id, ActKind.email, 'Emailed from ${team.me?.name ?? 'a rep'}\'s mail app: $subject',
          body: 'Subject: $subject\n\n$body');
      await openEmail(c.email, subject, body);
      return '';
    }

    try {
      final r = await _fn.httpsCallable('sendEmail').call<Map<String, dynamic>>(
          {'org': org, 'customerId': c.id, 'subject': subject, 'body': body});
      final who = c.first.isEmpty ? c.email : c.first;
      // Outside business hours nothing goes to a customer: it waits for the morning.
      if (r.data['queued'] == true) return 'Outside business hours: it goes to $who at 8 AM (Mon-Sat).';
      return 'Email sent to $who.';
    } on FirebaseFunctionsException catch (e) {
      debugPrint('Porchlight: sendEmail ${e.code} ${e.message}');
      if (e.message == 'email-not-set-up' ||
          e.code == 'not-found' ||
          e.code == 'unavailable' ||
          e.code == 'deadline-exceeded' ||
          (e.code == 'internal' && e.message == 'INTERNAL')) {
        return fallback();
      }
      return _why(e);
    } catch (e) {
      debugPrint('Porchlight: sendEmail failed $e');
      return fallback();
    }
  }

  Future<String?> saveCampaign(Campaign k) async {
    final col = _col('campaigns');
    if (col == null) return 'Join a team first.';
    final isNew = k.id.isEmpty;
    final ref = isNew ? col.doc() : col.doc(k.id);
    k.id = ref.id;
    final body = {
      'id': k.id,
      'subject': k.subject,
      'body': k.body,
      'audience': {'list': k.list, 'stages': k.stages, 'tags': k.tags},
      'status': 'draft',
      'updatedAt': FieldValue.serverTimestamp(),
      if (isNew) 'createdBy': Auth.instance.user?.uid ?? '',
      if (isNew) 'createdAt': FieldValue.serverTimestamp(),
    };
    try {
      await (isNew ? ref.set(body) : ref.update(body));
      return null;
    } catch (e) {
      debugPrint('Porchlight: save campaign failed $e');
      return 'Could not save. Check your connection.';
    }
  }

  /// Sends [k] (saved first). [test] sends one copy to the manager only.
  Future<String> sendCampaign(Campaign k, {bool test = false}) async {
    final err = await saveCampaign(k);
    if (err != null) return err;
    try {
      final r = await _fn
          .httpsCallable('sendCampaign', options: HttpsCallableOptions(timeout: const Duration(minutes: 9)))
          .call<Map<String, dynamic>>({'org': team.orgId, 'campaignId': k.id, 'test': test});
      final d = r.data;
      if (test) return 'Test sent to ${d['to']}.';
      final failed = (d['failed'] as num? ?? 0).toInt();
      return 'Sent to ${d['sent']} ${d['sent'] == 1 ? 'person' : 'people'}${failed > 0 ? ', $failed failed' : ''}.';
    } on FirebaseFunctionsException catch (e) {
      return _why(e);
    } catch (e) {
      return 'That did not go through. Check your connection.';
    }
  }

  Future<String?> deleteCampaign(Campaign k) async {
    try {
      await _col('campaigns')?.doc(k.id).delete();
      return null;
    } catch (_) {
      return 'Could not delete.';
    }
  }

  // ---------- mailing list ----------

  List<Subscriber> get mailingList => subscribers.values.toList()
    ..sort((a, b) => (b.createdAt ?? DateTime(3000)).compareTo(a.createdAt ?? DateTime(3000)));

  /// Adds an address by hand (someone who asked in person or by email).
  /// No welcome email: that is for website signups.
  Future<String?> addSubscriber(String raw, {String note = ''}) async {
    final email = raw.trim().toLowerCase();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) return 'That does not look like an email address.';
    if (subscribers.values.any((x) => x.email == email)) return 'Already on the list.';
    final col = _col('subscribers');
    if (col == null) return 'Join a team first.';
    final id = 'sub_${col.doc().id}';
    final cust = crm.customers.values.where((c) => c.email.trim().toLowerCase() == email).firstOrNull;
    try {
      await col.doc(id).set({
        'id': id,
        'email': email,
        'source': 'by hand',
        'code': '',
        'status': 'subscribed',
        'customerId': cust?.id ?? '',
        'note': note.trim(),
        'emails': 0,
        'addedBy': Auth.instance.user?.uid ?? '',
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: add subscriber failed $e');
      return 'Could not add. Check your connection.';
    }
  }

  /// Adds addresses from an old list (a Mailchimp export). New addresses
  /// come in as [rows] say; an address already here keeps its status, except
  /// that an opt-out in the file always wins. No welcome email.
  /// Returns (added, already here, newly marked unsubscribed).
  Future<(int, int, int)> importSubscribers(List<(String, bool)> rows, String source) async {
    final col = _col('subscribers');
    if (col == null) return (0, 0, 0);
    final have = {for (final x in subscribers.values) x.email: x};
    final custByEmail = {for (final c in crm.customers.values) c.email.trim().toLowerCase(): c.id};
    var added = 0, dupes = 0, optedOut = 0;
    var batch = _db.batch(), pending = 0;
    Future<void> flush() async {
      if (pending == 0) return;
      await batch.commit();
      batch = _db.batch();
      pending = 0;
    }

    final seen = <String>{};
    for (final (raw, unsub) in rows) {
      final email = raw.trim().toLowerCase();
      if (!seen.add(email)) continue;
      final old = have[email];
      if (old != null) {
        dupes++;
        if (unsub && old.subscribed) {
          batch.update(col.doc(old.id), {
            'status': 'unsubscribed',
            'unsubscribedAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          });
          pending++;
          optedOut++;
        }
      } else {
        final id = 'sub_${col.doc().id}';
        batch.set(col.doc(id), {
          'id': id,
          'email': email,
          'source': source,
          'code': '',
          'status': unsub ? 'unsubscribed' : 'subscribed',
          'customerId': custByEmail[email] ?? '',
          'note': '',
          'emails': 0,
          'addedBy': Auth.instance.user?.uid ?? '',
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
        pending++;
        added++;
      }
      if (pending >= 400) await flush();
    }
    await flush();
    return (added, dupes, optedOut);
  }

  Future<String?> setSubscribed(Subscriber x, bool on) async {
    try {
      await _col('subscribers')!.doc(x.id).update({
        'status': on ? 'subscribed' : 'unsubscribed',
        'updatedAt': FieldValue.serverTimestamp(),
        if (!on) 'unsubscribedAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (e) {
      debugPrint('Porchlight: subscriber update failed $e');
      return 'Could not save. Check your connection.';
    }
  }

  Future<String?> saveSubscriberNote(Subscriber x, String note) async {
    try {
      await _col('subscribers')!.doc(x.id).update({'note': note.trim(), 'updatedAt': FieldValue.serverTimestamp()});
      return null;
    } catch (_) {
      return 'Could not save. Check your connection.';
    }
  }

  Future<String?> deleteSubscriber(Subscriber x) async {
    try {
      await _col('subscribers')!.doc(x.id).delete();
      return null;
    } catch (_) {
      return 'Could not delete.';
    }
  }

  // ---------- automations ----------

  /// Rules, the review link, and the financing application link (shown on
  /// quotes as "Apply for financing").
  Future<(List<Rule>, String, String, String, String)> loadRules() async {
    final rules = defaultRules();
    var reviewUrl = '', financingUrl = '', postalAddress = '', officePhone = '';
    try {
      final d = (await _col('automations')!.doc('settings').get()).data() ?? const {};
      reviewUrl = d['reviewUrl'] as String? ?? '';
      financingUrl = d['financingUrl'] as String? ?? '';
      postalAddress = d['postalAddress'] as String? ?? '';
      officePhone = d['officePhone'] as String? ?? '';
      for (final r in rules) {
        final j = d[r.key];
        if (j is! Map) continue;
        r.on = j['on'] == true;
        r.days = (j['days'] as num? ?? r.days).toInt();
        if (j['subject'] is String) r.subject = j['subject'] as String;
        if (j['body'] is String) r.body = j['body'] as String;
        if (r.text != null && j['text'] is String) r.text = j['text'] as String;
        if (r.channel != null && const ['email', 'text', 'both'].contains(j['channel'])) r.channel = j['channel'] as String;
        if (r.hours != null && j['hours'] is num) r.hours = (j['hours'] as num).toInt();
      }
    } catch (e) {
      debugPrint('Porchlight: automations read failed $e');
    }
    return (rules, reviewUrl, financingUrl, postalAddress, officePhone);
  }

  Future<String?> saveRules(List<Rule> rules, String reviewUrl,
      {String financingUrl = '', String postalAddress = '', String officePhone = ''}) async {
    try {
      await _col('automations')!.doc('settings').set({
        for (final r in rules) r.key: r.toJson(),
        'reviewUrl': reviewUrl.trim(),
        'financingUrl': financingUrl.trim(),
        'postalAddress': postalAddress.trim(),
        'officePhone': officePhone.trim(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      return null;
    } catch (e) {
      debugPrint('Porchlight: automations save failed $e');
      return 'Could not save. Check your connection.';
    }
  }
}

extension FollowUpStore on Comms {
  DocumentReference<Map<String, dynamic>>? get _settings {
    final org = team.orgId;
    return org == null
        ? null
        : FirebaseFirestore.instance.collection('orgs').doc(org).collection('automations').doc('settings');
  }

  /// The follow-up as saved, or the defaults. Texts start off (the
  /// toll-free number has to be approved) unless the old lead texts were on.
  Future<FollowUp> loadFollowUp() async {
    try {
      final d = (await _settings!.get()).data() ?? const {};
      final f = d['leadFollowUp'];
      if (f is Map) {
        return FollowUp(
          on: f['on'] != false,
          textsOn: f['textsOn'] == true,
          steps: f['steps'] is List ? [for (final x in f['steps'] as List) if (x is Map) FollowStep.fromJson(x)] : null,
        );
      }
      // Unsaved: the form text is on once texting is connected (server: followUpConfig).
      return FollowUp(textsOn: (d['leadTexts'] as Map?)?['on'] == true || d['textingConnectedAt'] != null);
    } catch (e) {
      debugPrint('Porchlight: follow-up read failed $e');
      return FollowUp();
    }
  }

  Future<String?> saveFollowUp(FollowUp f) async {
    try {
      await _settings!.set({
        'leadFollowUp': {'on': f.on, 'textsOn': f.textsOn, 'steps': [for (final x in f.steps) x.toJson()]},
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      return null;
    } catch (e) {
      debugPrint('Porchlight: follow-up save failed $e');
      return 'Could not save. Check your connection.';
    }
  }

  /// The number texting is connected to, or '' if it never was.
  Future<String> textingNumber() async {
    try {
      return (await _settings!.get()).data()?['textingNumber'] as String? ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Points the Twilio number's replies and calls at Porchlight. With [sid],
  /// [token] and [from], saves the Twilio account first. needsSetup: no
  /// Twilio account saved yet.
  Future<({bool ok, bool needsSetup, String message})> connectTexting({String? sid, String? token, String? from}) async {
    try {
      final setup = sid != null;
      final r = await FirebaseFunctions.instance
          .httpsCallable(setup ? 'saveTwilio' : 'connectTwilio')
          .call<Map<String, dynamic>>({'org': team.orgId, if (setup) ...{'sid': sid, 'token': token, 'from': from}});
      return (ok: true, needsSetup: false, message: 'Connected ${prettyPhone(r.data['number'] as String? ?? '')}.');
    } on FirebaseFunctionsException catch (e) {
      // The web adds the status to the message ("texting-not-set-up [400]").
      if ((e.message ?? '').contains('texting-not-set-up')) return (ok: false, needsSetup: true, message: '');
      return (ok: false, needsSetup: false, message: e.message ?? 'That did not work.');
    } catch (_) {
      return (ok: false, needsSetup: false, message: 'That did not go through. Check your connection.');
    }
  }
}

final comms = Comms.instance;
