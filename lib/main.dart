import 'dart:async';
import 'dart:ui';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app_config.dart';
import 'auth.dart';
import 'phone/softphone.dart' show CallBar;
import 'ui/middle_scroll.dart';
import 'chat/chat.dart';
import 'chat/chat_screens.dart';
import 'crm/comms.dart';
import 'crm/crm.dart';
import 'crm/customer_screen.dart';
import 'crm/customers_screen.dart';
import 'crm/pipeline_screen.dart';
import 'crm/jobs.dart';
import 'crm/reports_screen.dart';
import 'crm/analytics_screen.dart';
import 'crm/price_book_screen.dart';
import 'crm/sales.dart';
import 'crm/team_pages.dart';
import 'crm/texts.dart';
import 'crm/texts_screen.dart';
import 'crm/sales_lists.dart';
import 'firebase_options.dart';
import 'geo_stub.dart' if (dart.library.js_interop) 'geo_web.dart';
import 'models.dart';
import 'nav_tabs.dart';
import 'notify.dart';
import 'schedule.dart';
import 'screens/account_screen.dart';
import 'screens/calendar_screen.dart';
import 'screens/dashboard_screen.dart';
import 'screens/claude_bubble.dart';
import 'screens/desk_nav.dart';
import 'screens/gate_screens.dart';
import 'emulators.dart';
import 'screens/onboard_screen.dart';
import 'screens/sign_in_screen.dart';
import 'store.dart';
import 'team.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  setupGeocoding();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  // Local testing only: `--dart-define=EMULATORS=true` points the app at the
  // Firebase emulators on this computer instead of the live project
  // (tool/emulators/README.md). Never set in a release build.
  if (useEmulators) await connectEmulators();

  // App Check: proves requests come from this app (reCAPTCHA Enterprise on
  // the web, Play Integrity on Android) so stolen config can't reach the
  // data. Nothing is refused until it is enforced in the Firebase console,
  // and a failure here must never stop the app from opening.
  try {
    if (useEmulators) throw 'emulators: App Check is off';
    if (kIsWeb && appCheckSiteKey.isEmpty) throw 'no web site key: App Check is off';
    await FirebaseAppCheck.instance.activate(
      providerWeb: ReCaptchaEnterpriseProvider(appCheckSiteKey),
      providerAndroid: kDebugMode ? const AndroidDebugProvider() : const AndroidPlayIntegrityProvider(),
    );
  } catch (e) {
    debugPrint('Porchlight: App Check did not start $e');
  }

  // Crashes go to Crashlytics in release builds; debug builds keep them local.
  // Crashlytics has no web SDK.
  if (!kIsWeb) {
    final crash = FirebaseCrashlytics.instance;
    await crash.setCrashlyticsCollectionEnabled(!kDebugMode);
    FlutterError.onError = crash.recordFlutterFatalError;
    PlatformDispatcher.instance.onError = (error, stack) {
      crash.recordError(error, stack, fatal: true);
      return true;
    };
  }

  await store.load();
  // Not awaited: the update check must never hold up the first frame.
  unawaited(AppConfig.load());
  // The calendar follows whoever is signed in and on which team.
  team.addListener(schedule.attach);
  team.addListener(crm.attach);
  team.addListener(sales.attach);
  team.addListener(jobs.attach);
  team.addListener(comms.attach);
  team.addListener(texts.attach);
  team.addListener(chats.attach);
  // No banner for a message in the chat that is already open.
  notify.quiet = (d) => d['kind'] == 'chat' && d['chatId'] != null && d['chatId'] == chats.openChatId;
  runApp(const PorchlightApp());
}

class PorchlightApp extends StatelessWidget {
  const PorchlightApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Porchlight: Door Knocking',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        scaffoldMessengerKey: messengerKey,
        // Middle-click autoscroll on the web and desktop, across every screen.
        // and the call in progress (calls from the browser), over every screen.
        builder: (context, child) => MiddleClickScroll(child: CallBar(child: child ?? const SizedBox.shrink())),
        home: const AuthGate(),
      );
}

/// Decides what to show, in order: update required -> sign in -> loading ->
/// could not load -> agree to terms -> join or start a team -> deactivated ->
/// the app. Everything is reloaded whenever the signed-in user changes, so a
/// second person on the same phone never sees the first person's data.
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});
  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  String? _loadedFor;

  void _switchTo(String? uid) {
    if (uid == _loadedFor) return;
    _loadedFor = uid;
    if (uid != null) team.beginLoad();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Point the phone's saved doors at this person first, then find their
      // team, then upload anything logged before sign-in or while offline.
      await store.useAccount(uid);
      await team.load();
      if (uid != null && _loadedFor == uid) await store.syncUp();
    });
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: AppConfig.needsUpdate,
        builder: (context, old, _) => old ? const UpdateScreen() : _gate(context),
      );

  Widget _gate(BuildContext context) {
    return StreamBuilder<User?>(
      stream: Auth.instance.changes,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) return const _Splash();
        final user = snap.data;
        _switchTo(user?.uid);
        if (user == null) return const SignInScreen();
        return ListenableBuilder(
          listenable: team,
          builder: (context, _) {
            if (team.loading) return const _Splash();
            if (team.error != null && !team.joined) return RetryScreen(message: team.error!);
            if (!team.termsOk) return const TermsGate();
            if (!team.joined) return const OnboardScreen();
            if (team.me?.active == false) return const _Deactivated();
            return const Shell();
          },
        );
      },
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash();
  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator(strokeWidth: 2.4)));
}

class _Deactivated extends StatelessWidget {
  const _Deactivated();
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('Your access is turned off', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              const Text('Ask your manager to reactivate you.',
                  textAlign: TextAlign.center, style: TextStyle(color: C.ink2)),
              const SizedBox(height: 20),
              TextButton(
                onPressed: Auth.instance.signOut,
                child: const Text('Sign out', style: TextStyle(fontWeight: FontWeight.w600)),
              ),
            ]),
          ),
        ),
      );
}

/// Tab order. Opens on the map.
class Tabs {
  static const home = 0, map = 1, calendar = 2, leads = 3, account = 4;

  /// Computer only: the sidebar's CRM pages.
  static const quotes = 5, invoices = 6, prices = 7, pipeline = 8, reports = 9, installs = 10, tasks = 11, employees = 12;

  /// Texts and emails with customers: a tab on the phone, the sidebar on a computer.
  static const inbox = 13;

  /// Seasonal routes (sidebar).
  static const routes = 14;

  /// The Books (owner; marketing sees their spend) and reimbursements (sidebar).
  static const books = 15, reimburse = 16;

  /// Everyone's hours for payroll (managers, bookkeeper).
  static const timesheets = 17;

  /// Team chat: everyone.
  static const chat = 18;

  /// Training (everyone) and inventory (everyone; installers work their truck).
  static const training = 19, inventory = 20;

  /// The business numbers: LTV:CAC, unit economics, funnel (managers).
  static const analytics = 21;
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  // Door knockers' phone app opens on the map; everyone else on Home.
  int tab = !kIsWeb && _knocks && navPrefs.tabs.any((t) => t.tab == Tabs.map) ? Tabs.map : Tabs.home;

  /// Door knockers keep the door-knocking Home on the phone; everyone else
  /// gets the dashboard there too.
  static bool get _knocks => team.me?.has(Role.setter) ?? false;
  final calKey = GlobalKey<CalendarScreenState>();

  @override
  void initState() {
    super.initState();
    notify.onOpen = _route;
    openAccountTab = () => _go(Tabs.account);
    // Ask for notification permission once they are actually in the app,
    // not on the sign-in screen.
    WidgetsBinding.instance.addPostFrameCallback((_) => notify.start());
    // Location on the clock (off unless a manager turned it on): keeps saving while on the clock.
  }


  @override
  void dispose() {
    notify.onOpen = null;
    super.dispose();
  }

  void openOnMap(House h) {
  }

  /// Where a tapped notification (or inbox entry) goes. The payload comes
  /// from functions/index.js: kind plus whatever ids it needs.
  void _route(Map<String, dynamic> data) {
    if (!mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    final kind = data['kind'] as String? ?? '';
    switch (kind) {
      case 'appt' || 'day':
        setState(() => tab = Tabs.calendar);
        final date = data['date'] as String?;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (date != null) calKey.currentState?.focusDate(date);
          final a = schedule.appts[data['apptId'] as String? ?? ''];
          if (a != null && mounted) showAppt(context, a, onOpen: openOnMap);
        });
      case 'callback':
        final h = store.houses[data['houseId'] as String? ?? ''];
        if (h != null) openOnMap(h);
      case 'zone':
        setState(() => tab = Tabs.map);
      case 'team':
        setState(() => tab = Tabs.account);
      case 'chat':
        setState(() => tab = Tabs.chat);
        final id = data['chatId'] as String? ?? '';
        if (id.isNotEmpty) {
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ChatThreadScreen(chatId: id)));
        }
      case 'chatReports':
        setState(() => tab = Tabs.chat);
        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ChatReportsScreen()));
      case 'texts':
        final phone = data['phone'] as String? ?? '';
        setState(() => tab = Tabs.inbox);
        if (phone.isNotEmpty) {
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TextThreadScreen(phone: phone)));
        }
      // Installers get install notices as 'customer', but cannot open
      // customers: send them to their installs.
      case 'customer' when team.backOffice:
        setState(() => tab = Tabs.installs);
      case 'customer':
        setState(() => tab = Tabs.leads);
        final id = data['customerId'] as String? ?? '';
        if (id.isNotEmpty) {
          Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => CustomerScreen(id: id, onOpenHouse: openOnMap),
          ));
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    // A computer gets the tabs down the side, so lists and maps use the width.
    final wide = MediaQuery.sizeOf(context).width >= 900;
    // The web app (and any wide screen) welcomes with the customizable
    // dashboard; the phone app keeps the door-knocking Home.
    final dash = kIsWeb || wide || !_knocks;
    // A role change can leave an installer or bookkeeper on a tab they no
    // longer have.
    if (team.backOffice && !wide && tab != Tabs.account && !navPrefs.tabs.any((t) => t.tab == tab)) tab = Tabs.home;
    // Every page has its place by number (Tabs). A section this build does
    // not have keeps its place with an empty page.
    final stack = IndexedStack(index: tab, children: [
      DashboardScreen(onGo: _go, onOpenHouse: openOnMap),
      const SizedBox.shrink(),
      CalendarScreen(key: calKey, onOpen: openOnMap),
      CustomersTab(onOpenHouse: openOnMap),
      const AccountScreen(),
      const QuotesTab(),
      const InvoicesTab(),
      const PriceBookScreen(),
      PipelineScreen(onOpenHouse: openOnMap),
      const ReportsScreen(),
      const SizedBox.shrink(),
      const TasksScreen(),
      const EmployeesScreen(),
      const TextsScreen(tab: true),
      const SizedBox.shrink(),
      const SizedBox.shrink(),
      const SizedBox.shrink(),
      const SizedBox.shrink(),
      const ChatsScreen(),
      const SizedBox.shrink(),
      const SizedBox.shrink(),
      const AnalyticsScreen(),
    ]);
    return Scaffold(
      // The keyboard must not resize the map. Without this the GoogleMap
      // platform view re-lays out every time the search field gains or
      // loses focus, which reads as a jitter.
      resizeToAvoidBottomInset: false,
      body: Stack(children: [
        Positioned.fill(
          child: wide
              ? Row(children: [
                  DeskNav(index: tab, onTap: _go),
                  const VerticalDivider(width: 1, color: C.line),
                  Expanded(child: stack),
                ])
              : stack,
        ),
        // Ask Claude, managers only. Sits above the pages' own + buttons; on the
        // map it goes bottom-left, clear of the map's button column.
        Positioned(
          right: tab == Tabs.map ? null : 16,
          left: tab == Tabs.map ? 16 : null,
          bottom: tab == Tabs.map ? 92 : 88,
          child: const ClaudeBubble(),
        ),
      ]),
      // A phone has no sidebar pages; show their nearest tab.
      bottomNavigationBar: wide
          ? null
          : ListenableBuilder(
              listenable: Listenable.merge([texts, chats, navPrefs]),
              builder: (_, __) {
                final bar = navPrefs.tabs;
                bool has(int t) => bar.any((x) => x.tab == t);
                // A page that isn't on the bar lights its nearest tab.
                final at = has(tab)
                    ? tab
                    : tab == Tabs.routes && has(Tabs.calendar)
                        ? Tabs.calendar
                        : tab > Tabs.account && tab != Tabs.inbox && tab != Tabs.chat && tab != Tabs.training && tab != Tabs.inventory && has(Tabs.leads)
                            ? Tabs.leads
                            : -1;
                final navBar = NavBar(
                  index: at,
                  onTap: _go,
                  items: [for (final t in bar) (t.tab, t.icon, t.label)],
                  inbox: texts.allowed ? texts.unread : null,
                  chat: chats.unreadCount,
                  badges: const {},
                );
                // The free store app's banner sits just above the tabs.
                return navBar;
              },
            ),
    );
  }

  /// A tab if it is on the bar (or the sidebar), else the same page pushed.
  void _open(int t, Widget page) {
    if (MediaQuery.sizeOf(context).width >= 900 || navPrefs.tabs.any((x) => x.tab == t)) {
      setState(() => tab = t);
    } else {
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    }
  }

  void _go(int i) {
    FocusScope.of(context).unfocus();
    setState(() => tab = i);
  }
}
