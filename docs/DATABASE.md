# LUMORA Database

LUMORA uses one SQLite database for durable records and audit history:

```
~/Library/Application Support/LUMORA/LUMORA.sqlite
```

Preferences that are small and UI-facing live in `UserDefaults` under the `lumora.*` namespace. OAuth tokens, if a future integration needs them, belong in the Keychain and never in this database.

## Upgrading from the previous NOVA build

On first launch, `Database.openDefault()` copies `~/Library/Application Support/NOVA/NOVA.sqlite` into `~/Library/Application Support/LUMORA/LUMORA.sqlite` with SQLite's backup API. The copy includes committed WAL content. The old database, its sidecar files, and its support folder are left untouched, so the migration is non-destructive. If the destination already exists, the migration is skipped. If copying fails, only the partial destination is removed; the app starts a temporary in-memory session and retries the migration on the next launch rather than creating an empty database that would block a retry.

Existing bookmark backup files stay in the old support folder; their database records still reference those paths. New backups are written under LUMORA.

Preferences use a similar one-time copy from the old `app.nova.cleaner` domain. See [REBRANDING.md](REBRANDING.md) for the full identity and permission implications.

## Access pattern

- `Database` is a locked wrapper around the SQLite C API. It opens with `SQLITE_OPEN_FULLMUTEX`, `foreign_keys = ON`, `synchronous = NORMAL`, and WAL journaling for file-backed databases.
- Access is serialized with a recursive lock, so stores can call each other inside a transaction.
- `openInMemory()` creates an isolated database for tests.
- `PRAGMA user_version` tracks the schema version. Migrations are append-only: never edit a shipped migration; add a new one and bump `Schema.latestVersion`.
- `integrityCheck()` runs `PRAGMA integrity_check`; `checkpoint()` truncates the WAL.

## Tables

### `scan_sessions`

One row per scan or smart-scan run.

| Column | Type | Notes |
| --- | --- | --- |
| `id` | TEXT PK | UUID |
| `kind` | TEXT | `cleanClutter`, `smartQuick`, `duplicates`, etc. |
| `started_at` / `finished_at` | REAL | Unix time |
| `status` | TEXT | `running`, `completed`, `cleaned`, `cancelled`, `failed` |
| `items_found` / `bytes_found` | INTEGER | Totals reported by the engine |
| `items_cleaned` / `bytes_cleaned` | INTEGER | Totals after a confirmed cleanup |
| `note` | TEXT | Plan name, truncation, or error text |

### `scan_results`

Findings for a session, capped by each module to keep the database reasonable.

| Column | Notes |
| --- | --- |
| `session_id` | FK → `scan_sessions`, `ON DELETE CASCADE` |
| `category` | `junk`, `privacy`, `storage`, `photos`, `performance`, ... |
| `title`, `detail`, `path` | Human-readable finding |
| `size_bytes`, `risk`, `actionable` | Ranking and safety hints |
| `metadata_json` | Optional engine-specific payload |

### `cleanup_operations`

Audit row for each confirmed cleanup: mode (`trash` / `permanent`), item and byte totals, status, and a JSON array of failures.

### `file_records`

A reusable cache of paths, sizes, modification dates, and hashes. Duplicate scans can reuse a hash while the size and mtime still match.

### `applications`

Installed app inventory cache: bundle ID, path, name, developer, version, size, and last seen.

### `startup_items`

Last known launchd inventory: label, plist path, scope, enabled flag, owner, and last seen. Live state (loaded, PID, disabled) is re-read from `launchctl` each time.

### `browser_profiles`

Discovered browser profiles: browser kind, profile name, and root path.

### `duplicate_groups`

Duplicate groups for a session: hash, file size, file count, and the retained path.

### `photo_analyses`

Per-file photo measurements: size, mtime, content hash, perceptual hash, blur score, luminance, contrast, dimensions, and analysis date.

### `automation_schedules`

Schedules: action kind, cadence (`daily`, `weekly`, `monthly`, `interval`), time fields, enabled flag, destructive flag, last run, next run, and creation date.

### `cloud_connections`

Reserved for optional cloud metadata: provider, display name, account label, a Keychain reference, scopes, and sync timestamps. It stores references, not tokens. The shipped Cloud Cleaner is read-only and does not create accounts.

### `activity_log`

Append-only human-readable audit entries with category, message, details, and date.

### `exclusion_rules`

User paths that every scanner must skip. Unique by path.

### `update_history`

What the user did in Software Updater: app path and name, from/to versions, source (`sparkle`, `homebrew`, `appStore`), action, and date.

### `bookmark_snapshots`

Local bookmark backups: browser, source path, backup path, item count, and creation date.

## Retention

LUMORA never deletes history behind the user's back. Users can delete individual sessions or backups, and Settings exposes the database location. The database is a normal user file; it is not transmitted anywhere.

## Migrating

1. Append a new SQL string to `Schema.migrations`.
2. Increment `Schema.latestVersion`.
3. Keep the new script idempotent (`IF NOT EXISTS`) and safe for existing installs.
4. Add a test that opens an older in-memory database, migrates it, and asserts the new schema and data.
