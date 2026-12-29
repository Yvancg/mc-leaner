# shellcheck shell=bash

# ----------------------------
# Globals
# ----------------------------

# Global counter: number of LEFTOVER? findings emitted in this run.
LEFTOVERS_FLAGGED_COUNT=0

# Summary list of flagged items for end-of-run legibility.
# Format: one string per item (pre-formatted for display).
LEFTOVERS_FLAGGED_ITEMS=()

# Newline-delimited list of flagged identifiers (paths) for run-summary consumption.
LEFTOVERS_FLAGGED_IDS_LIST=""

# Wall clock duration (seconds, best-effort) for this module.
LEFTOVERS_DUR_S=0

# Summary list of move failures for end-of-run legibility (apply-mode only).
# Format: one string per item (pre-formatted for display).
LEFTOVERS_MOVE_FAILURES=()

# Explain-mode tracing for installed-match decisions.
# When _leftovers_matches_installed returns true, it will set these for optional logging.
LEFTOVERS_INSTALLED_MATCH_KEY=""
LEFTOVERS_INSTALLED_MATCH_METHOD=""
