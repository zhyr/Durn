#!/bin/bash
# System-level installer: /Library/Input Methods/Durn.app + postinstall input-source registration.
# The unsigned build is for local verification only; real distribution requires Developer ID
# signing + notarization of both app and pkg (K-010).
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/scripts/release/common.sh"
durn_init
APP="$ROOT_DIR/dist/Durn.app"

# Always rebuild the app before packaging: building only when the app is absent would bundle
# the previous binary into a new pkg, which is a P0 release hazard (source changed but package
# content did not). Exception: release.sh sets DURN_REUSE_APP=1 because the app is already
# Developer-ID signed and notarized; rebuilding then would overwrite the ticket. build-app.sh
# skips itself in that case.
"$ROOT_DIR/scripts/build-app.sh"

VERSION="$DURN_VERSION"
PKG_ROOT="$ROOT_DIR/dist/pkgroot"
COMPONENT="$ROOT_DIR/dist/Durn-component.pkg"
PKG="$ROOT_DIR/dist/Durn-$VERSION-unsigned.pkg"
DISTRIBUTION="$ROOT_DIR/dist/Distribution-versioned.xml"

rm -rf "$PKG_ROOT" "$COMPONENT" "$PKG" "$DISTRIBUTION"
mkdir -p "$PKG_ROOT"
ditto "$APP" "$PKG_ROOT/Durn.app"
chmod +x "$ROOT_DIR/packaging/scripts/postinstall"

pkgbuild \
  --root "$PKG_ROOT" \
  --identifier com.durn.inputmethod.durn.pkg \
  --version "$VERSION" \
  --install-location "/Library/Input Methods" \
  --component-plist "$ROOT_DIR/packaging/Durn-component.plist" \
  --scripts "$ROOT_DIR/packaging/scripts" \
  "$COMPONENT"

sed "s/@VERSION@/${VERSION}/" "$ROOT_DIR/packaging/Distribution" > "$DISTRIBUTION"
productbuild \
  --distribution "$DISTRIBUTION" \
  --package-path "$ROOT_DIR/dist" \
  "$PKG"

echo "pkg: $PKG"
pkgutil --payload-files "$COMPONENT"

# Honesty check (prevents "build reported success but distributables were not updated"):
# build-app.sh / build-pkg.sh only produce the unsigned app and pkg; signing / notarization /
# zip / appcast are owned by release.sh and are NOT refreshed by these two scripts. If any of
# those distributables are older than the just-built app, they are decoupled from the current
# build, so we must explicitly tell the user to run the release pipeline.
APP_MTIME=$(stat -f %m "$APP" 2>/dev/null || echo 0)
stale=()
for f in \
  "$ROOT_DIR/dist/Durn-$VERSION-signed.pkg" \
  "$ROOT_DIR/dist/Durn-$VERSION-notarized.pkg" \
  "$ROOT_DIR/dist/Durn-$VERSION-macos-universal.zip" \
  "$ROOT_DIR/dist/appcast.json"; do
  [[ -f "$f" ]] || continue
  fm=$(stat -f %m "$f" 2>/dev/null || echo 0)
  (( fm < APP_MTIME )) && stale+=("$f")
done
if (( ${#stale[@]} > 0 )); then
  echo
  echo "!! WARNING: the following distributables are OLDER than the just-built app and do NOT include this build (build=${DURN_BUILD_NUMBER}):" >&2
  for f in "${stale[@]}"; do
    echo "    - $(basename "$f")  ($(stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' "$f"))" >&2
  done
  echo "   Reason: build-app.sh / build-pkg.sh only produce the unsigned app and pkg;" >&2
  echo "   signing / notarization / zip / appcast are owned by release.sh and are not refreshed here." >&2
  echo "   Refresh all artifacts: ./scripts/release/release.sh --notarize --keep-version" >&2
  echo "   (sign only, no notarization: ./scripts/release/release.sh --sign --keep-version)" >&2
fi
