# LUMORA Homebrew Cask template.
#
# This file is a template, not a published cask. Replace every placeholder
# below before publishing it in a tap:
#
#   __VERSION__       Release version, for example 1.0.0
#   __SHA256__        SHA-256 of the LUMORA.zip release artifact
#   __DOWNLOAD_URL__  Direct URL to LUMORA.zip
#   __PROJECT_URL__   Project or release homepage
#
# Artifact contract: the GitHub release must contain LUMORA.zip, whose only
# top-level item is LUMORA.app. No URL, repository, version, or checksum is
# invented here on purpose.
cask "lumora" do
  version "__VERSION__"
  sha256 "__SHA256__"

  url "__DOWNLOAD_URL__"
  name "LUMORA"
  desc "Native macOS system cleaner and optimization utility"
  homepage "__PROJECT_URL__"

  depends_on macos: ">= :ventura"

  app "LUMORA.app"

  uninstall quit: "com.lumora.mac"

  zap trash: [
    "~/Library/Application Support/LUMORA",
    "~/Library/Caches/com.lumora.mac",
    "~/Library/Preferences/com.lumora.mac.plist",
    "~/Library/Saved Application State/com.lumora.mac.savedState",
  ]
end
