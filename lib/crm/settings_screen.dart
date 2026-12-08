import 'package:flutter/material.dart';

import '../screens/addons_screen.dart';
import '../screens/team_screen.dart';
import '../team.dart';
import '../theme.dart';
import '../ui/shrink_old.dart';
import '../utils.dart';
import 'company_logo.dart';
import 'connections_screen.dart';
import 'crm.dart';
import 'csv_io.dart';
import 'customer_screen.dart' show PageBar;
import 'email_screens.dart';
import 'mailing_list_screen.dart';
import 'price_book_screen.dart';
import 'quote_photos.dart' show deleteQuotePhoto;
import 'sales.dart';

class _Item {
  final String section, title, sub;
  final IconData icon;
  final Color tint;
  final bool managers;
  final Future<void> Function(BuildContext) open;
  const _Item(this.section, this.title, this.sub, this.icon, this.tint, this.open, {this.managers = true});
}

Future<void> _push(BuildContext c, Widget w) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => w));

final _items = <_Item>[
  _Item('Add-ons', 'Add-ons', 'Books, door knocking, crews, inventory, training and e-sign: where to get them.',
      Icons.extension_outlined, const Color(0xFF0B5CFF), (c) => _push(c, const AddonsScreen())),
  _Item('Company', 'Company profile', 'Logo and company name, shown in the app and on quotes, invoices and emails.',
      Icons.image_outlined, const Color(0xFF0EA5E9), (c) => _push(c, const CompanyProfileScreen())),
  _Item('Company', 'Team & roles', 'Who works here, invites, what each role can see.', Icons.groups_outlined,
      const Color(0xFF0EA5E9), (c) => _push(c, const TeamScreen(pushed: true)), managers: false),
  _Item('Company', 'Address & links', 'Mailing address (required for marketing email), office phone, texting, financing and review links.',
      Icons.storefront_outlined, const Color(0xFFF59E0B), (c) => _push(c, const AutomationsScreen())),
  _Item('Payments', 'Payments & card fee', 'Card convenience fee, invoice due days, invoice footer.',
      Icons.payments_outlined, const Color(0xFF16A34A), (c) => _push(c, const SalesSettingsScreen())),
  _Item('Catalog', 'Price list', 'What you sell, per foot, each or flat.', Icons.sell_outlined,
      const Color(0xFF8B5CF6), (c) => _push(c, const PriceBookScreen()), managers: false),
  _Item('Templates', 'Quote defaults', 'Deposit, sales tax and how long quotes stay valid.', Icons.description_outlined,
      const Color(0xFF0B5CFF), (c) => _push(c, const SalesSettingsScreen())),
  _Item('Templates', 'Quote templates', 'Saved packages new quotes can start from.', Icons.bookmarks_outlined,
      const Color(0xFF0B5CFF), (c) => _push(c, const TemplatesScreen()), managers: false),
  _Item('Marketing', 'Automations', 'Quote follow-ups, invoice reminders, thank-yous, review requests.',
      Icons.bolt_outlined, const Color(0xFFEC4899), (c) => _push(c, const AutomationsScreen())),
  _Item('Marketing', 'Email blasts', 'One email to every customer in a stage or tag, or the mailing list.',
      Icons.campaign_outlined, const Color(0xFFEC4899), (c) => _push(c, const CampaignsScreen())),
  _Item('Marketing', 'Mailing list', 'Email signups from the website. Not in the pipeline.', Icons.mail_outline_rounded,
      const Color(0xFFEC4899), (c) => _push(c, const MailingListScreen())),
  _Item('Data', 'Import customers', 'From a QuoteIQ, Jobber or spreadsheet CSV. Duplicates are skipped.',
      Icons.upload_file_outlined, const Color(0xFF64748B), (c) async {
    final m = ScaffoldMessenger.of(c);
    final r = await importCustomers();
    if (r != null) snack(m, 'Added ${r.$1}, skipped ${r.$2} already here.');
  }),
  _Item('Data', 'Connections & API', "API keys and webhooks for Zapier, Make or a partner's software.",
      Icons.hub_outlined, const Color(0xFF64748B), (c) => _push(c, const ConnectionsScreen())),
  _Item('Data', 'Export customers', 'Everyone, as a CSV file.', Icons.download_outlined, const Color(0xFF64748B),
      (c) => exportCustomers(crm.all)),
  const _Item('Data', 'Lighter old photos', 'Owner: shrink photos uploaded before uploads were made light, so they load fast.',
      Icons.photo_size_select_large_outlined, Color(0xFF64748B), shrinkOldPhotos),
];

/// For the app-wide search: the settings cards this person can open.
List<(String, String, IconData, Future<void> Function(BuildContext))> settingsForSearch() => _items
    .where((i) => (team.runsCrm || !i.managers) && (i.managers || sales.allowed || i.title.startsWith('Team')))
    .map((i) => (i.title, '${i.section} · ${i.sub}', i.icon, i.open))
    .toList();

/// Every business setting on one page, grouped, with a search box. Like
/// QuoteIQ's All Settings.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String q = '';

  @override
  Widget build(BuildContext context) {
    final shown = _items
        .where((i) => (team.runsCrm || !i.managers) && (i.managers || sales.allowed || i.title.startsWith('Team')))
        .where((i) => q.isEmpty || '${i.section} ${i.title} ${i.sub}'.toLowerCase().contains(q.toLowerCase()))
        .toList();
    final sections = <String>{for (final i in shown) i.section}.toList();
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Column(children: [
          const PageBar('Business Settings'),
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              final cols = box.maxWidth >= 760 ? 2 : 1;
              final w = ((box.maxWidth.clamp(0, 900) - 32 - 12 * (cols - 1)) / cols).toDouble();
              return ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 40), children: [
                SearchField(
                  onChanged: (v) => setState(() => q = v.trim()),
                  decoration: const InputDecoration(hintText: 'Search settings'),
                ),
                for (final s in sections) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 22, bottom: 8),
                    child: Text(s.toUpperCase(),
                        style: const TextStyle(fontSize: 12, letterSpacing: 1, fontWeight: FontWeight.w700, color: C.muted)),
                  ),
                  Wrap(spacing: 12, runSpacing: 12, children: [
                    for (final i in shown.where((i) => i.section == s)) SizedBox(width: w, child: _card(i)),
                  ]),
                ],
                if (shown.isEmpty) const EmptyState('No setting matches.'),
              ]);
            }),
          ),
        ]),
      ),
    );
  }

  Widget _card(_Item i) => InkWell(
        onTap: () => i.open(context),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(14)),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(color: i.tint.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(9)),
              child: Icon(i.icon, size: 19, color: i.tint),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(i.title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(i.sub, style: const TextStyle(fontSize: 13, color: C.ink2)),
              ]),
            ),
          ]),
        ),
      );
}

/// The company's logo and name (on orgs/{org}). The owner edits; managers see.
class CompanyProfileScreen extends StatefulWidget {
  const CompanyProfileScreen({super.key});
  @override
  State<CompanyProfileScreen> createState() => _CompanyProfileScreenState();
}

class _CompanyProfileScreenState extends State<CompanyProfileScreen> {
  late final nameC = TextEditingController(text: team.orgName ?? '');
  late String logo = team.logoUrl;
  late String primary = team.brandPrimary, secondary = team.brandSecondary, accent = team.brandAccent;
  bool busy = false;

  @override
  void dispose() {
    nameC.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final m = ScaffoldMessenger.of(context);
    setState(() => busy = true);
    try {
      final url = await uploadLogo();
      if (url.isNotEmpty && mounted) setState(() => logo = url);
    } catch (e) {
      snack(m, '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _save() async {
    final m = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    setState(() => busy = true);
    final old = team.logoUrl;
    final err = await team.saveCompany(
        name: nameC.text, logo: logo, primary: primary, secondary: secondary, accent: accent);
    if (!mounted) return;
    setState(() => busy = false);
    snack(m, err ?? 'Saved.');
    if (err != null) return;
    if (old.isNotEmpty && old != logo) deleteQuotePhoto(old);
    nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final owner = team.isOwner;
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Column(children: [
          PageBar('Company Profile',
              action: owner
                  ? TextButton(
                      onPressed: busy ? null : _save,
                      child: const Text('Save', style: TextStyle(fontSize: 18, color: C.blue)),
                    )
                  : null),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(padding: const EdgeInsets.fromLTRB(18, 0, 18, 40), children: [
                  const FieldLabel('Logo'),
                  Row(children: [
                    CompanyLogo(url: logo, name: nameC.text, size: 96),
                    const SizedBox(width: 16),
                    if (owner)
                      Expanded(
                        child: Wrap(spacing: 8, runSpacing: 8, children: [
                          OutlinedButton.icon(
                            onPressed: busy ? null : _pick,
                            icon: const Icon(Icons.upload_rounded),
                            label: Text(logo.isEmpty ? 'Upload logo' : 'Change logo'),
                          ),
                          if (logo.isNotEmpty)
                            TextButton(
                              onPressed: busy ? null : () => setState(() => logo = ''),
                              child: const Text('Remove', style: TextStyle(color: C.red)),
                            ),
                        ]),
                      ),
                  ]),
                  const SizedBox(height: 6),
                  const Text(
                    'A square image works best (PNG with a clear background is fine). It shows in the sidebar, '
                    'at the top of customer quotes, invoices and their portal, and in emails.',
                    style: TextStyle(fontSize: 13, color: C.muted),
                  ),
                  const FieldLabel('Company name'),
                  TextField(controller: nameC, enabled: owner, maxLength: 80, onChanged: (_) => setState(() {})),
                  const SizedBox(height: 8),
                  Row(children: [
                    const Expanded(
                      child: Text('Brand colors', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                    ),
                    if (owner)
                      TextButton(
                        onPressed: () => setState(() {
                          primary = '#0F0F11';
                          secondary = '#F4EEDF';
                          accent = '#D4A43A';
                        }),
                        child: const Text('Use the default colors'),
                      ),
                  ]),
                  const Text('Customer quotes, invoices, their portal and emails are built from these.',
                      style: TextStyle(fontSize: 13, color: C.muted)),
                  const SizedBox(height: 10),
                  BrandColorField('Primary', 'Header band and headings', primary, brandDefaults.$1,
                      enabled: owner, onChanged: (v) => setState(() => primary = v)),
                  BrandColorField('Secondary', 'Soft background behind table headings and totals', secondary,
                      brandDefaults.$2, enabled: owner, onChanged: (v) => setState(() => secondary = v)),
                  BrandColorField('Accent', 'Pay and Approve buttons, links, amount due', accent, brandDefaults.$3,
                      enabled: owner, onChanged: (v) => setState(() => accent = v)),
                  const SizedBox(height: 14),
                  BrandPreview(
                    name: nameC.text,
                    logo: logo,
                    primary: hexColor(primary, brandDefaults.$1),
                    secondary: hexColor(secondary, brandDefaults.$2),
                    accent: hexColor(accent, brandDefaults.$3),
                  ),
                  if (!owner)
                    const Text('Only the owner can change these.', style: TextStyle(fontSize: 13, color: C.muted)),
                  if (owner) ...[
                    const SizedBox(height: 18),
                    PrimaryButton(busy ? 'Saving…' : 'Save', onTap: busy ? null : _save),
                  ],
                ]),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Card fee, invoice and quote defaults (orgs/{org}/settings/sales).
class SalesSettingsScreen extends StatefulWidget {
  const SalesSettingsScreen({super.key});
  @override
  State<SalesSettingsScreen> createState() => _SalesSettingsScreenState();
}

class _SalesSettingsScreenState extends State<SalesSettingsScreen> {
  late final s = SalesSettings.fromJson(sales.settings.toJson());
  late final feeC = TextEditingController(text: s.cardFeePct == 0 ? '' : '${s.cardFeePct}');
  late final dueC = TextEditingController(text: '${s.invoiceDueDays}');
  late final validC = TextEditingController(text: '${s.quoteValidDays}');
  late final depC = TextEditingController(text: '${s.depositPct}');
  late final taxC = TextEditingController(text: s.taxPct == 0 ? '' : '${s.taxPct}');
  late final noteC = TextEditingController(text: s.invoiceNote);
  late final venmoC = TextEditingController(text: s.venmo);
  bool busy = false;

  @override
  void dispose() {
    for (final c in [feeC, dueC, validC, depC, taxC, noteC, venmoC]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final m = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final fee = double.tryParse(feeC.text.trim()) ?? 0;
    if (fee < 0 || fee > 3) {
      snack(m, 'Card fee must be between 0 and 3%. Card networks do not allow more.');
      return;
    }
    s
      ..cardFeePct = fee
      ..invoiceDueDays = (int.tryParse(dueC.text.trim()) ?? 7).clamp(0, 120)
      ..quoteValidDays = (int.tryParse(validC.text.trim()) ?? 30).clamp(1, 365)
      ..depositPct = (int.tryParse(depC.text.trim()) ?? 50).clamp(0, 100)
      ..taxPct = (double.tryParse(taxC.text.trim()) ?? 0).clamp(0, 20)
      ..invoiceNote = noteC.text.trim()
      ..venmo = venmoC.text.trim().replaceAll('@', '').replaceAll(' ', '');
    if (s.venmo.isNotEmpty && !RegExp(r'^[A-Za-z0-9_-]{2,30}$').hasMatch(s.venmo)) {
      snack(m, 'That Venmo username is not right. Letters, numbers, - and _ only.');
      return;
    }
    setState(() => busy = true);
    final err = await sales.saveSettings(s);
    if (!mounted) return;
    setState(() => busy = false);
    snack(m, err ?? 'Saved.');
    if (err == null) nav.pop();
  }

  Widget _num(String label, TextEditingController c, {String suffix = ''}) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          FieldLabel(label),
          TextField(
            controller: c,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(suffixText: suffix),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Column(children: [
            PageBar('Payments & Defaults',
                action: TextButton(
                  onPressed: busy ? null : _save,
                  child: const Text('Save', style: TextStyle(fontSize: 18, color: C.blue)),
                )),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: ListView(padding: const EdgeInsets.fromLTRB(18, 0, 18, 40), children: [
                    const Text('Payments', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                    Row(children: [
                      _num('Card convenience fee', feeC, suffix: '%'),
                      const SizedBox(width: 12),
                      _num('Invoices due after', dueC, suffix: 'days'),
                    ]),
                    const SizedBox(height: 6),
                    const Text(
                      'Added on top when a customer pays an invoice by card, and shown to them before they pay. '
                      'Max 3%. Check, cash and Venmo pay no fee. Leave empty for no fee.',
                      style: TextStyle(fontSize: 13, color: C.muted),
                    ),
                    const FieldLabel('Venmo username'),
                    TextField(
                      controller: venmoC,
                      autocorrect: false,
                      decoration: const InputDecoration(prefixText: '@', hintText: 'your-company'),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Invoices offer Pay with Venmo, with the amount and invoice number filled in. '
                      'Record it on the invoice when it comes in (Record payment, Venmo). Leave empty to hide it.',
                      style: TextStyle(fontSize: 13, color: C.muted),
                    ),
                    const FieldLabel('Invoice footer'),
                    TextField(
                      controller: noteC,
                      minLines: 2,
                      maxLines: 6,
                      decoration: const InputDecoration(hintText: 'e.g. Make checks payable to Your Company.'),
                    ),
                    const SizedBox(height: 24),
                    const Text('Quote defaults', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                    Row(children: [
                      _num('Deposit', depC, suffix: '%'),
                      const SizedBox(width: 12),
                      _num('Sales tax', taxC, suffix: '%'),
                      const SizedBox(width: 12),
                      _num('Valid for', validC, suffix: 'days'),
                    ]),
                    const SizedBox(height: 6),
                    const Text('New quotes start with these. Each quote can still change them.',
                        style: TextStyle(fontSize: 13, color: C.muted)),
                    const SizedBox(height: 24),
                    PrimaryButton(busy ? 'Saving…' : 'Save', onTap: busy ? null : _save),
                  ]),
                ),
              ),
            ),
          ]),
        ),
      );
}

/// Saved quote templates. Made from a quote ("Save as template"); used on New Quote.
class TemplatesScreen extends StatelessWidget {
  const TemplatesScreen({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: ListenableBuilder(
            listenable: sales,
            builder: (context, _) {
              final list = sales.templateList;
              return Column(children: [
                const PageBar('Quote Templates'),
                Expanded(
                  child: list.isEmpty
                      ? ListView(children: const [
                          EmptyState('No templates yet.\nBuild a quote, then tap "Save as template"\nat the bottom.'),
                        ])
                      : ListView.separated(
                          itemCount: list.length,
                          separatorBuilder: (_, __) => const Divider(height: 1, color: C.line),
                          itemBuilder: (_, i) {
                            final t = list[i];
                            return ListTile(
                              title: Text(t.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: Text([for (final o in t.options) o.name].join(' · ')),
                              trailing: IconButton(
                                tooltip: 'Delete',
                                icon: const Icon(Icons.delete_outline_rounded, color: C.red),
                                onPressed: () => sales.deleteTemplate(t),
                              ),
                            );
                          },
                        ),
                ),
              ]);
            },
          ),
        ),
      );
}
