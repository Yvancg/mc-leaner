# shellcheck shell=bash
#
# ----------------------------
# Exported Globals
# ----------------------------
# These are exported for other modules.

INVENTORY_FILE=""
INVENTORY_INDEX_FILE=""
INVENTORY_READY="false"

# Optional: module duration in seconds (best-effort; used for run summaries).
INVENTORY_DUR_S="0"

# Optional: Homebrew lists for downstream modules (newline-delimited strings).
# These help modules avoid extra `brew list` calls when inventory already scanned brew.
INVENTORY_BREW_FORMULAE=""
INVENTORY_BREW_CASKS=""

# Optional derived index: list of Homebrew-provided executable basenames (from prefix/bin + prefix/sbin).
INVENTORY_BREW_BINS_FILE=""
INVENTORY_BREW_BINS_READY="false"

# Temp files created by inventory (cleaned up by the entrypoint at end of run).
INVENTORY_TMPFILES=()

# Optional in-memory cache for inventory lookups (only if bash supports associative arrays).
INVENTORY_CACHE_READY="false"
# Keys are inventory index keys; values are the full hit line: name\tsource\tapp_path

