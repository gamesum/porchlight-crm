# Porchlight

A free, open-source CRM for small service businesses: the people who quote a
job, book it and do the work. Phone app (Android, iOS) and web app, on your
own Firebase project.

Built by Shane Ward and given away. Use it, change it, run your business on
it, build a business on it. Keep the credit (see [NOTICE](NOTICE)).

## What's in it

- **Customers and pipeline**: leads to closed, with stages, follow-ups,
  tags, notes, photos and a timeline of everything that happened
- **Quotes and invoices**: a price list, line items, customer links to view,
  approve and pay (Stripe), deposits, reminders
- **Calendar**: appointments, open times to book into, the whole company's
  schedule
- **Inbox**: texts (Twilio) and email with customers, in one place
- **Automations**: follow-ups, reminders and review requests that send on
  their own, inside business hours, with opt-out handled
- **Team**: roles, invites, team chat, reports and analytics
- **Ask Claude**: an optional assistant that reads your schedule and
  customers (bring your own Anthropic key)
- **API and webhooks**: for Zapier, Make or your own software

## Run it yourself

Everything here is free. You need a Firebase project (the Blaze plan, for
Cloud Functions) and Flutter. Step by step: [SETUP.md](SETUP.md).

Texting, payments, email, maps and Claude each use an outside service you
sign up for yourself. [SERVICES.md](SERVICES.md) says what each one does,
how to get it, what it costs and how long it takes, so you can turn on only
what you need.

## Or use the hosted app

Don't want to run servers? The Porchlight app on Google Play and the App
Store is built on this code, plus paid add-ons. Sign up and start a
company: the core is free, with a small ad.
Extra sections (Books, door knocking, crews and time clock, inventory,
training, e-signed agreements) are a one-time unlock each. Texting, calling
and AI are pay as you go, at cost.

## Add-ons

Books, door knocking, crews and time clock, inventory, training and
e-signed agreements are paid add-ons, not in this repository. Each is a
one-time unlock in the Porchlight app on Google Play and the App Store.
The app's Add-ons page (Business settings, or the side menu) links here.

Running your own copy and want an add-on? Open an issue titled
"Add-ons for self-hosting" and we'll tell you when they're available.

## How it's built

- `lib/`: the Flutter app (phone and web)
- `functions/`: Cloud Functions (Node 22): notifications, texts, email,
  payments, the API
- `firestore.rules`, `storage.rules`: who can read and write what. Every
  write that moves money goes through a function, never the app.
- `hosting/`: public pages (quote and invoice links, legal pages)
- `test/`, `rules-test/`, `functions/smoke-*.mjs`: tests. `flutter test`;
  the rules and smoke tests run on the Firebase emulators
  (`tool/emulators/README.md`).

## Your responsibilities

Running your own copy makes you the company sending the texts, emails and
charges. Porchlight's authors give no legal advice. Before you go live:

- **Texts and calls**: get consent first, register your number (A2P 10DLC or
  toll-free verification), honor STOP. Porchlight keeps consent records and
  only texts 8 AM to 6 PM, Monday to Saturday, but the law is yours to follow
  (TCPA and state rules).
- **Email**: CAN-SPAM. Marketing email needs your address and an unsubscribe
  link; Porchlight adds both.
- **Sales at the customer's home**: the FTC Cooling-Off Rule and your state's
  rule. Mark those quotes as home sales; check the notice fits your state.
- **Payments**: Stripe handles card data, so card numbers never reach your
  server. Keep it that way.
- **Privacy**: publish your own privacy policy and terms. Templates are in
  `assets/legal/`; have a lawyer review them.

Security problems: see [SECURITY.md](SECURITY.md).

## License

[AGPL-3.0](LICENSE), with the additional terms in [NOTICE](NOTICE): keep the
credit, and don't use the Porchlight name or logo for your own version
([TRADEMARKS.md](TRADEMARKS.md)). If you run a changed copy for other people,
share your changes, under the same license.
