#!/bin/bash
#
# update-homebrew-cask.sh — write the LUMORA cask into a Homebrew tap.
#
# Usage:
#   scripts/update-homebrew-cask.sh \
#     --tap-dir /path/to/homebrew-lumora \
#     --version 0.1.0 \
#     --sha256 <sha256-of-LUMORA.zip> \
#     [--audit]
#
# The script refuses placeholder or malformed checksums and never pushes to a
# remote. Review the generated Casks/lumora.rb and run the audit before
# committing the tap.
#
set -euo pipefail

TAP_DIR=""
VERSION=""
SHA256=""
RUN_AUDIT=0

usage() {
    echo "usage: $0 --tap-dir <path> --version <x.y.z> --sha256 <64-hex> [--audit]" >&2
    exit 2
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --tap-dir)   TAP_DIR="${2:-}"; shift 2 ;;
        --version)   VERSION="${2:-}"; shift 2 ;;
        --sha256)    SHA256="${2:-}"; shift 2 ;;
        --audit)     RUN_AUDIT=1; shift ;;
        -h|--help)   usage ;;
        *)           echo "error: unknown argument: $1" >&2; usage ;;
    esac
done

[[ -n "$TAP_DIR" ]] || usage
[[ -n "$VERSION" ]] || usage
[[ -n "$SHA256" ]] || usage

[[ -d "$TAP_DIR" ]] || { echo "error: tap directory not found: $TAP_DIR" >&2; exit 1; }

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] \
    || { echo "error: invalid version '$VERSION'" >&2; exit 1; }

SHA256="$(printf '%s' "$SHA256" | tr '[:upper:]' '[:lower:]')"
[[ "$SHA256" =~ ^[0-9a-f]{64}$ ]] \
    || { echo "error: sha256 must be 64 hexadecimal characters" >&2; exit 1; }

CASK_DIR="$TAP_DIR/Casks"
CASK="$CASK_DIR/lumora.rb"
mkdir -p "$CASK_DIR"

TMP="$CASK.tmp"
cat > "$TMP" <<RUBY
cask "lumora" do
  version "$VERSION"
  sha256 "$SHA256"

  url "https://github.com/lubanrahat/LUMORA/releases/download/v#{version}/LUMORA.zip"
  name "LUMORA"
  desc "Native cleaner and optimization utility"
  homepage "https://github.com/lubanrahat/LUMORA"

  depends_on macos: :ventura

  app "LUMORA.app"

  uninstall quit: "com.lumora.mac"

  zap trash: [
    "~/Library/Application Support/LUMORA",
    "~/Library/Caches/com.lumora.mac",
    "~/Library/Preferences/com.lumora.mac.plist",
    "~/Library/Saved Application State/com.lumora.mac.savedState",
  ]
end
RUBY

/usr/bin/ruby -c "$TMP" >/dev/null
mv "$TMP" "$CASK"

echo "Updated: $CASK"
echo "Version: $VERSION"
echo "SHA-256: $SHA256"

if [[ "$RUN_AUDIT" == "1" ]]; then
    command -v brew >/dev/null 2>&1 || { echo "error: Homebrew is required for --audit" >&2; exit 1; }
    if [[ ! -d "$TAP_DIR/.git" ]]; then
        echo "error: --audit requires --tap-dir to be a git checkout (Homebrew taps are cloned as git repositories)" >&2
        exit 1
    fi
    echo "==> Tapping local tap for audit"
    brew tap --force lubanrahat/lumora "$TAP_DIR" >/dev/null
    brew trust --tap lubanrahat/lumora >/dev/null
    echo "==> Auditing cask"
    brew audit --cask lubanrahat/lumora/lumora
fi

echo
echo "Next: review, commit, and push the tap only after the release asset exists."
