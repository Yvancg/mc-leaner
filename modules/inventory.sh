#!/usr/bin/env bash
# mc-leaner: inventory
# Purpose: Build a canonical inventory of installed software for attribution.
# Safety: Inspection-only. No deletions, moves, or system changes.
# shellcheck shell=bash

# ----------------------------
# Contract
# ----------------------------
# - Inspection-only. No deletions, moves, or system changes.
# - Produces TSV artifacts and exports globals for cross-module lookups.
#
# ----------------------------
# Inputs
# ----------------------------
# - Filesystem app roots: /System/Applications, /Applications, $HOME/Applications
# - Optional: Homebrew (if `brew` is present)
#
# ----------------------------
# Outputs (exported globals)
# ----------------------------
# - INVENTORY_FILE (TSV): kind\tsource\tname\tbundle_id\tapp_path\tbrew_id
# - INVENTORY_INDEX_FILE (TSV): key\tname\tsource\tapp_path
# - INVENTORY_READY: true/false
# - INVENTORY_BREW_BINS_FILE (optional): newline list of brew executable basenames
# - INVENTORY_BREW_BINS_READY: true/false
# - INVENTORY_CACHE_READY: true/false (associative-array cache when supported)
#
# ----------------------------
# Notes
# ----------------------------
# - App discovery uses `find -L` to capture symlinked Apple apps (Cryptex).
# - Bundle id resolution is best-effort (Info.plist, then mdls).

# NOTE: This module uses best-effort probing across app roots and optional Homebrew.
# It enables `set -u` and `pipefail` but avoids `set -e` to prevent aborting on expected absence/permission errors.

set -uo pipefail

# Suppress SIGPIPE noise when output is piped to a consumer that exits early (e.g., `head -n`).
# Safety: logging/output ergonomics only; does not affect inspection results.
trap '' PIPE

# ----------------------------
# Load inventory submodules (original order)
# ----------------------------
source "$ROOT_DIR/modules/inventory/state.sh"
source "$ROOT_DIR/modules/inventory/core.sh"
source "$ROOT_DIR/modules/inventory/scan.sh"
source "$ROOT_DIR/modules/inventory/build.sh"
source "$ROOT_DIR/modules/inventory/lookup.sh"
source "$ROOT_DIR/modules/inventory/run.sh"

# End of module
