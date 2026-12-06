#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  cat <<'EOF'
Usage:
  scripts/release.sh [--publish <vX.Y.Z>] [--notes-file <path>] [--draft] [--dry-run]

Modes:
  (default)            Build, sign, notarize, and package the current Info.plist version.
  --publish <vX.Y.Z>   Bump Info.plist, run tests, build/sign/notarize/package, commit,
                       tag, push, and create a GitHub Release with auto-generated notes.

Options:
  --notes-file <path>  Use custom Markdown file for GitHub Release notes.
  --draft              Create the GitHub Release as a draft (with --publish).
  --dry-run            Preview version bump and auto-generated Release notes (with --publish).
  -h, --help           Show this help.

Environment:
  NOTARY_PROFILE       notarytool keychain profile (default: quotabar-notary).
  SIGN_IDENTITY        Developer ID Application SHA-1 or name (auto-detected if unique).
  SKIP_NOTARIZE=1      Skip Apple notarization and stapling (local testing only).
EOF
}

publish_arg=""
custom_notes=""
is_draft=0
dry_run=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --publish)
      [[ $# -ge 2 ]] || { echo '--publish requires a version (e.g. v0.1.1)' >&2; exit 1; }
      publish_arg="$2"
      shift 2
      ;;
    --notes-file)
      [[ $# -ge 2 ]] || { echo '--notes-file requires a file path' >&2; exit 1; }
      custom_notes="$2"
      [[ -f "$custom_notes" ]] || { echo "Notes file not found: $custom_notes" >&2; exit 1; }
      shift 2
      ;;
    --draft)
      is_draft=1
      shift
      ;;
    --dry-run)
      dry_run=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ $(uname -s) != Darwin ]]; then
  echo 'Release packaging must run on macOS.' >&2
  exit 1
fi

repo_url() {
  local remote
  remote=$(git remote get-url origin 2>/dev/null || true)
  remote="${remote%.git}"
  if [[ "$remote" =~ ^git@github\.com:(.+)$ ]]; then
    echo "https://github.com/${BASH_REMATCH[1]}"
  elif [[ "$remote" =~ ^https://github\.com/(.+)$ ]]; then
    echo "https://github.com/${BASH_REMATCH[1]}"
  else
    echo ""
  fi
}

generate_notes() {
  local ver="$1"
  local tag="$2"
  local prev_tag="$3"
  local commits="$4"
  local sha_line="$5"
  local url
  url=$(repo_url)

  echo "## What's Changed"
  if [[ -n "$commits" ]]; then
    printf '%s\n' "$commits"
  else
    echo "- Maintenance release."
  fi
  echo
  if [[ -n "$prev_tag" && -n "$url" ]]; then
    echo "**Full Changelog**: ${url}/compare/${prev_tag}...${tag}"
    echo
  fi
  cat <<EOF
## Installation
1. Download \`QuotaBar-v${ver}.zip\` below (Apple Silicon & Intel, signed with Apple Developer ID and notarized).
2. Unzip and drag \`QuotaBar.app\` into \`/Applications\` (or \`~/Applications\`).
3. Launch **QuotaBar**.

## Checksum (SHA-256)
\`\`\`
${sha_line}
\`\`\`
EOF
}

prev_tag=""
commits=""
version=""
tag=""
bumped_plist=0

cleanup() {
  if [[ -n "${submit_zip:-}" && -f "${submit_zip:-}" ]]; then rm -f "$submit_zip"; fi
  if [[ -n "${generated_notes:-}" && -f "${generated_notes:-}" ]]; then rm -f "$generated_notes"; fi
  if [[ "$bumped_plist" -eq 1 ]]; then
    git checkout -- Info.plist 2>/dev/null || true
  fi
}
trap cleanup EXIT

if [[ -n "$publish_arg" ]]; then
  version="${publish_arg#v}"
  if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
    echo "Invalid version '$publish_arg'. Expected semantic version like v0.1.1 or 0.1.1." >&2
    exit 1
  fi
  tag="v${version}"

  if [[ "$dry_run" -eq 0 ]]; then
    if ! command -v gh >/dev/null 2>&1; then
      echo 'GitHub CLI (gh) is required for --publish. Install it and run: gh auth login' >&2
      exit 1
    fi
    if ! gh auth status >/dev/null 2>&1; then
      echo 'GitHub CLI is not authenticated. Run: gh auth login' >&2
      exit 1
    fi
    if [[ -n "$(git status --porcelain)" ]]; then
      echo 'Working tree is not clean. Commit or stash changes before running --publish.' >&2
      exit 1
    fi
  fi

  if git rev-parse "$tag" >/dev/null 2>&1; then
    echo "Tag $tag already exists." >&2
    exit 1
  fi

  prev_tag=$(git describe --tags --abbrev=0 2>/dev/null || true)
  if [[ -n "$prev_tag" ]]; then
    commits=$(git log "${prev_tag}..HEAD" --no-merges --pretty=format:'- %s (`%h`)')
  else
    commits=$(git log --no-merges --pretty=format:'- %s (`%h`)')
  fi

  if [[ "$dry_run" -eq 1 ]]; then
    echo "==> Dry run for $tag (previous tag: ${prev_tag:-none})"
    echo
    if [[ -n "$custom_notes" ]]; then
      cat "$custom_notes"
    else
      generate_notes "$version" "$tag" "$prev_tag" "$commits" "<sha256>  QuotaBar-v${version}.zip"
    fi
    exit 0
  fi
else
  version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
  if [[ -z "$version" ]]; then
    echo 'Could not read CFBundleShortVersionString from Info.plist.' >&2
    exit 1
  fi
  tag="v${version}"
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

notary_profile="${NOTARY_PROFILE:-quotabar-notary}"
if [[ "${SKIP_NOTARIZE:-0}" != "1" && -z "$notary_profile" ]]; then
  echo 'NOTARY_PROFILE cannot be empty.' >&2
  exit 1
fi

if [[ -n "$publish_arg" ]]; then
  cur_build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Info.plist)
  next_build=$((cur_build + 1))
  echo "==> Updating Info.plist to v${version} (build ${next_build})..."
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${version}" Info.plist
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${next_build}" Info.plist
  bumped_plist=1
fi

echo "==> Running checks..."
./scripts/check.sh

echo "==> Building universal release signed with $identity..."
SIGN_IDENTITY="$identity" ./scripts/build.sh --universal

app="$PWD/dist/QuotaBar.app"
archive="$PWD/dist/QuotaBar-v${version}.zip"
checksum="$archive.sha256"

rm -f "$archive" "$checksum"

if [[ "${SKIP_NOTARIZE:-0}" != "1" ]]; then
  submit_zip=$(mktemp -t quotabar-notary).zip

  echo "==> Packaging for notarization..."
  /usr/bin/ditto -c -k --keepParent "$app" "$submit_zip"

  echo "==> Submitting to Apple notarization service (profile: $notary_profile)..."
  /usr/bin/xcrun notarytool submit "$submit_zip" --keychain-profile "$notary_profile" --wait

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

sha_line=$(cat "$checksum")
echo "==> Release artifacts ready:"
echo "    $archive"
echo "    $checksum"
echo "    $sha_line"

if [[ -n "$publish_arg" ]]; then
  notes_file="$custom_notes"
  if [[ -z "$notes_file" ]]; then
    generated_notes=$(mktemp -t quotabar-notes).md
    generate_notes "$version" "$tag" "$prev_tag" "$commits" "$sha_line" > "$generated_notes"
    notes_file="$generated_notes"
  fi

  echo "==> Committing version bump and creating tag $tag..."
  git add Info.plist
  git commit -m "Release ${tag}"
  bumped_plist=0
  git tag -a "$tag" -m "QuotaBar ${tag}"

  echo "==> Pushing commit and tag to origin..."
  git push origin HEAD --tags

  echo "==> Creating GitHub Release $tag..."
  gh_args=(release create "$tag" "$archive" "$checksum" --title "QuotaBar ${tag}" --notes-file "$notes_file")
  if [[ "$is_draft" -eq 1 ]]; then
    gh_args+=(--draft)
  fi
  gh "${gh_args[@]}"
fi
