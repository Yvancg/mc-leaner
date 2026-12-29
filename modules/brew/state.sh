# shellcheck shell=bash

# ----------------------------
# Summary Buckets
# ----------------------------
# Purpose: Store end-of-run buckets for a stable summary.
# Safety: In-memory only; no filesystem writes.
BREW_LEAVES_LIST=()
BREW_OUTDATED_UNPINNED=()
BREW_OUTDATED_PINNED=()
BREW_TOP_SIZES=()          # entries like: "name|mb|versions"
BREW_CACHE_LINES=()        # human-readable cache summary lines
BREW_FLAGGED_ITEMS=()      # actionable review items (end-of-run)

# ----------------------------
# Module-scoped state
# ----------------------------
BREW_EXPLAIN="false"
BREW_TMPFILES=()

# Stable exported summary fields (set in run_brew_module)
BREW_FLAGGED_COUNT="0"
BREW_FLAGGED_IDS_LIST=""
BREW_DUR_S=0
BREW_FORMULAE_COUNT="0"
BREW_CASKS_COUNT="0"
BREW_OUTDATED_UNPINNED_COUNT="0"
BREW_OUTDATED_PINNED_COUNT="0"
BREW_LEAVES_COUNT="0"
