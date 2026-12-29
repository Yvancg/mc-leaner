# shellcheck shell=bash
# ----------------------------
# Entrypoint
# ----------------------------
run_startup_module() {
  local mode="${1:-scan}"
  local apply="${2:-false}"
  local backup_dir="${3:-}"
  local explain="${4:-false}"
  local inventory_index="${5:-}"

  # Inputs
  local inventory_label="<none>"
  if [[ -n "${inventory_index}" ]]; then
    inventory_label="$(redact_path_for_log "${inventory_index}" "${explain}")"
  fi

  local include_system="${STARTUP_INCLUDE_SYSTEM:-false}"
  log "Startup: mode=${mode} apply=${apply} backup_dir=${backup_dir} explain=${explain} system=${include_system} inventory_index=${inventory_label}"

  # Explain flag used throughout via EXPLAIN.
  local _startup_prev_explain="${EXPLAIN:-false}"
  EXPLAIN="${explain}"

  # Optional: emit per-item system-domain startup records only when explicitly enabled.
  # This is intentionally an environment-controlled toggle so older runners remain compatible.
  local explain_system="${STARTUP_EXPLAIN_SYSTEM:-false}"
  if [[ "${explain}" != "true" ]]; then
    explain_system="false"
  fi
  STARTUP_INCLUDE_SYSTEM="${explain_system}"

  : "${mode}" "${backup_dir}" # reserved for contract consistency

  # Inventory index (if provided by runner) for attribution helpers.
  local _startup_prev_inventory_index_file="${INVENTORY_INDEX_FILE:-}"
  if [[ -n "${inventory_index}" ]]; then
    INVENTORY_INDEX_FILE="${inventory_index}"
    export INVENTORY_INDEX_FILE
  fi

  # Timing (best-effort wall clock duration for this module).
  local _startup_t0="" _startup_t1=""
  _startup_t0="$(/bin/date +%s 2>/dev/null || echo '')"
  STARTUP_DUR_S=0

  _startup_finish_timing() {
    # SAFETY: must be safe under `set -u` and when invoked on early returns.
    _startup_t1="$(/bin/date +%s 2>/dev/null || echo '')"
    if [[ -n "${_startup_t0:-}" && -n "${_startup_t1:-}" ]]; then
      STARTUP_DUR_S=$((_startup_t1 - _startup_t0))
    fi
  }

  _startup_on_return() {
    EXPLAIN="${_startup_prev_explain:-false}"

    # Restore prior inventory index binding for other modules.
    if [[ -n "${_startup_prev_inventory_index_file:-}" ]]; then
      INVENTORY_INDEX_FILE="${_startup_prev_inventory_index_file}"
      export INVENTORY_INDEX_FILE
    else
      unset INVENTORY_INDEX_FILE 2>/dev/null || true
    fi

    _startup_finish_timing
  }
  trap _startup_on_return RETURN

  # Summary counters (exported via globals for mc-leaner.sh run summary)
  STARTUP_CHECKED=0
  STARTUP_FLAGGED=0
  STARTUP_UNKNOWN=0
  STARTUP_BOOT_FLAGGED=0
  STARTUP_LOGIN_FLAGGED=0
  STARTUP_IMPACT_HIGH=0
  STARTUP_SURFACE="launchd+loginitems"

  # Compatibility aliases for mc-leaner.sh summary naming.
  STARTUP_CHECKED_COUNT=0
  STARTUP_FLAGGED_COUNT=0
  STARTUP_UNKNOWN_OWNER_COUNT=0
  STARTUP_BOOT_FLAGGED_COUNT=0
  STARTUP_LOGIN_FLAGGED_COUNT=0
  STARTUP_SURFACE_BREAKDOWN="${STARTUP_SURFACE}"
  STARTUP_THRESHOLD_MODE="n/a"
  STARTUP_ESTIMATED_RISK="low"

  # Collect identifiers for flagged startup items (prefer label; fall back to plist path).
  declare -a STARTUP_FLAGGED_IDS=()
  STARTUP_FLAGGED_IDS_LIST=""

  if [[ "${mode}" == "clean" || "${apply}" == "true" ]]; then
    _startup_explain "${explain}" "Startup: clean/apply requested, but startup is inspection-only; running scan"
  fi

  _startup_explain "${explain}" "Startup: scanning launchd + login items"

  _startup_scan_launchd_dir "${explain}" "${explain_system}" "${HOME}/Library/LaunchAgents" "LaunchAgent"

  if [[ "${include_system}" == "true" ]]; then
    _startup_scan_launchd_dir "${explain}" "${explain_system}" "/Library/LaunchAgents" "LaunchAgent"
    _startup_scan_launchd_dir "${explain}" "${explain_system}" "/Library/LaunchDaemons" "LaunchDaemon"
    _startup_scan_launchd_dir "${explain}" "${explain_system}" "/System/Library/LaunchDaemons" "LaunchDaemon"
  else
    _startup_explain "${explain}" "Startup: system launchd scan disabled (use --startup-system to include)"
  fi

  _startup_scan_login_items "${explain}"

  # Ignore EPIPE when downstream closes early (e.g., `head -n`).
  STARTUP_FLAGGED_IDS_LIST=""
  if [[ ${#STARTUP_FLAGGED_IDS[@]} -gt 0 ]]; then
    STARTUP_FLAGGED_IDS_LIST="$({ printf '%s\n' "${STARTUP_FLAGGED_IDS[@]}"; } 2>/dev/null || true)"
    STARTUP_FLAGGED_IDS_LIST="${STARTUP_FLAGGED_IDS_LIST%$'\n'}"
  fi

  # Estimated risk (v2.2.0): conservative summary hinting.
  STARTUP_ESTIMATED_RISK="low"
  if [[ "${STARTUP_IMPACT_HIGH:-0}" -ge 3 || ( "${STARTUP_IMPACT_HIGH:-0}" -ge 1 && "${STARTUP_BOOT_FLAGGED:-0}" -ge 3 ) ]]; then
    STARTUP_ESTIMATED_RISK="high"
  elif [[ "${STARTUP_IMPACT_HIGH:-0}" -ge 1 || "${STARTUP_FLAGGED:-0}" -ge 10 ]]; then
    STARTUP_ESTIMATED_RISK="medium"
  fi

  # Sync compatibility aliases for mc-leaner.sh summary.
  STARTUP_CHECKED_COUNT="${STARTUP_CHECKED}"
  STARTUP_FLAGGED_COUNT="${STARTUP_FLAGGED}"
  STARTUP_UNKNOWN_OWNER_COUNT="${STARTUP_UNKNOWN}"
  STARTUP_BOOT_FLAGGED_COUNT="${STARTUP_BOOT_FLAGGED}"
  STARTUP_LOGIN_FLAGGED_COUNT="${STARTUP_LOGIN_FLAGGED}"
  STARTUP_SURFACE_BREAKDOWN="${STARTUP_SURFACE}"

  log "Startup: inspected ${STARTUP_CHECKED} item(s); flagged ${STARTUP_FLAGGED} (unknown owner ${STARTUP_UNKNOWN})"

  summary_add "startup" "inspected=${STARTUP_CHECKED} flagged=${STARTUP_FLAGGED} unknown=${STARTUP_UNKNOWN} boot_flagged=${STARTUP_BOOT_FLAGGED} login_flagged=${STARTUP_LOGIN_FLAGGED} estimated_risk=${STARTUP_ESTIMATED_RISK} system_included=${STARTUP_INCLUDE_SYSTEM:-false}"
}

# End of module
