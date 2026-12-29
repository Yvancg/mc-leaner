#!/bin/bash
# mc-leaner: brew module (inspection-first)
# Purpose: provide visibility into Homebrew state and disk usage
# Safety: read-only; does NOT run brew cleanup/uninstall/upgrade; no filesystem writes
# shellcheck shell=bash
# Notes: best-effort parsing; macOS default bash 3.2 compatible

# NOTE: Modules run with strict mode for deterministic failures and auditability.
set -euo pipefail

# Suppress SIGPIPE noise and cascading stdout corruption when output is piped to a consumer that exits early
# (e.g., `head -n`, `rg -m`). Safety: logging ergonomics only; does not change inspection logic/results.
trap '' PIPE

# ----------------------------
# Defensive Checks
# ----------------------------
if ! type explain_log >/dev/null 2>&1; then
  explain_log() {
    # Purpose: Best-effort verbose logging when --explain is enabled.
    # Safety: Logging only.
    if [[ "${BREW_EXPLAIN:-false}" == "true" ]]; then
      log "$@"
    fi
  }
fi

# ----------------------------
# Load brew submodules (original order)
# ----------------------------
source "$ROOT_DIR/modules/brew/state.sh"
source "$ROOT_DIR/modules/brew/helpers.sh"
source "$ROOT_DIR/modules/brew/run.sh"

# End of module
