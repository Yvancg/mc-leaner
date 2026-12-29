# shellcheck shell=bash
# ----------------------------
# App Scanning
# ----------------------------
_inventory_scan_apps_root() {
  local root="$1"
  local source="$2"

  if [[ ! -d "$root" ]]; then
    return 0
  fi

  _inventory_debug "app scan root: $root (source=$source)"

  local app
  while IFS= read -r -d '' app; do
    local base name bid effective_source target
    base="$(basename "$app")"
    name="${base%.app}"

    # If the .app is a symlink, use its resolved target to decide whether it is a system app.
    # On newer macOS builds, some Apple apps appear under /Applications but point into Cryptex.
    target=""
    if [[ -L "$app" ]]; then
      target="$(readlink "$app" 2>/dev/null || true)"
      # Resolve relative symlinks to an absolute path (best-effort).
      if [[ -n "$target" && "$target" != /* ]]; then
        # Build an absolute path by resolving the directory part via `cd`.
        local link_dir tgt_dir tgt_base
        link_dir="$(dirname "$app")"
        tgt_dir="$(dirname "$target")"
        tgt_base="$(basename "$target")"
        target="$(cd "$link_dir" 2>/dev/null && cd "$tgt_dir" 2>/dev/null && pwd)/$tgt_base"
      fi
    fi
    if [[ -z "$target" ]]; then
      target="$app"
    fi

    effective_source="$source"
    if [[ "$target" == /System/Applications/* || "$target" == /System/Cryptexes/App/System/Applications/* ]]; then
      effective_source="system"
    fi

    bid="$(_inventory_bundle_id_for_app "$app")"

    _inventory_add_row "app" "$effective_source" "$name" "$bid" "$app" ""

    # Also index app bundle paths (both visible and resolved target) so modules can
    # resolve ownership from concrete filesystem locations without schema changes.
    _inventory_add_index "path:$app" "$name" "$effective_source" "$app"
    if [[ -n "$target" && "$target" != "$app" ]]; then
      _inventory_add_index "path:$target" "$name" "$effective_source" "$app"
    fi

    # Index keys
    if [[ -n "$bid" ]]; then
      _inventory_add_index "$bid" "$name" "$effective_source" "$app"
    fi

    # Normalized keys: avoid duplicate writes when base/name normalize identically
    local k_base="" k_name=""
    k_base="$(_inventory_normalize_app_key "$base")"
    k_name="$(_inventory_normalize_app_key "$name")"

    if [[ -n "$k_base" ]]; then
      _inventory_add_index "$k_base" "$name" "$effective_source" "$app"
    fi
    if [[ -n "$k_name" && "$k_name" != "$k_base" ]]; then
      _inventory_add_index "$k_name" "$name" "$effective_source" "$app"
    fi
  done < <(
    # Use `find -L` so we catch Apple Cryptex-installed apps that appear as symlinks in /Applications
    # (e.g. /Applications/Safari.app -> /System/Cryptexes/App/System/Applications/Safari.app).
    find -L "$root" -maxdepth 2 -type d -name "*.app" -print0 2>/dev/null
  )
}

# ----------------------------
# Homebrew Scanning
# ----------------------------
_inventory_have_brew() {
  command -v brew >/dev/null 2>&1
}

_inventory_scan_brew() {
  if ! _inventory_have_brew; then
    _inventory_debug "brew not found; skipping brew inventory"
    return 0
  fi

  _inventory_debug "brew present; scanning formulae/casks"

  # Capture lists once so downstream modules can reuse them.
  # Store as newline-delimited strings (no temp files).
  local formulae_list=""
  local casks_list=""

  formulae_list="$(brew list --formula 2>/dev/null || true)"
  casks_list="$(brew list --cask 2>/dev/null || true)"

  INVENTORY_BREW_FORMULAE="$(printf '%s\n' "$formulae_list" | awk 'NF' 2>/dev/null || true)"
  INVENTORY_BREW_CASKS="$(printf '%s\n' "$casks_list" | awk 'NF' 2>/dev/null || true)"

  if [[ "${EXPLAIN:-false}" == "true" ]]; then
    local nf nc
    nf="$(printf '%s\n' "${INVENTORY_BREW_FORMULAE}" | awk 'NF' | wc -l | tr -d ' ' 2>/dev/null || printf '0')"
    nc="$(printf '%s\n' "${INVENTORY_BREW_CASKS}" | awk 'NF' | wc -l | tr -d ' ' 2>/dev/null || printf '0')"
    _inventory_log "Inventory (explain): brew formulae list exported (lines=${nf})"
    _inventory_log "Inventory (explain): brew casks list exported (lines=${nc})"
  fi

  local f
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    _inventory_add_row "brew_formula" "brew" "$f" "" "" "$f"
    _inventory_add_index "brew:formula:$f" "$f" "brew" ""
  done <<< "$(printf '%s\n' "${INVENTORY_BREW_FORMULAE}" | awk 'NF')"

  local c
  while IFS= read -r c; do
    [[ -z "$c" ]] && continue
    _inventory_add_row "brew_cask" "brew" "$c" "" "" "$c"
    _inventory_add_index "brew:cask:$c" "$c" "brew" ""
  done <<< "$(printf '%s\n' "${INVENTORY_BREW_CASKS}" | awk 'NF')"
}
_inventory_build_brew_bins() {
  # Build a fast membership list for other modules (e.g. /usr/local/bin heuristics).
  # Output: one executable basename per line, sorted unique (LC_ALL=C).

  INVENTORY_BREW_BINS_READY="false"
  INVENTORY_BREW_BINS_FILE=""

  if ! _inventory_have_brew; then
    return 0
  fi

  local prefix=""
  prefix="$(brew --prefix 2>/dev/null || true)"
  if [[ -z "$prefix" ]]; then
    _inventory_debug "brew present but prefix could not be determined; skipping brew bins"
    return 0
  fi

  local tmp=""
  tmp="$(tmpfile_new "mc-leaner.inventory.brew_bins")"
  if [[ -z "$tmp" || ! -e "$tmp" ]]; then
    return 0
  fi

  local d
  for d in "$prefix/bin" "$prefix/sbin"; do
    [[ -d "$d" ]] || continue

    # Enumerate only top-level executables (regular files or symlinks) to keep this fast.
    # Use -L to follow symlinks for permission checks; suppress permission errors.
    while IFS= read -r -d '' p; do
      local b
      b="$(basename "$p")"
      [[ -n "$b" ]] && printf '%s\n' "$b" >> "$tmp"
    done < <(find -L "$d" -maxdepth 1 \( -type f -o -type l \) -perm -111 -print0 2>/dev/null)
  done

  # If nothing collected, keep vars unset/false.
  local rows
  rows="$(awk 'END{print NR+0}' "$tmp" 2>/dev/null || echo 0)"
  if [[ "$rows" -le 0 ]]; then
    tmpfile_cleanup "$tmp"
    return 0
  fi

  # Sort unique, locale-stable.
  local out=""
  out="$(tmpfile_new "mc-leaner.inventory.brew_bins")"
  if [[ -z "$out" || ! -e "$out" ]]; then
    tmpfile_cleanup "$tmp"
    return 0
  fi

  if ! LC_ALL=C sort -u "$tmp" > "$out" 2>/dev/null; then
    tmpfile_cleanup "$tmp" "$out"
    return 0
  fi

  tmpfile_cleanup "$tmp"

  local final_rows
  final_rows="$(awk 'END{print NR+0}' "$out" 2>/dev/null || echo 0)"
  if [[ "$final_rows" -le 0 ]]; then
    tmpfile_cleanup "$out"
    return 0
  fi

  INVENTORY_BREW_BINS_FILE="$out"
  INVENTORY_TMPFILES+=("$out")
  INVENTORY_BREW_BINS_READY="true"

  _inventory_debug "brew bins: ready=true entries=${final_rows} file=$(_inventory_redact_tmp_path "${INVENTORY_BREW_BINS_FILE}")"
  return 0
}

# ----------------------------
# Index Maintenance
# ----------------------------
_inventory_dedupe_index_file() {
  # Deduplicate INVENTORY_INDEX_FILE in-place.
  # Index lookups only need one hit per key, so keeping the first match is fine.
  # We keep the FIRST occurrence in original order (stable dedupe), and remove any later duplicates.
  # Format: key\tname\tsource\tapp_path

  local f="${INVENTORY_INDEX_FILE:-}"
  if [[ -z "$f" || ! -f "$f" ]]; then
    return 0
  fi

  # No work if 0/1 lines (avoid wc padding/locale quirks)
  local n="0"
  n="$(awk 'END{print NR+0}' "$f" 2>/dev/null || echo 0)"
  if [[ "$n" -le 1 ]]; then
    return 0
  fi

  local tmp=""
  tmp="$(_inventory_tmpfile)"
  if [[ -z "$tmp" || ! -e "$tmp" ]]; then
    return 0
  fi

  # Stable (first-seen) dedupe by key.
  # Only the FIRST occurrence of a key is kept.
  if ! awk -F'\t' 'NF>0 {k=$1; if (!(k in seen)) {seen[k]=1; print}}' "$f" > "$tmp" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null || true
    return 0
  fi

  mv -f "$tmp" "$f" 2>/dev/null || { rm -f "$tmp" 2>/dev/null || true; return 0; }
  return 0
}

