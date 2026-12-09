#!/usr/bin/env bash
# Builds a self-contained Headroom.app and publishes it as a GitHub release.
# Run by the owner, from clean main matching origin/main. The app carries its
# own tokscale, so a friend needs neither Xcode nor Rust (see install.sh).
#
# The app is ad-hoc signed (no Apple Developer account, so no notarization).
# Never sign with a personal identity here: the certificate name would be
# published inside a public download.
#
# Usage: scripts/release.sh [--prerelease] [--tokscale-bin PATH] [--no-publish]
#   --prerelease        allowed from any branch; marks the release as a prerelease
#                       (install.sh's "latest" never picks it up)
#   --tokscale-bin PATH use this real tokscale binary instead of building one
#                       (env: HEADROOM_TOKSCALE_BIN). Not the queue wrapper script.
#   --no-publish        build and zip only; skip `gh release create`
# Env: TOKSCALE_REPO (default https://github.com/stevmolina/tokscale)
#      TOKSCALE_REF  (default integration/headroom)
set -euo pipefail
cd "$(dirname "$0")/.."

PRERELEASE=0
PUBLISH=1
TOKSCALE_BIN="${HEADROOM_TOKSCALE_BIN:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --prerelease) PRERELEASE=1 ;;
    --no-publish) PUBLISH=0 ;;
    --tokscale-bin) shift; TOKSCALE_BIN="${1:?--tokscale-bin needs a path}" ;;
    *) echo "release.sh: unknown flag: $1 (want --prerelease, --tokscale-bin PATH or --no-publish)" >&2; exit 1 ;;
  esac
  shift
done
TOKSCALE_REPO="${TOKSCALE_REPO:-https://github.com/stevmolina/tokscale}"
TOKSCALE_REF="${TOKSCALE_REF:-integration/headroom}"

. scripts/lib/assemble-app.sh

# 1. Guard: a release comes from clean main that matches origin/main.
git fetch origin 2>/dev/null || { echo "release.sh: cannot fetch origin; check the network." >&2; exit 1; }
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
HEAD_FULL="$(git rev-parse HEAD)"
HEAD_SHA="$(git rev-parse --short HEAD)"
DIRTY_COUNT="$(git status --porcelain | wc -l | tr -d ' ')"
if [ "$PRERELEASE" -eq 1 ]; then
  [ "$DIRTY_COUNT" -eq 0 ] || { echo "release.sh: working tree is dirty ($DIRTY_COUNT file(s)); commit first." >&2; exit 1; }
else
  FAIL=""
  [ "$BRANCH" = "main" ] || FAIL="${FAIL}not on main (on '$BRANCH'); "
  [ "$HEAD_SHA" = "$(git rev-parse --short origin/main)" ] || FAIL="${FAIL}HEAD ($HEAD_SHA) does not match origin/main; "
  [ "$DIRTY_COUNT" -eq 0 ] || FAIL="${FAIL}working tree is dirty ($DIRTY_COUNT file(s)); "
  if [ -n "$FAIL" ]; then
    echo "release.sh: refuse to release: ${FAIL}to test from a branch use --prerelease." >&2
    exit 1
  fi
fi

N="$(git rev-list --count HEAD)"
VERSION="0.1.$N"
if [ "$PRERELEASE" -eq 1 ]; then TAG="v$VERSION-pre.$HEAD_SHA"; else TAG="v$VERSION"; fi
echo "Releasing $TAG from $BRANCH @ $HEAD_SHA"

# 2. tokscale: a real binary that supports `sessions --json`.
if [ -z "$TOKSCALE_BIN" ]; then
  SRC="build/tokscale-src"
  if [ -d "$SRC/.git" ]; then
    git -C "$SRC" fetch --depth 1 origin "$TOKSCALE_REF"
    git -C "$SRC" checkout -q --force FETCH_HEAD
  else
    mkdir -p build
    git clone --depth 1 --branch "$TOKSCALE_REF" "$TOKSCALE_REPO" "$SRC"
  fi
  (cd "$SRC" && cargo build --release -p tokscale-cli)
  TOKSCALE_BIN="$SRC/target/release/tokscale"
  TOKSCALE_LICENSE="$SRC/LICENSE"
else
  # Assumes target/release/tokscale inside a checkout; else set HEADROOM_TOKSCALE_LICENSE.
  TOKSCALE_LICENSE="${HEADROOM_TOKSCALE_LICENSE:-$(dirname "$TOKSCALE_BIN")/../../LICENSE}"
fi
[ -x "$TOKSCALE_BIN" ] || { echo "release.sh: tokscale binary not found or not executable: $TOKSCALE_BIN" >&2; exit 1; }
if [ "$(head -c 2 "$TOKSCALE_BIN")" = "#!" ]; then
  echo "release.sh: $TOKSCALE_BIN is a script (a wrapper), not the real binary." >&2
  exit 1
fi
file "$TOKSCALE_BIN" | grep -q "arm64" || { echo "release.sh: $TOKSCALE_BIN is not an arm64 binary." >&2; exit 1; }
"$TOKSCALE_BIN" sessions --help 2>&1 | grep -q -- "--json" \
  || { echo "release.sh: this tokscale has no 'sessions --json'; use the integration/headroom build." >&2; exit 1; }

# 3. Headroom, assembled like bundle.sh does, then tokscale inside.
require_full_xcode
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Headroom"
APP="build/release/Headroom.app"
mkdir -p build/release
assemble_app "$APP" "Headroom" "dev.stevmolina.headroom" "Headroom" "$BIN" "$VERSION"
cp "$TOKSCALE_BIN" "$APP/Contents/Resources/tokscale"
chmod 755 "$APP/Contents/Resources/tokscale"
if [ -f "$TOKSCALE_LICENSE" ]; then
  cp "$TOKSCALE_LICENSE" "$APP/Contents/Resources/LICENSE-tokscale"
else
  echo "release.sh: tokscale LICENSE not found next to the binary; pass a source checkout build." >&2
  exit 1
fi

# 4. Ad-hoc sign, inner binary first.
codesign --force --sign - "$APP/Contents/Resources/tokscale"
codesign --force --sign - "$APP"
codesign --verify --deep --strict -v "$APP"

# 5. Zip and checksum.
ZIP="build/release/Headroom-arm64.zip"
rm -f "$ZIP" "$ZIP.sha256"
ditto -c -k --keepParent "$APP" "$ZIP"
(cd build/release && shasum -a 256 Headroom-arm64.zip > Headroom-arm64.zip.sha256)
cat "$ZIP.sha256"

if [ "$PUBLISH" -eq 0 ]; then
  echo "Built $ZIP (not published)."
  exit 0
fi

# 6. Publish.
FLAGS=()
[ "$PRERELEASE" -eq 1 ] && FLAGS+=(--prerelease) || FLAGS+=(--latest)
gh release create "$TAG" "$ZIP" "$ZIP.sha256" \
  --target "$HEAD_FULL" \
  --title "Headroom $VERSION" \
  --notes "Install: curl -fsSL https://raw.githubusercontent.com/stevmolina/headroom/main/install.sh | bash" \
  "${FLAGS[@]}"
echo "Published $TAG"
