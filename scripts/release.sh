#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $(uname -s) != Darwin ]]; then
  echo 'Release packaging must run on macOS.' >&2
  exit 1
fi

version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
if [[ -z "$version" ]]; then
  echo 'Could not read CFBundleShortVersionString from Info.plist.' >&2
  exit 1
fi

identity="${SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  # Deduplicate SHA-1 hashes in case the same cert appears in multiple keychains.
  hashes=$(/usr/bin/security find-identity -v -p codesigning | awk '/"Developer ID Application:/ {print $2}' | sort -u)
  count=$(printf '%s\n' "$hashes" | grep -c . || true)
  if [[ "$count" -eq 1 ]]; then
    identity="$hashes"
  else
    echo 'Set SIGN_IDENTITY to your Developer ID Application certificate SHA-1 or name.' >&2
    echo 'Available identities:' >&2
    /usr/bin/security find-identity -v -p codesigning >&2
    exit 1
  fi
fi

if [[ "${SKIP_NOTARIZE:-0}" != "1" && -z "${NOTARY_PROFILE:-}" ]]; then
  cat >&2 <<'EOF'
Set NOTARY_PROFILE to a notarytool keychain profile name, e.g.:
  xcrun notarytool store-credentials "quotabar-notary" \
    --apple-id "you@example.com" \
    --team-id "YOUR_TEAM_ID" \
    --password "app-specific-password"

Then run:
  NOTARY_PROFILE="quotabar-notary" ./scripts/release.sh
EOF
  exit 1
fi

echo "==> Running checks..."
./scripts/check.sh

echo "==> Building universal release signed with $identity..."
SIGN_IDENTITY="$identity" ./scripts/build.sh --universal

app="$PWD/dist/QuotaBar.app"
archive="$PWD/dist/QuotaBar-${version}-universal.zip"
checksum="$archive.sha256"

rm -f "$archive" "$checksum"

if [[ "${SKIP_NOTARIZE:-0}" != "1" ]]; then
  submit_zip=$(mktemp -t quotabar-notary).zip
  trap 'rm -f "$submit_zip"' EXIT

  echo "==> Packaging for notarization..."
  /usr/bin/ditto -c -k --keepParent "$app" "$submit_zip"

  echo "==> Submitting to Apple notarization service..."
  /usr/bin/xcrun notarytool submit "$submit_zip" --keychain-profile "$NOTARY_PROFILE" --wait

  echo "==> Stapling notarization ticket..."
  /usr/bin/xcrun stapler staple "$app"
  /usr/bin/xcrun stapler validate "$app"

  echo "==> Assessing Gatekeeper acceptance..."
  /usr/sbin/spctl --assess --type execute --verbose=4 "$app"
else
  echo "==> SKIP_NOTARIZE=1: skipping notarization and stapling."
fi

echo "==> Creating release archive: $archive"
/usr/bin/ditto -c -k --keepParent "$app" "$archive"
(
  cd "$PWD/dist"
  /usr/bin/shasum -a 256 "$(basename "$archive")" > "$(basename "$checksum")"
)

echo "==> Release artifacts ready:"
echo "    $archive"
echo "    $checksum"
cat "$checksum"
