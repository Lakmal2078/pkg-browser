#!/usr/bin/env zsh
set -uo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/pkg-browser-preview-test.XXXXXX")
trap 'rm -rf "$TMP_ROOT"' EXIT

export CACHE_DIR="$TMP_ROOT/cache"
export PKG_BROWSER_FAKE_DIR="$TMP_ROOT/fake"
export PKG_BROWSER_BACKEND="fake"

mkdir -p \
  "$PKG_BROWSER_FAKE_DIR/info" \
  "$PKG_BROWSER_FAKE_DIR/rdepends" \
  "$PKG_BROWSER_FAKE_DIR/files"

printf 'git\n' > "$PKG_BROWSER_FAKE_DIR/installed.txt"

cat > "$PKG_BROWSER_FAKE_DIR/info/git.txt" <<'EOF'
Package: git
Version: 2.43.0-1
Section: vcs
Installed-Size: 18500
Depends: libc6 (>= 2.34), libcurl4 | libcurl3-gnutls, zlib1g
Recommends: patch, less (>= 590)
Description: fast revision control system
 Git is a fast, scalable, distributed revision control system.
 .
 Designed to handle everything with speed and efficiency.
EOF

cat > "$PKG_BROWSER_FAKE_DIR/rdepends/git.txt" <<'EOF'
git-lfs
hub
EOF

cat > "$PKG_BROWSER_FAKE_DIR/files/git.list" <<'EOF'
.
/usr/bin/git
/usr/lib/libgit.so
/usr/share/doc/git/
/usr/lib/git-core/git-sh-setup.sh
EOF

source "$REPO_ROOT/pkg-browser.zsh"
USE_GLOW=0
USE_BAT=0
GLOW_CMD=""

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

assert_not_contains() {
  local name="$1" needle="$2" haystack="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    PASS=$(( PASS + 1 ))
    printf '  [PASS] %s\n' "$name"
  else
    FAIL=$(( FAIL + 1 ))
    printf '  [FAIL] %s\n    unexpected: %q\n' "$name" "$needle"
  fi
}

printf 'Running Preview Extractor & Dual-Mode Renderer tests...\n'

# 1. Pure field extraction & size formatting
extracted_fields=$(_preview_extract_fields < "$PKG_BROWSER_FAKE_DIR/info/git.txt")
assert_contains "extracts Version field" $'FIELD\tVersion\t2.43.0-1' "$extracted_fields"
assert_contains "formats MB Installed-Size" $'FIELD\tInstalled-Size\t18.1 MB  (18500 KB)' "$extracted_fields"
assert_contains "extracts DESC_BLANK for dot line" $'DESC_BLANK\t\t' "$extracted_fields"
assert_contains "extracts continuation DESC line" $'DESC\t\tDesigned to handle everything with speed and efficiency.' "$extracted_fields"

# 2. Pure size-bar calculation
bar_small=$(_preview_extract_size_bar_parts 512)
assert_contains "small package uses cyan (36)" $'\t36' "$bar_small"
bar_huge=$(_preview_extract_size_bar_parts 60000)
assert_contains "huge package caps at 100% red (31)" $'\t100\t31' "$bar_huge"

# 3. Unified dependency & recommends extraction
deps_list=$(_preview_extract_dep_list "Depends" "git")
assert_eq "extracts clean Depends names" $'libc6\nlibcurl4\nzlib1g' "$deps_list"
recs_list=$(_preview_extract_dep_list "Recommends" "git")
assert_eq "extracts clean Recommends names" $'patch\nless' "$recs_list"

# 4. File classification
classified=$(printf '/usr/share/doc/git/\n/usr/lib/git-core/run.sh\n/usr/lib/libgit.so\n/usr/bin/git\n' | _preview_extract_file_entries 30)
assert_contains "classifies dir"    $'dir\t/usr/share/doc/git/' "$classified"
assert_contains "classifies script" $'script\t/usr/lib/git-core/run.sh' "$classified"
assert_contains "classifies lib"    $'lib\t/usr/lib/libgit.so' "$classified"
assert_contains "classifies file"   $'file\t/usr/bin/git' "$classified"

# 5. Activity log exact token extraction (git must NOT match git-lfs)
cat > "$ACTIVITY_LOG" <<'EOF'
2026-12-27 06:00  install   git-lfs
2026-12-27 06:05  install   git curl
2026-12-27 06:10  remove    git-gui
EOF
act_git=$(_preview_extract_activity "git" "$ACTIVITY_LOG")
assert_contains     "activity matches exact git token" "install   git curl" "$act_git"
assert_not_contains "activity ignores git-lfs"         "git-lfs" "$act_git"
assert_not_contains "activity ignores git-gui"         "git-gui" "$act_git"

# 6. Dual-mode rendering: Markdown mode (without glow binary)
export PKG_BROWSER_RENDER_MODE="markdown"
assert_eq "render mode resolves to markdown" "markdown" "$(_preview_render_mode)"

echo "info" > "$TAB_FILE"
md_info=$(_pkg_preview "git")
assert_contains "markdown header table" "| **[Info]** | Deps | Files | Log |" "$md_info"
assert_contains "markdown bold Version" "**Version:** 2.43.0-1" "$md_info"
assert_contains "markdown status heading" "### Status: 🟢 installed (1.0.0)" "$md_info"

echo "deps" > "$TAB_FILE"
md_deps=$(_pkg_preview "git")
assert_contains "markdown Depends heading" "### Depends" "$md_deps"
assert_contains "markdown Needed-by heading" "### Needed-by" "$md_deps"
assert_contains "markdown tree item" "* ├── libc6" "$md_deps"

echo "files" > "$TAB_FILE"
md_files=$(_pkg_preview "git")
assert_contains "markdown Files heading" "### Files (4 files)" "$md_files"
assert_contains "markdown dir bold" "* **/usr/share/doc/git/**" "$md_files"
assert_contains "markdown script backticks" '* `/usr/lib/git-core/git-sh-setup.sh`' "$md_files"
assert_contains "markdown lib italic" "* */usr/lib/libgit.so*" "$md_files"

echo "log" > "$TAB_FILE"
md_log=$(_pkg_preview "git")
assert_contains "markdown Local Activity heading" "### Local Activity" "$md_log"
assert_contains "markdown fenced code block" '```text' "$md_log"

# 7. Dual-mode rendering: ANSI mode
export PKG_BROWSER_RENDER_MODE="ansi"
assert_eq "render mode resolves to ansi" "ansi" "$(_preview_render_mode)"

echo "info" > "$TAB_FILE"
ansi_info=$(_pkg_preview "git")
assert_contains "ansi header marker" ">[Info]<" "$ansi_info"
assert_contains "ansi Version value" "2.43.0-1" "$ansi_info"

echo "deps" > "$TAB_FILE"
ansi_deps=$(_pkg_preview "git")
assert_contains "ansi Depends label" "Depends:" "$ansi_deps"
assert_contains "ansi Needed-by label" "Needed-by:" "$ansi_deps"

printf '\nResults: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
