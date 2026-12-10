# Minimal Sync

**Your Apple Health data, sent to a server you own.** Minimal Sync is an iPhone app that sends the Health data you choose to a small receiver your AI agent builds for you. No accounts, no cloud in the middle: your data goes straight from your phone to your receiver, encrypted.

![Minimal Sync: welcome, how it works, receiver connected, and the status screen](docs/images/hero.png)

> **Early days.** Minimal Sync is a working name, and the app is in a private TestFlight beta. There's no public beta yet, so to try it you build it yourself (see [Build it yourself](#build-it-yourself)).

## How it works

1. **Copy the prompt.** The app gives you one prompt, the same for everyone. Paste it into your agent: Codex, Claude Code or any agent that can write and deploy code.
2. **Your agent builds a receiver.** It follows the public [receiver contract](https://github.com/lawrencebrown/minimal-sync-spec) and deploys a small HTTPS endpoint wherever you like. Then it gives you a connect link.
3. **Open the link.** Your phone hands the receiver its secret and checks the receiver rejects a wrong signature and answers a signed one, before anything is sent.
4. **Choose what to share.** Apple Health asks only about the types you turn on. Your history is sent first, then new data as it's added.

<p align="center">
  <img src="docs/images/screen-prompt.png" width="270" alt="Send this to your agent: the prompt, with Copy prompt">
  <img src="docs/images/screen-types.png" width="270" alt="Choose what you share: a toggle for each data type">
</p>

## What it sends

Weight, body fat, lean body mass, steps, resting heart rate, heart rate variability and sleep (with its stages). Each sample carries its value, unit, start and end time, and the app or device that recorded it. Deletions in Health are sent too, so your receiver stays in step. Workouts aren't read yet.

## Privacy and security

- **No servers of ours.** There are no accounts, no analytics and no backend. The app talks only to the receiver you connect.
- **Read-only.** The app only ever asks Apple Health for read access, and only for the types you turn on.
- **Your phone makes the secret.** It's generated on the phone, kept in the Keychain on that device only, and given to your receiver once, when you connect. It's never in the prompt, so no chat log holds it.
- **Encrypted and signed.** Every request is encrypted with AES-256-GCM and signed with HMAC-SHA256 ([Standard Webhooks](https://www.standardwebhooks.com/)), with keys derived from the secret. A receiver rejects anything it can't verify.
- **HTTPS only,** except to addresses on your own network, where the app warns you.

The full contract, with test vectors, is in [minimal-sync-spec](https://github.com/lawrencebrown/minimal-sync-spec).

## What's here

| Path | What it is |
|---|---|
| [`app/`](app/) | The iPhone app: SwiftUI, iOS 17 and later, no third-party dependencies. [`app/README.md`](app/README.md) covers building, testing and the end-to-end check. |
| [`receivers/node-file/`](receivers/node-file/) | The smallest receiver: one Node file that stores samples in a JSON file. Use it to try the app without an agent. |

## Build it yourself

You need a Mac with Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). To run it on an iPhone you need an Apple developer account, since the app uses HealthKit.

1. In [`app/project.yml`](app/project.yml), set `DEVELOPMENT_TEAM` to your team id and `PRODUCT_BUNDLE_IDENTIFIER` to a bundle id of your own (both targets).
2. Generate the project and build:

   ```bash
   cd app && xcodegen generate
   ```

   ```bash
   xcodebuild -project app/MinimalSync.xcodeproj -scheme MinimalSync -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath app/build build
   ```

   Or open `app/MinimalSync.xcodeproj` in Xcode and press Run.

The simulator works for everything except background delivery and the camera. Add some data in the simulator's Health app first.

## Try it without an agent

Start the test receiver on your Mac (Node 22.18 or later):

```bash
DATA_FILE=/tmp/minimal-sync.json node receivers/node-file/server.ts
```

It prints a connect link. Open it in the simulator, or on your iPhone over Wi-Fi; [`receivers/node-file/README.md`](receivers/node-file/README.md) has the details. The samples land in the data file.

## Build your own receiver

Paste the app's prompt into your agent, or point it at [`RECEIVER.md`](https://github.com/lawrencebrown/minimal-sync-spec/blob/main/spec/RECEIVER.md). The spec repo has a checker that runs every test vector against your receiver.

## Support

- **Bugs and questions:** [open an issue](../../issues/new/choose). Never paste health readings, your secret (`ms_…`) or a connect link with a code (`mc_…`) in an issue.
- **Security problems:** please report them privately, see [SECURITY.md](SECURITY.md).

## Licence

MIT, see [LICENSE](LICENSE). The bundled [Host Grotesk](https://github.com/Element-Type/HostGrotesk) font is under the SIL Open Font License (`app/MinimalSync/Fonts/OFL.txt`).
