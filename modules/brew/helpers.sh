# shellcheck shell=bash

# ----------------------------
# Helpers
# ----------------------------

_brew_tmpfile() {
  # Purpose: Create a temp file path for this module only.
  # Safety: Creates an empty temp file.
  local p
  p="$(tmpfile_new "mc-leaner.brew")"
  [[ -n "${p:-}" ]] || return 1

  # Register for cleanup (safe under set -u)
  BREW_TMPFILES+=("${p}")

  printf '%s' "${p}"
}

_brew_array_len() {
  # Purpose: safe array length under `set -u` (returns 0 if unset)
  # Inputs: variable name
  local name="$1"

  # Harden: only accept a valid shell identifier before any eval. Inputs are
  # internal today, but this guards against future callers passing untrusted text.
  if [[ ! "${name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    printf '0\n'
    return 0
  fi

  # `declare -a foo` (without assignment) makes `declare -p foo` succeed even though
  # expanding `${foo[@]}` still errors under `set -u`. So we must check "is set" too.
  if declare -p "$name" >/dev/null 2>&1; then
    if eval '[[ ${'"$name"'[@]+x} ]]'; then
      eval "printf '%s\n' \${#${name}[@]}"
    else
      printf '0\n'
    fi
  else
    printf '0\n'
  fi
}


_brew_exists() {
  # Purpose: check whether Homebrew is installed
  command -v brew >/dev/null 2>&1
}

_brew_prefix() {
  # Purpose: return brew prefix (best-effort)
  # Safety: read-only
  brew --prefix 2>/dev/null || printf ''
}

_brew_kb_to_mb() {
  # Purpose: convert KB to MB (integer)
  # Safety: must be robust if caller passes non-numeric text (e.g., contaminated stdout).
  local kb_raw="${1:-0}"
  local kb="0"
  # Strip whitespace
  kb_raw="$(printf '%s' "${kb_raw}" | tr -d '[:space:]' 2>/dev/null || true)"
  # Accept only digits; fail closed to 0.
  if [[ -n "${kb_raw}" && "${kb_raw}" =~ ^[0-9]+$ ]]; then
    kb="${kb_raw}"
  else
    kb="0"
  fi

  printf '%s\n' $((kb / 1024))
}

_brew_dir_mb() {
  # Purpose: return directory size in MB (integer)
  # Notes: du -sk is stable across macOS
  # Safety: tolerate non-numeric outputs (treat as 0).
  local p="$1"
  local kb="0"
  local du_out=""

  du_out="$(du -sk "$p" 2>/dev/null | awk '{print $1}' 2>/dev/null || true)"
  du_out="$(printf '%s' "${du_out}" | tr -d '[:space:]' 2>/dev/null || true)"

  if [[ -n "${du_out}" && "${du_out}" =~ ^[0-9]+$ ]]; then
    kb="${du_out}"
  else
    kb="0"
  fi

  _brew_kb_to_mb "${kb}"
}


_brew_sorted_unique_lines() {
  # Purpose: normalize text list (sorted unique)
  # Usage: echo "$text" | _brew_sorted_unique_lines
  sort | awk 'NF' | uniq
}

_brew_display_path() {
  # Purpose: display a path without leaking full filesystem paths.
  # Behavior:
  #   - explain=true: show basename only, prefixed with "..." (never full path)
  #   - explain=false: print "redacted"
  local p="${1:-}"
  redact_path_for_log "${p}" "${BREW_EXPLAIN:-false}"
}

_brew_list_formulae() {
  # Purpose: list installed formulae
  # Inventory integration: if inventory already collected brew formulae, reuse it to reduce brew calls.
  # Supported env vars (set by inventory/orchestrator):
  #   - INVENTORY_READY=true
  #   - INVENTORY_BREW_FORMULAE_FILE=/path/to/file (newline-delimited)
  #   - INVENTORY_BREW_FORMULAE (newline-delimited)
  if [[ "${INVENTORY_READY:-false}" == "true" ]]; then
    if [[ -n "${INVENTORY_BREW_FORMULAE_FILE:-}" && -f "${INVENTORY_BREW_FORMULAE_FILE}" ]]; then
      cat "${INVENTORY_BREW_FORMULAE_FILE}" 2>/dev/null || true
      return 0
    fi
    if [[ -n "${INVENTORY_BREW_FORMULAE:-}" ]]; then
      printf "%s\n" "${INVENTORY_BREW_FORMULAE}" | awk 'NF'
      return 0
    fi
  fi

  brew list --formula 2>/dev/null || true
}

_brew_list_casks() {
  # Purpose: list installed casks
  # Inventory integration: if inventory already collected brew casks, reuse it to reduce brew calls.
  # Supported env vars (set by inventory/orchestrator):
  #   - INVENTORY_READY=true
  #   - INVENTORY_BREW_CASKS_FILE=/path/to/file (newline-delimited)
  #   - INVENTORY_BREW_CASKS (newline-delimited)
  if [[ "${INVENTORY_READY:-false}" == "true" ]]; then
    if [[ -n "${INVENTORY_BREW_CASKS_FILE:-}" && -f "${INVENTORY_BREW_CASKS_FILE}" ]]; then
      cat "${INVENTORY_BREW_CASKS_FILE}" 2>/dev/null || true
      return 0
    fi
    if [[ -n "${INVENTORY_BREW_CASKS:-}" ]]; then
      printf "%s\n" "${INVENTORY_BREW_CASKS}" | awk 'NF'
      return 0
    fi
  fi

  brew list --cask 2>/dev/null || true
}

_brew_leaves() {
  # Purpose: list leaf formulae (not depended on by other formulae)
  brew leaves 2>/dev/null || true
}

_brew_list_pinned_formulae() {
  # Purpose: list pinned formulae (excluded from brew upgrade)
  brew list --pinned 2>/dev/null || true
}

_brew_outdated_formulae() {
  # Purpose: list outdated formulae
  # Notes: do NOT upgrade here
  brew outdated --formula 2>/dev/null || true
}

_brew_outdated_casks() {
  # Purpose: list outdated casks
  brew outdated --cask 2>/dev/null || true
}

_brew_top_n_largest_formulae() {
  # Purpose: print top N largest formulae by Cellar size
  # Inputs: N
  # Performance: single-pass scan of Cellar/* instead of one `du` per formula.
  local n="${1:-10}"

  local prefix
  prefix="$(_brew_prefix)"
  [[ -n "$prefix" ]] || return 0

  local cellar="$prefix/Cellar"
  [[ -d "$cellar" ]] || return 0

  local tmp
  tmp="$(_brew_tmpfile)"
  [[ -n "${tmp:-}" ]] || return 0
  : > "${tmp}"

  # `du -sk Cellar/*` yields: <kb> <path>
  # Convert to MB and capture the formula name from the directory basename.
  du -sk "$cellar"/* 2>/dev/null \
    | awk '{kb=$1; $1=""; sub(/^\s+/,"",$0); if(kb ~ /^[0-9]+$/ && length($0)>0) print kb"\t"$0; }' \
    | while IFS=$'\t' read -r kb p; do
        [[ -n "${kb:-}" && -n "${p:-}" ]] || continue
        local f
        f="$(basename "$p" 2>/dev/null || echo "")"
        [[ -n "$f" ]] || continue
        local mb
        mb="$(_brew_kb_to_mb "$kb")"
        { printf "%s|%s\n" "$mb" "$f"; } >> "${tmp}" 2>/dev/null || true
      done

  # Sort by size desc and print top N.
  while IFS='|' read -r mb f; do
    [[ -n "$f" ]] || continue

    # Versions: avoid `brew` calls; list version directories under Cellar/<formula>.
    local versions_list=()
    local v
    for v in "$cellar/$f"/*; do
      [[ -e "$v" ]] || continue
      [[ -d "$v" ]] || continue
      versions_list+=("$(basename "$v" 2>/dev/null || printf '%s' '')")
    done
    local versions
    versions="$(printf '%s\n' "${versions_list[@]}" | _brew_sorted_unique_lines || true)"
    versions=$(printf '%s\n' "$versions" | tr '\n' ' ' | sed -E 's/[[:space:]]+/ /g' | sed -E 's/[[:space:]]+$//')

    log "BREW SIZE: ${f} | ${mb}MB | versions: ${versions:-unknown}"
    BREW_TOP_SIZES+=("${f}|${mb}|${versions:-unknown}")
    if [[ "${BREW_EXPLAIN}" == "true" ]]; then
      explain_log "  source: Cellar size (single-pass scan)"
    fi
  done < <(sort -t '|' -k1,1nr "${tmp}" 2>/dev/null | head -n "$n" 2>/dev/null)
}

_brew_cache_downloads_summary() {
  # Purpose: summarize Homebrew cache (root + downloads)
  # Notes: read-only; safe
  local cache_root="$HOME/Library/Caches/Homebrew"
  local downloads_dir="$cache_root/downloads"

  [[ -d "$cache_root" ]] || return 0

  local root_mb
  root_mb="$(_brew_dir_mb "$cache_root")"
  local cache_root_disp
  cache_root_disp="$(_brew_display_path "${cache_root}")"
  log "BREW CACHE: Homebrew | ${root_mb}MB | path: ${cache_root_disp}"
  BREW_CACHE_LINES+=("BREW CACHE: Homebrew | ${root_mb}MB | path: ${cache_root_disp}")

  if [[ "${BREW_EXPLAIN}" == "true" ]]; then
    # Top 3 subfolders by size (best-effort)
    # Avoid temp files and redirections here to prevent weird failure modes under piped output.
    find "$cache_root" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null \
      | while IFS= read -r -d '' d; do
          local mb
          mb="$(_brew_dir_mb "$d")"
          { printf "%s|%s\n" "$mb" "$d"; } 2>/dev/null || true
        done \
      | sort -t '|' -k1,1nr 2>/dev/null \
      | head -n 3 2>/dev/null \
      | while IFS='|' read -r mb p; do
          [[ -n "${p:-}" ]] || continue
          explain_log "  cache subdir: ${mb}MB | $(_brew_display_path "${p}")"
        done
  fi

  [[ -d "$downloads_dir" ]] || return 0

  local total_mb
  total_mb="$(_brew_dir_mb "$downloads_dir")"

  local count
  count=$(find "$downloads_dir" -type f 2>/dev/null | wc -l | tr -d ' ' || echo "0")

  # Oldest file mtime (best-effort)
  local oldest
  oldest=$(find "$downloads_dir" -type f -print0 2>/dev/null \
    | xargs -0 stat -f "%m %N" 2>/dev/null \
    | sort -n \
    | head -n 1 \
    | awk '{print $1}' || true)

  if [[ -n "$oldest" ]]; then
    local oldest_h
    oldest_h=$(date -r "$oldest" "+%Y-%m-%d %H:%M:%S" 2>/dev/null || echo "unknown")
    log "BREW CACHE: downloads | ${total_mb}MB | files: ${count} | oldest: ${oldest_h}"
    BREW_CACHE_LINES+=("BREW CACHE: downloads | ${total_mb}MB | files: ${count} | oldest: ${oldest_h}")
  else
    log "BREW CACHE: downloads | ${total_mb}MB | files: ${count}"
    BREW_CACHE_LINES+=("BREW CACHE: downloads | ${total_mb}MB | files: ${count}")
  fi
}
