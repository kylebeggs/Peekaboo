#!/bin/zsh
# Generates the Xcode project and builds a Release app into /tmp/peekaboo-dd.
set -euo pipefail

cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null || {
  echo "xcodegen not found. Install it with: brew install xcodegen" >&2
  exit 1
}
# Fails when only the Command Line Tools are selected, or Xcode has not been set up yet.
xcodebuild -version >/dev/null || {
  echo "A full Xcode install is required (the Command Line Tools are not enough)." >&2
  echo "If Xcode is installed, run:" >&2
  echo "  sudo xcode-select -s /Applications/Xcode.app" >&2
  echo "  sudo xcodebuild -runFirstLaunch" >&2
  exit 1
}

xcodegen generate
xcodebuild -project Peekaboo.xcodeproj -scheme Peekaboo -configuration Release \
  -derivedDataPath /tmp/peekaboo-dd build
