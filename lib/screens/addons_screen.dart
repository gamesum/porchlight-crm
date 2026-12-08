import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../crm/customer_screen.dart' show PageBar;
import '../theme.dart';

/// Where people get the paid add-ons. SETUP: point it at your own page if
/// you sell add-ons of your own; keep the Porchlight one otherwise.
const addonsUrl = 'https://github.com/gamesum/porchlight-crm#add-ons';

/// The paid add-ons this copy doesn't include, and where to get them.
const addons = <(IconData, String, String)>[
  (Icons.account_balance_outlined, 'Books',
      'Bookkeeping built in: bank feeds, expenses, receipts, profit and loss, owner draws.'),
  (Icons.map_outlined, 'Door knocking',
      'Territories on a map, house-by-house knock results, and leads booked at the door.'),
  (Icons.engineering_outlined, 'Crew',
      'Install scheduling, routes, a time clock, timesheets and crew pay.'),
  (Icons.inventory_2_outlined, 'Inventory',
      'Stock in the shop and on each truck, tools, counts, orders and materials per job.'),
  (Icons.school_outlined, 'Training',
      'Courses and videos for new hires, with progress for each person.'),
  (Icons.draw_outlined, 'E-sign',
      'Agreements your customers sign online, filled in from the quote.'),
];

class AddonsScreen extends StatelessWidget {
  const AddonsScreen({super.key});

  Future<void> _open() => launchUrl(Uri.parse(addonsUrl), mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Column(children: [
            const PageBar('Add-ons'),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 40), children: [
                const Text('Porchlight is free. These sections are paid add-ons, each a one-time unlock.',
                    style: TextStyle(fontSize: 15, color: C.ink2, height: 1.4)),
                const SizedBox(height: 16),
                for (final (icon, name, what) in addons)
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(border: Border.all(color: C.line), borderRadius: BorderRadius.circular(12)),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Icon(icon, color: C.blue, size: 26),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: C.ink)),
                          const SizedBox(height: 3),
                          Text(what, style: const TextStyle(fontSize: 13.5, color: C.ink2, height: 1.35)),
                        ]),
                      ),
                      const Icon(Icons.lock_outline_rounded, size: 18, color: C.muted),
                    ]),
                  ),
                const SizedBox(height: 8),
                PrimaryButton('Get add-ons', onTap: _open),
                const SizedBox(height: 10),
                const Text('Opens where to buy them and how they install.',
                    textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: C.muted)),
              ]),
            ),
          ]),
        ),
      );
}
