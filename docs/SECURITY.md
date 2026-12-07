# LUMORA Security Model

LUMORA removes files, so the deletion path is the most important part of the code. The design assumes every path proposed by a scanner is untrusted until it is revalidated.

## Threat model

LUMORA defends against:

- A buggy or overly broad scanner rule proposing a system, personal, or cloud-synced path.
- A path that is a symbolic link pointing somewhere else.
- A path that disappears or is replaced between scan and cleanup.
- A user selection that contains both a parent folder and one of its children.
- A malicious app name or bundle identifier attempting to widen leftover matching.
- Accidental destructive automation.

LUMORA does not attempt to defend against a compromised macOS, a malicious process running as the same user with Full Disk Access, or a user who deliberately confirms permanent deletion of their own files. It never asks for or uses administrator credentials, and it never disables SIP, Gatekeeper, FileVault, or TCC.

## Deletion pipeline

Every removal goes through `CleanupEngine`:

1. Paths are standardized and symlinks are resolved for comparison.
2. The path must exist.
3. The path itself must not be a symbolic link.
4. `PathSafety` rejects:
   - system prefixes (`/System`, `/usr`, `/bin`, `/private/var/db`, `/Library/LaunchDaemons`, and others);
   - personal-data and security components (`Library/Keychains`, `Library/Mail`, `Library/Messages`, TCC, AddressBook, Photos libraries, `Library/Mobile Documents`, `Library/CloudStorage`);
   - protected exact names such as `Photos Library.photoslibrary`.
5. The path must be a descendant of an allowed root explicitly passed by the calling module. Roots themselves are protected.
6. Nested selections are coalesced so a folder and its child are not processed twice.
7. Each candidate is revalidated immediately before the move, so a changed filesystem is not trusted.
8. Cleanup uses `FileManager.trashItem`. A failure is reported per item; items are never silently skipped.

Permanent deletion is used **only** by Trash Manager, requires two separate confirmations, and still passes through the same validation pipeline.

`PathSafety.isProtected(_:allowPersonalData:)` exists because modules such as Clean Clutter should never touch mail or photos, while a future explicit export feature may need to read them. No shipped module passes `allowPersonalData: true` to a deletion call.

## Process and system changes

- **Startup Manager** reads launch agents and daemons and runs `launchctl enable` / `disable` for the current user's agents only. Apple jobs and system-level jobs are read-only. LUMORA never edits or deletes a launchd plist as part of toggling.
- **Performance Monitor** sends `SIGTERM` only after explicit confirmation, never to PID 1 or itself, and reports macOS permission failures instead of retrying with privilege.
- **Software Updater** runs Homebrew as the current user. It never runs `sudo`.
- **Trash Manager** is the only permanent-delete surface.
- **Browser Cleaner** refuses to modify a browser whose process is running and never touches passwords, Keychain, payment methods, or extension state.
- **Cloud Cleaner** is read-only: it measures and reveals cloud folders. `PathSafety` blocks those folders from deletion anyway.
- **Bookmark Manager** reads browser bookmark files and writes exports/backups under LUMORA's own Application Support directory. It does not write browser databases.

## Code signing and runtime

- App Sandbox is **off**. A general-purpose cleaner needs to inspect user-chosen folders and launchd state; sandboxing would make the advertised features impossible without broad user-selected-folder grants.
- Hardened Runtime is **on**.
- Local builds are ad-hoc signed (`CODE_SIGN_IDENTITY = "-"`).
- The bundle identifier is `com.lumora.mac`. A bundle-identifier change makes macOS treat the app as new for TCC, notifications, login items, Keychain service lookups, and saved state. The app copies its own database and preferences non-destructively but never copies permissions. See [REBRANDING.md](REBRANDING.md).
- Release builds should be signed with a Developer ID and notarized. See [BUILD.md](BUILD.md).

## Permissions

LUMORA asks for nothing at launch. Full Disk Access is optional and only improves coverage of protected system logs and caches. The permission screen explains exactly why it helps. Notification permission is requested only when the user enables notifications. Folder access prompts are triggered only by a user-initiated scan of that folder.

## Logging

`AppLog` uses `os.Logger`. Cleanup and scan messages include counts and sizes; they do not include file contents. The SQLite activity log is local and user-visible, and users can delete records.

## Reporting a problem

If you find a path that LUMORA proposes for deletion and should not, treat it as a security bug. Reproduce it with a temporary directory, capture the scan rule and the revalidation result, and open an issue with the paths redacted as needed. Do not test destructive behavior against real personal data.
