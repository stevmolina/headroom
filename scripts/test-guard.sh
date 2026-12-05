#!/usr/bin/env bash
# Tests the scripts/bundle.sh install guard without touching /Applications.
# Default: fast refusal checks in scratch clones (no build).
# --full: also builds the Dev test copy here and checks /Applications is untouched.
set -euo pipefail
cd "$(dirname "$0")/.."

pass=0
fail=0
check() {
  case "$3" in
    *"$2"*) pass=$((pass + 1)); echo "ok: $1" ;;
    *) fail=$((fail + 1)); echo "FAIL: $1 (want '$2', got: $3)" ;;
  esac
}

ROOT="$(pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

git init -q --bare "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/seed"
cd "$TMP/seed"
git config user.email test@test
git config user.name test
echo one > f.txt
git add f.txt
git commit -qm one
git branch -M main
echo two >> f.txt
git commit -qam two
git push -q origin main

setup_clone() {
  git clone -q "$TMP/origin.git" "$TMP/$1"
  mkdir -p "$TMP/$1/scripts"
  cp "$ROOT/scripts/bundle.sh" "$TMP/$1/scripts/bundle.sh"
  chmod +x "$TMP/$1/scripts/bundle.sh"
}

run_bundle() {
  set +e
  if [ -n "$2" ]; then
    out="$("$1/scripts/bundle.sh" "$2" 2>&1)"
  else
    out="$("$1/scripts/bundle.sh" 2>&1)"
  fi
  code=$?
  set -e
  cd "$TMP"
}

# 1. Non-main branch is refused.
setup_clone branch
cd "$TMP/branch"
git checkout -qb feature
run_bundle "$TMP/branch" ""
check "branch refused" "not on main (on 'feature')" "$out"
check "branch hint" "scripts/bundle.sh --no-install" "$out"
check "branch exit 1" "1" "$code"

# 2. Dirty tree on main is refused.
setup_clone dirty
cd "$TMP/dirty"
git checkout -q main
echo local-change >> f.txt
run_bundle "$TMP/dirty" ""
check "dirty refused" "working tree is dirty (" "$out"
check "dirty exit 1" "1" "$code"

# 3. Clean main behind origin is refused.
cd "$TMP/seed"
echo three >> f.txt
git commit -qam three
git push -q origin main
setup_clone behind
cd "$TMP/behind"
git checkout -q main
git reset -q --hard HEAD~1
run_bundle "$TMP/behind" ""
check "behind refused" "does not match origin/main" "$out"
check "behind exit 1" "1" "$code"

# 4. Unknown flags are rejected.
run_bundle "$TMP/behind" "--bogus"
check "unknown flag" "unknown flag" "$out"

if [ "${1:-}" = "--full" ]; then
  cd "$ROOT"
  before="$(stat -f %m /Applications/Headroom.app 2>/dev/null || echo 0)"
  ./scripts/bundle.sh --no-install
  [ -x "build/Headroom Dev.app/Contents/MacOS/Headroom Dev" ] \
    && check "dev binary" "Headroom Dev" "Headroom Dev" \
    || { fail=$((fail + 1)); echo "FAIL: dev binary missing"; }
  devid="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "build/Headroom Dev.app/Contents/Info.plist")"
  check "dev bundle id" "dev.stevmolina.headroom.dev" "$devid"
  devname="$(/usr/libexec/PlistBuddy -c 'Print CFBundleName' "build/Headroom Dev.app/Contents/Info.plist")"
  check "dev name" "Headroom Dev" "$devname"
  after="$(stat -f %m /Applications/Headroom.app 2>/dev/null || echo 0)"
  check "installed app untouched" "$before" "$after"
fi

echo "guard tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
