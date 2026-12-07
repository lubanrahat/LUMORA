# LUMORA Roadmap

## Initial release — version 0.1.0

The first release is feature-complete across all 18 modules.

| Area | Status |
| --- | --- |
| App shell, navigation, command palette, toasts | Done |
| Design system and shared components | Done |
| SQLite schema, migrations, stores, activity log | Done |
| Safety pipeline (`PathSafety`, `CleanupEngine`) | Done |
| Dashboard with live system data | Done |
| Smart Scan (Quick / Deep / Custom) | Done |
| Clean Clutter | Done |
| Browser Cleaner | Done |
| Trash Manager (restore + confirmed permanent delete) | Done |
| Duplicate Finder | Done |
| Large File Finder | Done |
| Disk Analyzer | Done |
| Analyze Photos (on-device Vision) | Done |
| App Uninstaller | Done |
| Startup Manager | Done |
| Performance Monitor | Done |
| Software Updater | Done |
| Cloud Cleaner (read-only) | Done |
| Bookmark Manager | Done |
| Automation | Done |
| Scan History and CSV export | Done |
| Settings, exclusions, permissions | Done |
| App icon and accent color | Done (icon is a documented placeholder) |
| Unit tests for safety, scheduling, persistence | Done |
| Architecture, database, security, privacy, build, testing docs | Done |
| NOVA → LUMORA rebrand and data migration | Done |

## Release checklist

- [ ] Run the manual verification checklist in [TESTING.md](TESTING.md) on a clean macOS account.
- [ ] Sign, notarize, staple, and package with `./scripts/notarize.sh`.
- [ ] Confirm no analytics, accounts, or unexpected network calls (only update checks and user-opened links).
- [ ] Verify permission copy matches the actual TCC prompts on macOS 13, 14, and the current release.
- [ ] Tag `v0.1.0`, publish the source and `LUMORA.zip` + `LUMORA.zip.sha256`, and confirm the release workflow succeeds.
- [ ] Update `lubanrahat/homebrew-lumora` with the real release checksum, audit the cask, and install-test `brew install --cask lubanrahat/lumora/lumora`.
- [ ] Confirm the Homebrew cask token `lumora` remains free before publishing the tap.

## Near-term work

These are improvements to shipped features, not missing functionality.

1. **Localization.** Move user-facing strings into String Catalogs and add translations. The project already generates string symbols.
2. **Accessibility pass.** VoiceOver labels for the treemap, charts, checkboxes, and drag targets; keyboard navigation for every destructive action.
3. **Performance on very large libraries.** Streaming duplicate groups to SQLite instead of holding them in memory for millions of files.
4. **Sparkle self-update (optional).** If LUMORA is distributed outside the App Store, ship a signed appcast so users can update it with the same mechanism the Software Updater already understands.
5. **More launchd coverage.** Surface `SMAppService` login items and per-user `launchctl print` details without widening privileges.
6. **APFS-aware disk reporting.** Show purgeable space and local snapshots in Disk Analyzer where the volume reports them.
7. **Automation notifications.** Actionable “review results” notifications that open the relevant module instead of only reporting completion.

## Ideas under evaluation

These are deliberately not promised. Each must pass the product rules: real data only, local-only, free, no unsafe automation.

- Scheduled **report-only** scans that never delete anything, regardless of configuration.
- A read-only “what changed since last scan” comparison in Scan History.
- Exportable cleanup reports (HTML/PDF) generated locally.
- A menu-bar performance glance with the same sampler, no background helper when the app is closed.
- Additional browser families where bookmark and cache formats are public and stable.

## Non-goals

LUMORA will not add:

- Subscriptions, trials, licenses, ads, accounts, or paid feature flags.
- Analytics, telemetry, crash upload, or remote configuration.
- A privileged helper, SIP/Gatekeeper/FileVault changes, or TCC bypass.
- “Memory booster,” “registry cleaner,” or other actions that fabricate a benefit or destabilize the system.
- Antivirus-style scanning or claims that a file is malicious.
- Silent deletion, background deletion while the app is closed, or auto-emptying the Trash.
- Uploading file names, photos, browsing data, or scan history to any service.

## Design decisions that constrain future work

- **Trash-first.** Any new cleanup must be recoverable. Permanent deletion stays confined to Trash Manager.
- **Explicit roots.** A new scanner must declare the roots it reads and the roots it may clean. “Scan everything” is not an allowed design.
- **Append-only migrations.** Existing installs upgrade in place; no destructive schema resets.
- **Default actor isolation is `nonisolated`.** New UI and stores are explicitly `@MainActor`; engines stay synchronous and `Sendable`.
- **macOS 13 floor.** Avoid newer-only SwiftUI APIs or gate them behind availability checks.
