#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin ]]; then echo 'Build the macOS app on a Mac with Xcode/Command Line Tools.' >&2; exit 1; fi
if ! xcrun --find swift >/dev/null 2>&1; then echo 'Install Xcode or run xcode-select --install.' >&2; exit 1; fi
if [[ $(sw_vers -productVersion | cut -d. -f1) -lt 15 ]]; then echo 'macOS 15+ required.' >&2; exit 1; fi
args=(-c release --product QuotaBar)
case "${1:-}" in
  '') ;;
  --universal) args+=(--arch arm64 --arch x86_64);;
  *) echo 'Usage: scripts/build.sh [--universal]' >&2; exit 1;;
esac
swift build "${args[@]}"
bin=$(swift build "${args[@]}" --show-bin-path)
app="$PWD/dist/QuotaBar.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/QuotaBar" "$app/Contents/MacOS/QuotaBar"
chmod 755 "$app/Contents/MacOS/QuotaBar"
cp Info.plist "$app/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"; fi
/usr/bin/plutil -lint "$app/Contents/Info.plist"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  /usr/bin/codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$app"
else
  /usr/bin/codesign --force --sign - "$app"
fi
/usr/bin/codesign --verify --deep --strict "$app"
/usr/bin/file "$app/Contents/MacOS/QuotaBar"
echo "Built: $app"
