#!/bin/bash
# mc-leaner: startup
# Purpose: Inspect macOS startup execution surfaces (launchd + login items) for visibility.
# Safety: Inspection-only (never modifies system state). In clean/apply mode, it still only scans.
# shellcheck shell=bash

# NOTE: Modules run with strict mode for deterministic failures and auditability.

# Strict mode: avoid `set -e` in inspection modules (best-effort scanning).
set -uo pipefail

# Suppress SIGPIPE noise when output is piped to a consumer that exits early (e.g., `head -n`).
# Safety: logging/output ergonomics only; does not affect inspection results.
trap '' PIPE


# ----------------------------
# Module Contract
# ----------------------------
# run_startup_module <mode> <apply> <backup_dir> <explain> [inventory_index]
# Note: Kept near the top so simple greps and partial prints (e.g., `sed -n '1,260p'`) will find it.

# ----------------------------
# Contract: startup output + summary (v2.2.0+)
# ----------------------------
# Safety: inspection-only. `mode=clean` and `apply=true` still scan only.
#
# Item format:
#   STARTUP? <timing> | source: <source> | owner: <owner> | conf: <conf> | impact: <impact> | impact_s: <sec> | label: <label> | exec: <exec>
#
# Exports (for RUN SUMMARY):
#   STARTUP_CHECKED_COUNT
#   STARTUP_FLAGGED_COUNT
#   STARTUP_BOOT_FLAGGED_COUNT
#   STARTUP_LOGIN_FLAGGED_COUNT
#   STARTUP_FLAGGED_IDS_LIST (newline-delimited)
#   STARTUP_DUR_S (best-effort seconds)
#   STARTUP_ESTIMATED_RISK (low|medium|high)

# ----------------------------
# Defensive Checks
# ----------------------------
# Purpose: Provide safe fallbacks when shared helpers are not loaded.
# Safety: Logging only; must not change inspection behavior.

if ! command -v log >/dev/null 2>&1; then
  log() {
    # Ignore EPIPE when downstream closes early (e.g., `head -n`, `rg -m`).
    { printf '%s\n' "$*"; } 2>/dev/null || true
  }
fi

if ! command -v explain_log >/dev/null 2>&1; then
  explain_log() {
    # Purpose: Best-effort verbose logging when --explain is enabled.
    # Safety: Logging only.
    if [[ "${EXPLAIN:-false}" == "true" ]]; then
      log "$@"
    fi
  }
fi


# Ensure shared SERVICE? emitter is available (label-deduped, network-facing heuristics).
if ! command -v service_emit_record >/dev/null 2>&1; then
  _startup_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=/dev/null
  [[ -f "${_startup_dir}/../lib/utils.sh" ]] && source "${_startup_dir}/../lib/utils.sh"
fi

# Final fallback: if service_emit_record is still unavailable, define a no-op.
# Safety: preserves inspection output (STARTUP?) while skipping SERVICE? emission.
if ! command -v service_emit_record >/dev/null 2>&1; then
  service_emit_record() { return 0; }
fi


# ----------------------------
# Load startup submodules (original order)
# ----------------------------
source "$ROOT_DIR/modules/startup/state.sh"
source "$ROOT_DIR/modules/startup/helpers.sh"
source "$ROOT_DIR/modules/startup/scan.sh"
source "$ROOT_DIR/modules/startup/run.sh"

# End of module
