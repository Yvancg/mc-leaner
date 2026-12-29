# shellcheck shell=bash
run_inventory_module() {
  # Contract:
  #   run_inventory_module <mode> <apply> <backup_dir>
  local mode="$1"
  local apply="$2"
  local backup_dir="$3"

  # Inputs
  _inventory_log "Inventory: mode=${mode} apply=${apply} backup_dir=${backup_dir} (inspection-only; apply ignored)"

  # Inventory is always inspection-only.
  _inventory_debug "mode=${mode} apply=${apply} backup=${backup_dir}"

  # Timing: capture inventory module duration (seconds) for the top-level run summary.
  # Use SECONDS (bash builtin) for low overhead and broad compatibility.
  local start_s="${SECONDS}"

  inventory_build "${mode}"

  # Best-effort duration; avoid negative values if SECONDS is reset.
  local dur_s=$((SECONDS - start_s))
  if [[ "${dur_s}" -lt 0 ]]; then
    dur_s="0"
  fi
  INVENTORY_DUR_S="${dur_s}"
  export INVENTORY_DUR_S

  # Summary collector integration (best-effort)
  if command -v summary_set >/dev/null 2>&1; then
    local inv_items
    inv_items="$(awk 'END{print NR+0}' "$INVENTORY_FILE" 2>/dev/null || echo 0)"
    summary_set "inventory" "ready" "$INVENTORY_READY"
    summary_set "inventory" "items" "$inv_items"
    summary_set "inventory" "brew_bins_ready" "${INVENTORY_BREW_BINS_READY}"
    summary_set "inventory" "dur_s" "${INVENTORY_DUR_S}"
  fi
}

# End of module
