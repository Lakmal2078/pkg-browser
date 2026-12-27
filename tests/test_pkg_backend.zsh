#!/usr/bin/env zsh
set -uo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/pkg-browser-test.XXXXXX")
trap 'rm -rf "$TMP_ROOT"' EXIT

export CACHE_DIR="$TMP_ROOT/cache"
export PKG_BROWSER_FAKE_DIR="$TMP_ROOT/fake"
export PKG_BROWSER_BACKEND="fake"

mkdir -p \
  "$PKG_BROWSER_FAKE_DIR/info" \
  "$PKG_BROWSER_FAKE_DIR/status" \
  "$PKG_BROWSER_FAKE_DIR/rdepends" \
  "$PKG_BROWSER_FAKE_DIR/files" \
  "$PKG_BROWSER_FAKE_DIR/changelog_uri"

# Fixture catalog
cat > "$PKG_BROWSER_FAKE_DIR/all.txt" <<'EOF'
curl                                 command line tool for transferring data
git                                  fast, scalable, distributed revision control system
python3.11                           Interactive high-level object-oriented language
python3x11                           Dummy package to test literal dot matching
EOF

cat > "$PKG_BROWSER_FAKE_DIR/installed.txt" <<'EOF'
git
python3x11
EOF

cat > "$PKG_BROWSER_FAKE_DIR/upgradable.txt" <<'EOF'
git
EOF

cat > "$PKG_BROWSER_FAKE_DIR/info/git.txt" <<'EOF'
Package: git
Version: 2.43.0-1
Section: vcs
Architecture: amd64
Installed-Size: 18500
Maintainer: Test Maintainer <test@example.com>
Depends: libc6 (>= 2.34), libcurl4
Recommends: patch, less
Description: fast, scalable, distributed revision control system
EOF

cat > "$PKG_BROWSER_FAKE_DIR/rdepends/git.txt" <<'EOF'
git-lfs
hub
EOF

cat > "$PKG_BROWSER_FAKE_DIR/files/git:amd64.list" <<'EOF'
.
/usr/bin/git
/usr/share/doc/git/
/usr/lib/git-core/git-sh-setup.sh
EOF

cp "$PKG_BROWSER_FAKE_DIR/files/git:amd64.list" "$PKG_BROWSER_FAKE_DIR/files/git.list"

# Source the script under test (no main() execution because ZSH_EVAL_CONTEXT includes :file)
source "$REPO_ROOT/pkg-browser.zsh"

# Force deterministic plain ANSI rendering in tests and keep test EXIT trap intact
USE_GLOW=0
USE_BAT=0
_load_theme "$(_saved_theme)"
_spinner_start() { :; }
_spinner_stop()  { :; }

PASS=0
FAIL=0

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    PASS=$(( PASS + 1 ))
    printf '  [PASS] %s\n' "$name"
  else
    FAIL=$(( FAIL + 1 ))
    printf '  [FAIL] %s\n    expected: %q\n    actual:   %q\n' "$name" "$expected" "$actual"
  fi
}

assert_contains() {
  local name="$1" needle="$2" haystack="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    PASS=$(( PASS + 1 ))
    printf '  [PASS] %s\n' "$name"
  else
    FAIL=$(( FAIL + 1 ))
    printf '  [FAIL] %s\n    missing: %q\n' "$name" "$needle"
  fi
}

assert_ok() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then
    PASS=$(( PASS + 1 ))
    printf '  [PASS] %s\n' "$name"
  else
    FAIL=$(( FAIL + 1 ))
    printf '  [FAIL] %s (expected exit 0)\n' "$name"
  fi
}

assert_fail() {
  local name="$1"; shift
  if ! "$@" >/dev/null 2>&1; then
    PASS=$(( PASS + 1 ))
    printf '  [PASS] %s\n' "$name"
  else
    FAIL=$(( FAIL + 1 ))
    printf '  [FAIL] %s (expected non-zero exit)\n' "$name"
  fi
}

printf 'Running Package Backend behavioral tests...\n'

# 1. Adapter resolution & platform identity
assert_eq "fake backend resolves to fake" "fake" "$(_pkg_backend_resolve)"
assert_eq "fake platform label" "Test/Fake" "$(_pkg_backend_platform_label)"
assert_eq "auto debian resolution" "debian" "$(PKG_BROWSER_BACKEND=auto PREFIX="" _pkg_backend_resolve)"
assert_eq "auto termux resolution" "termux" "$(PKG_BROWSER_BACKEND=auto PREFIX="/data/data/com.termux/files/usr" _pkg_backend_resolve)"
assert_eq "termux platform label" "Termux/Android" "$(PKG_BROWSER_BACKEND=termux _pkg_backend_platform_label)"
assert_eq "termux fzf hint" "pkg install fzf" "$(PKG_BROWSER_BACKEND=termux _pkg_backend_fzf_install_hint)"
assert_eq "termux upgradable count is 0" "0" "$(PKG_BROWSER_BACKEND=termux _pkg_backend_count_upgradable)"
assert_fail "termux disables changelog" env PKG_BROWSER_BACKEND=termux zsh -c 'source "$1"; _pkg_backend_supports_changelog' -- "$REPO_ROOT/pkg-browser.zsh"

# 2. Package-name validation
assert_ok   "valid name: python3.11" _pkg_backend_validate_name "python3.11"
assert_ok   "valid name: g++"        _pkg_backend_validate_name "g++"
assert_fail "reject empty name"      _pkg_backend_validate_name ""
assert_fail "reject option flag"     _pkg_backend_validate_name "-y"
assert_fail "reject path traversal"  _pkg_backend_validate_name "../etc/passwd"
assert_fail "reject shell metachar"  _pkg_backend_validate_name "git;rm"
assert_fail "reject uppercase"       _pkg_backend_validate_name "Git"

# 3. Cache refresh via Package Backend seam
_refresh_cache >/dev/null
assert_eq "CACHE_ALL count"   "4" "$(wc -l < "$CACHE_ALL" | tr -d ' ')"
assert_eq "CACHE_INST count"  "2" "$(wc -l < "$CACHE_INST" | tr -d ' ')"
assert_eq "CACHE_AVAIL count" "2" "$(wc -l < "$CACHE_AVAIL" | tr -d ' ')"

# 4. Stats box uses backend upgradable count (and handles 0 upgradable cleanly)
stats_out=$(_stats_box)
assert_contains "stats box shows Installed 2"  "Installed      2" "$stats_out"
assert_contains "stats box shows Available 2"  "Available      2" "$stats_out"
assert_contains "stats box shows Upgradable 1" "Upgradable     1" "$stats_out"

rm -f "$PKG_BROWSER_FAKE_DIR/upgradable.txt"
stats_zero_out=$(_stats_box)
assert_contains "stats box handles 0 upgradable without error" "Total          4" "$stats_zero_out"
debian_upgr=$(PKG_BROWSER_BACKEND=debian _pkg_backend_count_upgradable)
assert_ok "debian count_upgradable outputs single integer" zsh -c '[[ "$1" =~ "^[0-9]+$" ]]' -- "$debian_upgr"

# 5. Preview tabs via Package Backend seam
echo "info" > "$TAB_FILE"
info_out=$(_pkg_preview "git")
assert_contains "info preview shows version" "2.43.0-1" "$info_out"
assert_contains "info preview shows installed badge" "installed (1.0.0)" "$info_out"

echo "deps" > "$TAB_FILE"
deps_out=$(_pkg_preview "git")
assert_contains "deps preview shows Depends" "libc6" "$deps_out"
assert_contains "deps preview shows Needed-by from rdepends" "git-lfs" "$deps_out"

echo "files" > "$TAB_FILE"
files_out=$(_pkg_preview "git")
assert_contains "files preview lists /usr/bin/git" "/usr/bin/git" "$files_out"

uninst_files_out=$(_pkg_preview "curl")
assert_contains "uninstalled files preview notes not installed" "package not installed" "$uninst_files_out"

# 6. File indexing strips :arch suffix and excludes '.'
index_out=$(_pkg_backend_index_files)
assert_contains "file index maps /usr/bin/git to git" $'/usr/bin/git\tgit' "$index_out"

# 7. _do_action literal matching (python3.11 must install even though python3x11 is installed) + remove git
printf 'y\n' | _do_action "o python3.11" "* git" >/dev/null
actions_log=$(cat "$PKG_BROWSER_FAKE_DIR/actions.log")
assert_contains "_do_action installs python3.11 literally" "install python3.11" "$actions_log"
assert_contains "_do_action removes git" "remove git" "$actions_log"
assert_fail "CACHE_TS invalidated after action" test -f "$CACHE_TS"

# 8. Backend mutations reject invalid package names
assert_fail "install rejects invalid name" _pkg_backend_install "../bad"
assert_fail "remove rejects invalid name"  _pkg_backend_remove "--purge"

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
