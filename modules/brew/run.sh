# shellcheck shell=bash

# ----------------------------
# Module Entry Point
# ----------------------------
run_brew_module() {
  # Contract:
  #   run_brew_module <mode> <apply> <backup_dir> <explain> [inventory_index_file]
  local mode="${1:-scan}"
  local apply="${2:-false}"
  local backup_dir="${3:-}"
  local explain="${4:-false}"
  local inventory_index_file="${5:-}"

  # Reserved args for contract consistency.
  : "${mode}" "${backup_dir}" "${inventory_index_file}"

  # Module-scoped explain flag (do not mutate global EXPLAIN)
  BREW_EXPLAIN="${explain}"

  # Inputs
  log "Homebrew: mode=${mode} apply=${apply} backup_dir=${backup_dir} explain=${explain} (read-only module; apply ignored)"

  # Stable exported summary fields (must be set even on early returns).
  BREW_FLAGGED_COUNT="0"
  BREW_FLAGGED_IDS_LIST=""
  BREW_FORMULAE_COUNT="0"
  BREW_CASKS_COUNT="0"
  BREW_OUTDATED_UNPINNED_COUNT="0"
  BREW_OUTDATED_PINNED_COUNT="0"
  BREW_LEAVES_COUNT="0"
  BREW_DUR_S=0

  # Timing + temp cleanup (RETURN trap)
  local _brew_t0="" _brew_t1=""
  _brew_t0="$(/bin/date +%s 2>/dev/null || printf '')"

  _brew_finish_timing() {
    _brew_t1="$(/bin/date +%s 2>/dev/null || printf '')"
    if [[ "${_brew_t0:-}" =~ ^[0-9]+$ && "${_brew_t1:-}" =~ ^[0-9]+$ ]]; then
      BREW_DUR_S=$((_brew_t1 - _brew_t0))
    fi
  }

  _brew_tmp_cleanup() {
    tmpfile_cleanup "${BREW_TMPFILES[@]:-}"
    BREW_TMPFILES=()
  }

  _brew_on_return() {
    _brew_finish_timing
    _brew_tmp_cleanup
  }
  trap _brew_on_return RETURN


  # Reset summary buckets per run
  BREW_LEAVES_LIST=()
  BREW_OUTDATED_UNPINNED=()
  BREW_OUTDATED_PINNED=()
  BREW_TOP_SIZES=()
  BREW_CACHE_LINES=()
  BREW_FLAGGED_ITEMS=()

  if ! _brew_exists; then
    log "Homebrew not found, skipping brew hygiene."
    if type summary_add >/dev/null 2>&1; then
      summary_add "brew" "present=false formulae=0 casks=0 outdated_unpinned=0 outdated_pinned=0 leaves=0 flagged=0"
    fi
    return 0
  fi

  log "Homebrew: scanning installation (inspection-first)..."

  if [[ "${BREW_EXPLAIN}" == "true" ]]; then
    if [[ "${INVENTORY_READY:-false}" == "true" ]]; then
      if [[ -n "${INVENTORY_BREW_FORMULAE_FILE:-}" || -n "${INVENTORY_BREW_FORMULAE:-}" ]]; then
        explain_log "Inventory (brew): using inventory-provided formula list"
      else
        explain_log "Inventory (brew): no formula list provided; using brew list"
      fi
      if [[ -n "${INVENTORY_BREW_CASKS_FILE:-}" || -n "${INVENTORY_BREW_CASKS:-}" ]]; then
        explain_log "Inventory (brew): using inventory-provided cask list"
      else
        explain_log "Inventory (brew): no cask list provided; using brew list"
      fi
    fi
  fi

  local formulae
  local casks
  formulae="$(_brew_list_formulae)"
  casks="$(_brew_list_casks)"

  local n_formulae
  local n_casks
  n_formulae=$(printf '%s\n' "$formulae" | awk 'NF' | wc -l | tr -d ' ' || printf '0')
  n_casks=$(printf '%s\n' "$casks" | awk 'NF' | wc -l | tr -d ' ' || printf '0')

  log "BREW SUMMARY:"
  log "  formulas: ${n_formulae}"
  log "  casks: ${n_casks}"
  BREW_FORMULAE_COUNT="${n_formulae}"
  BREW_CASKS_COUNT="${n_casks}"

  # Leaves (not depended on by other formulae). Leaves are not necessarily unused.
  local leaves
  leaves="$(_brew_leaves)"
  if [[ -n "$leaves" ]]; then
    log "BREW LEAVES (not depended on by other formulae):"
    if [[ "${BREW_EXPLAIN}" == "true" ]]; then
      explain_log "  note: leaves may still be actively used (explicit installs)."
    fi
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      BREW_LEAVES_LIST+=("$f")
      log "  ${f}"
      if [[ "${BREW_EXPLAIN}" == "true" ]]; then
        explain_log "    reason: brew leaves (no other formula depends on it)"
      fi
    done <<< "$(printf '%s\n' "$leaves" | awk 'NF')"
  else
    log "BREW LEAVES (not depended on by other formulae): none"
  fi
  BREW_LEAVES_COUNT="$(_brew_array_len BREW_LEAVES_LIST)"

  # Outdated (split pinned vs unpinned)
  local outdated_f
  local outdated_c
  local pinned_f

  outdated_f="$(_brew_outdated_formulae)"
  outdated_c="$(_brew_outdated_casks)"
  pinned_f="$(_brew_list_pinned_formulae)"

  # Build a fast lookup string for pinned formulae (newline wrapped)
  local pinned_lookup
  pinned_lookup="$(printf "\n%s\n" "$pinned_f")"

  local outdated_unpinned=""
  local outdated_pinned=""

  if [[ -n "$outdated_f" ]]; then
    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      # First token is the formula name (brew outdated prints just the name)
      local name
      name="$(echo "$line" | awk '{print $1}')"
      if grep -Fxq "$name" <<< "$pinned_lookup"; then
        outdated_pinned="${outdated_pinned}${line}"$'\n'
        BREW_OUTDATED_PINNED+=("$name")
      else
        outdated_unpinned="${outdated_unpinned}${line}"$'\n'
        BREW_OUTDATED_UNPINNED+=("$name")
        BREW_FLAGGED_ITEMS+=("outdated:${name}")
      fi
    done <<< "$outdated_f"
  fi

  if [[ -n "$outdated_unpinned" ]]; then
    log "BREW OUTDATED (formulae):"
    printf '%s\n' "$outdated_unpinned" | awk 'NF' | while IFS= read -r line; do
      log "  ${line}"
    done
  else
    log "BREW OUTDATED (formulae): none"
  fi

  if [[ -n "$outdated_pinned" ]]; then
    log "BREW OUTDATED BUT PINNED (formulae):"
    printf '%s\n' "$outdated_pinned" | awk 'NF' | while IFS= read -r line; do
      log "  ${line}"
      if [[ "${BREW_EXPLAIN}" == "true" ]]; then
        explain_log "    note: pinned formulae are excluded from brew upgrade"
      fi
    done
  fi

  if [[ -n "$outdated_c" ]]; then
    log "BREW OUTDATED (casks):"
    printf '%s\n' "$outdated_c" | awk 'NF' | while IFS= read -r line; do
      log "  ${line}"
    done
  else
    log "BREW OUTDATED (casks): none"
  fi
  BREW_OUTDATED_UNPINNED_COUNT="$(_brew_array_len BREW_OUTDATED_UNPINNED)"
  BREW_OUTDATED_PINNED_COUNT="$(_brew_array_len BREW_OUTDATED_PINNED)"

  # Disk usage top N
  log "BREW DISK USAGE (top 10 formulae by Cellar size):"
  _brew_top_n_largest_formulae 10

  # Downloads cache summary
  _brew_cache_downloads_summary

  log "Homebrew: inspection complete."

  # ----------------------------
  # Summary (actionable items at end)
  # ----------------------------
  log "Homebrew: flagged items:"
  local flags_len
  flags_len="$(_brew_array_len BREW_FLAGGED_ITEMS)"
  if [[ "$flags_len" -gt 0 ]]; then
    for item in "${BREW_FLAGGED_ITEMS[@]}"; do
      log "  - ${item}"
    done
  else
    log "  none"
  fi

  log "BREW SUMMARY (review list):"

  if (( ${#BREW_OUTDATED_UNPINNED[@]} > 0 )); then
    log "  Outdated (unpinned):"
    for f in "${BREW_OUTDATED_UNPINNED[@]}"; do
      log "    - ${f}"
    done
  else
    log "  Outdated (unpinned): none"
  fi

  if (( ${#BREW_OUTDATED_PINNED[@]} > 0 )); then
    log "  Outdated but pinned:"
    for f in "${BREW_OUTDATED_PINNED[@]}"; do
      log "    - ${f}"
    done
  else
    log "  Outdated but pinned: none"
  fi

  if (( ${#BREW_TOP_SIZES[@]} > 0 )); then
    log "  Largest formulae (top 10 by Cellar size):"
    for entry in "${BREW_TOP_SIZES[@]}"; do
      local name
      local rest
      local mb
      local ver
      name="${entry%%|*}"
      rest="${entry#*|}"
      mb="${rest%%|*}"
      ver="${rest#*|}"
      log "    - ${name}: ${mb}MB (versions: ${ver})"
    done
  else
    log "  Largest formulae: none"
  fi

  if (( ${#BREW_CACHE_LINES[@]} > 0 )); then
    log "  Cache highlights:"
    for line in "${BREW_CACHE_LINES[@]}"; do
      log "    - ${line#BREW CACHE: }"
    done
  else
    log "  Cache highlights: none"
  fi

  if (( ${#BREW_LEAVES_LIST[@]} > 0 )); then
    log "  Leaves (informational, not necessarily unused):"
    for f in "${BREW_LEAVES_LIST[@]}"; do
      log "    - ${f}"
    done
  else
    log "  Leaves: none"
  fi

  log "Homebrew: inspection-only (read-only). No cleanup actions are performed."

  # Export flagged identifiers list for run summary consumption.
  BREW_FLAGGED_COUNT="$(_brew_array_len BREW_FLAGGED_ITEMS)"
  BREW_FLAGGED_IDS_LIST="$({ printf '%s\n' "${BREW_FLAGGED_ITEMS[@]:-}"; } 2>/dev/null || true)"

  # ----------------------------
  # Global summary hook
  # ----------------------------
  if type summary_add >/dev/null 2>&1; then
    summary_add "brew" "present=true formulae=${BREW_FORMULAE_COUNT} casks=${BREW_CASKS_COUNT} outdated_unpinned=${BREW_OUTDATED_UNPINNED_COUNT} outdated_pinned=${BREW_OUTDATED_PINNED_COUNT} leaves=${BREW_LEAVES_COUNT} flagged=${BREW_FLAGGED_COUNT}"
  fi
}
