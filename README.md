# Minimal Sync

An iPhone app that sends the Apple Health data you choose to a small server of your own, which your AI agent builds for you. There are no accounts and no servers in between: your data goes straight from your phone to your receiver, encrypted.

1. The app gives you a prompt. You paste it into your agent (Codex, Claude Code, …).
2. The agent builds and deploys a receiver from the [receiver contract](https://github.com/lawrencebrown/minimal-sync-spec), then gives you a connect link.
3. You open the link. The phone claims the receiver and checks that only it can send there.
4. You choose the data types. History sends first, then changes as they happen.

Minimal Sync is a working name, and the app is in early testing. It reads weight, body fat, lean mass, steps, resting heart rate, heart rate variability and sleep.

## What's here

| Path | What it is |
|---|---|
| [`app/`](app/) | The iPhone app: SwiftUI, iOS 17 and later, no third-party dependencies. [`app/README.md`](app/README.md) covers building, testing and the end-to-end check. |
| [`receivers/node-file/`](receivers/node-file/) | The smallest receiver: one Node file that stores samples in a JSON file. Use it to try the app locally without an agent. |

The receiver contract, its JSON Schema and test vectors are in [minimal-sync-spec](https://github.com/lawrencebrown/minimal-sync-spec).

## Build it yourself

You need a Mac with Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). To run it on an iPhone you need an Apple developer account, since the app uses HealthKit.

1. In `app/project.yml`, set `DEVELOPMENT_TEAM` to your team id and `PRODUCT_BUNDLE_IDENTIFIER` to a bundle id of your own (both targets).
2. Generate the project and build:

   ```bash
   cd app && xcodegen generate
   ```

   ```bash
   xcodebuild -project app/MinimalSync.xcodeproj -scheme MinimalSync -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath app/build build
   ```

3. Start the test receiver (Node 22.18 or later) and open the connect link it prints. See [`receivers/node-file/README.md`](receivers/node-file/README.md).

The simulator works for everything except background delivery and the camera.

## Licence

MIT, see [`LICENSE`](LICENSE). The bundled Host Grotesk font is under the SIL Open Font License (`app/MinimalSync/Fonts/OFL.txt`).
