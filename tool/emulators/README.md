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
`trainee@porchlight.test`); the password is `PASSWORD` in `seed.mjs`. These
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

