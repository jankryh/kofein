#!/bin/bash
# release.sh — build, sign, notarize, zip and publish a GitHub Release that Kofein's updater picks up.
#
#   1. bump ./VERSION (e.g. 1.2.0 -> 1.3.0) and commit
#   2. ./release.sh "What changed in this version"
#
# Requires: gh (authenticated), a clean git tree.
# Notarization (recommended for public releases) needs a Developer ID certificate in the keychain and a
# notarytool profile, created once with:
#   xcrun notarytool store-credentials kofein-notary --apple-id <you@example.com> --team-id <TEAMID>
# Override the profile name with NOTARY_PROFILE=..., skip notarization with NOTARIZE=0.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="$(tr -d '[:space:]' < VERSION)"
TAG="v$VERSION"
# Release notes: argument, else the matching section of CHANGELOG.md.
changelog_section() { awk -v hdr="## [$1]" 'index($0, hdr) == 1 {f=1; next} /^## \[/ {f=0} f' CHANGELOG.md; }
NOTES="${1:-$(changelog_section "$VERSION")}"
[[ -n "$NOTES" ]] || NOTES="Kofein $VERSION"
NOTARY_PROFILE="${NOTARY_PROFILE:-kofein-notary}"
NOTARIZE="${NOTARIZE:-1}"

[[ -z "$(git status --porcelain)" ]] || { echo "Working tree not clean — commit first."; exit 1; }
git rev-parse "$TAG" >/dev/null 2>&1 && { echo "Tag $TAG already exists — bump ./VERSION."; exit 1; }

./build.sh

ZIP="build/Kofein-$VERSION.zip"
rm -f "$ZIP"

if codesign -dv --verbose=2 build/Kofein.app 2>&1 | grep -c "Authority=Developer ID Application" >/dev/null; then
  if [[ "$NOTARIZE" == "1" ]]; then
    echo "Notarizing…"
    ditto -c -k --keepParent build/Kofein.app "$ZIP"
    # App Store Connect API key (~/.appstoreconnect/notary.env) when present, because MDM wipes the Keychain profile.
    ASC_ENV="${ASC_ENV:-$HOME/.appstoreconnect/notary.env}"
    if [[ -f "$ASC_ENV" ]]; then
      . "$ASC_ENV"
      NOTARY_AUTH=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
    else
      NOTARY_AUTH=(--keychain-profile "$NOTARY_PROFILE")
    fi
    xcrun notarytool submit "$ZIP" "${NOTARY_AUTH[@]}" --wait
    xcrun stapler staple build/Kofein.app
    spctl --assess --type execute --verbose build/Kofein.app
    rm -f "$ZIP"
  fi
else
  echo "WARNING: not signed with a Developer ID — users will see a Gatekeeper warning."
fi

ditto -c -k --keepParent build/Kofein.app "$ZIP"
SHA256="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo "SHA-256: $SHA256"
# Ed25519 update signature (key in the login keychain, see Tools/sign_update.swift)
swift Tools/sign_update.swift "$ZIP"
swift Tools/sign_update.swift --verify "$ZIP"

git add BUILD_NUMBER && git commit -qm "Release $TAG (build $(cat BUILD_NUMBER))"
git tag -a "$TAG" -m "Kofein $VERSION"
git push origin HEAD --follow-tags
gh release create "$TAG" "$ZIP" "$ZIP.sig" --title "Kofein $VERSION" \
  --notes "$NOTES"$'\n\n'"SHA-256 (\`Kofein-$VERSION.zip\`): \`$SHA256\`"
echo "Released $TAG"

# Bump the Homebrew cask (jankryh/homebrew-tap), if the tap checkout exists.
TAP="${TAP_DIR:-$HOME/Projects/homebrew-tap}"
if [[ -f "$TAP/Casks/kofein.rb" ]]; then
  sed -i '' -E "s/^  version \".*\"/  version \"$VERSION\"/; s/^  sha256 \".*\"/  sha256 \"$SHA256\"/" "$TAP/Casks/kofein.rb"
  git -C "$TAP" commit -qam "kofein $VERSION" && git -C "$TAP" push -q && echo "Homebrew cask bumped to $VERSION"
fi
