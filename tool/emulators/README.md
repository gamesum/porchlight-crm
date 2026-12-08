# Local test crew on the Firebase emulators

Runs Porchlight against emulators on this computer with a made-up company, so
crew levels (Trainee, Installer, Team Lead) can be tried without touching live
data. Nothing here reaches the real project.

1. Start the emulators from the repo root (needs Java; ports are in `firebase.json`):

   ```
   firebase emulators:start --only firestore,auth,storage --project your-project-id
   ```

2. Seed them (wipes the emulators first, so run it again for a clean start):

   ```
   node tool/emulators/seed.mjs
   ```

3. Run the app pointed at the emulators. Port 8080 is the Firestore emulator,
   so the web app uses 8085:

   ```
   flutter run -d web-server --web-port 8085 --dart-define=EMULATORS=true
   flutter run -d emulator-5554 --dart-define=EMULATORS=true      # Android emulator
   ```

   On a real phone on the same Wi-Fi, add `--dart-define=EMULATOR_HOST=<this computer's IP>`.

Sign in with one of the seeded accounts (`boss@`, `lead@`, `inst@`,
`trainee@porchlight.test`); the password is `PASSWORD` in `password.mjs`. These
accounts exist only in the emulator.

Not emulated: Cloud Functions. The "on our way" text, push notifications and
anything else a function does will fail or do nothing here.

## Inventory, toolboxes and counts

`node tool/emulators/seed-inventory.mjs` (after `seed.mjs`) adds made-up places, two
toolboxes, tools and items. Moving a toolbox, logging materials and counting go through
the `inventory` function, so also start the Functions emulator, pointed at the emulators
above:

```
FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 firebase emulators:start --only functions --project your-project-id
```

The Firestore emulator uses the `firestore.rules` of the folder it was started from.


## Testing on a copy of the real data

Instead of the made-up company, the emulators can hold a copy of the real one. The copy
is read once from the live project and kept on this computer; nothing is ever written
back, and the emulators cannot reach the live project.

1. Pull a copy (read-only; needs `gcloud` signed in as someone who can read the project).
   It goes to `../live-copy`, outside the repo. **Never commit it or copy it into the repo.**

   ```
   LIVE_TOKEN="$(gcloud auth print-access-token)" node tool/emulators/pull-live.mjs
   ```

   Left out on purpose: keys, tokens and anything else secret, bank links, integrations,
   payment records, chats, messages and email. Phone numbers and email addresses are
   replaced with made-up ones (also inside notes). Names, addresses, jobs, hours,
   inventory and Books are real, so treat the folder as private.

2. Load it (wipes the emulators first; stop the Functions emulator before running it,
   start it again after):

   ```
   node tool/emulators/load-live.mjs
   ```

   It prints a local sign-in for each active person (`<name>@porchlight.test`, password
   `PASSWORD` in `password.mjs`). These work only in the emulator.

Run `seed.mjs` again to go back to the made-up company. Pull again whenever the copy is
too old to be useful. Photos are not copied: pictures that point at live storage still
show (they are read-only links), but new uploads go to the storage emulator.
