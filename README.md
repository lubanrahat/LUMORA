# LUMORA

**Premium, minimal, native macOS cleanup and optimization.**

LUMORA is a native macOS cleaner and system utility. It finds junk, browser caches, duplicates, large files, and startup items; analyzes photos on-device; inspects disk usage and live performance; and can run recurring maintenance while it is open. Everything runs locally, and every feature is free.

- **Native:** Swift 6, SwiftUI, AppKit. No Electron, no web view shell, no simulator.
- **macOS 13 or later**, Apple Silicon and Intel.
- **Free forever:** no subscription, license, account, ad, trial, or feature gate.
- **Offline:** the only network traffic is an update check you explicitly start against feeds an app already declares, plus links you choose to open.
- **Trash-first:** cleanup moves files to the Trash. Permanent deletion exists only in Trash Manager behind two confirmations.

## Modules

| Module | What it does |
| --- | --- |
| Dashboard | Real disk, memory, CPU, app, startup, and scan history summary |
| Smart Scan | Quick, Deep, or Custom pass over the real cleaning engines |
| Clean Clutter | Conservative junk rules for caches, logs, crash reports, developer data, saved state |
| Browser Cleaner | Browser profile discovery and cache cleanup; history/cookies opt-in |
| Duplicate Finder | Size → quick fingerprint → SHA-256 matching with keep-one enforcement |
| Large File Finder | Largest files in folders you choose |
| Analyze Photos | On-device Vision feature prints plus sharpness, luminance, and contrast |
| App Uninstaller | Removes an app and its bundle-identifier leftovers |
| Startup Manager | launchd agents/daemons with live state; toggles user agents only |
| Trash Manager | Review the Trash, restore items, or permanently delete with confirmation |
| Disk Analyzer | Real directory tree, treemap, and drill-down |
| Performance Monitor | Live CPU, memory, network, battery, thermal, and top processes |
| Software Updater | Sparkle appcasts declared by apps and `brew outdated` |
| Cloud Cleaner | Read-only measurement and reveal of synced cloud folders |
| Bookmark Manager | Reads Safari/Chromium bookmarks; exports Netscape HTML and local backups |
| Automation | Recurring maintenance while LUMORA is open; destructive jobs need confirmation |
| Scan History | Sessions, findings, cleanup audit, activity log, CSV export |
| Settings | Preferences, exclusions, permissions, storage, and privacy controls |

## Build

Requirements: macOS 13+, and a current Xcode that supports the modern project format (`project.xcproj`). Built and tested with Xcode 27.

```sh
./scripts/build-release.sh
```

Or with Xcode:

```sh
xcodebuild -project LUMORA.xcodeproj -scheme LUMORA -configuration Debug build
xcodebuild test -project LUMORA.xcodeproj -scheme LUMORA
```

The app is ad-hoc signed by default, which is fine for local use. See [docs/BUILD.md](docs/BUILD.md) for a Developer ID build and notarization, and [docs/TESTING.md](docs/TESTING.md) for the test suite.

## Install

1. Build with `./scripts/build-release.sh`, or download a notarized `LUMORA.zip` release.
2. Unzip it if needed, then drag `LUMORA.app` into `/Applications`.
3. Launch LUMORA and grant only the permissions you are comfortable with. Full Disk Access is optional and only improves coverage of system caches and logs.

Locally built ad-hoc apps run on the Mac that built them. A downloaded build should be Developer ID signed and notarized; if you are testing an unnotarized preview, macOS may require right-clicking the app and choosing **Open** once. Do not disable Gatekeeper globally.

## Homebrew

LUMORA is prepared for Homebrew distribution from the `lubanrahat/homebrew-lumora` tap. Once the signed and notarized `v0.1.0` release is published and the cask contains the real release checksum:

```sh
brew install --cask lubanrahat/lumora/lumora
brew upgrade --cask lumora
brew uninstall --cask lumora
```

The cask is not published before the real release artifact and SHA-256 exist. See [docs/HOMEBREW_DISTRIBUTION.md](docs/HOMEBREW_DISTRIBUTION.md) for the complete release, signing, notarization, packaging, tap, and troubleshooting procedure.

## Upgrading from the previous NOVA build

LUMORA is a rebrand of the same application. On first launch it copies the old database with SQLite's backup API and imports the old preferences, leaving the previous app's data untouched. Because the bundle identifier changed to `com.lumora.mac`, macOS treats LUMORA as a new app: Full Disk Access, folder permissions, notifications, and the login item must be granted or enabled again.

See [docs/REBRANDING.md](docs/REBRANDING.md) for the complete migration notes.

## Documentation

- [Architecture](docs/ARCHITECTURE.md)
- [Brand identity and assets](docs/BRANDING.md)
- [Database](docs/DATABASE.md)
- [Security model](docs/SECURITY.md)
- [Privacy](docs/PRIVACY.md)
- [Build, sign, and notarize](docs/BUILD.md)
- [Testing](docs/TESTING.md)
- [Homebrew distribution and release pipeline](docs/HOMEBREW_DISTRIBUTION.md)
- [Rebranding and migration report](docs/REBRANDING.md)
- [Roadmap and design decisions](docs/ROADMAP.md)

## License

LUMORA is free software. There is no paid version and no license key. If you redistribute a build, keep the source available and do not add tracking, paywalls, or hidden cleanup.
