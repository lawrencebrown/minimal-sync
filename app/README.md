# iOS app

The Minimal Sync iPhone app. SwiftUI, iOS 17 and later, no third-party dependencies.

| Path | What it is |
|---|---|
| `project.yml` | The XcodeGen spec: bundle id, permission text, URL scheme, local-network http. The `.xcodeproj` and `MinimalSync/Info.plist` are generated from it and ignored by git. |
| `DESIGN.md` | Type, greys, spacing and components for every screen. |
| `MinimalSync/` | The app target: the setup flow (welcome, how it works, setup prompt, connect receiver, data types), the status screen and its settings sheet. `Theme.swift` holds the colours, type and shared components; `Fonts/` the bundled Host Grotesk and its licence. `app/DESIGN.md` has the look. |
| `Core/` | The `MinimalSyncCore` Swift package: secret, key derivation, signing, encryption, payloads, request building, the data types, HealthKit mapping, anchored reads and anchor storage, the sync engine, receiver address checks, connect links and the pairing check, the setup prompt and the Keychain secret store. It imports Apple frameworks only. |
| `scripts/` | Helper scripts. |

## Generate and build

Run `xcodegen generate` again whenever you add or remove a Swift file; the generated project lists files one by one.

```bash
cd app && xcodegen generate
```

```bash
xcodebuild -project app/MinimalSync.xcodeproj -scheme MinimalSync -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath app/build build
```

Signing is automatic with the developer team in `project.yml`. Simulator builds are signed to run locally, so they carry their HealthKit and Keychain entitlements.

## Check HealthKit and the Keychain in the simulator

Debug builds have a check that runs at launch. It reads the Keychain secret, asks for Health access, reads the `bodyMass` changes since the saved anchor and prints them as a payload. It never prints the secret.

```bash
xcrun simctl install booted app/build/Build/Products/Debug-iphonesimulator/MinimalSync.app
```

```bash
xcrun simctl launch --console-pty booted com.example.minimalsync -debugReadBodyMass
```

Add `-debugSaveAnchor` to save the anchor afterwards, as a receiver's 2xx would. Then add or delete a weight in the simulator's Health app (Search → Body Measurements → Weight) and run it again: only the change is printed.

## Pair with the Node receiver

The app opens on setup. **Send this to your agent** (after Welcome's **Get started** and a short *How it works*) shows the start of the setup prompt with **Copy prompt**, the same for every user: no secret, no types, no mode. The agent makes a claim code and puts it in the connect link. **I have a connect link** opens the connect screen, which takes a `minimalsync://connect?url=…&code=…` link, a pasted address or a scanned QR code. **Paste** takes a connect link, or a whole copied message with one in it, and connects at once; with Universal Clipboard, a link copied on a Mac works too. With a code it first claims the receiver, sending this phone's secret ("Takes this phone's secret"), then runs the two-ping check. When every check passes, **Continue** goes to the data types; its **Continue** asks Apple Health about the chosen types, saves the receiver, forgets the saved anchors and opens the status screen, which sends the whole history: the last sync, samples sent per type and the last error, with **Sync now**. Every request except the claim is encrypted; there is no mode to choose. **Settings** changes the data types, re-pairs (a new secret, then back to the prompt, for a new receiver; a receiver already claimed answers a new secret with 409) or resets the app.

To pair the simulator with the Node receiver, start it unclaimed; it prints a connect link with a claim code:

```bash
DATA_FILE=/tmp/ms-pair.json node receivers/node-file/server.ts
```

Then open the link it prints for `127.0.0.1` (or `localhost`) in the simulator:

```bash
xcrun simctl openurl booted "minimalsync://connect?url=http%3A%2F%2F127.0.0.1%3A7333%2F&code=mc_…"
```

The receiver logs `200 claimed`, `401 bad signature` and `200 ping`, and saves the secret in `/tmp/ms-pair.json.secret`. Delete both files afterwards. Opening the same link again is a safe retry: the receiver answers `200 claim: already claimed by this phone`.

Receivers set up the old way, with `MINIMAL_SYNC_SECRET`, take a link without a code. To give one a known test secret, launch the app with `-debugSetSecret` before connecting:

```bash
xcrun simctl launch booted com.example.minimalsync -debugSetSecret "$MINIMAL_SYNC_SECRET"
```

On an iPhone, put the app's arguments after `--`, and open the link with `--payload-url`:

```bash
xcrun devicectl device process launch --device 'Your iPhone' --payload-url "minimalsync://connect?url=http%3A%2F%2F192.168.1.20%3A7333%2F&code=mc_…" com.example.minimalsync
```

`-debugConfigure <URL> <secret>` still skips pairing altogether, with every data type chosen. The app syncs every time it comes to the front; each sync prints one line, such as `sync (open): 1 requests, sent 704, deleted 0, ok`.

To check every quantity type at once in the simulator, launch with `-debugWriteSamples`. It writes one known sample of each quantity type (weight 70.5 kg, body fat 20 %, lean mass 56.4 kg, 1,200 steps, resting heart rate 58 bpm, HRV 45 ms) and one interval of each sleep stage in the last two hours, and prints `debug: wrote 12 samples`. The first time, a sheet asks to let the app write: tap **Turn On All**, then **Allow**. Then bring the app to the front again; the receiver gets one sample of each quantity type in its contract unit, and six `sleep` samples in seconds with `meta.stage` set. This argument works in the simulator only, and only in debug builds: the app never writes to Health on a phone.

## End-to-end check

Run this before a release. It takes about five minutes in the simulator. Commands run from the repo root; `DATA_FILE` keeps the test samples out of the receiver's default folder. Delete the data file and its `.secret` file afterwards.

1. Build and install the app in the simulator (*Generate and build*). If it is already paired, open **Settings → Reset**.
2. In the simulator's Health app, add a weight: Search → Body Measurements → Weight → **+**.
3. In Minimal Sync: **Get started**, then **Continue**. On *Send this to your agent*, tap **Copy prompt**, paste it somewhere you can read it (such as Notes in the simulator) and check the full text holds no `ms_` secret and no data types.
4. Start the receiver unclaimed:

   ```bash
   DATA_FILE=/tmp/ms-e2e.json node receivers/node-file/server.ts
   ```

5. Open the connect link it prints for `127.0.0.1`, with its claim code:

   ```bash
   xcrun simctl openurl booted "minimalsync://connect?url=http%3A%2F%2F127.0.0.1%3A7333%2F&code=mc_…"
   ```

   All three checks show **Passed**. Tap **Continue**, keep **Weight**, tap **Continue**. The status screen shows every weight in Health under *Sent since connecting*. The receiver logs `200 claimed`, `401 bad signature`, `200 ping` and `204 N upserted`.
6. Add another weight in Health and come back to Minimal Sync (or tap **Sync now**). The receiver logs `1 upserted`, and **Sent since connecting** goes up by one.
7. Delete that weight in Health (Weight → Show All Data → swipe left) and come back. The receiver logs `0 upserted, 1 deleted`, and the sample is gone from the data file.
8. **Settings → Reset**, stop the receiver, and delete `/tmp/ms-e2e.json` and `/tmp/ms-e2e.json.secret` (or the reset phone's new secret gets 409).

To count what arrived without printing any readings:

```bash
node -e 'const d=require("/tmp/ms-e2e.json");console.log(Object.keys(d).length,"samples")'
```

Not covered yet: scanning the QR code with a real camera (the simulator has none).

## Background sync

The app syncs without being opened in two ways:

- **HealthKit wakes it** when a chosen type changes (`HKObserverQuery` with immediate background delivery; Apple may hold some types to hourly).
- **A background refresh task** (`com.example.minimalsync.refresh`) sweeps as a fallback when iOS allows, at most every 15 minutes.

Each background run has a 20-second budget: no new batch starts after it, and the next run carries on from the saved anchors. Health data can't be read while the phone is locked, so data is sent soon after it's added, once the phone is unlocked. A run that finds the phone locked is not an error: it sends nothing, leaves the status screen as it was, and debug builds print `phone locked, later`. The status screen says the same in a footnote under Last synced.

The simulator can't check the wake-up: HealthKit there treats Background App Refresh as off, so it never launches the app (its log says "BAR is disabled"), and the refresh task can't be scheduled. In the simulator you can only see that the observer is set up: debug builds print `background delivery for bodyMass: on`. Check the wake-up on an iPhone: close the app, add a weight in Health, and watch the receiver. Debug builds print each run's trigger, such as `sync (health change): …`.

## Run on an iPhone

The project signs automatically with the developer team in `project.yml`. With the phone connected and in Developer Mode:

```bash
xcodebuild -project app/MinimalSync.xcodeproj -scheme MinimalSync -destination 'platform=iOS,name=Your iPhone' -derivedDataPath app/build -allowProvisioningUpdates build
```

```bash
xcrun devicectl device install app --device 'Your iPhone' app/build/Build/Products/Debug-iphoneos/MinimalSync.app
```

```bash
xcrun devicectl device process launch --console --terminate-existing --device 'Your iPhone' com.example.minimalsync -debugReadBodyMass
```

The phone must be unlocked (or mirrored) the first time, so the Health access sheet can show. On a phone with years of weight data, the output is long; it is your real data, so don't paste it anywhere.

## Test the contract core

The tests live in `Core/Tests`. They check that the Swift code reproduces the independent Node implementation byte for byte: the keys, every signature, and the exact encrypted bodies. They also cover the setup prompt, HealthKit mapping, anchors, the sync engine (batching, 413, re-pairing, redirects, retries), address checks and the pairing check and the Keychain. `Core/Tests/MinimalSyncCoreTests/Spec/` holds copies of the spec files they read, so they run on a phone too.

On the Mac (fastest):

```bash
cd app/Core && swift test
```

On a simulator or an iPhone, hosted in the app (the `MinimalSyncTests` target), so the Keychain suite runs with a real entitlement:

```bash
xcodebuild test -project app/MinimalSync.xcodeproj -scheme MinimalSync -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath app/build
```

```bash
xcodebuild test -project app/MinimalSync.xcodeproj -scheme MinimalSync -destination 'platform=iOS,name=Your iPhone' -derivedDataPath app/build -allowProvisioningUpdates
```

If `xcodebuild test` fails with "Failed to prevent system sleep", which can happen in automated sessions, `app/scripts/test-core-ios.sh` runs the package tests in the simulator another way (the Keychain suite skips itself there).

