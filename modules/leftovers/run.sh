# shellcheck shell=bash

# ----------------------------
# Public Entry Point
# ----------------------------

run_leftovers_module() {
  local apply="$1"
  local backup_dir="$2"
  local explain="${3:-false}"
  local inventory_file="${4:-}"
  local inventory_index_file="${5:-${INVENTORY_INDEX_FILE:-}}"
  local threshold_mb="${6:-}"

  # Inputs
  log "Leftovers: apply=${apply} backup_dir=${backup_dir} explain=${explain} inventory_file=${inventory_file:-<none>} inventory_index=${inventory_index_file:-<none>} threshold_mb=${threshold_mb:-<none>}"

  # Timing (best-effort wall clock duration for this module).
  local _leftovers_t0="" _leftovers_t1=""
  _leftovers_t0="$(/bin/date +%s 2>/dev/null || echo '')"
  LEFTOVERS_DUR_S=0

  # Temp files created by this module (cleaned on RETURN).
  local -a _leftovers_tmpfiles
  _leftovers_tmpfiles=()

  _leftovers_tmp_cleanup() { tmpfile_cleanup "${_leftovers_tmpfiles[@]:-}"; }

  _leftovers_finish_timing() {
    # SAFETY: must be safe under `set -u` and when invoked on early returns.
    _leftovers_t1="$(/bin/date +%s 2>/dev/null || echo '')"
    if [[ -n "${_leftovers_t0:-}" && -n "${_leftovers_t1:-}" && "${_leftovers_t0}" =~ ^[0-9]+$ && "${_leftovers_t1}" =~ ^[0-9]+$ ]]; then
      LEFTOVERS_DUR_S=$((_leftovers_t1 - _leftovers_t0))
    fi
  }

  # Single RETURN trap per function (bash only keeps one handler per signal).
  # Safety: timing + tmp cleanup only; no behavior changes to scan/clean logic.
  _leftovers_on_return() {
    _leftovers_finish_timing
    _leftovers_tmp_cleanup
  }
  trap _leftovers_on_return RETURN

  log "Leftovers: scanning user-level support locations (inspection-first)..."
  if [[ "$explain" == "true" ]]; then
    explain_log "Leftovers (explain): using inventory file: ${inventory_file}"
    explain_log "Leftovers (explain): using inventory index file: ${inventory_index_file:-<none>}"
  fi

  LEFTOVERS_FLAGGED_COUNT=0
  LEFTOVERS_FLAGGED_ITEMS=()
  LEFTOVERS_FLAGGED_IDS_LIST=""
  LEFTOVERS_MOVE_FAILURES=()

  if [[ -z "$inventory_file" || ! -f "$inventory_file" ]]; then
    if [[ "$explain" == "true" ]]; then
      explain_log "Leftovers: missing inventory file; skipping leftovers module."
    else
      log "Leftovers: missing inventory file; skipping."
    fi
    _leftovers_summary_emit
    return 0
  fi

  # If the inventory index file is missing, build a minimal one locally.
  # Format: key<TAB>name<TAB>source<TAB>path
  # Keys:
  # - bundle id (if present)
  # - normalized app name (lowercase alnum)
  # This keeps leftovers resilient even if mc-leaner.sh only passes inventory_file.
  local inventory_index_tmp=""
  if [[ -z "${inventory_index_file}" || ! -f "${inventory_index_file}" ]]; then
    inventory_index_tmp="$(tmpfile_new "mcleaner_inventory_index")"
    [[ -n "$inventory_index_tmp" ]] && _leftovers_tmpfiles+=("$inventory_index_tmp")

    awk -F'\t' '
      ($1=="app"){
        src=$2; name=$3; bid=$4; path=$5;
        if(bid!="") print bid "\t" name "\t" src "\t" path;
        key=name;
        gsub(/[^A-Za-z0-9]/,"",key);
        key=tolower(key);
        if(key!="") print key "\t" name "\t" src "\t" path;
      }
    ' "${inventory_file}" | sort -u > "${inventory_index_tmp}" || true

    inventory_index_file="${inventory_index_tmp}"

    if [[ "${explain}" == "true" ]]; then
      local _ix
      _ix=$(wc -l < "${inventory_index_file}" 2>/dev/null || echo "0")
      explain_log "Leftovers (explain): built fallback inventory index: ${_ix} lines"
    fi
  fi

  # Optional allowlist: exact paths to treat as eligible leftovers (inspection-first, reversible).
  local repo_root
  repo_root="$(_leftovers_repo_root)"
  local allowlist_file="${repo_root}/config/leftovers-allowlist.conf"
  if [[ "$explain" == "true" ]]; then
    if [[ -f "$allowlist_file" ]]; then
      explain_log "Leftovers: allowlist enabled at ${allowlist_file}"
    else
      explain_log "Leftovers: allowlist not found (optional): ${allowlist_file}"
    fi
  fi

  # Build a normalized key set from the inventory index for fast installed checks.
  # We store only column 1 (key) as exact-match candidates.
  local installed_index_keys_file
  installed_index_keys_file="$(tmpfile_new "mcleaner_installed_index_keys")"
  [[ -n "$installed_index_keys_file" ]] && _leftovers_tmpfiles+=("$installed_index_keys_file")

  awk -F'\t' '{print $1}' "${inventory_index_file}" 2>/dev/null | sed '/^$/d' | sort -u > "${installed_index_keys_file}" || true

  if [[ "$explain" == "true" ]]; then
    local _k
    _k=$(wc -l < "${installed_index_keys_file}" 2>/dev/null || echo "0")
    explain_log "Leftovers (explain): installed inventory keys loaded: ${_k}"
  fi

  local targets=()
  targets+=("$HOME/Library/Application Support")
  targets+=("$HOME/Library/Containers")
  targets+=("$HOME/Library/Group Containers")
  targets+=("$HOME/Library/Saved Application State")
  targets+=("$HOME/Library/Preferences")

  if [[ -z "${threshold_mb}" ]]; then
    threshold_mb="50"
  fi
  if ! grep -Eq '^[0-9]+$' <<< "${threshold_mb}"; then
    log "Leftovers: invalid threshold MB: ${threshold_mb} (expected integer)"
    _leftovers_summary_emit
    return 1
  fi
  local min_mb="${threshold_mb}"
  local found_any="false"

  # Scan each target directory if it exists.
  local t
  for t in "${targets[@]}"; do
    [[ -d "$t" ]] || continue

    # Preferences: report-only for v1.4.0 (no moves).
    local prefs_report_only="false"
    if [[ "$t" == "$HOME/Library/Preferences" ]]; then
      prefs_report_only="true"
    fi

    if _leftovers_scan_target "$t" "$prefs_report_only" "$min_mb" "$apply" "$backup_dir" "$explain" "$installed_index_keys_file" "$allowlist_file"; then
      found_any="true"
    fi
  done

  if [[ "$found_any" != "true" || "${LEFTOVERS_FLAGGED_COUNT}" -eq 0 ]]; then
    log "Leftovers: no large leftovers found (by heuristics)."
    _leftovers_summary_emit
    return 0
  fi

  log "Leftovers: flagged ${LEFTOVERS_FLAGGED_COUNT} item(s)."

  # Print a compact summary at the end for legibility.
  log "Leftovers: flagged items:"
  local item
  for item in "${LEFTOVERS_FLAGGED_ITEMS[@]}"; do
    log "  - ${item}"
  done

  if [[ "$apply" == "true" && "${#LEFTOVERS_MOVE_FAILURES[@]}" -gt 0 ]]; then
    log "Leftovers: move failures:"
    for item in "${LEFTOVERS_MOVE_FAILURES[@]}"; do
      log "  - ${item}"
    done
  fi

  log "Leftovers: run with --apply to relocate selected leftovers (user-confirmed, reversible)."

  # Normalize export (strip trailing newline if present).
  LEFTOVERS_FLAGGED_IDS_LIST="$(printf '%s' "${LEFTOVERS_FLAGGED_IDS_LIST}" | sed '$s/\n$//')"

  _leftovers_summary_emit
}
