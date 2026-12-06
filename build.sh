#!/bin/zsh
# Builds build/AudioFocus.app (no Xcode project needed). Usage: ./build.sh [--install]
set -euo pipefail
cd "$(dirname "$0")"

APP=build/AudioFocus.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

clang -dynamiclib -fobjc-arc -O2 -Wall -framework Foundation \
  Helper/MRHelper.m -o "$APP/Contents/Resources/MRHelper.dylib"
cp Helper/mrhelper.pl "$APP/Contents/Resources/"

swiftc -O -target arm64-apple-macos14.0 \
  -framework AppKit -framework SwiftUI -framework ApplicationServices -framework ServiceManagement -framework Network \
  Sources/*.swift -o "$APP/Contents/MacOS/AudioFocus"

cp Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# The helper is loaded by /usr/bin/perl, which accepts an ad-hoc signature.
codesign --force -s - "$APP/Contents/Resources/MRHelper.dylib"
# Signing (as in MonitorControl): the first "Apple Development" identity in the keychain, so the
# Accessibility permission survives rebuilds; otherwise ad-hoc. Override with CODESIGN_IDENTITY.
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "Built $APP (signed: $([ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ] && echo "Apple Development" || echo ad-hoc))"

# Browser extension for Zen/Firefox (unsigned: needs xpinstall.signatures.required = false).
rm -f build/AudioFocus.xpi
(cd Extension && zip -q -X ../build/AudioFocus.xpi manifest.json background.js content.js popup.html popup.css popup.js icons/*.png)
echo "Built build/AudioFocus.xpi"

if [ "${1:-}" = "--install" ]; then
  # Replaces /Applications/AudioFocus.app and starts the installed copy.
  pkill -x AudioFocus && sleep 1 || true
  rm -rf /Applications/AudioFocus.app
  ditto "$APP" /Applications/AudioFocus.app
  open /Applications/AudioFocus.app
  echo "Installed /Applications/AudioFocus.app"
fi
