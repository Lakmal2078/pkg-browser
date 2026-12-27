#!/usr/bin/env zsh
# -*- coding: utf-8 -*-
# ================================================================
#  pkg-browser.zsh  –  Interactive Debian/Ubuntu/Termux pkg browser
#  Features : dashboard · spinner · themes · stats · activity log
#             tree deps · preview tabs · file search · pkg icons
#             coloured status badges · size bars · ASCII art
#  Deps     : fzf, apt, dpkg   Optional: bat/batcat, curl, glow
# ================================================================

setopt nullglob extendedglob

# ── UTF-8 locale ────────────────────────────────────────────────
export LANG="${LANG:-en_US.UTF-8}"
export LC_ALL="${LC_ALL:-en_US.UTF-8}"
export LC_CTYPE="${LC_CTYPE:-en_US.UTF-8}"

# zsh prompt colours (only for print -P outside fzf)
C_TITLE="%F{cyan}%B";  C_OK="%F{green}%B"
C_WARN="%F{yellow}%B"; C_ERR="%F{red}%B"; C_RST="%f%b"

# ── Tool detection ──────────────────────────────────────────────
# Check for bat/batcat
USE_BAT=0; BAT_CMD=""
for _b in bat batcat; do
  command -v "$_b" &>/dev/null && { BAT_CMD="$_b"; USE_BAT=1; break }
done
export USE_BAT BAT_CMD

# Check for glow (Markdown rendering)
USE_GLOW=0; GLOW_CMD=""
if command -v glow &>/dev/null; then
  GLOW_CMD="glow"
  USE_GLOW=1
fi
export USE_GLOW GLOW_CMD

# ================================================================
#  STATE STORE (local-substitutable, side-effect-free on source)
#  Owns all cache/preference paths, lazy dir creation, unified TTL
#  checks, atomic writes, and cache invalidation.
# ================================================================
CACHE_DIR="${CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/pkg-browser}"
CACHE_ALL="$CACHE_DIR/all.txt"
CACHE_INST="$CACHE_DIR/installed.txt"
CACHE_AVAIL="$CACHE_DIR/available.txt"
CACHE_TS="$CACHE_DIR/timestamp"
CACHE_FILES="$CACHE_DIR/files.txt"
CACHE_FILES_TS="$CACHE_DIR/files_timestamp"
CACHE_PREVIEW_DIR="$CACHE_DIR/previews"
ACTIVITY_LOG="$CACHE_DIR/activity.log"
THEME_FILE="$CACHE_DIR/theme"
TAB_FILE="$CACHE_DIR/preview_tab"
export CACHE_DIR CACHE_ALL CACHE_INST CACHE_AVAIL ACTIVITY_LOG CACHE_PREVIEW_DIR TAB_FILE

_state_init() {
  [[ -d "$CACHE_DIR" ]] || mkdir -m 0700 -p "$CACHE_DIR"
  [[ -d "$CACHE_PREVIEW_DIR" ]] || mkdir -m 0700 -p "$CACHE_PREVIEW_DIR"
}

_state_write_atomic() {
  local target="$1"
  local dir="${target:h}"
  [[ -d "$dir" ]] || mkdir -m 0700 -p "$dir"
  local tmp
  tmp=$(mktemp "${dir}/.tmp.XXXXXX" 2>/dev/null || mktemp)
  cat > "$tmp" && mv -f "$tmp" "$target"
}

_state_is_stale() {
  local target="$1" ttl="$2" ts_file="${3:-}"
  [[ ! -s "$target" ]] && return 0
  local now; now=$(date +%s)
  local mtime=0
  if [[ -n "$ts_file" ]]; then
    [[ ! -f "$ts_file" ]] && return 0
    mtime=$(cat "$ts_file" 2>/dev/null || echo 0)
  else
    mtime=$(stat -c %Y "$target" 2>/dev/null || echo 0)
  fi
  (( now - mtime > ttl ))
}

_state_get_tab() {
  [[ -r "$TAB_FILE" ]] && cat "$TAB_FILE" || printf 'info\n'
}

_state_set_tab() {
  printf '%s\n' "$1" | _state_write_atomic "$TAB_FILE"
}

_state_get_theme() {
  [[ -r "$THEME_FILE" ]] && cat "$THEME_FILE" || printf 'cyber\n'
}

_state_set_theme() {
  printf '%s\n' "$1" | _state_write_atomic "$THEME_FILE"
}

_state_invalidate_catalog() {
  rm -f "$CACHE_TS"
}

_state_invalidate_all() {
  rm -f "$CACHE_TS" "$CACHE_FILES" "$CACHE_FILES_TS"
  rm -f "$CACHE_PREVIEW_DIR"/*.txt(N) 2>/dev/null || true
}

# ================================================================
#  PACKAGE BACKEND & PLATFORM ADAPTERS
#  Deep module owning platform detection, privilege escalation,
#  package-name validation, and all package-manager invocations.
#  Override via PKG_BROWSER_BACKEND=auto|debian|termux|fake
# ================================================================
_pkg_backend_resolve() {
  case "${PKG_BROWSER_BACKEND:-auto}" in
    debian|termux|fake)
      printf '%s\n' "$PKG_BROWSER_BACKEND"
      ;;
    *)
      if [[ -n "${PREFIX:-}" && "$PREFIX" == *termux* ]]; then
        printf 'termux\n'
      else
        printf 'debian\n'
      fi
      ;;
  esac
}

_pkg_backend_validate_name() {
  local pkg="$1"
  [[ -n "$pkg" && "$pkg" =~ '^[a-z0-9][a-z0-9+.-]*$' ]]
}

_pkg_adapter_debian_sudo() {
  (( EUID == 0 )) && return 0
  printf 'sudo\n'
}

_pkg_backend_platform_label() {
  case "$(_pkg_backend_resolve)" in
    termux) printf 'Termux/Android\n' ;;
    fake)   printf 'Test/Fake\n' ;;
    *)      printf 'Debian/Ubuntu\n' ;;
  esac
}

_pkg_backend_fzf_install_hint() {
  case "$(_pkg_backend_resolve)" in
    termux)
      printf 'pkg install fzf\n'
      ;;
    fake)
      printf 'fake install fzf\n'
      ;;
    *)
      local sudo_cmd; sudo_cmd=$(_pkg_adapter_debian_sudo)
      if [[ -n "$sudo_cmd" ]]; then
        printf '%s apt install fzf\n' "$sudo_cmd"
      else
        printf 'apt install fzf\n'
      fi
      ;;
  esac
}

_pkg_backend_supports_changelog() {
  case "$(_pkg_backend_resolve)" in
    termux) return 1 ;;
    *)      return 0 ;;
  esac
}

_pkg_backend_list_all() {
  case "$(_pkg_backend_resolve)" in
    termux)
      local apt_out
      apt_out=$(apt-cache search '' 2>/dev/null)
      if [[ -n "$apt_out" ]]; then
        printf '%s\n' "$apt_out" \
          | awk '{pkg=$1; desc=$0; sub(/^[^[:space:]]+[[:space:]]+(-[[:space:]]+)?/, "", desc); printf "%-35s  %s\n", pkg, desc}' \
          | sort -k1,1
      else
        pkg list-all 2>/dev/null \
          | awk 'NR>1{split($1,a,"/");printf "%-35s  %s %s\n",a[1],$2,$3}' \
          | sort -k1,1
      fi
      ;;
    fake)
      local f="${PKG_BROWSER_FAKE_DIR:-}/all.txt"
      [[ -r "$f" ]] && sort -k1,1 "$f"
      ;;
    *)
      apt-cache search '' 2>/dev/null \
        | awk '{pkg=$1; desc=$0; sub(/^[^[:space:]]+[[:space:]]+(-[[:space:]]+)?/, "", desc); printf "%-35s  %s\n", pkg, desc}' \
        | sort -k1,1
      ;;
  esac
}

_pkg_backend_list_installed() {
  case "$(_pkg_backend_resolve)" in
    fake)
      local f="${PKG_BROWSER_FAKE_DIR:-}/installed.txt"
      [[ -r "$f" ]] && sort "$f"
      ;;
    *)
      dpkg-query -W -f='${Package}\n' 2>/dev/null | sort
      ;;
  esac
}

_pkg_backend_count_upgradable() {
  case "$(_pkg_backend_resolve)" in
    termux)
      printf '0\n'
      ;;
    fake)
      local f="${PKG_BROWSER_FAKE_DIR:-}/upgradable.txt"
      if [[ -r "$f" ]]; then
        wc -l < "$f" | tr -d ' '
      else
        printf '0\n'
      fi
      ;;
    *)
      local n
      n=$(apt list --upgradable 2>/dev/null | grep -c 'upgradable' 2>/dev/null) || true
      printf '%d\n' "${n:-0}"
      ;;
  esac
}

_pkg_backend_show_info() {
  local pkg="$1"
  _pkg_backend_validate_name "$pkg" || return 1
  case "$(_pkg_backend_resolve)" in
    fake)
      local f="${PKG_BROWSER_FAKE_DIR:-}/info/${pkg}.txt"
      [[ -r "$f" ]] && cat "$f"
      ;;
    *)
      apt-cache show -- "$pkg" 2>/dev/null
      ;;
  esac
}

_pkg_backend_status() {
  local pkg="$1"
  _pkg_backend_validate_name "$pkg" || return 1
  case "$(_pkg_backend_resolve)" in
    fake)
      local f="${PKG_BROWSER_FAKE_DIR:-}/status/${pkg}.txt"
      if [[ -r "$f" ]]; then
        cat "$f"
      elif [[ -r "${PKG_BROWSER_FAKE_DIR:-}/installed.txt" ]] \
        && grep -qxF "$pkg" "${PKG_BROWSER_FAKE_DIR}/installed.txt"; then
        printf 'install ok installed 1.0.0\n'
      fi
      ;;
    *)
      dpkg-query -W -f='${Status} ${Version}' -- "$pkg" 2>/dev/null
      ;;
  esac
}

_pkg_backend_rdepends() {
  local pkg="$1"
  _pkg_backend_validate_name "$pkg" || return 1
  case "$(_pkg_backend_resolve)" in
    termux)
      return 0
      ;;
    fake)
      local f="${PKG_BROWSER_FAKE_DIR:-}/rdepends/${pkg}.txt"
      [[ -r "$f" ]] && head -10 "$f"
      ;;
    *)
      apt-cache rdepends \
        --no-suggests --no-conflicts --no-breaks \
        --no-replaces --no-enhances -- "$pkg" 2>/dev/null \
        | awk 'NR>1&&/^  /{gsub(/^ +/,"");print}' \
        | head -10
      ;;
  esac
}

_pkg_backend_list_files() {
  local pkg="$1"
  _pkg_backend_validate_name "$pkg" || return 1
  case "$(_pkg_backend_resolve)" in
    fake)
      local f="${PKG_BROWSER_FAKE_DIR:-}/files/${pkg}.list"
      [[ -r "$f" ]] && grep -v '^\.$' "$f" | sort
      ;;
    *)
      dpkg -L -- "$pkg" 2>/dev/null | grep -v '^\.$' | sort
      ;;
  esac
}

_pkg_backend_changelog_uri() {
  local pkg="$1"
  _pkg_backend_validate_name "$pkg" || return 1
  case "$(_pkg_backend_resolve)" in
    termux)
      return 0
      ;;
    fake)
      local f="${PKG_BROWSER_FAKE_DIR:-}/changelog_uri/${pkg}.txt"
      [[ -r "$f" ]] && cat "$f"
      ;;
    *)
      apt-get changelog --print-uris -- "$pkg" 2>/dev/null \
        | awk '{print $1}' | tr -d "'"
      ;;
  esac
}

_pkg_backend_index_files() {
  local info_dir=""
  case "$(_pkg_backend_resolve)" in
    termux) info_dir="${PREFIX}/var/lib/dpkg/info" ;;
    fake)   info_dir="${PKG_BROWSER_FAKE_DIR:-}/files" ;;
    *)      info_dir="/var/lib/dpkg/info" ;;
  esac
  local f pkgname
  for f in "$info_dir"/*.list(N); do
    pkgname="${${f:t:r}%:*}"
    grep -v '^\.$' "$f" \
      | awk -v p="$pkgname" '{printf "%s\t%s\n",$0,p}'
  done | sort
}

_pkg_backend_install() {
  local -a valid=()
  local p
  for p in "$@"; do
    _pkg_backend_validate_name "$p" || return 2
    valid+=("$p")
  done
  [[ ${#valid} -eq 0 ]] && return 0

  case "$(_pkg_backend_resolve)" in
    termux)
      pkg install -y -- "${valid[@]}"
      ;;
    fake)
      if [[ -n "${PKG_BROWSER_FAKE_DIR:-}" ]]; then
        printf 'install %s\n' "${valid[*]}" >> "${PKG_BROWSER_FAKE_DIR}/actions.log"
        for p in "${valid[@]}"; do
          printf '%s\n' "$p" >> "${PKG_BROWSER_FAKE_DIR}/installed.txt"
        done
        sort -u -o "${PKG_BROWSER_FAKE_DIR}/installed.txt" "${PKG_BROWSER_FAKE_DIR}/installed.txt"
      fi
      return "${PKG_BROWSER_FAKE_INSTALL_RC:-0}"
      ;;
    *)
      local sudo_cmd; sudo_cmd=$(_pkg_adapter_debian_sudo)
      if [[ -n "$sudo_cmd" ]]; then
        "$sudo_cmd" apt-get install -y -- "${valid[@]}"
      else
        apt-get install -y -- "${valid[@]}"
      fi
      ;;
  esac
}

_pkg_backend_remove() {
  local -a valid=()
  local p
  for p in "$@"; do
    _pkg_backend_validate_name "$p" || return 2
    valid+=("$p")
  done
  [[ ${#valid} -eq 0 ]] && return 0

  case "$(_pkg_backend_resolve)" in
    termux)
      pkg uninstall -y -- "${valid[@]}"
      ;;
    fake)
      if [[ -n "${PKG_BROWSER_FAKE_DIR:-}" ]]; then
        printf 'remove %s\n' "${valid[*]}" >> "${PKG_BROWSER_FAKE_DIR}/actions.log"
        if [[ -r "${PKG_BROWSER_FAKE_DIR}/installed.txt" ]]; then
          local tmp_inst="${PKG_BROWSER_FAKE_DIR}/installed.tmp"
          cp "${PKG_BROWSER_FAKE_DIR}/installed.txt" "$tmp_inst"
          for p in "${valid[@]}"; do
            grep -vxF "$p" "$tmp_inst" > "${tmp_inst}.next" || true
            mv "${tmp_inst}.next" "$tmp_inst"
          done
          mv "$tmp_inst" "${PKG_BROWSER_FAKE_DIR}/installed.txt"
        fi
      fi
      return "${PKG_BROWSER_FAKE_REMOVE_RC:-0}"
      ;;
    *)
      local sudo_cmd; sudo_cmd=$(_pkg_adapter_debian_sudo)
      if [[ -n "$sudo_cmd" ]]; then
        "$sudo_cmd" apt-get remove -y -- "${valid[@]}"
      else
        apt-get remove -y -- "${valid[@]}"
      fi
      ;;
  esac
}

# ================================================================
#  1. NERD FONTS ICON SYSTEM
# ================================================================
# Returns modern Nerd Font v3 icon and colour code for a package
_pkg_icon() {
  local pkg="$1"
  case "$pkg" in
    python*|py-*|py3-*)        echo " \033[33m"  ;;  # Python (Yellow)
    ruby*|gem-*)               echo " \033[31m"  ;;  # Ruby (Red)
    node*|npm*|nodejs*)        echo " \033[32m"  ;;  # NodeJS (Green)
    java*|openjdk*|jdk*|jre*)  echo " \033[33m"  ;;  # Java (Yellow)
    nginx*|apache*|httpd*)     echo "󰖟 \033[36m"  ;;  # Web (Cyan)
    mysql*|mariadb*|postgres*|sqlite*) echo " \033[35m" ;; # DB (Magenta)
    git|git-*)                 echo " \033[34m"  ;;  # Git (Blue)
    curl|wget|aria2*)          echo "󰇚 \033[36m"  ;;  # Download (Cyan)
    gcc*|g++*|clang*|llvm*)    echo " \033[31m"  ;;  # C/C++ (Red)
    make|cmake|ninja*|meson*)  echo "󱁤 \033[33m"  ;;  # Tools (Yellow)
    vim|neovim|nano|emacs*)    echo " \033[32m"  ;;  # Editor (Green)
    tmux|screen|zellij*)       echo "󰞷 \033[36m"  ;;  # Terminal (Cyan)
    docker*|podman*|kubectl*)  echo " \033[34m"  ;;  # Container (Blue)
    ssh*|openssh*|openssl*)    echo "󰌆 \033[31m"  ;;  # Key/Security (Red)
    ffmpeg*|mpv*|vlc*)         echo "󰕼 \033[35m"  ;;  # Media (Magenta)
    lib*)                      echo "󰗚 \033[37m"  ;;  # Library (White)
    linux*|kernel*)            echo " \033[37m"  ;;  # Linux (White)
    zsh*|bash*|fish*|sh-*)     echo " \033[32m"  ;;  # Shell (Green)
    fzf*|fd*|ripgrep*|rg*)     echo "󰍉 \033[36m"  ;;  # Search (Cyan)
    htop*|btop*|top*)          echo "󰄧 \033[33m"  ;;  # Stats (Yellow)
    nmap*|wireshark*|tcpdump*) echo "󰒍 \033[31m"  ;;  # Network (Red)
    rust*|cargo*)              echo " \033[31m"  ;;  # Rust (Red)
    go|golang*)                echo " \033[36m"  ;;  # Go (Cyan)
    *)                         echo "󰏖 \033[0m"   ;;  # Default Package (White)
  esac
}

# ================================================================
#  THEME SYSTEM
# ================================================================
typeset -A THEMES
THEMES[cyber]="fg:#cdd6f4,fg+:#cba6f7,bg+:#313244,hl:#89b4fa,hl+:#89dceb,prompt:#cba6f7,pointer:#f38ba8,marker:#a6e3a1,header:#89b4fa,border:#6c7086|\033[1;36m|\033[36m|\033[1;35m"
THEMES[nord]="fg:#d8dee9,fg+:#88c0d0,bg+:#3b4252,hl:#81a1c1,hl+:#88c0d0,prompt:#81a1c1,pointer:#bf616a,marker:#a3be8c,header:#5e81ac,border:#4c566a|\033[1;34m|\033[34m|\033[1;36m"
THEMES[gruvbox]="fg:#ebdbb2,fg+:#fabd2f,bg+:#3c3836,hl:#83a598,hl+:#8ec07c,prompt:#fabd2f,pointer:#fb4934,marker:#b8bb26,header:#83a598,border:#504945|\033[1;33m|\033[33m|\033[1;32m"
THEMES[rose]="fg:#e0def4,fg+:#c4a7e7,bg+:#26233a,hl:#9ccfd8,hl+:#ebbcba,prompt:#c4a7e7,pointer:#eb6f92,marker:#9ccfd8,header:#9ccfd8,border:#403d52|\033[1;35m|\033[35m|\033[1;36m"
THEMES[mono]="fg:#c0c0c0,fg+:#ffffff,bg+:#2a2a2a,hl:#888888,hl+:#ffffff,prompt:#aaaaaa,pointer:#ffffff,marker:#888888,header:#aaaaaa,border:#444444|\033[1;37m|\033[37m|\033[0;37m"

_load_theme() {
  local name="${1:-cyber}"
  [[ -z "${THEMES[$name]}" ]] && name="cyber"
  CURRENT_THEME="$name"
  local parts=("${(@s:|:)THEMES[$name]}")
  FZF_COLORS="$parts[1]"
  HDR_CLR="$(printf '%b' "$parts[2]")"
  BDR_CLR="$(printf '%b' "$parts[3]")"
  STA_CLR="$(printf '%b' "$parts[4]")"
  export CURRENT_THEME FZF_COLORS HDR_CLR BDR_CLR STA_CLR
}

_save_theme()  { _state_set_theme "$CURRENT_THEME" }
_saved_theme() { _state_get_theme }

# ================================================================
#  ANIMATED SPINNER & CLEANUP
# ================================================================
_SPINNER_PID=""
_SPINNER_FRAMES=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
_CLEANUP_TMP_DIR=""

_cleanup() {
  _spinner_stop
  if [[ -n "$_CLEANUP_TMP_DIR" && -d "$_CLEANUP_TMP_DIR" ]]; then
    rm -rf "$_CLEANUP_TMP_DIR"
    _CLEANUP_TMP_DIR=""
  fi
}

_spinner_start() {
  local msg="${1:-Loading}"
  {
    local i=0
    while true; do
      printf '\r\033[K  \033[1;36m%s\033[0m  %s' \
        "${_SPINNER_FRAMES[$((i % ${#_SPINNER_FRAMES} + 1))]}" "$msg" >&2
      sleep 0.1
      (( i++ ))
    done
  } &
  _SPINNER_PID=$!
  trap '_cleanup' INT TERM EXIT
}

_spinner_stop() {
  if [[ -n "$_SPINNER_PID" ]] && kill -0 "$_SPINNER_PID" 2>/dev/null; then
    kill "$_SPINNER_PID" 2>/dev/null || true
    wait "$_SPINNER_PID" 2>/dev/null || true
    _SPINNER_PID=""
  fi
  printf '\r\033[K' >&2
}

# ================================================================
#  ACTIVITY LOG
# ================================================================
_log_activity() {
  local action="$1" pkg="$2"
  _state_init
  local line
  line=$(printf '%s  %-8s  %s' "$(date '+%Y-%m-%d %H:%M')" "$action" "$pkg")
  {
    [[ -r "$ACTIVITY_LOG" ]] && cat "$ACTIVITY_LOG"
    printf '%s\n' "$line"
  } | tail -200 | _state_write_atomic "$ACTIVITY_LOG"
}

# ================================================================
#  UI PANEL HELPERS (auto-fit responsive rounded Unicode boxes)
# ================================================================
_ui_term_cols() {
  local c=""
  local sz; sz=$(stty size </dev/tty 2>/dev/null || true)
  if [[ -n "$sz" ]]; then
    c="${sz#* }"
  elif [[ -n "${COLUMNS:-}" && "$COLUMNS" =~ '^[0-9]+$' ]]; then
    c="$COLUMNS"
  else
    c=$(tput cols 2>/dev/null || echo 80)
  fi
  (( c < 30 )) && c=30
  printf '%d\n' "$c"
}

_ui_term_rows() {
  local r=""
  local sz; sz=$(stty size </dev/tty 2>/dev/null || true)
  if [[ -n "$sz" ]]; then
    r="${sz%% *}"
  elif [[ -n "${LINES:-}" && "$LINES" =~ '^[0-9]+$' ]]; then
    r="$LINES"
  else
    r=$(tput lines 2>/dev/null || echo 24)
  fi
  (( r < 14 )) && r=14
  printf '%d\n' "$r"
}

_ui_box_width() {
  local cols; cols=$(_ui_term_cols)
  local w=$(( cols - 2 ))
  (( w < 28 )) && w=28
  printf '%d\n' "$w"
}

_ui_repeat() {
  local ch="$1" n="$2"
  (( n <= 0 )) && return 0
  local out=""
  local i
  for (( i=0; i<n; i++ )); do out+="$ch"; done
  printf '%s' "$out"
}

_ui_panel_top() {
  local w="$1" title="${2:-}"
  if [[ -n "$title" ]]; then
    local pad=$(( w - ${#title} - 3 ))
    (( pad < 1 )) && pad=1
    printf '%s╭─ %s%s %s%s╮\033[0m\n' \
      "$BDR_CLR" "$HDR_CLR" "$title" "$BDR_CLR" "$(_ui_repeat '─' "$pad")"
  else
    printf '%s╭%s╮\033[0m\n' "$BDR_CLR" "$(_ui_repeat '─' "$w")"
  fi
}

_ui_panel_div() {
  local w="$1"
  printf '%s├%s┤\033[0m\n' "$BDR_CLR" "$(_ui_repeat '─' "$w")"
}

_ui_panel_bot() {
  local w="$1"
  printf '%s╰%s╯\033[0m\n' "$BDR_CLR" "$(_ui_repeat '─' "$w")"
}

_show_activity() {
  [[ ! -s "$ACTIVITY_LOG" ]] && return
  local max_rows="${1:-6}"
  local w; w=$(_ui_box_width)
  _ui_panel_top "$w" "Recent Activity"

  local line ts act act_trim pkg ac pkg_w ts_short
  tail -"$max_rows" "$ACTIVITY_LOG" | while IFS= read -r line; do
    ts="${line:0:16}"
    ts_short="${line:5:11}"
    act="${line:18:8}"
    act_trim="${act// /}"
    pkg="${line:28}"
    case "$act_trim" in
      install) ac=$'\033[1;32m' ;;
      remove)  ac=$'\033[1;31m' ;;
      search)  ac=$'\033[1;33m' ;;
      *)       ac=$'\033[37m'   ;;
    esac
    if (( w < 48 )); then
      pkg_w=$(( w - 23 ))
      (( pkg_w < 1 )) && pkg_w=1
      if (( ${#pkg} > pkg_w )); then
        (( pkg_w > 3 )) && pkg="${pkg:0:$(( pkg_w - 3 ))}..." || pkg="${pkg:0:$pkg_w}"
      fi
      printf '%s│\033[0m \033[2m%s\033[0m %s%-7s\033[0m %-*s %s│\033[0m\n' \
        "$BDR_CLR" "$ts_short" "$ac" "${act_trim:0:7}" "$pkg_w" "$pkg" "$BDR_CLR"
    else
      pkg_w=$(( w - 30 ))
      (( pkg_w < 1 )) && pkg_w=1
      if (( ${#pkg} > pkg_w )); then
        (( pkg_w > 3 )) && pkg="${pkg:0:$(( pkg_w - 3 ))}..." || pkg="${pkg:0:$pkg_w}"
      fi
      printf '%s│\033[0m \033[2m%s\033[0m  %s%-8s\033[0m  %-*s %s│\033[0m\n' \
        "$BDR_CLR" "$ts" "$ac" "$act_trim" "$pkg_w" "$pkg" "$BDR_CLR"
    fi
  done
  _ui_panel_bot "$w"
}

# ================================================================
#  STATS BOX
# ================================================================
_stats_box() {
  local total inst avail upgr w
  total=$(wc -l < "$CACHE_ALL" 2>/dev/null || echo 0)
  inst=$(wc -l  < "$CACHE_INST" 2>/dev/null || echo 0)
  avail=$(wc -l < "$CACHE_AVAIL" 2>/dev/null || echo 0)
  upgr=$(_pkg_backend_count_upgradable)
  [[ -z "$upgr" ]] && upgr=0

  w=$(_ui_box_width)
  _ui_panel_top "$w" "Package Statistics"

  local pct=$(( total > 0 ? inst * 100 / total : 0 ))
  local bar_max=$(( w - 27 ))
  (( bar_max < 6 )) && bar_max=6
  local i_bar=$(( total > 0 ? inst * bar_max / total : 0 ))
  (( inst > 0 && i_bar == 0 )) && i_bar=1
  (( i_bar > bar_max )) && i_bar=$bar_max
  local a_bar=$(( bar_max - i_bar ))
  local filled; filled=$(_ui_repeat '█' "$i_bar")
  local empty;  empty=$(_ui_repeat '░' "$a_bar")

  printf '%s│\033[0m \033[1;32m●\033[0m \033[1;32mInstalled  %5d\033[0m  \033[32m%s\033[2m%s\033[0m \033[1;37m%3d%%\033[0m %s│\033[0m\n' \
    "$BDR_CLR" "$inst" "$filled" "$empty" "$pct" "$BDR_CLR"

  local tail_pad=$(( w - 20 ))
  (( tail_pad < 0 )) && tail_pad=0
  printf '%s│\033[0m \033[1;36m●\033[0m \033[36mAvailable  %5d\033[0m%*s %s│\033[0m\n' \
    "$BDR_CLR" "$avail" "$tail_pad" "" "$BDR_CLR"
  printf '%s│\033[0m \033[1;33m●\033[0m \033[33mTotal      %5d\033[0m%*s %s│\033[0m\n' \
    "$BDR_CLR" "$total" "$tail_pad" "" "$BDR_CLR"
  if (( upgr > 0 )); then
    printf '%s│\033[0m \033[1;31m●\033[0m \033[1;31mUpgradable %5d\033[0m%*s %s│\033[0m\n' \
      "$BDR_CLR" "$upgr" "$tail_pad" "" "$BDR_CLR"
  fi
  _ui_panel_bot "$w"
}

# ================================================================
#  THEME SELECTOR
# ================================================================
_theme_selector() {
  local names=("${(@k)THEMES}")
  local choice
  choice=$(printf '%s\n' "${names[@]}" | sort \
    | _fzf_runner_exec \
        --prompt="  Select theme > " \
        --header="  [ENTER] apply   [ESC] cancel" \
        --height=12 \
        --preview="echo 'Theme: {}'" \
        --preview-window="right:20%:wrap")
  if [[ -n "$choice" ]]; then
    _load_theme "$choice"
    _save_theme
    print -P "${C_OK}Theme set: $choice${C_RST}"
  fi
}

# ================================================================
#  ASCII ART GENERATOR  (per-package)
# ================================================================
_pkg_ascii_art() {
  local pkg="$1"
  case "$pkg" in
    git|git-*)
      printf '\033[33m'
      printf '   _____ _ _\n'
      printf '  / ____(_) |\n'
      printf ' | |  __ _| |_\n'
      printf ' | | |_ | | __|\n'
      printf ' | |__| | | |_\n'
      printf '  \_____|_|\__|\n'
      printf '\033[0m  Git Version Control\n'
      ;;
    python*|py3-*)
      printf '\033[33m'
      printf '  ____        _   _\n'
      printf ' |  _ \ _   _| |_| |__   ___  _ __\n'
      printf ' | |_) | | | | __| '"'"'_ \ / _ \| '"'"'_ \ \n'
      printf ' |  __/| |_| | |_| | | | (_) | | | |\n'
      printf ' |_|    \__, |\__|_| |_|\___/|_| |_|\n'
      printf '        |___/\n'
      printf '\033[0m  Python Interpreter\n'
      ;;
    nginx*)
      printf '\033[32m'
      printf '  _ __   __ _(_)_ __ __  __\n'
      printf ' | '"'"'_ \ / _` | | '"'"'_ \\ \/ /\n'
      printf ' | | | | (_| | | | | |>  < \n'
      printf ' |_| |_|\__, |_|_| |_/_/\_\ \n'
      printf '        |___/\n'
      printf '\033[0m  Web Server\n'
      ;;
    vim|neovim)
      printf '\033[32m'
      printf '  __   _____ __  __\n'
      printf '  \ \ / /_ _|  \/  |\n'
      printf '   \ V / | || |\/| |\n'
      printf '    \_/ |___|_|  |_|\n'
      printf '\033[0m  Text Editor\n'
      ;;
    curl)
      printf '\033[36m'
      printf '   ___ _   _ _ __ _ \n'
      printf '  / __| | | | '"'"'__| |\n'
      printf ' | (__| |_| | |  | |\n'
      printf '  \___|\__,_|_|  |_|\n'
      printf '\033[0m  URL Transfer Tool\n'
      ;;
    gcc*|clang*)
      printf '\033[31m'
      printf '   ____\n'
      printf '  / ___|  ___ ___\n'
      printf ' | |  _ / __/ __|\n'
      printf ' | |_| | (_| (__\n'
      printf '  \____|\___\___|\n'
      printf '\033[0m  C Compiler\n'
      ;;
    *)
      local icon_info; icon_info=$(_pkg_icon "$pkg")
      local icon="${icon_info%% *}"
      local icon_color="${icon_info#* }"
      printf '%b  %s  %s\033[0m\n' "$icon_color" "$icon" "$pkg"
      ;;
  esac
}

# ================================================================
#  2. TRUE COLOR (24-BIT) GRADIENT GENERATOR
# ================================================================
_gradient_print() {
  local text="$1"
  local len=${#text}
  local r_start=100 g_start=180 b_start=255 # Light Cyan/Blue
  local r_end=230   g_end=80   b_end=255   # Soft Purple/Magenta
  local i
  for (( i=1; i<=len; i++ )); do
    local char="${text:$((i-1)):1}"
    local r=$(( r_start + (r_end - r_start) * (i - 1) / (len > 1 ? len - 1 : 1) ))
    local g=$(( g_start + (g_end - g_start) * (i - 1) / (len > 1 ? len - 1 : 1) ))
    local b=$(( b_start + (b_end - b_start) * (i - 1) / (len > 1 ? len - 1 : 1) ))
    printf '\033[38;2;%d;%d;%dm%s' "$r" "$g" "$b" "$char"
  done
  printf '\033[0m\n'
}

# ================================================================
#  3. SMOOTH UNICODE PROGRESS BAR (delegates to Preview modules)
# ================================================================
_size_bar() {
  local kb="$1"
  _preview_render_size_bar "$kb"
}

# ================================================================
#  DASHBOARD  (auto-fit responsive panels inspired by menu -i)
# ================================================================
_dashboard() {
  clear
  local w; w=$(_ui_box_width)
  local rows; rows=$(_ui_term_rows)
  local plat; plat=$(_pkg_backend_platform_label)
  local now_time; now_time=$(date '+%H:%M')
  local compact_h=0
  (( rows < 28 )) && compact_h=1

  # ── Top Brand & Status Panel ────────────────────────────────────
  _ui_panel_top "$w"
  local title title_len
  if (( w < 34 )); then
    title="✦ PKG-BROWSER ✦"
    title_len=15
  else
    title="✦  P K G - B R O W S E R  ✦"
    title_len=27
  fi
  local lpad=$(( (w - title_len) / 2 ))
  (( lpad < 0 )) && lpad=0
  local rpad=$(( w - lpad - title_len ))
  (( rpad < 0 )) && rpad=0
  printf '%s│\033[0m%*s' "$BDR_CLR" "$lpad" ""
  _gradient_print "$title" | tr -d '\n'
  printf '%*s%s│\033[0m\n' "$rpad" "" "$BDR_CLR"

  _ui_panel_div "$w"
  local info_plain info_colored
  if (( w < 54 )); then
    info_plain=" ● ${now_time}  ● ${plat}  ● ${CURRENT_THEME}"
    info_colored=" \033[1;32m●\033[0m \033[1;34m${now_time}\033[0m  \033[1;32m●\033[0m \033[36m${plat}\033[0m  \033[1;32m●\033[0m \033[35m${CURRENT_THEME}\033[0m"
  else
    info_plain=" ● Time: ${now_time}  ● OS: ${plat}  ● Theme: ${CURRENT_THEME}"
    info_colored=" \033[1;32m●\033[0m \033[1;34mTime:\033[0m ${now_time}  \033[1;32m●\033[0m \033[1;34mOS:\033[0m ${plat}  \033[1;32m●\033[0m \033[1;34mTheme:\033[0m \033[1;35m${CURRENT_THEME}\033[0m"
  fi
  if (( ${#info_plain} > w )); then
    info_plain=" ● ${now_time} ● ${CURRENT_THEME}"
    info_colored=" \033[1;32m●\033[0m \033[1;34m${now_time}\033[0m \033[1;32m●\033[0m \033[35m${CURRENT_THEME}\033[0m"
  fi
  local info_pad=$(( w - ${#info_plain} ))
  (( info_pad < 0 )) && info_pad=0
  printf '%s│\033[0m%b%*s%s│\033[0m\n' "$BDR_CLR" "$info_colored" "$info_pad" "" "$BDR_CLR"
  _ui_panel_bot "$w"
  (( ! compact_h )) && echo ""

  # ── Stats & Activity ────────────────────────────────────────────
  _stats_box
  if [[ -s "$ACTIVITY_LOG" ]] && (( rows >= 20 )); then
    (( ! compact_h )) && echo ""
    local act_limit=6
    (( rows < 34 )) && act_limit=3
    (( rows < 25 )) && act_limit=2
    _show_activity "$act_limit"
  fi
  (( ! compact_h )) && echo ""

  # ── Keybindings Panel (auto 2-column on wide/medium screens) ────
  _ui_panel_top "$w" "Keybindings"
  local -a keys=(
    "ENTER|Install / Remove"
    "TAB|Multi-select toggle"
    "CTRL-F|Cycle filter mode"
    "CTRL-S|Search by file path"
    "CTRL-T|Cycle preview tab"
    "CTRL-R|Refresh pkg cache"
    "CTRL-Y|Switch color theme"
    "ESC|Quit browser"
  )
  local i k1 d1 k2 d2
  if (( w >= 56 )); then
    local d_w=$(( (w - 21) / 2 ))
    local rem=$(( w - 21 - d_w * 2 ))
    for (( i=1; i<=${#keys[@]}; i+=2 )); do
      k1="${keys[$i]%%|*}"; d1="${keys[$i]#*|}"
      k2="${keys[$((i+1))]%%|*}"; d2="${keys[$((i+1))]#*|}"
      (( ${#d1} > d_w )) && d1="${d1:0:$(( d_w - 3 ))}..."
      (( ${#d2} > d_w )) && d2="${d2:0:$(( d_w - 3 ))}..."
      printf '%s│\033[0m \033[1;36m%-7s\033[0m \033[37m%-*s\033[0m \033[2m│\033[0m \033[1;36m%-7s\033[0m \033[37m%-*s\033[0m %*s%s│\033[0m\n' \
        "$BDR_CLR" "$k1" "$d_w" "$d1" "$k2" "$d_w" "$d2" "$rem" "" "$BDR_CLR"
    done
  else
    local desc_w=$(( w - 12 ))
    (( desc_w < 8 )) && desc_w=8
    for (( i=1; i<=${#keys[@]}; i++ )); do
      k1="${keys[$i]%%|*}"; d1="${keys[$i]#*|}"
      (( ${#d1} > desc_w )) && d1="${d1:0:$(( desc_w - 3 ))}..."
      printf '%s│\033[0m  \033[1;36m%-8s\033[0m \033[37m%-*s\033[0m %s│\033[0m\n' \
        "$BDR_CLR" "$k1" "$desc_w" "$d1" "$BDR_CLR"
    done
  fi
  _ui_panel_bot "$w"
  (( ! compact_h )) && echo ""

  printf '  \033[1;32m❯\033[0m \033[1;36mPress ENTER to open browser...\033[0m '
  read -r
}

# ================================================================
#  CACHE MANAGEMENT
# ================================================================
_cache_stale() {
  _state_is_stale "$CACHE_ALL" 3600 "$CACHE_TS"
}

_refresh_cache() {
  _spinner_start "Refreshing package cache"
  _state_init
  _pkg_backend_list_all | _state_write_atomic "$CACHE_ALL"
  _pkg_backend_list_installed | _state_write_atomic "$CACHE_INST"
  comm -23 <(awk '{print $1}' "$CACHE_ALL") "$CACHE_INST" | _state_write_atomic "$CACHE_AVAIL"
  date +%s | _state_write_atomic "$CACHE_TS"
  _spinner_stop
  print -P "${C_OK}[ok] Cache ready ($(wc -l < "$CACHE_ALL") packages)${C_RST}"
}

_ensure_cache() {
  if _cache_stale; then
    _refresh_cache
  fi
}

_get_pkg_info() {
  local pkg="$1"
  _pkg_backend_validate_name "$pkg" || return
  local cache_file="$CACHE_PREVIEW_DIR/${pkg}.txt"
  if _state_is_stale "$cache_file" 300; then
    _pkg_backend_show_info "$pkg" | _state_write_atomic "$cache_file"
  fi
  cat "$cache_file"
}

# ================================================================
#  PREVIEW EXTRACTOR (in-process data extraction)
# ================================================================
_preview_extract_fields() {
  awk '
    /^(Version|Section|Installed-Size|Maintainer|Homepage|Depends|Recommends|Suggests|Description):/ {
      colon = index($0, ":")
      key = substr($0, 1, colon - 1)
      val = substr($0, colon + 2)
      in_desc = (key == "Description")
      if (key == "Installed-Size") {
        size_kb = val + 0
        if      (size_kb >= 1048576) val = sprintf("%.1f GB  (%s KB)", size_kb / 1048576, val)
        else if (size_kb >= 1024)    val = sprintf("%.1f MB  (%s KB)", size_kb / 1024, val)
        else                         val = sprintf("%s KB", val)
      }
      printf "FIELD\t%s\t%s\n", key, val
      next
    }
    in_desc && /^ / {
      if ($0 == " .") {
        printf "DESC_BLANK\t\t\n"
      } else {
        sub(/^ /, "")
        printf "DESC\t\t%s\n", $0
      }
      next
    }
    /^[A-Z]/ { in_desc = 0 }
  '
}

_preview_extract_size_kb() {
  local pkg="$1"
  _get_pkg_info "$pkg" | awk '/^Installed-Size:/{print $2; exit}'
}

_preview_extract_size_bar_parts() {
  local kb="$1"
  local bar_width=20
  local max_kb=10240
  local total_steps=160
  local steps=$(( kb >= max_kb ? total_steps : kb * total_steps / max_kb ))
  local full_blocks=$(( steps / 8 ))
  local partial_step=$(( steps % 8 ))
  local empty_blocks=$(( bar_width - full_blocks - (partial_step > 0 ? 1 : 0) ))

  local bar=""
  local i
  for (( i=0; i<full_blocks; i++ )); do bar+="█"; done
  if (( partial_step > 0 )); then
    local -a fraction_chars; fraction_chars=("▏" "▎" "▍" "▌" "▋" "▊" "▉")
    bar+="${fraction_chars[$partial_step]}"
  fi
  for (( i=0; i<empty_blocks; i++ )); do bar+="░"; done

  local pct=$(( kb >= max_kb ? 100 : kb * 100 / max_kb ))
  local clr
  if   (( kb >= 51200 )); then clr="31"
  elif (( kb >= 10240 )); then clr="33"
  elif (( kb >= 1024  )); then clr="32"
  else                         clr="36"
  fi
  printf '%s\t%d\t%s\n' "$bar" "$pct" "$clr"
}

_preview_extract_dep_list() {
  local field="$1" pkg="$2"
  _get_pkg_info "$pkg" \
    | awk -v f="$field" '
        index($0, f ": ") == 1 {
          line = substr($0, length(f) + 3)
          n = split(line, deps, ", ")
          for (i = 1; i <= n; i++) {
            sub(/ \(.*\)/, "", deps[i])
            sub(/ \|.*$/, "", deps[i])
            gsub(/^ +| +$/, "", deps[i])
            if (deps[i] != "") print deps[i]
          }
          exit
        }
      '
}

_preview_extract_file_entries() {
  local limit="${1:-30}"
  head -"$limit" | awk '{
    if      ($0 ~ /\/$/)                         kind = "dir"
    else if ($0 ~ /\.(sh|zsh|bash|py|rb|pl)$/)   kind = "script"
    else if ($0 ~ /\.(so|a)$/)                   kind = "lib"
    else                                         kind = "file"
    printf "%s\t%s\n", kind, $0
  }'
}

_preview_extract_activity() {
  local pkg="$1"
  local log_file="${2:-$ACTIVITY_LOG}"
  [[ -r "$log_file" ]] || return 0
  awk -v p="$pkg" '{
    for (i = 4; i <= NF; i++) {
      if ($i == p) { print; break }
    }
  }' "$log_file" | tail -5
}

_preview_fetch_changelog() {
  local uri="$1"
  curl -s --proto '=http,https' --max-time 5 "$uri" 2>/dev/null | head -30
}

# ================================================================
#  PREVIEW RENDERER (deep dual-mode: markdown | ansi)
# ================================================================
_preview_render_mode() {
  case "${PKG_BROWSER_RENDER_MODE:-auto}" in
    markdown|ansi)
      printf '%s\n' "$PKG_BROWSER_RENDER_MODE"
      ;;
    *)
      if (( USE_GLOW )); then
        printf 'markdown\n'
      else
        printf 'ansi\n'
      fi
      ;;
  esac
}

_preview_render_header() {
  local pkg="$1" tab="$2"
  local icon_info; icon_info=$(_pkg_icon "$pkg")
  local icon="${icon_info%% *}"
  local icon_color="${icon_info#* }"

  if [[ "$(_preview_render_mode)" == "markdown" ]]; then
    local t_info="Info" t_deps="Deps" t_files="Files" t_log="Log"
    case "$tab" in
      info)  t_info="**[Info]**" ;;
      deps)  t_deps="**[Deps]**" ;;
      files) t_files="**[Files]**" ;;
      log)   t_log="**[Log]**" ;;
    esac
    printf '| %s | %s | %s | %s |  *Package:* %s `%s` |\n' \
      "$t_info" "$t_deps" "$t_files" "$t_log" "$icon" "$pkg"
    printf '| :---: | :---: | :---: | :---: | :--- |\n'
  else
    local sep; sep=$(awk 'BEGIN{for(i=0;i<56;i++) printf "\xe2\x94\x80"; print ""}')
    local t_info="  Info " t_deps="  Deps " t_files=" Files " t_log="  Log  "
    case "$tab" in
      info)  t_info=">[Info]<" ;;
      deps)  t_deps=">[Deps]<" ;;
      files) t_files=">[Files]<" ;;
      log)   t_log=">[Log  ]<" ;;
    esac
    echo "$sep"
    printf '  %s  %s  %s  %s    \033[1mpackage:\033[0m %b%s \033[1;36m%s\033[0m\n' \
      "$t_info" "$t_deps" "$t_files" "$t_log" "$icon_color" "$icon" "$pkg"
    echo "$sep"
  fi
}

_preview_render_status() {
  local inst="$1" is_inst="$2"
  local status_str status_clr status_icon
  if (( is_inst )); then
    local ver; ver=$(echo "$inst" | awk '{print $NF}')
    status_str="installed ($ver)"
    status_clr=$'\033[32m'
    status_icon="🟢"
  else
    status_str="not installed"
    status_clr=$'\033[31m'
    status_icon="🔴"
  fi

  if [[ "$(_preview_render_mode)" == "markdown" ]]; then
    printf '\n### Status: %s %s\n\n' "$status_icon" "$status_str"
  else
    printf '  \033[1;33m%-18s\033[0m  %s%s %s\033[0m\n\n' \
      "status:" "$status_clr" "$status_icon" "$status_str"
  fi
}

_preview_render_fields() {
  local mode; mode=$(_preview_render_mode)
  awk -F'\t' -v mode="$mode" '
    $1 == "FIELD" {
      if (mode == "markdown") {
        printf "**%s:** %s  \n", $2, $3
      } else {
        printf "  \033[1;33m%-18s\033[0m  \033[36m%s\033[0m\n", $2":", $3
      }
      next
    }
    $1 == "DESC_BLANK" {
      if (mode == "markdown") print "\n"
      else print ""
      next
    }
    $1 == "DESC" {
      if (mode == "markdown") printf "> %s  \n", $3
      else printf "    \033[37m%s\033[0m\n", $3
      next
    }
  '
}

_preview_render_size_bar() {
  local kb="$1"
  local parts; parts=$(_preview_extract_size_bar_parts "$kb")
  local bar pct clr
  IFS=$'\t' read -r bar pct clr <<< "$parts"
  if [[ "$(_preview_render_mode)" == "markdown" ]]; then
    printf '%s %d%%' "$bar" "$pct"
  else
    printf '\033[%sm%s\033[0m %d%%' "$clr" "$bar" "$pct"
  fi
}

_preview_render_size_row() {
  local kb="$1"
  [[ -z "$kb" || "$kb" == "0" ]] && return 0
  if [[ "$(_preview_render_mode)" == "markdown" ]]; then
    printf '**%-18s**  ' "Size bar:"
  else
    printf '  \033[1;33m%-18s\033[0m  ' "Size bar:"
  fi
  _preview_render_size_bar "$kb"
  printf '\n'
}

_preview_render_list_section() {
  local title="$1" title_clr="$2" item_clr="$3" items="$4" empty_label="${5:-none}"
  local mode; mode=$(_preview_render_mode)

  if [[ "$mode" == "markdown" ]]; then
    printf '### %s\n' "$title"
    if [[ -z "$items" ]]; then
      [[ "$empty_label" != "omit" ]] && printf '  *(%s)*\n' "$empty_label"
      return 0
    fi
    local lines=("${(@f)items}")
    local n=${#lines[@]} i conn
    for (( i=1; i<=n; i++ )); do
      (( i == n )) && conn="└──" || conn="├──"
      printf '  * %s %s\n' "$conn" "${lines[$i]}"
    done
  else
    printf '  \033[1;%sm%s:\033[0m\n' "$title_clr" "$title"
    if [[ -z "$items" ]]; then
      [[ "$empty_label" != "omit" ]] && printf '  \033[2m(%s)\033[0m\n' "$empty_label"
      return 0
    fi
    local lines=("${(@f)items}")
    local n=${#lines[@]} i conn
    for (( i=1; i<=n; i++ )); do
      (( i == n )) && conn="  └── " || conn="  ├── "
      printf '\033[33m%s\033[%sm%s\033[0m\n' "$conn" "$item_clr" "${lines[$i]}"
    done
  fi
}

_preview_render_files() {
  local total="$1" classified="$2"
  local mode; mode=$(_preview_render_mode)

  if [[ "$mode" == "markdown" ]]; then
    printf '### Files (%d files)\n\n' "$total"
    printf '%s\n' "$classified" | awk -F'\t' '
      $1 == "dir"    { printf "  * **%s**\n", $2; next }
      $1 == "script" { printf "  * `%s`\n",   $2; next }
      $1 == "lib"    { printf "  * *%s*\n",   $2; next }
      $2 != ""       { printf "  * %s\n",     $2 }
    '
    (( total > 30 )) && printf '\n  *... (+%d more)*\n' $(( total - 30 ))
  else
    printf '  \033[1;33m%-18s\033[0m  \033[36m(%d files)\033[0m\n\n' "Files:" "$total"
    printf '%s\n' "$classified" | awk -F'\t' '
      $1 == "dir"    { printf "  \033[34m%s\033[0m\n", $2; next }
      $1 == "script" { printf "  \033[32m%s\033[0m\n", $2; next }
      $1 == "lib"    { printf "  \033[35m%s\033[0m\n", $2; next }
      $2 != ""       { printf "  \033[37m%s\033[0m\n", $2 }
    '
    (( total > 30 )) && printf '  \033[2m... (+%d more)\033[0m\n' $(( total - 30 ))
  fi
}

_preview_render_notice() {
  local text="$1" tone="${2:-muted}"
  if [[ "$(_preview_render_mode)" == "markdown" ]]; then
    printf '\n*(%s)*\n' "$text"
  elif [[ "$tone" == "error" ]]; then
    printf '  \033[31m(%s)\033[0m\n' "$text"
  else
    printf '  \033[2m(%s)\033[0m\n' "$text"
  fi
}

_preview_render_code_block() {
  local title="$1" content="$2" empty_text="$3"
  if [[ "$(_preview_render_mode)" == "markdown" ]]; then
    printf '### %s\n\n' "$title"
    if [[ -n "$content" ]]; then
      printf '```text\n%s\n```\n' "$content"
    else
      printf '*(%s)*\n' "$empty_text"
    fi
  else
    printf '  \033[1;33m%s:\033[0m\n' "$title"
    if [[ -n "$content" ]]; then
      printf '%s\n' "$content" | awk '{printf "  \033[37m%s\033[0m\n", $0}'
    else
      printf '  \033[2m(%s)\033[0m\n' "$empty_text"
    fi
  fi
}

# ================================================================
#  5. TAB-BASED PREVIEWS
# ================================================================
_next_tab() {
  local cur; cur=$(_state_get_tab)
  case "$cur" in
    info)  _state_set_tab "deps"  ;;
    deps)  _state_set_tab "files" ;;
    files) _state_set_tab "log"   ;;
    *)     _state_set_tab "info"  ;;
  esac
}

_preview_tab_info() {
  local pkg="$1"
  local lines; lines=$(tput lines 2>/dev/null || echo 24)
  if [[ "$(_preview_render_mode)" == "ansi" ]] && (( lines >= 28 )); then
    _pkg_ascii_art "$pkg"
    echo ""
  fi
  _get_pkg_info "$pkg" | _preview_extract_fields | _preview_render_fields
  echo ""
  local kb; kb=$(_preview_extract_size_kb "$pkg")
  _preview_render_size_row "$kb"
}

_preview_tab_deps() {
  local pkg="$1"
  local deps recs rdeps
  deps=$(_preview_extract_dep_list "Depends" "$pkg")
  recs=$(_preview_extract_dep_list "Recommends" "$pkg")
  rdeps=$(_pkg_backend_rdepends "$pkg")

  _preview_render_list_section "Depends" "33" "36" "$deps" "none"
  echo ""
  _preview_render_list_section "Recommends" "35" "35" "$recs" "none"
  if [[ -n "$rdeps" ]]; then
    echo ""
    _preview_render_list_section "Needed-by" "36" "37" "$rdeps" "omit"
  fi
}

_preview_tab_files() {
  local pkg="$1" is_inst="$2"
  if (( is_inst )); then
    local flist total classified
    flist=$(_pkg_backend_list_files "$pkg")
    if [[ -n "$flist" ]]; then
      total=$(printf '%s\n' "$flist" | wc -l | tr -d ' ')
      classified=$(printf '%s\n' "$flist" | _preview_extract_file_entries 30)
    else
      total=0
      classified=""
    fi
    _preview_render_files "$total" "$classified"
  else
    _preview_render_notice "package not installed – no file list" "error"
  fi
}

_preview_tab_log() {
  local pkg="$1"
  if _pkg_backend_supports_changelog && command -v curl &>/dev/null; then
    local uri; uri=$(_pkg_backend_changelog_uri "$pkg")
    if [[ -n "$uri" && "$uri" != "null" ]]; then
      local cl; cl=$(_preview_fetch_changelog "$uri")
      _preview_render_code_block "Changelog (Live)" "$cl" "Empty changelog"
    else
      _preview_render_notice "changelog URI unavailable" "muted"
    fi
  else
    _preview_render_notice "changelog fetch not available on this platform" "muted"
  fi
  echo ""
  local act_matches; act_matches=$(_preview_extract_activity "$pkg")
  _preview_render_code_block "Local Activity" "$act_matches" "no recorded activity"
}

_pkg_preview() {
  local pkg="$1"
  [[ -z "$pkg" ]] && return
  pkg="${pkg// /}"; pkg="${pkg%% *}"
  [[ -z "$pkg" ]] && return
  _pkg_backend_validate_name "$pkg" || return

  local tab; tab=$(_state_get_tab)
  local inst; inst=$(_pkg_backend_status "$pkg")
  local is_inst=0
  echo "$inst" | grep -q '^install ok' && is_inst=1

  local mode; mode=$(_preview_render_mode)
  {
    _preview_render_header "$pkg" "$tab"
    _preview_render_status "$inst" "$is_inst"
    case "$tab" in
      info)  _preview_tab_info  "$pkg"             ;;
      deps)  _preview_tab_deps  "$pkg"             ;;
      files) _preview_tab_files "$pkg" "$is_inst"  ;;
      log)   _preview_tab_log   "$pkg"             ;;
    esac
  } | if [[ "$mode" == "markdown" && -n "${GLOW_CMD:-}" ]]; then
    "$GLOW_CMD" -s dark -
  elif [[ "$mode" == "ansi" ]] && (( USE_BAT )); then
    "$BAT_CMD" --color=always --style=plain --language=yaml
  else
    cat
  fi
}


# ================================================================
#  BUILD LIST
# ================================================================
_build_list() {
  local mode="${1:-all}"
  awk -v mode="$mode" '
    NR == FNR { inst[$1] = 1; next }
    {
      is_inst = ($1 in inst)
      if (mode == "installed" && !is_inst) next
      if (mode == "available" && is_inst)  next
      desc = $0
      sub(/^[^[:space:]]+[[:space:]]+/, "", desc)
      marker = is_inst ? "✔" : "✘"
      printf "%s %-33s  %s\n", marker, $1, desc
    }
  ' "$CACHE_INST" "$CACHE_ALL"
}

# ================================================================
#  ACTION (install / remove)
# ================================================================
_do_action() {
  local -a pkgs=("$@")
  [[ ${#pkgs} -eq 0 ]] && return
  local -a to_install=() to_remove=()
  for raw in "${pkgs[@]}"; do
    local p; p=$(echo "$raw" | awk '{print $2}')
    _pkg_backend_validate_name "$p" || continue
    if grep -qxF "$p" "$CACHE_INST"; then
      to_remove+=("$p")
    else
      to_install+=("$p")
    fi
  done

  [[ ${#to_install} -eq 0 && ${#to_remove} -eq 0 ]] && return

  print -P "\n${C_TITLE}=== Package Action Summary ===${C_RST}"
  [[ ${#to_install} -gt 0 ]] && print -P "${C_OK}  • Install (${#to_install}):${C_RST} ${to_install[*]}"
  [[ ${#to_remove} -gt 0 ]]  && print -P "${C_WARN}  • Remove  (${#to_remove}):${C_RST} ${to_remove[*]}"
  print -n "\nProceed with changes? [Y/n] "; read -r ans
  if [[ "$ans" =~ ^[Nn]$ ]]; then
    print -P "${C_WARN}[!] Action cancelled by user.${C_RST}"
    return
  fi

  if [[ ${#to_install} -gt 0 ]]; then
    print -P "\n${C_OK}[+] Installing: ${to_install[*]}${C_RST}"
    _log_activity "install" "${to_install[*]}"
    local inst_err=0
    _pkg_backend_install "${to_install[@]}" || inst_err=$?
    if [[ $inst_err -eq 0 ]]; then
      print -P "${C_OK}[✔] Installation completed successfully.${C_RST}"
    else
      print -P "${C_ERR}[✘] Installation finished with errors (code ${inst_err}).${C_RST}"
    fi
  fi

  if [[ ${#to_remove} -gt 0 ]]; then
    print -P "\n${C_WARN}[-] Removing: ${to_remove[*]}${C_RST}"
    _log_activity "remove" "${to_remove[*]}"
    local rem_err=0
    _pkg_backend_remove "${to_remove[@]}" || rem_err=$?
    if [[ $rem_err -eq 0 ]]; then
      print -P "${C_OK}[✔] Removal completed successfully.${C_RST}"
    else
      print -P "${C_ERR}[✘] Removal finished with errors (code ${rem_err}).${C_RST}"
    fi
  fi

  _state_invalidate_all
}

# ================================================================
#  FILE SEARCH
# ================================================================
_file_cache_stale() {
  _state_is_stale "$CACHE_FILES" 3600 "$CACHE_FILES_TS"
}

_file_search() {
  local script_path="$1"
  if _file_cache_stale; then
    _spinner_start "Building file index"
    _pkg_backend_index_files | _state_write_atomic "$CACHE_FILES"
    date +%s | _state_write_atomic "$CACHE_FILES_TS"
    _spinner_stop
    print -P "${C_OK}[ok] File index ($(wc -l < "$CACHE_FILES") files)${C_RST}"
  fi
  _log_activity "search" "(file index)"
  local preview_cmd
  preview_cmd="pkg=\$(echo {-1}|tr -d '()'); $(_fzf_runner_callback "$script_path" '_pkg_preview "$2"' '"$pkg"')"
  local selected
  selected=$(
    awk -F'\t' '{printf "%-55s  (%s)\n",$1,$2}' "$CACHE_FILES" \
    | _fzf_runner_exec \
        --ansi --prompt=" 󰍉 [file search] > " \
        --header="  Path/filename fragment  [ESC] back  [ENTER] open pkg" \
        --preview="$preview_cmd" \
        --preview-window="down:40%:wrap"
  )
  [[ -n "$selected" ]] && echo "$selected" | awk '{gsub(/[()]/,"");print $NF}'
}

# ================================================================
#  FZF RUNNER & SUBSHELL DISPATCH
#  Deep module owning fzf capability probing, shared picker flags,
#  safe subshell callback quoting, and keybinding-to-intent decoding.
# ================================================================
_FZF_SUPPORTS_BORDER_LABEL=""
_FZF_RUNNER_OUT=""
_FZF_RUNNER_EXIT=0
_FZF_RUNNER_INTENT=""

_fzf_runner_cmd() {
  printf '%s\n' "${PKG_BROWSER_FZF_CMD:-fzf}"
}

_fzf_runner_probe_capabilities() {
  [[ -n "$_FZF_SUPPORTS_BORDER_LABEL" ]] && return 0
  local fzf_bin; fzf_bin=$(_fzf_runner_cmd)
  if "$fzf_bin" --border-label="" --version &>/dev/null 2>&1; then
    _FZF_SUPPORTS_BORDER_LABEL=1
  else
    _FZF_SUPPORTS_BORDER_LABEL=0
  fi
}

_fzf_runner_callback() {
  local script_path="$1" snippet="$2"
  shift 2
  local cmd="zsh -c 'source \"\$1\"; ${snippet}' -- ${(q)script_path}"
  local arg
  for arg in "$@"; do
    cmd+=" ${arg}"
  done
  printf '%s\n' "$cmd"
}

_fzf_runner_preview_pos() {
  local cols="${1:-80}"
  if (( cols < 120 )); then
    printf 'down:45%%:wrap\n'
  else
    printf 'right:48%%:wrap\n'
  fi
}

_fzf_runner_next_mode() {
  case "${1:-all}" in
    all)       printf 'installed\n' ;;
    installed) printf 'available\n' ;;
    *)         printf 'all\n'       ;;
  esac
}

_fzf_runner_exec() {
  local fzf_bin; fzf_bin=$(_fzf_runner_cmd)
  "$fzf_bin" \
    --bind="esc:abort" \
    --color="$FZF_COLORS" \
    --pointer="❯" \
    --border=double \
    "$@"
}

_fzf_runner_decode_intent() {
  local flag_dir="$1" fzf_exit="$2" fzf_out="$3"
  local intent="act"
  if [[ -f "$flag_dir/toggle" ]]; then
    intent="toggle_filter"
  elif [[ -f "$flag_dir/filesearch" ]]; then
    intent="file_search"
  elif [[ -f "$flag_dir/theme" ]]; then
    intent="select_theme"
  elif (( fzf_exit != 0 )) || [[ -z "$fzf_out" ]]; then
    intent="quit"
  fi
  rm -f "$flag_dir/toggle" "$flag_dir/filesearch" "$flag_dir/theme"
  printf '%s\n' "$intent"
}

_fzf_header() {
  local mode="$1"
  local tab; tab=$(_state_get_tab)
  printf '  [TAB] select  [ENTER] install/remove  [CTRL-R] refresh  [CTRL-S] files  [CTRL-Y] theme\n'
  printf '  [CTRL-F] filter: %-12s [CTRL-T] preview tab: %-8s [ESC] quit\n' \
    "$mode" "$tab"
}

_fzf_runner_pick_packages() {
  local script_path="$1" mode="$2" last_query="$3" flag_dir="$4" tmplist="$5"
  local cols; cols=$(tput cols 2>/dev/null || echo 80)
  local preview_pos; preview_pos=$(_fzf_runner_preview_pos "$cols")
  local preview_cmd; preview_cmd=$(_fzf_runner_callback "$script_path" '_pkg_preview "$2"' '{2}')
  local reload_cmd; reload_cmd=$(_fzf_runner_callback "$script_path" '_state_invalidate_catalog && _ensure_cache >/dev/null && _build_list "$2"' "${(q)mode}")
  local next_tab_cmd; next_tab_cmd=$(_fzf_runner_callback "$script_path" '_next_tab')

  local toggle_flag="$flag_dir/toggle"
  local filesearch_flag="$flag_dir/filesearch"
  local theme_flag="$flag_dir/theme"
  rm -f "$toggle_flag" "$filesearch_flag" "$theme_flag"

  _fzf_runner_probe_capabilities
  local -a border_label=()
  if (( _FZF_SUPPORTS_BORDER_LABEL )); then
    border_label=(--border-label=" 󰏖 pkg-browser [$CURRENT_THEME] " --border-label-pos=3)
  fi

  _FZF_RUNNER_OUT=$(
    _fzf_runner_exec \
      --ansi --multi \
      --query="$last_query" \
      --prompt=" 󰍉 [search] > " \
      --header="$(_fzf_header "$mode")" \
      --preview="$preview_cmd" \
      --preview-window="$preview_pos" \
      --bind="tab:toggle+down" \
      --bind="ctrl-r:reload(${reload_cmd})" \
      --bind="ctrl-f:execute-silent(touch ${(q)toggle_flag})+abort" \
      --bind="ctrl-s:execute-silent(touch ${(q)filesearch_flag})+abort" \
      --bind="ctrl-y:execute-silent(touch ${(q)theme_flag})+abort" \
      --bind="ctrl-t:execute-silent(${next_tab_cmd})+refresh-preview" \
      --marker="󰄬" \
      --margin=1,2 \
      --info=inline-right \
      "${border_label[@]}" \
      < "$tmplist"
  )
  _FZF_RUNNER_EXIT=$?
  _FZF_RUNNER_INTENT=$(_fzf_runner_decode_intent "$flag_dir" "$_FZF_RUNNER_EXIT" "$_FZF_RUNNER_OUT")
}

# ================================================================
#  4. MAIN LOOP (THIN INTENT DISPATCH)
# ================================================================
main() {
  local fzf_bin; fzf_bin=$(_fzf_runner_cmd)
  if ! command -v "$fzf_bin" &>/dev/null; then
    local install_hint; install_hint=$(_pkg_backend_fzf_install_hint)
    print -P "${C_ERR}Error: fzf required. Run: ${install_hint}${C_RST}"
    exit 1
  fi

  _CLEANUP_TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/pkg-browser.XXXXXX" 2>/dev/null || mktemp -d)
  trap '_cleanup' EXIT INT TERM

  _state_init
  _load_theme "$(_saved_theme)"
  [[ ! -f "$TAB_FILE" ]] && _state_set_tab "info"
  _ensure_cache
  _dashboard

  local mode="all"
  local last_query=""
  local script_path="${(%):-%x}"

  while true; do
    local tmplist="$_CLEANUP_TMP_DIR/tmplist"
    _build_list "$mode" > "$tmplist"

    _fzf_runner_pick_packages "$script_path" "$mode" "$last_query" "$_CLEANUP_TMP_DIR" "$tmplist"
    rm -f "$tmplist"

    case "$_FZF_RUNNER_INTENT" in
      toggle_filter)
        mode=$(_fzf_runner_next_mode "$mode")
        ;;
      file_search)
        local found_pkg; found_pkg=$(_file_search "$script_path")
        if [[ -n "$found_pkg" ]]; then
          last_query="$found_pkg"
          mode="all"
        fi
        ;;
      select_theme)
        _theme_selector
        ;;
      act)
        local -a selected=()
        local line
        while IFS= read -r line; do [[ -n "$line" ]] && selected+=("$line"); done <<< "$_FZF_RUNNER_OUT"
        _do_action "${selected[@]}"
        print -P "\n${C_TITLE}Press ENTER to continue...${C_RST}"
        read -r
        ;;
      quit)
        break
        ;;
    esac
  done

  _cleanup
  print -P "${C_OK}Bye! 󰗠${C_RST}"
}

# ── Entry point ──────────────────────────────────────────────────
if [[ "$ZSH_EVAL_CONTEXT" != *:file* ]]; then
  main "$@"
fi