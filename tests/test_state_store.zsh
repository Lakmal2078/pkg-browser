#!/usr/bin/env zsh
set -uo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/pkg-browser-state-test.XXXXXX")
trap 'rm -rf "$TMP_ROOT"' EXIT

export CACHE_DIR="$TMP_ROOT/cache"
export PKG_BROWSER_FAKE_DIR="$TMP_ROOT/fake"
export PKG_BROWSER_BACKEND="fake"

mkdir -p "$PKG_BROWSER_FAKE_DIR/info"

cat > "$PKG_BROWSER_FAKE_DIR/all.txt" <<'EOF'
0ad-data                             - Real-time strategy game data
curl                                 command line tool for transferring data
git                                  fast revision control system
ripgrep                              line-oriented search tool
EOF

cat > "$PKG_BROWSER_FAKE_DIR/installed.txt" <<'EOF'
git
EOF

cat > "$PKG_BROWSER_FAKE_DIR/info/git.txt" <<'EOF'
Package: git
Version: 2.43.0-1
EOF

# Source script and verify zero filesystem side effects
source "$REPO_ROOT/pkg-browser.zsh"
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

printf 'Running State Store behavioral tests...\n'

# 1. Source-time purity (zero mkdir on source)
assert_fail "source does not create CACHE_DIR"         test -d "$CACHE_DIR"
assert_fail "source does not create CACHE_PREVIEW_DIR" test -d "$CACHE_PREVIEW_DIR"

# 2. Default accessors work without existing files
assert_eq "default tab is info"    "info"  "$(_state_get_tab)"
assert_eq "default theme is cyber" "cyber" "$(_state_get_theme)"

# 3. Atomic write creates parent dir lazily and leaves no temp files
printf 'hello-state\n' | _state_write_atomic "$CACHE_DIR/sample.txt"
assert_ok "atomic write creates CACHE_DIR lazily" test -d "$CACHE_DIR"
assert_eq "atomic write stores content" "hello-state" "$(cat "$CACHE_DIR/sample.txt")"
leftover_tmp=( "$CACHE_DIR"/.tmp.*(N) )
assert_eq "no leftover .tmp files" "0" "${#leftover_tmp}"

# 4. Tab cycling & theme persistence
_next_tab; assert_eq "tab cycle 1: deps"  "deps"  "$(_state_get_tab)"
_next_tab; assert_eq "tab cycle 2: files" "files" "$(_state_get_tab)"
_next_tab; assert_eq "tab cycle 3: log"   "log"   "$(_state_get_tab)"
_next_tab; assert_eq "tab cycle 4: info"  "info"  "$(_state_get_tab)"

_load_theme "nord"
_save_theme
assert_eq "saved theme persists nord" "nord" "$(_saved_theme)"

# 5. Unified TTL staleness checks
assert_ok "missing file is stale" _state_is_stale "$CACHE_ALL" 3600 "$CACHE_TS"
_refresh_cache >/dev/null
assert_fail "fresh catalog cache is not stale" _state_is_stale "$CACHE_ALL" 3600 "$CACHE_TS"
printf '%d\n' $(( $(date +%s) - 4000 )) | _state_write_atomic "$CACHE_TS"
assert_ok "expired timestamp file is stale" _state_is_stale "$CACHE_ALL" 3600 "$CACHE_TS"

# mtime-based TTL (preview cache)
_get_pkg_info "git" >/dev/null
assert_fail "fresh preview cache is not stale" _state_is_stale "$CACHE_PREVIEW_DIR/git.txt" 300
touch -d '10 minutes ago' "$CACHE_PREVIEW_DIR/git.txt"
assert_ok "aged preview cache is stale" _state_is_stale "$CACHE_PREVIEW_DIR/git.txt" 300

# 6. Invalidation helpers
date +%s | _state_write_atomic "$CACHE_TS"
printf '/usr/bin/git\tgit\n' | _state_write_atomic "$CACHE_FILES"
date +%s | _state_write_atomic "$CACHE_FILES_TS"

_state_invalidate_catalog
assert_fail "invalidate_catalog removes CACHE_TS" test -f "$CACHE_TS"
assert_ok   "invalidate_catalog keeps CACHE_FILES" test -f "$CACHE_FILES"

date +%s | _state_write_atomic "$CACHE_TS"
_state_invalidate_all
assert_fail "invalidate_all removes CACHE_TS"       test -f "$CACHE_TS"
assert_fail "invalidate_all removes CACHE_FILES"    test -f "$CACHE_FILES"
assert_fail "invalidate_all removes CACHE_FILES_TS" test -f "$CACHE_FILES_TS"
assert_fail "invalidate_all removes preview cache"  test -f "$CACHE_PREVIEW_DIR/git.txt"

# 7. Activity log truncation at 200 lines
for i in {1..205}; do
  printf '2026-12-27 07:00  install   pkg-%d\n' "$i"
done | _state_write_atomic "$ACTIVITY_LOG"
_log_activity "install" "pkg-final"
assert_eq "activity log capped at 200 lines" "200" "$(wc -l < "$ACTIVITY_LOG" | tr -d ' ')"
assert_eq "latest activity entry kept" "pkg-final" "$(tail -1 "$ACTIVITY_LOG" | awk '{print $NF}')"

# 8. Unified _build_list across all 3 filter modes
all_lines=$(_build_list "all")
inst_lines=$(_build_list "installed")
avail_lines=$(_build_list "available")
assert_eq "_build_list all count"       "4" "$(printf '%s\n' "$all_lines" | wc -l | tr -d ' ')"
assert_eq "_build_list installed count" "1" "$(printf '%s\n' "$inst_lines" | wc -l | tr -d ' ')"
assert_eq "_build_list available count" "3" "$(printf '%s\n' "$avail_lines" | wc -l | tr -d ' ')"
assert_ok "installed list marks git with ✔"   grep -q '^✔ git ' <<< "$inst_lines"
assert_ok "available list marks curl with ✘"  grep -q '^✘ curl ' <<< "$avail_lines"
assert_ok "hyphenated pkg desc not corrupted" grep -q '^✘ 0ad-data                           - Real-time strategy game data$' <<< "$avail_lines"

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
