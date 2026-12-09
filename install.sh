#!/usr/bin/env bash
# Installs or updates Headroom:
#   curl -fsSL https://raw.githubusercontent.com/stevmolina/headroom/main/install.sh | bash
#
# Needs no Xcode and no Rust: the release app carries its own tokscale.
# curl does not set the quarantine flag, which is why the un-notarized app opens.
#
# Env overrides:
#   HEADROOM_VERSION=v0.1.42   install this tag instead of the latest release
#   HEADROOM_INSTALL_DIR=DIR   install into DIR instead of /Applications
#   HEADROOM_NO_OPEN=1         do not open the app afterwards
#   HEADROOM_REPO=owner/name   download from another repo (default stevmolina/headroom)
set -euo pipefail

main() {
  local repo="${HEADROOM_REPO:-stevmolina/headroom}"
  local dir="${HEADROOM_INSTALL_DIR:-/Applications}"
  local version="${HEADROOM_VERSION:-}"
  local zip_name="Headroom-arm64.zip"
  local base tmp app

  say() { printf '%s\n' "$*"; }
  die() { printf 'Headroom install: %s\n' "$*" >&2; exit 1; }

  [ "$(uname -s)" = "Darwin" ] || die "this is for macOS only."
  local major
  major="$(sw_vers -productVersion | cut -d. -f1)"
  [ "$major" -ge 14 ] || die "macOS 14 or later is required (this Mac has $(sw_vers -productVersion))."
  [ "$(uname -m)" = "arm64" ] || die "an Apple silicon Mac (M1 or newer) is required. This build does not run on Intel."

  if [ -n "$version" ]; then
    base="https://github.com/$repo/releases/download/$version"
  else
    base="https://github.com/$repo/releases/latest/download"
  fi

  tmp="$(mktemp -d)"
  trap "rm -rf '$tmp'" EXIT

  say "Downloading Headroom ${version:-(latest)}..."
  curl -fSL --progress-bar -o "$tmp/$zip_name" "$base/$zip_name" \
    || die "download failed. Check your connection, or that release exists: $base/$zip_name"
  curl -fsSL -o "$tmp/$zip_name.sha256" "$base/$zip_name.sha256" \
    || die "could not download the checksum file."

  say "Checking the download..."
  local want got
  want="$(awk '{print $1}' "$tmp/$zip_name.sha256")"
  got="$(shasum -a 256 "$tmp/$zip_name" | awk '{print $1}')"
  [ -n "$want" ] && [ "$want" = "$got" ] || die "checksum mismatch (wanted $want, got $got). Nothing was installed."
  say "sha256 ok: $got"

  ditto -x -k "$tmp/$zip_name" "$tmp/out"
  [ -d "$tmp/out/Headroom.app" ] || die "the download did not contain Headroom.app."
  xattr -dr com.apple.quarantine "$tmp/out/Headroom.app" 2>/dev/null || true

  mkdir -p "$dir" 2>/dev/null || true
  [ -w "$dir" ] || die "cannot write to $dir. Re-run with HEADROOM_INSTALL_DIR=\$HOME/Applications, or as an admin user."
  app="$dir/Headroom.app"

  # Only the real install quits a running Headroom; a test install elsewhere leaves it alone.
  if [ "$dir" = "/Applications" ]; then
    pkill -x Headroom 2>/dev/null || true
    sleep 1
  fi
  rm -rf "$app"
  ditto "$tmp/out/Headroom.app" "$app"
  xattr -dr com.apple.quarantine "$app" 2>/dev/null || true
  say "Installed $app"

  if [ "${HEADROOM_NO_OPEN:-}" != "1" ]; then
    open "$app"
    say "Headroom is running. Look for the ring in your menu bar."
  fi
}

main "$@"
