# LUMORA Privacy

LUMORA is designed so that using it does not create a record anywhere except on your Mac.

## What stays local

- File names, paths, sizes, hashes, duplicate groups, photo measurements, and scan results.
- Browser profile names and artifact sizes. Browser cookies, history, and passwords are never read for cleanup and never exported.
- Startup item inventory and state.
- Disk and performance samples.
- Update history, activity log, exclusions, automations, and bookmark backups.
- The SQLite database at `~/Library/Application Support/LUMORA/LUMORA.sqlite`.

## What leaves the Mac

Nothing by default.

The only outbound requests are:

1. **Update checks you start.** LUMORA reads the `SUFeedURL` that an installed app already declares in its `Info.plist`, downloads that appcast, and compares versions. It also runs `brew outdated` using your existing Homebrew installation. These requests go to the vendor's feed or to Homebrew's configured endpoints, exactly as those tools would on their own.
2. **Links you click.** Opening a release page, the App Store, or a Homebrew page opens your browser.

There is no analytics, telemetry, crash reporting, account, sync, advertising, or remote configuration. LUMORA ships without any third-party networking SDK.

## Cloud data

Cloud Cleaner inspects local synced folders through the filesystem. It does not authenticate to iCloud, Dropbox, Google Drive, or OneDrive, does not call their APIs, and does not upload file names or contents. It reports sizes and reveals items in Finder. `PathSafety` blocks those folders from every deletion path.

The `cloud_connections` table and `KeychainStore` exist only as infrastructure for an explicitly configured integration. The shipped build creates no cloud accounts and stores no tokens.

## Photos

Photo Analyzer decodes a small thumbnail with ImageIO and runs Apple's Vision framework on-device. Pixel data and feature prints stay in memory. The database stores measurements (sharpness, luminance, contrast, dimensions, hashes), not image data or face/object labels.

## Browser data

Browser Cleaner reads profile metadata and artifact sizes. History, cookies, sessions, local storage, and form data are opt-in categories, and the module refuses to touch them while the browser is running. It never reads or modifies saved passwords, payment methods, Keychain items, or extension state. Bookmark Manager reads bookmark files and writes exports to a location you choose.

## Permissions

- **Full Disk Access** is optional. It is used to reach system caches and logs that macOS otherwise hides. Without it, modules skip what they cannot read and say so.
- **Notifications** are requested only if you turn on notifications.
- **Folder prompts** appear only when you scan that folder.
- LUMORA never asks for administrator credentials, never installs a privileged helper, and never disables SIP, Gatekeeper, FileVault, or TCC.

## Deleting your data

You can remove individual scan sessions and activity entries in Scan History, remove bookmark backups in Bookmark Manager, and delete the database file from Settings or Finder. Removing the app and its Application Support folder leaves nothing behind. There is no server-side copy to delete.

## Children and sensitive data

LUMORA does not build a profile, infer identity, or classify personal content beyond "soft focus / dark / low contrast". It is not a monitoring tool and does not run in the background when closed.

## Changes

If a future version adds a feature that requires network access, it must be opt-in, documented here, and visible in the UI before it runs. The default remains local-only.
