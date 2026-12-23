# Relay

Relay is a free, native dashboard and automation app for production teams. Bring show controls, device status, audio tools, and automation together on a canvas you can arrange for your workflow.

Relay is free and open source under the MIT license. Every feature is unlocked: no purchase, license key, or account is required. We are looking for contributors and future maintainers who want to help carry the project forward.

## Install

1. Download `Relay-<version>.zip` from the [latest release](https://github.com/dbullard/Relay/releases/latest) (a Mac running macOS 15.6 or later).
2. Unzip it and drag **Relay** to your **Applications** folder, then open it. Relay is signed and notarized by Apple.
3. Follow the [Install guide](docs/guide/installing.md) for permissions, the Setup Wizard, and connecting services, then the [Quick start](docs/guide/quickstart.md) to build your first dashboard.

**Already using Relay 1.3 or 1.3.1?** Relay 2.0 is a new app, so it doesn't pick up your old settings automatically. It offers to import them on first launch. See [Moving from Relay 1.3 or 1.3.1](docs/guide/app/migrating-from-1-3.md).

Relay checks this repository's releases for updates (`Relay > Check for Updates…`).

## What Relay does

![Relay's Home screen, with New Dashboard and Open File](docs/images/home-screen.jpg)

![Relay's module picker, listing audio, planning, utility, video, and wireless modules](docs/images/module-picker.jpg)

![The Setup Wizard's starter tiles step, with a live layout preview](docs/guide/images/wizard-3-tiles.jpg)

- Custom dashboard layouts with live controls and status tiles.
- Visual automation graphs, shared values, and universal automation.
- Integrations for ProPresenter, Resolume, Companion, audio consoles, wireless systems, MIDI/DAW transport, and NDI video.
- Audio analysis, transcription, roster tools, and local-network dashboard sharing.
- Optional Preview features for newer integrations and automation capabilities.

Availability depends on connected hardware, platform support, and any separately licensed vendor software. Preview is off by default. Change it in **Settings → Preview**, then restart Relay.

## Build from source (macOS)

Most people should install the release above. To build Relay yourself, use a Mac with Xcode 26.3 or newer and its command-line tools selected. Some project/helper configurations target newer macOS SDK versions; check the deployment targets in Xcode if your toolchain reports a platform mismatch.

```sh
git clone https://github.com/dbullard/Relay.git
cd Relay
open Relay.xcodeproj
```

Choose the **Relay** scheme, select **My Mac**, and choose your own signing team if running through Xcode. No maintainer credentials or hosted backend are needed for the basic app. Xcode resolves Sparkle through Swift Package Manager; the shared package lockfile is committed.

For an unsigned local build:

```sh
xcodebuild build -project Relay.xcodeproj -scheme Relay \
  -destination 'platform=macOS' \
  CODE_SIGN_IDENTITY='-' CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
```

Run the macOS tests:

```sh
xcodebuild test -project Relay.xcodeproj -scheme Relay \
  -destination 'platform=macOS' \
  CODE_SIGN_IDENTITY='-' CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  -parallel-testing-enabled NO
```

The test suite includes integration fixtures that use shared preferences; serial execution avoids known interference between parallel test processes. Ad-hoc/unsigned development builds may not support every capability that needs Apple signing or permissions. They are not distributable releases.

See [development setup](docs/DEVELOPMENT.md) for optional configuration and NDI runtime setup. Planning Center, YouTube, and other integrations that need API keys or tokens use your own accounts; see [docs/INTEGRATIONS.md](docs/INTEGRATIONS.md).

## Relay for Windows (early)

A separate Windows app that opens the same dashboards is being built in [`windows/`](windows/README.md). It has the canvas and the basic modules so far, and isn't released yet.

## Documentation

User guides live in the repository under [docs/guide](docs/guide/README.md): dashboards, automation, integrations, protocols, and troubleshooting. They are plain Markdown, so you can read them on GitHub and improve them with pull requests.

## Reporting bugs and contributing

- [Report a bug](https://github.com/dbullard/Relay/issues/new/choose) with your app version, macOS version, reproduction steps, and expected behavior.
- [Request a feature](https://github.com/dbullard/Relay/issues/new/choose), especially if you can help test or implement it.
- Read [CONTRIBUTING.md](CONTRIBUTING.md) before submitting a pull request.
- Read [SECURITY.md](SECURITY.md) for sensitive reports. Do not put credentials, customer logs, private dashboards, or personal information in public issues.

You can contribute code, documentation, hardware testing, or issue triage. We do not promise response times or support for every device. Maintainer access will grow through sustained contributions and review, rather than being granted automatically.

## Privacy and optional services

Relay collects no analytics or crash reports. Community builds contain no YouTube OAuth credentials or maintainer backend configuration. Local diagnostic logs and export remain available.

Bug reports are filed as GitHub issues: **Settings → Help → Report a Bug** opens a prefilled issue in your browser, and nothing is sent until you submit it there. In-app updates check this repository's GitHub releases.

## License and third-party components

Relay-owned source is licensed under the [MIT License](LICENSE). Third-party files retain their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

The proprietary NDI runtime is **not included** and is not relicensed by this project. The NDI headers retain their MIT notices. NDI functionality requires a separately installed runtime and compliance with NDI's terms. This repository does not include customer logs, private sample dashboards, the original Git history, or signing credentials.

Forks should clearly identify themselves and avoid suggesting that their releases are official Relay releases.

## Name and branding

The MIT License covers the source code only. It does not grant rights to the Relay name, logo, or app icon. You are welcome to fork and redistribute the code, but please give your fork a distinct name and icon, and don't present it as the official Relay app. Saying that your project is "based on Relay" is fine.
