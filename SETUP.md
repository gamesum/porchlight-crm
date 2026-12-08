# Run Porchlight on your own Firebase

About an hour the first time. You need: Flutter (stable), Node 22, the
Firebase CLI (`npm i -g firebase-tools`) and a Google account.

This gets the core running. For texting, payments, email, maps and Claude,
see [SERVICES.md](SERVICES.md): each one is optional, and it lists what to
sign up for, what it costs and how long it takes. Start Twilio's carrier
registration on day one if you'll text customers: it takes 1 to 3 weeks.

## 1. Make a Firebase project

1. In the [Firebase console](https://console.firebase.google.com), create a
   project. Note its project ID (e.g. `acme-crm`).
2. Upgrade it to the **Blaze** plan (Cloud Functions need it; a small company
   stays inside the free allowance most months).
3. Turn on:
   - **Authentication**: Email/Password, and Google if you want it
   - **Firestore** (production mode)
   - **Storage**
   - **Hosting**

## 2. Point the code at it

```
./tool/setup.sh acme-crm
dart pub global activate flutterfire_cli
flutterfire configure --project acme-crm
```

`setup.sh` puts your project ID where the code has `your-project-id`.
`flutterfire configure` writes `lib/firebase_options.dart` and the Android
and iOS config files.

If you will publish to the app stores, change the app ID `org.porchlight.app`
to your own (`android/app/build.gradle.kts`, the Kotlin folder under
`android/app/src/main/kotlin/`, and the bundle ID in Xcode), and give the
app your own name and icon ([TRADEMARKS.md](TRADEMARKS.md)).

For iOS, pick your own Apple team in Xcode (Runner → Signing & Capabilities).

Android Google sign-in needs your app's SHA-1 in the Firebase console
(Project settings → your Android app → Add fingerprint). Get it with
`cd android && ./gradlew signingReport`.

App Check (optional, recommended once you're live): register the web app
with reCAPTCHA Enterprise in the Firebase console (App Check), put the site
key in `appCheckSiteKey` in `lib/app_config.dart`, and register Play
Integrity for Android. Turn on enforcement only after it shows verified
requests.

## 3. Google Maps

In Google Cloud (same project), enable **Maps SDK for Android**, **Maps SDK
for iOS**, **Maps JavaScript API** and **Places API**, and make a key for
each platform:

- Android: `android/local.properties` → `MAPS_API_KEY=...`
  (see `android/local.properties.example`)
- iOS: copy `ios/Flutter/Secrets.xcconfig.example` to
  `ios/Flutter/Secrets.xcconfig` and paste the key
- Web: put the key in `web/maps.key` (one line, not committed)

## 4. Deploy the server

```
cd functions && npm ci && cd ..
firebase deploy --only firestore,storage,functions
```

Optional secrets (each feature stays off until you add it):

| Feature | How |
|---|---|
| Ask Claude | `firebase functions:secrets:set ANTHROPIC_API_KEY` |
| Card and bank payments | Firestore doc `private/stripe`: `{ secret: "sk_live_..." }`. The webhook sets itself up on first use. |
| Texts and calls | In the app: Business settings → Address & links → Texting, with your Twilio account SID, token and number |
| Email | Firestore doc `private/email`: `{ user, pass, secret, from }`. `pass` is a Google app password; `secret` is any long random string (it signs unsubscribe links). |

Your time zone: create `functions/.env` with `COMPANY_TZ=America/Chicago`
(any IANA name) before you deploy. Without it, times are Mountain.
Add `COMPANY_STATE=IL` (your two-letter state) on its own line: it fills in
addresses typed without a state.

**The first functions deploy asks for `ANTHROPIC_API_KEY`.** Not using Ask
Claude yet? Set it to `none` (`firebase functions:secrets:set ANTHROPIC_API_KEY`,
then type `none`). Ask Claude won't work until you put a real key there.

In the app, under Business settings → Address & links, fill in **Office phone** (the
line customers call) and **Company mailing address**. They go at the bottom
of emails, in texts from the company number, and in `{office}` in
follow-ups, and calls to the company number ring the office phone.

Documents under `private/` are server-only: the rules let no app read them.
Add them in the Firebase console (Firestore → Start collection `private`).
One Firebase project serves one company's Stripe, email and Twilio.

## 5. Legal pages

Edit `assets/legal/*.md` (they are templates: put in your company name,
address and contact, and have a lawyer read them), and the names at the top
of `lib/legal.dart`. Then:

```
dart run tool/build_legal.dart
```

## 6. Build and run

```
flutter pub get
flutter run                          # phone
MSYS_NO_PATHCONV=1 bash tool/build_web.sh && firebase deploy --only hosting   # web, at /app/
```

Sign up in the app and start your company: the first person is the owner.
Invite the team from Account → Team.

## Tests

```
flutter test
cd rules-test && npm ci && npm test     # needs Java 11+ for the emulators
```

## Keep the credit

The Account screen shows "Built on Porchlight by Shane Ward". Keep it (see
[NOTICE](NOTICE)).
