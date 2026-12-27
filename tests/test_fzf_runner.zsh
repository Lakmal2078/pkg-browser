#!/usr/bin/env zsh
set -uo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/pkg-browser-fzf-test.XXXXXX")
trap 'rm -rf "$TMP_ROOT"' EXIT

export CACHE_DIR="$TMP_ROOT/cache"
export PKG_BROWSER_BACKEND="fake"

# Fake fzf executable for TTY-free ports & adapters testing
FAKE_FZF="$TMP_ROOT/fake-fzf"
PROBE_COUNT_FILE="$TMP_ROOT/probe_count"
printf '0\n' > "$PROBE_COUNT_FILE"

cat > "$FAKE_FZF" <<EOF
#!/usr/bin/env zsh
for arg in "\$@"; do
  if [[ "\$arg" == "--version" ]]; then
    c=\$(cat "$PROBE_COUNT_FILE")
    printf '%d\n' \$(( c + 1 )) > "$PROBE_COUNT_FILE"
    printf '0.50.0\n'
    exit 0
  fi
done
if [[ -n "\${FAKE_FZF_TOUCH_FLAG:-}" ]]; then
  touch "\$FAKE_FZF_TOUCH_FLAG"
  exit 130
fi
if [[ -n "\${FAKE_FZF_OUTPUT:-}" ]]; then
  printf '%s\n' "\$FAKE_FZF_OUTPUT"
  exit "\${FAKE_FZF_EXIT:-0}"
fi
exit "\${FAKE_FZF_EXIT:-130}"
EOF
chmod +x "$FAKE_FZF"

export PKG_BROWSER_FZF_CMD="$FAKE_FZF"

source "$REPO_ROOT/pkg-browser.zsh"
_load_theme "cyber"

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

printf 'Running Fzf Runner & Subshell Dispatch tests...\n'

# 1. Pure layout & mode transitions
assert_eq "narrow terminal preview pos" "down:45%:wrap"  "$(_fzf_runner_preview_pos 100)"
assert_eq "wide terminal preview pos"   "right:48%:wrap" "$(_fzf_runner_preview_pos 140)"
assert_eq "mode: all -> installed"      "installed"      "$(_fzf_runner_next_mode all)"
assert_eq "mode: installed -> available" "available"     "$(_fzf_runner_next_mode installed)"
assert_eq "mode: available -> all"      "all"            "$(_fzf_runner_next_mode available)"

# 2. Safe subshell callback quoting
cb=$(_fzf_runner_callback "/tmp/my dir/pkg browser.zsh" '_pkg_preview "$2"' '{2}')
assert_contains "callback quotes path with spaces" '/tmp/my\ dir/pkg\ browser.zsh' "$cb"
assert_contains "callback appends placeholder arg" ' {2}' "$cb"

# 3. Intent decoding & flag cleanup
FLAG_DIR="$TMP_ROOT/flags"
mkdir -p "$FLAG_DIR"

touch "$FLAG_DIR/toggle"
assert_eq "decode toggle_filter" "toggle_filter" "$(_fzf_runner_decode_intent "$FLAG_DIR" 130 "")"
assert_fail "toggle flag cleaned up" test -f "$FLAG_DIR/toggle"

touch "$FLAG_DIR/filesearch"
assert_eq "decode file_search" "file_search" "$(_fzf_runner_decode_intent "$FLAG_DIR" 130 "")"
assert_fail "filesearch flag cleaned up" test -f "$FLAG_DIR/filesearch"

touch "$FLAG_DIR/theme"
assert_eq "decode select_theme" "select_theme" "$(_fzf_runner_decode_intent "$FLAG_DIR" 130 "")"
assert_fail "theme flag cleaned up" test -f "$FLAG_DIR/theme"

assert_eq "decode act on selection"  "act"  "$(_fzf_runner_decode_intent "$FLAG_DIR" 0 "✔ git  desc")"
assert_eq "decode quit on esc exit"  "quit" "$(_fzf_runner_decode_intent "$FLAG_DIR" 130 "✔ git")"
assert_eq "decode quit on empty out" "quit" "$(_fzf_runner_decode_intent "$FLAG_DIR" 0 "")"

# 4. Capability probe runs once per session
_fzf_runner_probe_capabilities
_fzf_runner_probe_capabilities
_fzf_runner_probe_capabilities
assert_eq "border-label supported" "1" "$_FZF_SUPPORTS_BORDER_LABEL"
assert_eq "fzf --version probed only once" "1" "$(cat "$PROBE_COUNT_FILE")"

# 5. End-to-end picker & theme selector via fake fzf adapter
TMPLIST="$TMP_ROOT/tmplist"
printf '✔ git  fast vcs\n' > "$TMPLIST"

FAKE_FZF_OUTPUT="✔ git  fast vcs" FAKE_FZF_EXIT=0 \
  _fzf_runner_pick_packages "$REPO_ROOT/pkg-browser.zsh" "all" "" "$FLAG_DIR" "$TMPLIST"
assert_eq "picker returns act intent" "act" "$_FZF_RUNNER_INTENT"
assert_eq "picker returns selected line" "✔ git  fast vcs" "$_FZF_RUNNER_OUT"

FAKE_FZF_TOUCH_FLAG="$FLAG_DIR/toggle" \
  _fzf_runner_pick_packages "$REPO_ROOT/pkg-browser.zsh" "all" "" "$FLAG_DIR" "$TMPLIST"
assert_eq "picker decodes toggle_filter from flag" "toggle_filter" "$_FZF_RUNNER_INTENT"

FAKE_FZF_OUTPUT="gruvbox" FAKE_FZF_EXIT=0 _theme_selector >/dev/null
assert_eq "theme selector applies chosen theme" "gruvbox" "$CURRENT_THEME"
assert_eq "theme selector persists chosen theme" "gruvbox" "$(_saved_theme)"

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
