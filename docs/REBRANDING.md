# Rebranding Report: NOVA → LUMORA

Status: implemented and verified in the working tree.

## Scope

This was a branding migration, not a rewrite. Modules, engines, safety rules, database schema, supported macOS version (13+), sandbox/hardened-runtime settings, and feature behavior are unchanged.

## Identity mapping

| Before | After |
| --- | --- |
| NOVA | LUMORA |
| `NOVA.app` | `LUMORA.app` |
| `NOVA` target / scheme | `LUMORA` target / scheme |
| `NOVA.xcodeproj` | `LUMORA.xcodeproj` |
| `NOVA/` source folder | `LUMORA/` source folder |
| `NOVATests` / `NOVATests.xctest` | `LUMORATests` / `LUMORATests.xctest` |
| `NOVAApp` / `NOVACommands` | `LUMORAApp` / `LUMORACommands` |
| `app.nova.cleaner` | `com.lumora.mac` |
| `app.nova.cleaner.tests` | `com.lumora.mac.tests` |
| `~/Library/Application Support/NOVA` | `~/Library/Application Support/LUMORA` |
| `NOVA.sqlite` | `LUMORA.sqlite` |
| `nova.*` preference keys | `lumora.*` key prefix |
| Log subsystem `app.nova.cleaner` | `com.lumora.mac` |
| Cask token (planned) | `lumora` |

Files renamed:

- `NOVA.xcodeproj` → `LUMORA.xcodeproj`
- `NOVA/` → `LUMORA/`
- `NOVATests/` → `LUMORATests/`
- `NOVA/App/NOVAApp.swift` → `LUMORA/App/LUMORAApp.swift`
- `NOVA/App/NOVACommands.swift` → `LUMORA/App/LUMORACommands.swift`
- `NOVA.xcscheme` → `LUMORA.xcscheme`

Xcode user state (`xcuserdata`) was removed rather than migrated; it is generated state, not user data.

## Bundle identifier and signing

- New identifier: `com.lumora.mac` (tests: `com.lumora.mac.tests`).
- The project still uses ad-hoc signing for local builds, hardened runtime on, app sandbox off, and no entitlements file. No capability was removed.
- No provisioning profile is required for the current non-sandboxed configuration.
- For public distribution, sign with a Developer ID and notarize with `scripts/notarize.sh`. No certificate, team ID, or notary profile is included in the repository.

### macOS identity implications

Changing the bundle identifier changes the app's identity to macOS. This cannot be migrated silently:

- **TCC / Full Disk Access:** LUMORA starts with no Full Disk Access. Grant it again only if you want system-level cache/log coverage. Older grants remain attached to the old app.
- **Files & Folders / Automation:** macOS may prompt again on first use.
- **Notifications:** authorization must be granted again if notifications are enabled.
- **Login item:** the old `SMAppService` registration is bundle-scoped. LUMORA intentionally does **not** copy the old “launch at login” value; enable “Open LUMORA at login” again.
- **Keychain:** service names are identifiers, so any item saved by a future integration under the old service belongs to the old bundle. The shipped build stores no cloud tokens. Do not delete old Keychain items automatically.
- **Saved state / window restoration:** resets because the bundle identifier changed.
- **Launch Services:** the app registers as a new application; the old app remains installed until you remove it.

## Data migration

Both migrations are one-time, non-destructive, and never delete old data.

### SQLite database

`Database.openDefault()` calls `migrateLegacyDatabaseIfNeeded()`:

1. If `~/Library/Application Support/LUMORA/LUMORA.sqlite` exists, stop.
2. If `~/Library/Application Support/NOVA/NOVA.sqlite` does not exist, stop.
3. Create the LUMORA support folder.
4. Copy the old database with SQLite's backup API (`sqlite3_backup_init` / `sqlite3_backup_step`), which includes committed WAL content.
5. Leave the old database, `-wal`, `-shm`, and support folder untouched.
6. If copying fails, remove only its partial files, log the failure, and start a temporary in-memory session so the migration can be retried on the next launch.

Bookmark backup files created by the old build remain in `~/Library/Application Support/NOVA/Bookmark Backups`. Database records still point at those existing paths, so they remain reachable. New backups are written under LUMORA's support folder. Nothing is moved or deleted automatically.

### Preferences

`SettingsStore` imports the old `app.nova.cleaner` domain once:

- old `nova.<key>` values are copied to `lumora.<key>`;
- an existing LUMORA value always wins;
- the old domain is never modified;
- the marker `lumora.migratedFromNOVA` prevents repeats;
- `launchAtLogin` is deliberately excluded because login items are bundle-scoped.

## Audit

Before the change, 371 lines across the source, project file, scheme, tests, docs, and scripts referenced NOVA. The rename covered the project and product names, display name, target/test names, scheme, paths, UI labels, error text, exports, user agent, logging subsystem, database and preference namespaces, documentation, scripts, and release configuration.

After the change, the only remaining “NOVA” strings are intentional legacy constants and migration documentation:

- `SettingsStore.Legacy.bundleIdentifier = "app.nova.cleaner"`
- `SettingsStore.Legacy.keyPrefix = "nova."`
- `Database.legacyAppSupportDirectory` / `legacyURL()` reading `NOVA` and `NOVA.sqlite`
- this report and the upgrade section in `README.md`

No user-facing LUMORA screen, menu, notification, export, log subsystem, or bundle metadata uses the old brand.

## Homebrew token check

Local check on the build machine:

```text
brew search --cask lumora     → no cask named lumora (only an unrelated "lumo")
brew info --cask lumora       → Error: Cask 'lumora' is unavailable: No Cask with this name exists.
```

This shows no conflict in the current official Homebrew cask API on this machine. Availability in third-party taps cannot be guaranteed; run `brew search --cask lumora` again immediately before publishing.

The cask is staged at `../homebrew-lumora/Casks/lumora.rb` with a pending checksum because no signed release exists yet. It has deliberately not been published. The tap repository `lubanrahat/homebrew-lumora` does not exist yet; see [HOMEBREW_DISTRIBUTION.md](HOMEBREW_DISTRIBUTION.md) for the exact creation and first-push procedure.

## Distribution files added

- `../homebrew-lumora/`: separate tap repository contents (`Casks/lumora.rb`, README, MIT license) staged for `lubanrahat/homebrew-lumora`. The cask checksum is pending until the signed release exists.
- `.github/workflows/release.yml`: runs tests, archives a universal Release build, Developer ID signs, notarizes, staples, verifies, packages `LUMORA.zip` + SHA-256, and publishes a GitHub Release on `v*` tags. It fails during preflight when required secrets are missing.
- `.github/workflows/update-homebrew-tap.yml`: manual workflow that verifies a release asset and checksum, updates the tap cask, audits it, and pushes the tap with a scoped `TAP_GITHUB_TOKEN`.
- `scripts/package-app-for-homebrew.sh`: validates the app, creates a correctly rooted `LUMORA.zip`, and writes the checksum.
- `scripts/notarize.sh`: Developer ID archive/export, notarization, stapling, Gatekeeper verification, and packaging.
- `scripts/update-homebrew-cask.sh`: writes a cask only from a real 64-character checksum and optionally audits it.
- `scripts/generate-app-icon.swift`: regenerates the placeholder icon set.
- `docs/BRANDING.md`: identity, placeholder-icon replacement steps, palette, and in-app brand surfaces.
- `docs/HOMEBREW_DISTRIBUTION.md`: complete signing, notarization, release, tap, and troubleshooting runbook.

The release workflow uses `macos-latest` because the project's modern `project.xcproj` format requires Xcode 27 or newer; it fails clearly if the runner cannot open the project. It never publishes an ad-hoc build. No credentials are committed, and the workflow does not claim success when secrets are unavailable.

## Verification

Final results on macOS (Xcode 27, arm64 host):

- **Debug build:** succeeded; no Swift warnings (only Xcode's benign “no AppIntents dependency” metadata note).
- **Release build:** succeeded via `./scripts/build-release.sh`; ad-hoc signature verifies.
- **Unit tests:** 19 executed, 0 failures (9 path-safety, 7 scheduling, 3 persistence).
- **Launch smoke test:** LUMORA launched, stayed running, and exited cleanly when signaled.
- **Info.plist identity:** `CFBundleIdentifier=com.lumora.mac`, `CFBundleName=LUMORA`, `CFBundleDisplayName=LUMORA`, `CFBundleExecutable=LUMORA`, minimum macOS 13.0.
- **Binary:** universal `arm64` + `x86_64`; hardened runtime flag present; ad-hoc signed.
- **Database migration observed:** the previous database had 16 scan sessions; the new `LUMORA.sqlite` also had 16. The old `NOVA.sqlite`, `-wal`, `-shm`, and support folder remained intact.
- **Preference migration observed:** a deliberately written legacy `nova.sensitivity` value was copied to `lumora.sensitivity` on the next launch and the migration marker was set. The test key was removed afterward.
- **Old artifact cleanup:** no `NOVA.app`, `NOVA.xcodeproj`, or `NOVA/` source directory remains in the repository. `NOVA` survives only in the intentional legacy migration constants and documentation.

## Remaining manual steps

1. The old NOVA project has been closed and its generated `xcuserdata` removed. Open `LUMORA.xcodeproj` and let Xcode regenerate user state.
2. Run the app once. Confirm preferences and scan history arrived. If the old database was absent, LUMORA starts fresh.
3. Re-grant Full Disk Access if you used it, re-approve notifications, and re-enable “Open LUMORA at login”.
4. Keep the old app and support folder until you have verified the migration. After backing up, remove them manually if desired. LUMORA never deletes them.
5. Replace the placeholder icon if final brand artwork is ready (see [BRANDING.md](BRANDING.md) and `scripts/generate-app-icon.swift`).
6. Sign with your Developer ID, notarize, publish a `LUMORA.zip` release, fill the cask placeholders, and publish the tap.
7. Re-run `brew search --cask lumora` before publishing the tap to confirm the token is still free.
