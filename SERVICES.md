# Outside services: what each one does and how to get it

Porchlight runs on Firebase. Everything else is optional: each feature
below stays off, quietly, until you add its key. You can launch with only
Firebase and add the rest as you need them.

The code for each service starts with a `SETUP:` comment that says the same
thing in short, so you can find it from either side. Search the code for
`SETUP:` to see them all.

Times are hands-on time, plus any waiting on the provider's approval.
Prices are rough, in US dollars, and change: check the provider's page.

| Service | What it runs in Porchlight | Needed? | Your time | Waiting |
|---|---|---|---|---|
| [Firebase](#firebase) | Everything: sign-in, data, server, files, web app | Yes | 30 min | none |
| [Google Maps](#google-maps) | Maps, address autocomplete, drive times | Strongly suggested | 20 min | none |
| [Email](#email) | Quotes, invoices, follow-ups, mailing list, Inbox | Strongly suggested | 15 min | none |
| [Stripe](#stripe) | Card and bank payments on invoices | If you take payments online | 30 min | 1 to 3 business days |
| [Twilio](#twilio) | Texts, two-way texting, calls in and out | If you text customers | 45 min | 1 to 3 weeks (carrier approval) |
| [Anthropic (Claude)](#anthropic-claude) | Ask Claude in the app, the Claude connector | Optional | 10 min | none |
| [Website lead form](#website-lead-form) | Leads from your own website land in Porchlight | Optional | 30 to 60 min | none |
| [Meta Conversions API](#meta-conversions-api) | Tells Meta which ad leads booked, quoted, bought | Optional | 30 min | none |
| [API keys and webhooks](#api-keys-and-webhooks) | Zapier, Make, your own software | Optional | 10 min | none |
| [Calendar feed](#calendar-feed) | Your Porchlight schedule in Google or Apple Calendar | Built in | 2 min | none |
| [HighLevel](#highlevel) | Two-way sync if you also use HighLevel | Only HighLevel users | 15 min | none |
| [GIPHY](#giphy) | GIFs in team chat | Optional | 10 min | none |
| [Weather](#weather) | The weather on Home | Built in | 1 min | none |

---

## Firebase

**What it does.** Sign-in (email and Google), the database (Firestore),
the server code (Cloud Functions in `functions/`), photos and files
(Storage), and the web app (Hosting, at `/app/`).

**What you need.** A Google account and a Firebase project on the **Blaze**
(pay as you go) plan. Cloud Functions require Blaze.

**How to get it.** Follow [SETUP.md](SETUP.md) steps 1, 2, 4 and 6: create
the project, run `./tool/setup.sh <project-id>` and `flutterfire configure`,
then deploy.

For Google sign-in on iPhone, also put your iOS client ID in
`ios/Runner/Info.plist`: `GIDClientID`, and the reversed ID under
`CFBundleURLSchemes`. `flutterfire configure` puts both in
`ios/Runner/GoogleService-Info.plist` (`CLIENT_ID` and `REVERSED_CLIENT_ID`).

**Time.** About 30 minutes, then a few minutes per deploy.

**Cost.** A company of a few people usually stays inside the free monthly
allowance. Set a budget alert in Google Cloud Billing anyway (2 minutes).

**Where in the code.** `firebase.json`, `firestore.rules`, `storage.rules`,
`functions/index.js`, `lib/firebase_options.dart`.

---

## Google Maps

**What it does.** The customer map, the map on Home, address
autocomplete when you type a customer's address, pins, and measuring a
roofline on the satellite view.

**What you need.** Keys from Google Cloud, in the same project as Firebase.

**How to get it.**
1. [Google Cloud console](https://console.cloud.google.com) → your project →
   APIs & Services → Library. Enable **Maps SDK for Android**, **Maps SDK
   for iOS**, **Maps JavaScript API** and **Places API (New)**.
2. APIs & Services → Credentials → Create credentials → API key. Make one
   per platform and restrict each: Android apps (your package name and
   SHA-1), iOS apps (your bundle ID), websites (your domain).
3. Put them in:
   - Android: `android/local.properties` → `MAPS_API_KEY=...`
   - iOS: `ios/Flutter/Secrets.xcconfig` (copy the `.example` file)
   - Web: `web/maps.key`, one line. `tool/build_web.sh` puts it in the page.

None of these files are committed.

**Time.** 20 minutes.

**Cost.** Google gives a free monthly amount for each Maps product, and a
small company stays well under it. A billing account is still required.

**Where in the code.** `lib/places.dart` (autocomplete),
`lib/crm/measure_screen.dart`, `lib/screens/dash_widgets.dart`, and the
map screens. Set your service area's center in `lib/legal.dart`
(`homeLat`, `homeLng`): maps open there before you have customers, and the
weather on Home is for that spot.

---

## Email

**What it does.** Sends quotes, invoices, receipts, follow-ups, the mailing
list and team notices from your own address. With inbox sync on, customer
replies show up in Porchlight's Inbox under the right customer.

**What you need.** A Google Workspace or Gmail address, with 2-Step
Verification turned on, and an **app password** for it. Other providers
work if they offer SMTP and IMAP with a password.

**How to get it.**
1. On the Google account: Security → 2-Step Verification → turn it on.
2. Security → App passwords → create one named "Porchlight". Copy the
   16 letters.
3. Firebase console → Firestore → collection `private`, document `email`:
   ```
   user:   you@yourcompany.com
   pass:   the 16-letter app password
   from:   "Your Company <you@yourcompany.com>"
   secret: any long random string (signs unsubscribe links)
   ```
4. In the app: Business settings → **Address & links**. Add your **mailing address**
   (the law requires it on marketing email) and your **Office phone**.

**Time.** 15 minutes.

**Cost.** Free with Gmail. Google Workspace is about $7 per user a month.
Gmail sends about 500 emails a day and Workspace about 2,000, which is
plenty unless your mailing list is bigger than that.

**Where in the code.** `functions/index.js`, sections `email` (sending) and
`email inbox` (sync over IMAP, every few minutes).

---

## Stripe

**What it does.** A "Pay now" button on invoices and deposits: card, and US
bank (ACH). Payments are marked paid on their own, and the card fee setting
(if you pass the fee on) is added at checkout.

**What you need.** A Stripe account, activated for live payments, and its
secret key.

**How to get it.**
1. Sign up at [stripe.com](https://stripe.com) and fill in the business
   details: legal name, EIN or SSN, bank account for payouts.
2. To take bank payments: Settings → Payment methods → turn on **ACH Direct
   Debit**.
3. Developers → API keys → reveal the **Secret key** (`sk_live_...`).
4. Firestore → `private/stripe`: `{ secret: "sk_live_..." }`

The webhook (how Stripe tells Porchlight a payment went through) sets
itself up the first time someone pays. You don't need to create it.

**Time.** 30 minutes to fill in the forms. Stripe usually activates the
account in 1 to 3 business days. Test with `sk_test_...` first if you like.

**Cost.** No monthly fee. Cards are about 2.9% + 30¢; ACH about 0.8%,
capped at $5.

**Where in the code.** `functions/index.js`, section `card payments`.

---

## Twilio

**What it does.**
- Texts from your company number: appointment confirmations, "on our
  way", the lead form text, missed-call texts.
- Two-way texting in the Inbox.
- Calls in: they ring your office phone, and a missed call gets a text back.
- Calls out from the app, with call history.

Without Twilio, texts open on the rep's own phone instead, which is fine to
start with.

**What you need.** A Twilio account, a phone number, and **carrier
registration**. US carriers block business texts from numbers that aren't
registered.

**How to get it.**
1. Sign up at [twilio.com](https://www.twilio.com) and upgrade from trial
   (add a card).
2. Buy a number (Phone Numbers → Buy a number). Pick one of these:
   - **Toll-free** (8XX): one form, **toll-free verification**. The easiest
     route for a small company.
   - **Local** (10DLC): register a **brand** and a **campaign** under
     Messaging → Regulatory compliance (A2P 10DLC). Sole proprietors have
     a simpler version.
3. For either form you'll describe your texts and show how people opt in.
   Porchlight's website checkbox consent and the SMS terms page
   (`assets/legal/sms.md`, served at `/sms`) are built for this: publish
   them before you apply.
4. In the app: Business settings → **Address & links** → Texting → Connect texting. Enter the
   Account SID (`AC...`), Auth Token and the number. Porchlight checks them
   with Twilio and points the number's texts and calls at your server on
   its own.
5. Set your **Office phone** on the same screen: incoming calls ring it.

**Time.** 45 minutes of forms. Carriers take **1 to 3 weeks** to approve,
and a rejection means fixing the wording and waiting again. Start this
first.

**Cost.** A number is about $1 to $2 a month. Texts are about 1¢ per
segment plus carrier fees, and calls about 1 to 2¢ a minute. 10DLC
registration adds a few dollars once and a few dollars a month.

**Rules Porchlight enforces for you.**
- Texts go out only during business hours.
- Only to people who ticked the website consent box.
- Never marketing.
- "Reply STOP to opt out." on the first text.

These live in `functions/index.js`, section `the text filter`: read it
before you loosen anything.

**Where in the code.** `functions/index.js`, sections `texts`,
`text consent`, `the text filter`, `two-way texts`, `calls out`.

---

## Anthropic (Claude)

**What it does.** **Ask Claude** in the app: questions about your
customers and schedule, drafting messages, reading a photo. Also the
**Claude connector**, which lets someone use Porchlight from Claude
itself, as themselves.

**What you need.** An Anthropic API key.

**How to get it.**
1. [console.anthropic.com](https://console.anthropic.com) → sign up → Plans
   & Billing → add a card and some prepaid credit.
2. API keys → Create key.
3. `firebase functions:secrets:set ANTHROPIC_API_KEY`, paste it, then
   redeploy functions.

**Time.** 10 minutes.

**Cost.** Pay per use. Each person has a daily cap, and so does the whole
company (`functions/shared.js`), so a busy week can't run up a surprise
bill. Set a monthly limit in the Anthropic console too.

**Before people use it.** Each person agrees once in the app, because their
questions and customer details are sent to Anthropic (`lib/ai_consent.dart`).

**Where in the code.** `functions/assistant.js`, `functions/mcp.js`, and in
`functions/index.js` the section `Claude (MCP)`. The instructions Claude
gets are `SYSTEM`, near the top of `assistant.js`, and `instructions` in
`mcp.js`: put your trade and service area in both.

---

## Website lead form

**What it does.** When someone fills in the quote form on your website,
they become a lead in Porchlight within seconds. The owner gets a push,
and the lead follow-up starts (if it's on). Ad clicks (Facebook, Google)
are kept with the lead.

**What you need.** Your own website with a form you can send to an address
(any site builder that does webhooks, Zapier, or a few lines of code).

**How to get it.**
1. Make a long random key (40+ letters and numbers).
2. Firestore → `private/webLeads`: `{ key: "<that key>", org: "<your company id>" }`.
   Your company ID is the document ID under `orgs/` in Firestore.
3. Have the form POST JSON to
   `https://us-central1-<project-id>.cloudfunctions.net/webLead`, with the
   header `x-lead-key: <that key>`. The body:
   ```json
   { "id": "unique-form-id", "name": "Jane Public", "phone": "8015551212",
     "email": "jane@x.com", "street": "", "city": "", "state": "", "zip": "",
     "message": "", "source": "quote-form",
     "smsConsent": true, "consentText": "the exact checkbox wording",
     "fbclid": "", "fbp": "", "gclid": "", "utmSource": "", "utmCampaign": "",
     "submittedAt": 1760000000000 }
   ```
   `smsConsent` must be what the person actually ticked, and
   `consentText` the exact wording beside the box. That record is what
   lets Porchlight text them.
4. The wording must start with `Text me about my quote and appointments.`
   (then add your own: who texts, how often, rates, STOP and HELP). To
   start it differently, put `WEB_CONSENT_PREFIX=Your first sentence.` in
   `functions/.env` and deploy. Leads whose wording doesn't match are
   emailed, never texted.
5. Send the form to `webLead` from your **server**, never from the
   browser: the key in a web page is public, and anyone could then make
   Porchlight text any number.

**Time.** 30 to 60 minutes, depending on your site.

**Cost.** Free.

**Where in the code.** `functions/index.js`, section `website leads`.
`functions/smoke-weblead.mjs` shows a complete example.

---

## Meta Conversions API

**What it does.** When a lead from a Facebook or Instagram ad books,
gets a quote, buys or is installed, Porchlight tells Meta, so your ads find
more people like the ones who actually buy. Contact details are hashed
before they leave, and phone numbers are never sent. Tag a customer
"No ads" to leave them out.

**What you need.** A Meta Business account, a dataset (pixel), and a
Conversions API access token.

**How to get it.**
1. [Events Manager](https://business.facebook.com/events_manager) → Connect
   data → Web → create or pick a dataset. Copy its ID.
2. In the dataset: Settings → Conversions API → Generate access token.
3. Firestore → `private/meta`:
   `{ pixelId: "<dataset id>", accessToken: "<token>", enabled: true }`.
   Add `testEventCode` while you check it in Events Manager's Test events
   tab, then remove it.

**Time.** 30 minutes.

**Cost.** Free.

**Where in the code.** `functions/index.js`, section `Meta Conversions API`.

---

## API keys and webhooks

**What it does.** Lets other software read and add customers and get told
when things happen (new lead, quote approved, paid, inventory low...). It
works with Zapier, Make, n8n or your own code.

**How to get it.** In the app: Business settings → **Connections & API**. Make an
API key (shown once) or add a webhook URL. The full reference is served
at `/api-docs.html` on your Hosting site.

**Time.** 10 minutes. **Cost.** Free.

**Where in the code.** `functions/index.js`, section `API and webhooks`.

---

## Calendar feed

**What it does.** Each person's Porchlight schedule (appointments,
installs, their follow-ups) shows up in Google Calendar or Apple Calendar,
read-only. Google refreshes it every few hours.

**How to get it.** In the app: Calendar → the Google Calendar button → Add to
Google Calendar.
There's no outside account and nothing to set up.

**Where in the code.** `functions/index.js`, section `Calendar feed`;
`lib/screens/google_calendar.dart`.

---

## HighLevel

**What it does.** Only for companies that also run HighLevel (GoHighLevel):
it pulls their contacts and pipeline stages into Porchlight every night and
keeps them from double-texting the same lead. Skip it if you don't use
HighLevel.

**How to get it.**
1. In HighLevel: Settings → Private Integrations → create one with View
   Contacts and View Opportunities.
2. In Porchlight: Business settings → Connections & API → Connect HighLevel. Paste
   the token (`pit-...`) and your location ID.

**Time.** 15 minutes. **Cost.** Free (beyond HighLevel itself).

**Where in the code.** `functions/index.js`, sections `HighLevel` and
`HighLevel sync`.

---

## GIPHY

**What it does.** A GIF button in team chat.

**How to get it.** [developers.giphy.com](https://developers.giphy.com) →
Create an app → API → copy the key. Then Firestore → `private/giphy`:
`{ key: "<key>" }`.

**Time.** 10 minutes. **Cost.** Free.

**Where in the code.** `functions/index.js`, section `team chat`.

---

## Weather

**What it does.** Today's temperature on Home, from
[Open-Meteo](https://open-meteo.com). It needs no key and no account.

**How to set it.** Set `homeLat` and `homeLng` in `lib/legal.dart` to your
service area.

**Where in the code.** `lib/screens/dash_widgets.dart`.

---

## Your company's details

These aren't services, but each one takes a minute and they show up in
customers' messages:

| What | Where |
|---|---|
| Company name, logo, brand colors | In the app: Business settings |
| Office phone, mailing address | In the app: Business settings → Address & links |
| Time zone | `functions/.env`: `COMPANY_TZ=America/Chicago` (default Mountain) |
| Business hours for texts | `BUSINESS_HOURS` in `functions/index.js` (Mon to Sat, 8 to 6) |
| Support email and phone in the app | `lib/legal.dart` |
| Privacy, terms, SMS terms | `assets/legal/*.md`, then `dart run tool/build_legal.dart` |
