# shellcheck shell=bash

# Contribute to the global end-of-run summary (if available).
# Contract: modules should add a short, actionable summary of what was flagged and what failed.
_leftovers_summary_emit() {
  # summary_add is defined in lib/utils.sh and used by mc-leaner.sh to print a global summary.
  if ! command -v summary_add >/dev/null 2>&1; then
    return 0
  fi

  local flagged_count="${LEFTOVERS_FLAGGED_COUNT:-0}"
  local move_failures_count="${#LEFTOVERS_MOVE_FAILURES[@]}"

  summary_add "leftovers" "flagged=${flagged_count} move_failures=${move_failures_count}"
}

# Treat Apple/system-owned containers as protected. Users should not relocate these.
_leftovers_is_protected_owner() {
  local owner="$1"
  case "$owner" in
    com.apple.*|group.com.apple.*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# Coerce a value to an integer (digits only). Empty becomes 0.
_leftovers_to_int() {
  local v="$1"
  v="${v//[^0-9]/}"
  [[ -n "$v" ]] && echo "$v" || echo "0"
}

# Best-effort repo root discovery (works whether sourced or executed).
_leftovers_repo_root() {
  local here
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # modules/leftovers/ -> repo root
  (cd "${here}/../.." 2>/dev/null && pwd)
}

_leftovers_expand_path() {
  # Purpose: Expand a limited set of tokens in a path string.
  # Safety: avoid `eval` so allowlist parsing cannot execute arbitrary code.
  # Supported expansions:
  # - Leading `~`
  # - `$HOME`
  # - `${HOME}`
  local raw="$1"

  # Leading ~
  raw="${raw/#\~/$HOME}"

  # $HOME and ${HOME} anywhere in the string
  raw="${raw//\$HOME/$HOME}"
  raw="${raw//\$\{HOME\}/$HOME}"

  printf '%s' "$raw"
}

# Purpose: Confirm a move in a safe, dependency-tolerant way.
# Safety: No silent approvals; cancellation defaults to "No".
_leftovers_confirm_move() {
  local p="$1"

  # Prefer the shared confirmation helper when available.
  if command -v ask_yes_no >/dev/null 2>&1; then
    ask_yes_no $'Move this folder to backup?\n\n'"${p}"
    return $?
  fi

  # Fallback: terminal prompt.
  local ans=""
  local prompt_out="/dev/stderr"
  local prompt_in="/dev/stdin"
  if [[ -w /dev/tty ]]; then
    prompt_out="/dev/tty"
  fi
  if [[ -r /dev/tty ]]; then
    prompt_in="/dev/tty"
  fi
  printf "\n" > "$prompt_out"
  printf "Move this folder to backup?\n" > "$prompt_out"
  printf "  %s\n" "${p}" > "$prompt_out"
  printf "Type 'yes' to confirm: " > "$prompt_out"
  read -r ans < "$prompt_in"
  [[ "$ans" == "yes" ]]
}

# ----------------------------
# Relocation Helpers
# ----------------------------

# Provide a targeted hint when macOS blocks moves from sandboxed locations.
_leftovers_move_hint() {
  local src="$1"

  # Sandbox / privacy-protected locations can trigger "Operation not permitted" even for user-owned data.
  case "$src" in
    "$HOME/Library/Containers/"*|"$HOME/Library/Group Containers/"*)
      echo "If this keeps failing: quit the related app, then grant Full Disk Access to your terminal (System Settings → Privacy & Security → Full Disk Access)."
      ;;
    *)
      echo ""
      ;;
  esac
}

# Move using the shared move contract from lib/fs.sh (move_attempt).
_leftovers_move_to_backup() {
  local src="$1"
  local backup_dir="$2"

  # SAFETY: this module must be run via mc-leaner.sh which sources lib/fs.sh.
  if ! command -v move_attempt >/dev/null 2>&1; then
    log "Leftovers: cannot move (move_attempt not available). Run via mc-leaner.sh, not the module directly."
    LEFTOVERS_MOVE_FAILURES+=("${src} | failed: move_attempt not available")
    return 1
  fi

  move_attempt "$src" "$backup_dir"

  case "${MOVE_LAST_STATUS:-failed}" in
    moved)
      # Defensive: some implementations accidentally surface stderr as a "dest" string.
      # Treat obvious mv error text as a failure.
      if grep -Eqi 'permission denied|operation not permitted|mv:' <<< "${MOVE_LAST_DEST:-}"; then
        local hint
        hint="$(_leftovers_move_hint "$src")"

        log "Leftovers: move failed (permission): ${MOVE_LAST_DEST}"
        [[ -n "$hint" ]] && log "Leftovers: hint: ${hint}"

        if [[ -n "$hint" ]]; then
          LEFTOVERS_MOVE_FAILURES+=("${src} | failed(permission): ${MOVE_LAST_DEST} | hint: ${hint}")
        else
          LEFTOVERS_MOVE_FAILURES+=("${src} | failed(permission): ${MOVE_LAST_DEST}")
        fi
        return 1
      fi

      log "Moved ${src} to backup: ${MOVE_LAST_DEST}"
      return 0
      ;;
    skipped)
      log "Leftovers: move skipped: ${MOVE_LAST_MESSAGE:-unknown reason}"
      LEFTOVERS_MOVE_FAILURES+=("${src} | skipped: ${MOVE_LAST_MESSAGE:-unknown reason}")
      return 1
      ;;
    failed|*)
      local hint
      hint="$(_leftovers_move_hint "$src")"

      # Special-case: macOS privacy controls (TCC) often block moves from ~/Library/Containers and ~/Library/Group Containers.
      # When this is the likely cause, emit a short, actionable hint right under the failure.
      local lower_msg
      lower_msg="${MOVE_LAST_MESSAGE:-}"
      lower_msg="$(echo "$lower_msg" | tr '[:upper:]' '[:lower:]' 2>/dev/null || echo "${MOVE_LAST_MESSAGE:-}")"

      log "Leftovers: move failed (${MOVE_LAST_CODE:-unknown}): ${MOVE_LAST_MESSAGE:-unknown error}"

      if grep -Eq "operation not permitted|permission denied" <<< "$lower_msg"; then
        log "Leftovers: hint: likely blocked by macOS privacy controls. Quit the related app, then grant Full Disk Access to your terminal (and VS Code if you use its integrated terminal), then retry."
      else
        [[ -n "$hint" && "${MOVE_LAST_CODE:-}" == "permission" ]] && log "Leftovers: hint: ${hint}"
      fi

      if grep -Eq "operation not permitted|permission denied" <<< "$lower_msg"; then
        LEFTOVERS_MOVE_FAILURES+=("${src} | failed(permission): ${MOVE_LAST_MESSAGE:-unknown error} | hint: Quit the related app, grant Full Disk Access to your terminal (and VS Code if used), then retry")
      else
        if [[ -n "$hint" && "${MOVE_LAST_CODE:-}" == "permission" ]]; then
          LEFTOVERS_MOVE_FAILURES+=("${src} | failed(permission): ${MOVE_LAST_MESSAGE:-unknown error} | hint: ${hint}")
        else
          LEFTOVERS_MOVE_FAILURES+=("${src} | failed(${MOVE_LAST_CODE:-unknown}): ${MOVE_LAST_MESSAGE:-unknown error}")
        fi
      fi
      return 1
      ;;
  esac
}


_leftovers_strip_team_prefix() {
  # Some group/container folders include an Apple Team ID prefix, e.g. UBF8T346G9.com.microsoft.teams
  # If present, strip "<TEAMID>." so we can match installed bundle IDs.
  local s="$1"
  if grep -Eq '^[A-Z0-9]{10}\.' <<< "$s"; then
    echo "${s#*.}"
  else
    echo "$s"
  fi
}

_leftovers_matches_installed() {
  # Returns 0 (true) when the owner/folder name can be linked to an installed app.
  # Uses inventory-derived keys (bundle ids + normalized app name keys) for exact matching.
  # This is intentionally conservative: exact key matches only.
  local raw="$1"
  local installed_index_keys_file="$2"

  [[ -f "$installed_index_keys_file" ]] || return 1

  # Reset explain-mode tracing vars at start.
  LEFTOVERS_INSTALLED_MATCH_KEY=""
  LEFTOVERS_INSTALLED_MATCH_METHOD=""

  local s
  s="$(_leftovers_strip_team_prefix "$raw")"

  # Candidate keys:
  # - full bundle-like id (as-is)
  # - strip group. prefix
  # - full normalized (alnum lower)
  # - last segment normalized (e.g. Telegram)
  # - previous segment normalized (e.g. WhatsApp in net.whatsapp.WhatsApp.shared)
  local cand

  # 1) Direct id match
  if [[ -n "$s" ]] && grep -qFx -- "$s" "$installed_index_keys_file" 2>/dev/null; then
    LEFTOVERS_INSTALLED_MATCH_KEY="$s"
    LEFTOVERS_INSTALLED_MATCH_METHOD="bundle-id"
    return 0
  fi

  # 2) Strip group. prefix and try direct
  if [[ "$s" == group.* ]]; then
    local remainder
    remainder="${s#group.}"
    if [[ -n "$remainder" ]] && grep -qFx -- "$remainder" "$installed_index_keys_file" 2>/dev/null; then
      LEFTOVERS_INSTALLED_MATCH_KEY="$remainder"
      LEFTOVERS_INSTALLED_MATCH_METHOD="bundle-id (group.)"
      return 0
    fi
    s="$remainder"
  fi

  # 3) Normalized full key
  cand="$(echo "$s" | tr -cd '[:alnum:]' | tr '[:upper:]' '[:lower:]' 2>/dev/null || echo "$s")"
  if [[ -n "$cand" ]] && grep -qFx -- "$cand" "$installed_index_keys_file" 2>/dev/null; then
    LEFTOVERS_INSTALLED_MATCH_KEY="$cand"
    LEFTOVERS_INSTALLED_MATCH_METHOD="normalized(full)"
    return 0
  fi

  # 4) Last segment normalized
  local last_seg
  last_seg="${s##*.}"
  last_seg="$(echo "$last_seg" | tr -cd '[:alnum:]' | tr '[:upper:]' '[:lower:]' 2>/dev/null || echo "$last_seg")"
  if [[ -n "$last_seg" ]] && grep -qFx -- "$last_seg" "$installed_index_keys_file" 2>/dev/null; then
    LEFTOVERS_INSTALLED_MATCH_KEY="$last_seg"
    LEFTOVERS_INSTALLED_MATCH_METHOD="normalized(last)"
    return 0
  fi

  # 5) Previous segment normalized
  local prev_seg
  prev_seg=""
  if grep -q '\.' <<< "$s"; then
    prev_seg="${s%.*}"
    prev_seg="${prev_seg##*.}"
    prev_seg="$(echo "$prev_seg" | tr -cd '[:alnum:]' | tr '[:upper:]' '[:lower:]' 2>/dev/null || echo "$prev_seg")"
    if [[ -n "$prev_seg" ]] && grep -qFx -- "$prev_seg" "$installed_index_keys_file" 2>/dev/null; then
      LEFTOVERS_INSTALLED_MATCH_KEY="$prev_seg"
      LEFTOVERS_INSTALLED_MATCH_METHOD="normalized(prev)"
      return 0
    fi
  fi

  return 1
}

_leftovers_looks_like_bundle_id() {
  # Conservative patterns.
  # 1) Standard bundle id: at least 2 dots, only [A-Za-z0-9._-]
  #    Examples: com.google.Chrome, net.whatsapp.WhatsApp, org.mozilla.firefox
  # 2) TeamID-prefixed container id: <TEAMID>.<token> (common in Group Containers)
  #    Examples: BQR82RBBHL.slack, UBF8T346G9.com.microsoft.teams
  #
  # Safety note: this only makes an entry *eligible* for leftover consideration.
  # We still run installed-match checks and size thresholds before flagging.
  local s="$1"

  # Standard bundle id (>= 2 dots)
  if grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*\.[A-Za-z0-9._-]*\.[A-Za-z0-9._-]+$' <<< "$s"; then
    return 0
  fi

  # TeamID-prefixed (exactly one TeamID prefix; remainder must be non-empty token)
  # Allow one or more dots in the remainder.
  if grep -Eq '^[A-Z0-9]{10}\.[A-Za-z0-9][A-Za-z0-9._-]*$' <<< "$s"; then
    return 0
  fi

  return 1
}

_dir_mb() {
  # Purpose: return directory size in MB (integer)
  # Notes: macOS du supports -sk (KiB)
  local p="$1"
  local kb
  kb=$(du -sk "$p" 2>/dev/null | awk '{print $1}' || echo "0")
  echo $((kb / 1024))
}

_path_mtime_human() {
  # Purpose: best-effort mtime in local time
  local p="$1"
  local epoch
  epoch=$(stat -f "%m" "$p" 2>/dev/null || echo "")
  if [[ -z "$epoch" ]]; then
    echo "unknown"
  else
    date -r "$epoch" "+%Y-%m-%d %H:%M:%S" 2>/dev/null || echo "unknown"
  fi
}
