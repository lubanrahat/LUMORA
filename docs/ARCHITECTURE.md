# LUMORA Architecture

LUMORA is a native macOS cleaner and system utility built with Swift 6, SwiftUI, and AppKit. It has no web runtime, no Electron shell, no account system, and no server component. Every module runs on the Mac it is installed on.

## Design goals

1. **Real work only.** A module either reads real system data or performs a real, revalidated change. There is no sample data, demo mode, or invented measurement.
2. **Trash-first.** Cleanup moves items to the Trash. Permanent deletion exists only in Trash Manager and requires two explicit confirmations.
3. **Least authority.** The app is not sandboxed because a system cleaner must read user-selected folders and launchd state. It does not install privileged helpers, disable SIP/Gatekeeper/FileVault, or bypass TCC.
4. **Offline by default.** The only network requests are update checks the user explicitly starts (appcast feeds and Homebrew), plus links the user opens.
5. **Free forever.** There are no paid tiers, trials, licenses, ads, analytics, or feature gates in the code or the UI.

## Layering

```
LUMORA/
├── App/                 App entry, composition root, navigation, commands
├── Models/              Domain types shared by engines and views
├── Core/
│   ├── Database/        SQLite wrapper, schema, stores, activity log
│   ├── Design/          Palette, metrics, shared components, formatters
│   ├── Filesystem/      File enumeration and sizing
│   ├── Permissions/     TCC-aware permission probes
│   ├── Security/        PathSafety, CleanupEngine, hashing
│   ├── Settings/        UserDefaults preferences and exclusions
│   └── System/          CPU/memory/network/battery/disk/process sampling
├── Services/            One engine per domain (junk, browser, duplicates, ...)
├── Features/            One SwiftUI feature folder per sidebar module
└── Assets.xcassets/     App icon and accent color
```

### App shell

- `LUMORAApp` creates the `AppEnvironment` and `AppState`, then hosts `RootView` in a `NavigationSplitView`.
- `RootView` maps every `SidebarModule` case to a feature view. The switch is exhaustive; there is no “under construction” route.
- `AppState` owns navigation selection, the command palette, and toast presentation.
- `AppEnvironment` is the composition root. It opens SQLite once, builds shared stores, and injects them through the environment.

### Feature pattern

Most modules follow the same shape:

1. A `@MainActor` model owns phase, progress, results, and selection.
2. Scanning runs in `Task.detached` and reports `ScanProgress` back to the main actor.
3. Results are written to `ScanStore` as a session plus findings.
4. Cleanup calls `CleanupEngine`, which revalidates every path.
5. The outcome is written to `cleanup_operations` and `activity_log`.

This keeps scanners pure and makes the deletion path auditable.

## Shared engines

| Engine | Responsibility |
| --- | --- |
| `FileScanner` | Enumerates files with size, dates, package skipping, exclusions, and limits. |
| `JunkScanner` | Conservative junk rules for caches, logs, crash reports, developer data, saved state, and installers. |
| `BrowserService` | Discovers browser profiles and classifies caches, history, cookies, sessions, storage, downloads, form data, and permissions. |
| `DuplicateService` | Groups by size, confirms with a quick fingerprint, then SHA-256. |
| `PhotoScanner` | Decodes small thumbnails with ImageIO and runs Vision feature prints plus sharpness, luminance, and contrast checks. |
| `AppInventoryService` | Reads installed applications and bundle identifiers. |
| `StartupService` | Reads launch agents/daemons, loaded state, disabled state, and toggles user agents through `launchctl`. |
| `TrashService` | Reads `~/.Trash` and performs permanent deletion only through `CleanupEngine`. |
| `DiskAnalyzerService` | Builds a real directory tree for the treemap and drill-down. |
| `SoftwareUpdaterService` | Parses Sparkle appcasts and queries `brew outdated --json=v2`. |
| `CloudCleanerService` | Measures local and logical size of synced cloud folders without modifying them. |
| `BookmarkService` | Reads Safari and Chromium bookmark files and exports standard Netscape HTML. |
| `SmartScanService` | Orchestrates the engines above for Quick, Deep, and Custom scans. |
| `AutomationService` | Runs due schedules while LUMORA is open. |

## Deletion pipeline

All file removal goes through `CleanupEngine`. A scanner’s path is never trusted:

1. The path is standardized and symlinks are resolved.
2. It must exist and must not be a symbolic link.
3. `PathSafety` rejects protected system prefixes, protected personal-data components, and exact protected paths.
4. The path must be a descendant of an explicit allowed root supplied by the calling module.
5. The cleanup root itself cannot be removed.
6. Nested selections are coalesced so a parent and child are not both processed.
7. Each candidate is revalidated immediately before the Trash move or permanent delete.

## Concurrency

- The default actor isolation is `nonisolated`; UI and stores are explicitly `@MainActor`.
- Scanning engines are synchronous, `Sendable`-friendly, and run inside detached tasks.
- `Database` serializes access with a recursive lock and opens SQLite in `FULLMUTEX` mode.
- `PerformanceSampler` is an actor so sampling does not block the main thread.
- Strict concurrency is enabled (`SWIFT_STRICT_CONCURRENCY = complete`).

## Persistence

SQLite is the durable store for scan sessions, findings, cleanup operations, automations, activity, exclusions, update history, and bookmark snapshots. User preferences use `UserDefaults`. See [DATABASE.md](DATABASE.md).

## Module map

| Module | Real source of truth |
| --- | --- |
| Dashboard | Disk, system, app inventory, startup, performance, and scan history |
| Smart Scan | `SmartScanService` over the real engines |
| Clean Clutter | `JunkScanner` + `CleanupEngine` |
| Browser Cleaner | `BrowserService` + `CleanupEngine` |
| Duplicate Finder | `DuplicateService` + `CleanupEngine` |
| Large File Finder | `FileScanner` + `CleanupEngine` |
| Analyze Photos | `PhotoScanner` (ImageIO + Vision) |
| App Uninstaller | `AppInventoryService` + `CleanupEngine` |
| Startup Manager | `StartupService` + `launchctl` |
| Trash Manager | `TrashService` + permanent deletion with confirmation |
| Disk Analyzer | `DiskAnalyzerService` |
| Performance Monitor | `PerformanceSampler` (mach, libproc, getifaddrs, IOKit) |
| Software Updater | Sparkle appcasts + Homebrew |
| Cloud Cleaner | `CloudCleanerService`, read-only |
| Bookmark Manager | `BookmarkService`, read-only browser files |
| Automation | `AutomationService` + `AutomationStore` |
| Scan History | `ScanStore` + `ActivityRepository` |
| Settings | `SettingsStore`, `ExclusionStore`, permissions |

## Extending LUMORA

1. Add a case to `SidebarModule`.
2. Add a feature view under `LUMORA/Features/`.
3. Add a route to `RootView` (the switch must remain exhaustive).
4. Put scanning logic in a `Services/` engine, not in the view.
5. Persist findings through `ScanStore` and delete only through `CleanupEngine`.
6. Add tests for new safety rules and schedule logic.
