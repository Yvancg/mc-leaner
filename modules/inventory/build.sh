# shellcheck shell=bash
# ----------------------------
# Public API
# ----------------------------
inventory_build() {
  # Public: build inventory files and export globals.
  # Respects EXPLAIN for verbose logging.
  #
  # Usage:
  #   inventory_build [mode]
  # Modes:
  #   - scan      (default): scan apps + Homebrew
  #   - brew-only: scan Homebrew only (skip app roots)

  local build_mode="${1:-scan}"
  local brew_only="false"
  case "${build_mode}" in
    brew-only|brew_only|brew)
      brew_only="true"
      ;;
    *)
      brew_only="false"
      ;;
  esac

  INVENTORY_FILE="$(_inventory_tmpfile)"
  INVENTORY_INDEX_FILE="$(_inventory_tmpfile)"

  if [[ -z "$INVENTORY_FILE" || -z "$INVENTORY_INDEX_FILE" ]]; then
    _inventory_log "Inventory: failed to create temp files; skipping"
    INVENTORY_READY="false"
    return 1
  fi

  if [[ ! -e "$INVENTORY_FILE" || ! -e "$INVENTORY_INDEX_FILE" ]]; then
    _inventory_log "Inventory: temp files not created; skipping"
    INVENTORY_READY="false"
    return 1
  fi

  : > "$INVENTORY_FILE"
  : > "$INVENTORY_INDEX_FILE"
  INVENTORY_TMPFILES+=("$INVENTORY_FILE" "$INVENTORY_INDEX_FILE")

  _inventory_enable_cache_if_supported

  if [[ "${brew_only}" == "true" ]]; then
    _inventory_log "Inventory: building installed software list (Homebrew only)..."
    _inventory_debug "brew-only inventory: skipping app scans"
  else
    _inventory_log "Inventory: building installed software list (apps + Homebrew)..."
  fi

  # App roots (skip in brew-only mode)
  if [[ "${brew_only}" != "true" ]]; then
    _inventory_scan_apps_root "/System/Applications" "system"
    _inventory_scan_apps_root "/Applications" "user"
    _inventory_scan_apps_root "$HOME/Applications" "user"
  fi

  # Homebrew
  _inventory_scan_brew
  _inventory_build_brew_bins
  _inventory_dedupe_index_file

  local apps_system apps_user brew_formula brew_cask
  apps_system="$(awk -F'\t' '$1=="app" && $2=="system" {c++} END{print c+0}' "$INVENTORY_FILE" 2>/dev/null || echo 0)"
  apps_user="$(awk -F'\t' '$1=="app" && $2=="user" {c++} END{print c+0}' "$INVENTORY_FILE" 2>/dev/null || echo 0)"
  brew_formula="$(awk -F'\t' '$1=="brew_formula" {c++} END{print c+0}' "$INVENTORY_FILE" 2>/dev/null || echo 0)"
  brew_cask="$(awk -F'\t' '$1=="brew_cask" {c++} END{print c+0}' "$INVENTORY_FILE" 2>/dev/null || echo 0)"

  local idx_lines
  idx_lines="$(awk 'END{print NR+0}' "$INVENTORY_INDEX_FILE" 2>/dev/null || echo 0)"

  _inventory_log "Inventory: apps system=$apps_system user=$apps_user; brew formulae=$brew_formula casks=$brew_cask; index_lines=$idx_lines"
  if [[ "${EXPLAIN:-false}" == "true" ]]; then
    _inventory_log "Inventory (explain): index file=$(_inventory_redact_tmp_path "${INVENTORY_INDEX_FILE}")"
  fi

  INVENTORY_READY="true"
  export INVENTORY_FILE INVENTORY_INDEX_FILE INVENTORY_READY INVENTORY_CACHE_READY INVENTORY_DUR_S
  export INVENTORY_BREW_BINS_FILE INVENTORY_BREW_BINS_READY
  export INVENTORY_BREW_FORMULAE INVENTORY_BREW_CASKS
  return 0
}
