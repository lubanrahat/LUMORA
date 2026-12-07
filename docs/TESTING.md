# LUMORA Testing

LUMORA has a hosted unit-test bundle (`LUMORATests`) that runs against the app target. Tests never touch personal data: destructive cases create their own unique temporary directories, and database tests use an in-memory SQLite database.

## Run

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild test -project LUMORA.xcodeproj -scheme LUMORA -configuration Debug -derivedDataPath .build
```

In Xcode: open the `LUMORA` scheme, then Product → Test (⌘U).

## Coverage

`LUMORATests/SafetyAndAutomationTests.swift` covers the rules most likely to cause damage or surprising behavior:

### Path safety and deletion

- A child of an explicitly allowed root can be deleted.
- The allowed root itself is rejected.
- A path outside every allowed root is rejected.
- A missing path is rejected.
- System prefixes are protected; a normal user path is not.
- Personal data (Mail) is protected unless explicitly opted in.
- Descendant checks are component-aware (`/a/bc` is not inside `/a/b`).
- `CleanupEngine.deletePermanently` rejects an outside path and leaves the file intact.
- `CleanupEngine.deletePermanently` inside the root removes only the target and leaves siblings.

### Automation scheduling

- Daily schedules roll to tomorrow when the time has passed and stay today when it is ahead.
- Weekly schedules find the next matching weekday.
- Monthly schedules skip a month when the day has passed.
- Interval schedules add the configured minutes.
- Disabled schedules have no next run.

### Persistence

- Scan session create → finish → read → delete round trip.
- Automation schedule save → read → delete round trip.
- Activity log and exclusion rules store independently, and duplicate exclusions are ignored.

## Adding tests

- Put new tests in `LUMORATests/`; the folder is a target member, so new files are compiled automatically.
- Prefer pure functions and isolated stores. Use `Database.openInMemory()`.
- For anything that writes, create a `LUMORA-tests-<UUID>` directory under the temporary directory and remove it in `tearDown`.
- Never point a test at `~`, `/Applications`, the real Trash, or a cloud folder.
- Add a regression test with every safety fix: the smallest test that would have failed before the change.

## Manual verification checklist

Before a release, verify by hand on a disposable account or with disposable files:

1. Smart Scan Quick and Deep complete and report plausible sizes.
2. Clean Clutter cleanup moves files to the Trash and they can be restored.
3. Browser Cleaner skips a running browser and only clears caches by default.
4. Trash Manager restores a file and permanently deletes a disposable file after two confirmations.
5. Duplicate Finder keeps one copy and never preselects all copies.
6. Startup Manager toggles a disposable user agent and leaves Apple/system jobs read-only.
7. Performance Monitor charts update and quitting a process requires confirmation.
8. Software Updater reports only updates declared by an appcast or Homebrew.
9. Cloud Cleaner reports sizes and reveals folders without modifying them.
10. Bookmark Manager exports HTML and creates a backup without writing browser files.
11. An automation runs while LUMORA is open; a destructive automation waits for confirmation.
12. The database opens, `PRAGMA integrity_check` returns `ok`, and Scan History matches actions.

## CI sketch

On a macOS runner with Xcode installed:

```yaml
- run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
- run: xcodebuild test -project LUMORA.xcodeproj -scheme LUMORA -configuration Debug -derivedDataPath .build
- run: xcodebuild -project LUMORA.xcodeproj -scheme LUMORA -configuration Release -derivedDataPath .build build
```

No signing identity is required for the test or Release compile steps.

## Distribution validation

After a signed and notarized release exists:

```sh
REQUIRE_DEVELOPER_ID=1 ./scripts/package-app-for-homebrew.sh build/export/LUMORA.app dist
codesign --verify --deep --strict --verbose=2 build/export/LUMORA.app
spctl --assess --type execute --verbose=4 build/export/LUMORA.app
shasum -a 256 -c dist/LUMORA.zip.sha256
brew tap --force lubanrahat/lumora /path/to/homebrew-lumora
brew trust --tap lubanrahat/lumora
brew audit --cask lubanrahat/lumora/lumora
```

Homebrew 7 no longer accepts a cask file path for `brew audit`; tap the local tap first as shown. The `--new` audit includes official-repository eligibility checks that a new third-party tap is not expected to satisfy.

Cask installation and launch must be tested separately on a clean macOS account or VM. See [HOMEBREW_DISTRIBUTION.md](HOMEBREW_DISTRIBUTION.md).
