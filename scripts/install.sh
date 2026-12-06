#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -s) == Darwin ]] || { echo 'macOS required'; exit 1; }
if [[ ! -d dist/QuotaBar.app ]]; then scripts/build.sh; fi
if pgrep -x QuotaBar >/dev/null; then echo 'Quit QuotaBar using its menu, then run install.sh again.' >&2; exit 1; fi
mkdir -p "$HOME/Applications"
# Use a per-user application directory: no sudo and no replacement of unrelated apps.
app="$HOME/Applications/QuotaBar.app"
if [[ -e "$app" ]]; then
  id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)
  [[ "$id" == 'net.toolinbox.quota-bar' || "$id" == 'com.quota-bar.local' ]] || { echo "Refusing to replace an unrelated app: $app" >&2; exit 1; }
fi
/usr/bin/ditto dist/QuotaBar.app "$app"
/usr/bin/codesign --verify --strict "$app"
open "$app"
echo "Installed: $app"
