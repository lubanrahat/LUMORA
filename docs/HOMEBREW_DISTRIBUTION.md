# LUMORA Homebrew Distribution

This document is the production runbook for signing, notarizing, packaging, releasing, and publishing LUMORA through Homebrew.

## Current status

As of 2026-12-07:

- The app version is `0.1.0` and the bundle identifier is `com.lumora.mac`.
- The repository is `https://github.com/lubanrahat/LUMORA`.
- The tap contents are staged at `../homebrew-lumora`, but the remote repository `lubanrahat/homebrew-lumora` does **not** exist yet.
- No signed `v0.1.0` release exists.
- No Developer ID Application certificate or notarization credentials are present on this machine.
- The cask checksum is intentionally pending. Do not publish the tap until the real release checksum replaces it.

The final installation command, once the release and tap are published, is:

```sh
brew install --cask lubanrahat/lumora/lumora
```

## Artifact contract

The Homebrew cask downloads exactly this asset from the GitHub Release:

```text
LUMORA.zip
└── LUMORA.app/
```

- `LUMORA.app` must be at the root of the archive.
- The app must be Developer ID signed with hardened runtime enabled.
- The app must be notarized and the ticket stapled before the final ZIP is created.
- The release must include `LUMORA.zip.sha256`.
- The cask must use the real checksum. Never use `sha256 :no_check` for a stable release.

## Project facts

| Item | Value |
| --- | --- |
| Xcode project | `LUMORA.xcodeproj` |
| Shared scheme | `LUMORA` |
| Swift | Swift 6 language mode |
| Deployment target | macOS 13.0 |
| Architectures | `arm64` and `x86_64` universal Release build |
| Bundle identifier | `com.lumora.mac` |
| App bundle | `LUMORA.app` |
| Executable | `LUMORA` |
| Hardened Runtime | Enabled |
| App Sandbox | Disabled |
| Entitlements file | None |
| Embedded frameworks/helpers | None |
| Data directory | `~/Library/Application Support/LUMORA` |
| Preferences | `~/Library/Preferences/com.lumora.mac.plist` |
| Caches | `~/Library/Caches/com.lumora.mac` |
| Saved state | `~/Library/Saved Application State/com.lumora.mac.savedState` |

The app has no embedded frameworks or helper applications, so signing is limited to the main app bundle. Xcode's archive/export flow signs it directly.

## Prerequisites

- macOS with a current Xcode that supports the modern `project.xcproj` format. This project was built with Xcode 27.2.
- An Apple Developer Program membership.
- A `Developer ID Application` certificate and its private key in the login Keychain.
- An Apple ID and an app-specific password for notarization, or a stored `notarytool` keychain profile.
- Homebrew for local cask validation.
- GitHub repository access for `lubanrahat/LUMORA` and `lubanrahat/homebrew-lumora`.

## Required GitHub Actions secrets

Configure these in the main repository under **Settings → Secrets and variables → Actions**.

| Secret | Required | Purpose |
| --- | --- | --- |
| `APPLE_TEAM_ID` | Yes | Apple Developer team identifier used by `codesign` and notarytool. |
| `APPLE_ID` | Yes | Apple ID used by notarytool. |
| `APPLE_APP_SPECIFIC_PASSWORD` | Yes | App-specific password for the Apple ID. Never use the account password. |
| `DEVELOPER_ID_APPLICATION` | Yes | Full identity, for example `Developer ID Application: Name (TEAMID)`. |
| `DEVELOPER_ID_APPLICATION_P12_BASE64` | Hosted runners | Base64-encoded `.p12` containing the Developer ID certificate and private key. If omitted, the runner must already have the certificate installed. |
| `DEVELOPER_ID_APPLICATION_P12_PASSWORD` | With P12 | Password used when exporting/importing the `.p12`. |
| `KEYCHAIN_PASSWORD` | With P12 | Random password for the temporary GitHub Actions keychain. Not a user password. |
| `TAP_GITHUB_TOKEN` | Tap automation | Fine-grained PAT with **Contents: Read and write** on `lubanrahat/homebrew-lumora` only. |

Do not put any of these values in the repository, workflow files, scripts, release notes, or logs.

### Export the certificate for CI

In Keychain Access, export the `Developer ID Application` certificate and private key as a password-protected `.p12`, then encode it:

```sh
base64 -i DeveloperID.p12 | pbcopy
```

Paste the clipboard value into `DEVELOPER_ID_APPLICATION_P12_BASE64`. Store the `.p12` password in `DEVELOPER_ID_APPLICATION_P12_PASSWORD`. Delete the local `.p12` after uploading the secret.

## Local ad-hoc build versus public release

`./scripts/build-release.sh` produces an ad-hoc signed app for local testing only. It is not suitable for public distribution and will not pass Gatekeeper on another Mac.

Public releases must use `./scripts/notarize.sh`, which requires Developer ID credentials.

## Signing setup

1. Confirm the identity is installed:

   ```sh
   security find-identity -v -p codesigning
   ```

   You need a line containing `Developer ID Application: ... (TEAMID)`.

2. Set the identity and team for the release command:

   ```sh
   export APPLE_TEAM_ID="YOURTEAMID"
   export DEVELOPER_ID_APPLICATION="Developer ID Application: Your Name (YOURTEAMID)"
   ```

The project has no entitlements file. Do not add unnecessary entitlements. Full Disk Access is a TCC permission granted by the user, not an entitlement.

## Notarization setup

Use either a stored keychain profile or environment credentials.

### Option A: stored profile

```sh
xcrun notarytool store-credentials LUMORA-notary \
  --apple-id "you@example.com" \
  --team-id "YOURTEAMID" \
  --password "app-specific-password"

export NOTARY_PROFILE="LUMORA-notary"
```

### Option B: environment credentials

```sh
export APPLE_ID="you@example.com"
export APPLE_APP_SPECIFIC_PASSWORD="xxxx-xxxx-xxxx-xxxx"
export APPLE_TEAM_ID="YOURTEAMID"
```

The script requires a notarytool keychain profile or Apple ID credentials; it never reads credentials from the repository.

## Build, sign, notarize, staple, and package

From the repository root:

```sh
APPLE_TEAM_ID="YOURTEAMID" \
DEVELOPER_ID_APPLICATION="Developer ID Application: Your Name (YOURTEAMID)" \
NOTARY_PROFILE="LUMORA-notary" \
VERSION="0.1.0" \
./scripts/notarize.sh
```

The script:

1. Archives a Release build with `ARCHS="arm64 x86_64"` and `ONLY_ACTIVE_ARCH=NO`.
2. Enables hardened runtime and timestamped Developer ID signing.
3. Exports the app with the `developer-id` method.
4. Verifies the bundle identifier, version, signature authority, hardened runtime, and both architectures.
5. Creates a pre-notarization ZIP.
6. Submits to Apple with `notarytool --wait`.
7. Requires the final status to be `Accepted`; otherwise it prints the notary log and exits non-zero.
8. Staples and validates the ticket.
9. Runs `spctl --assess`.
10. Calls the Homebrew packaging script with Developer ID enforcement enabled.

It never reports success unless Apple returns `Accepted`.

## ZIP packaging

To package an already signed app:

```sh
REQUIRE_DEVELOPER_ID=1 \
./scripts/package-app-for-homebrew.sh build/export/LUMORA.app dist
```

The script:

- requires a bundle named `LUMORA.app`;
- validates `CFBundleIdentifier`, `CFBundleName`, and `CFBundleExecutable`;
- verifies the code signature;
- optionally requires a Developer ID authority;
- uses `ditto` so extended attributes and resource forks are preserved;
- places `LUMORA.app` at the archive root;
- rejects unexpected top-level entries;
- validates the ZIP integrity;
- writes `LUMORA.zip` and `LUMORA.zip.sha256`.

Output:

```text
Archive:  .../dist/LUMORA.zip
SHA-256:  <64 hex characters>
Checksum: .../dist/LUMORA.zip.sha256
```

## Create the GitHub Release

The normal path is a tag push:

```sh
git tag v0.1.0
git push origin v0.1.0
```

The `Release` workflow runs the test suite, builds, signs, notarizes, staples, verifies, packages, creates the release, and uploads `LUMORA.zip` and `LUMORA.zip.sha256`.

The workflow derives the marketing version from the tag (`v0.1.0` → `0.1.0`) and passes it to the build. If secrets are missing, the workflow fails during preflight with the exact missing secret names; it does not publish an unsigned artifact.

You can also create the release manually:

1. Run `./scripts/notarize.sh`.
2. Create a GitHub Release for `v0.1.0`.
3. Upload `dist/LUMORA.zip` and `dist/LUMORA.zip.sha256`.
4. Copy the SHA-256 into the release notes.

Do not create the tap cask until the release asset exists and its checksum is known.

## Create the Homebrew Tap

The tap is a separate repository:

```text
lubanrahat/homebrew-lumora
└── Casks/
    └── lumora.rb
```

The local contents are staged at `../homebrew-lumora` relative to the main repository. The remote repository does not exist yet.

### 1. Create the empty remote repository

Create a public repository named `homebrew-lumora` under `lubanrahat` at:

```text
https://github.com/new
```

Do not initialize it with a README, license, or `.gitignore`; this repository already has those files.

If you use the GitHub CLI:

```sh
gh repo create lubanrahat/homebrew-lumora --public \
  --description "Homebrew tap for LUMORA" \
  --homepage "https://github.com/lubanrahat/LUMORA"
```

### 2. Replace the pending checksum

After the release exists:

```sh
cd /path/to/LUMORA
./scripts/update-homebrew-cask.sh \
  --tap-dir /path/to/homebrew-lumora \
  --version 0.1.0 \
  --sha256 "$(shasum -a 256 /path/to/LUMORA.zip | awk '{print $1}')" \
  --audit
```

The script writes `Casks/lumora.rb`, validates Ruby syntax, and can run a Homebrew audit. Homebrew 7 no longer accepts a cask file path for `brew audit`; the script taps the local tap, trusts it, and audits the cask by token. The `--new` audit additionally checks whether a cask is eligible for the official `homebrew/cask` repository, including repository notability, so it is not the right gate for a new third-party tap. Use the standard audit for this tap:

```sh
brew audit --cask lubanrahat/lumora/lumora
```

### 3. Push the tap

```sh
cd /path/to/homebrew-lumora
git remote add origin https://github.com/lubanrahat/homebrew-lumora.git
git add Casks/lumora.rb README.md LICENSE
git commit -m "Add LUMORA cask 0.1.0"
git push -u origin main
```

Never push the staged cask while its checksum is `PENDING_RELEASE_SHA256`.

## Cask update procedure

### Automated

1. Publish the signed release.
2. Copy the SHA-256 from the release's `LUMORA.zip.sha256`.
3. In the main repository, run **Actions → Update Homebrew Tap → Run workflow** with:
   - version: `0.1.0`
   - sha256: the release checksum
4. The workflow verifies that `v0.1.0` exists and contains both assets, checks the checksum, clones the tap, updates the cask, audits it, commits, and pushes.

This requires `TAP_GITHUB_TOKEN` with contents-write access to the tap only. The workflow is manual by design; it cannot publish a cask for a release that does not exist.

### Manual

```sh
./scripts/update-homebrew-cask.sh \
  --tap-dir /path/to/homebrew-lumora \
  --version 0.1.0 \
  --sha256 "<real-sha256>" \
  --audit

cd /path/to/homebrew-lumora
git diff
git add Casks/lumora.rb
git commit -m "Update LUMORA to 0.1.0"
git push origin main
```

## Installation testing

After the tap and release are published:

```sh
brew tap lubanrahat/lumora
brew install --cask lubanrahat/lumora/lumora
```

Homebrew 7 protects third-party taps. It may ask you to trust the tap or cask on first use. If your Homebrew version requires an explicit step, trust the tap once and then install:

```sh
brew trust --tap lubanrahat/lumora
brew install --cask lubanrahat/lumora/lumora
```

Or use the fully qualified install command without a separate `brew tap`:

```sh
brew install --cask lubanrahat/lumora/lumora
```

Verify:

```sh
codesign --verify --deep --strict --verbose=2 /Applications/LUMORA.app
codesign -dv --verbose=4 /Applications/LUMORA.app 2>&1 | grep "Authority=Developer ID Application"
spctl --assess --type execute --verbose=4 /Applications/LUMORA.app
defaults read /Applications/LUMORA.app/Contents/Info.plist CFBundleShortVersionString
open /Applications/LUMORA.app
```

Upgrade and uninstall:

```sh
brew upgrade --cask lumora
brew uninstall --cask lumora
brew uninstall --cask --zap lumora
```

`--zap` removes only LUMORA-owned application data. It does not remove documents, photos, browser profiles, or other applications. Turn off “Open LUMORA at login” before uninstalling if it was enabled.

Do not claim installation success until the cask has been installed and the app launched.

## Troubleshooting

### The release workflow fails immediately

Check the preflight error. It names each missing secret. See [Required GitHub Actions secrets](#required-github-actions-secrets).

### `xcodebuild` cannot open the project

The project uses the modern `project.xcproj` format and requires Xcode 27 or newer. Use a runner or Mac with a compatible Xcode.

### Signing fails with “no identity found”

- Confirm `DEVELOPER_ID_APPLICATION` exactly matches the identity shown by `security find-identity -v -p codesigning`.
- On hosted runners, provide `DEVELOPER_ID_APPLICATION_P12_BASE64` and its password, or preinstall the certificate on a self-hosted runner.
- Confirm `APPLE_TEAM_ID` matches the certificate's team.

### Notarization is `Invalid`

The script prints the notary log. Common causes are a missing hardened runtime, an unsigned nested component, a malformed ZIP, or a certificate that is not a Developer ID Application certificate. Fix the cause and rerun; do not bypass notarization.

### `spctl` rejects the app

The app is not signed with a Developer ID, not notarized, or the ticket was not stapled. Do not disable Gatekeeper. Rerun `./scripts/notarize.sh`.

### `brew install` fails with HTTP 404 for `LUMORA.zip`

This is expected before the first release is published. The cask URL is:

```text
https://github.com/lubanrahat/LUMORA/releases/download/v0.1.0/LUMORA.zip
```

It returns 404 when the `v0.1.0` release, or the `LUMORA.zip` asset on that release, does not exist. Confirm the current state:

```sh
curl -sS https://api.github.com/repos/lubanrahat/LUMORA/releases
git ls-remote --tags origin
```

An empty release list and no `v0.1.0` tag mean the cask cannot install yet. Do not change the URL to a file that does not exist and do not remove the checksum. Publish the signed and notarized release first, then update the tap with its checksum.

A locally force-tapped staging copy also produces this error. Check where the tap is coming from:

```sh
ls -ld /opt/homebrew/Library/Taps/lubanrahat/homebrew-lumora
```

If that path is a local checkout rather than a clone of a real remote, you are testing the staging cask, not a published tap. To test the app before the release exists, run the built app directly:

```sh
open build/export/LUMORA.app
```

### The cask checksum does not match

Download `LUMORA.zip` and `LUMORA.zip.sha256` from the same release, verify with `shasum -a 256 -c LUMORA.zip.sha256`, and regenerate the cask with the release checksum.

### `brew audit` reports the pending checksum

That is expected before the release exists. Run the cask update script with the real SHA-256. `PENDING_RELEASE_SHA256` must never be pushed to the public tap.

Homebrew 7 also disables `brew audit <path>`. Tap the local tap and audit by token:

```sh
brew tap --force lubanrahat/lumora /path/to/homebrew-lumora
brew trust --tap lubanrahat/lumora
brew audit --cask lubanrahat/lumora/lumora
```

The `--new` flag is intended for submission to the official `homebrew/cask` repository and includes a repository-notability check. A small but valid third-party tap can fail that check even when the cask itself is correct; use the standard audit above.

### Homebrew refuses to load the untrusted tap

Homebrew 7 protects third-party taps. Trust the tap once after verifying that `https://github.com/lubanrahat/homebrew-lumora` is the repository you expect:

```sh
brew trust --tap lubanrahat/lumora
```

Do not trust taps you do not recognize.

### Homebrew cannot find the tap

- Confirm `https://github.com/lubanrahat/homebrew-lumora` exists and is public.
- Confirm the cask is at `Casks/lumora.rb` on the default branch.
- Run `brew update` and retry.

### App permissions after install

The bundle identifier is `com.lumora.mac`. Full Disk Access and other TCC permissions are granted per app identity and must be approved on each Mac. They are not part of the cask.

## Security rules

- Public releases use Developer ID signing and notarization, never ad-hoc signing.
- Gatekeeper, SIP, and macOS privacy permissions are never disabled or bypassed.
- No certificate, private key, app-specific password, or GitHub token is committed to the repository.
- Release workflows do not print secrets.
- The cask never uses `sha256 :no_check` for a stable release.
- The tap update workflow verifies the release asset and checksum before changing the cask.
- Uninstall/zap removes only LUMORA-owned data.
- The app remains free of mandatory accounts and subscriptions.

## Remaining manual actions

1. Install a valid Developer ID Application certificate and export its `.p12` for CI.
2. Add all required GitHub Actions secrets listed above.
3. Create the empty `lubanrahat/homebrew-lumora` repository.
4. Push the release workflow and tag `v0.1.0` only after secrets are configured.
5. Confirm Apple returns `Accepted`; the workflow will staple and verify automatically.
6. Run the tap update workflow or the manual cask update script with the real checksum.
7. Push the tap, then install with `brew install --cask lubanrahat/lumora/lumora` and launch the app.
