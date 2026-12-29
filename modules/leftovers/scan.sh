# shellcheck shell=bash

# ----------------------------
# Internal Helpers
# ----------------------------

_leftovers_scan_target() {
  local target_dir="$1"
  local report_only="$2"
  local min_mb="$3"
  local apply="$4"
  local backup_dir="$5"
  local explain="$6"
  local installed_index_keys_file="$7"
  local allowlist_file="${8:-}"

  if [[ "$explain" == "true" ]]; then
    explain_log "Leftovers (explain): scanning ${target_dir}"
  fi

  # We intentionally limit to the first level to reduce false positives.
  # For Containers and Group Containers, items are usually top-level bundle IDs.
  local -a items
  items=()
  while IFS= read -r p; do
    [[ -n "$p" ]] && items+=("$p")
  done < <(find "$target_dir" -mindepth 1 -maxdepth 1 -type d 2>/dev/null || true)

  if [[ "${#items[@]}" -eq 0 ]]; then
    if [[ "$explain" == "true" ]]; then
      explain_log "Leftovers: no candidate folders found in ${target_dir}"
    fi
    return 1
  fi

  # Build normalized allowlist (absolute paths) for fast exact matching.
  # Format: one path per line; supports comments (# ...) and blank lines; supports ~ and env vars.
  local allowlist_norm_file=""
  if [[ -n "$allowlist_file" && -f "$allowlist_file" ]]; then
    allowlist_norm_file="$(tmpfile_new "mcleaner_leftovers_allowlist")"
    while IFS= read -r line || [[ -n "$line" ]]; do
      # Purpose: Strip comments.
      line="${line%%#*}"
      # Purpose: Trim whitespace.
      line="$(echo "$line" | awk '{$1=$1;print}')"
      [[ -z "$line" ]] && continue

      local expanded
      expanded="$(_leftovers_expand_path "$line")"

      # Only allow user-level Library paths for safety.
      case "$expanded" in
        "$HOME/Library/"* )
          echo "$expanded" >> "$allowlist_norm_file"
          ;;
        * )
          if [[ "$explain" == "true" ]]; then
            explain_log "Leftovers: ignore allowlist entry outside ~/Library: ${expanded}"
          fi
          ;;
      esac
    done < "$allowlist_file"
  fi

  local any_in_target="false"
  local p
  for p in "${items[@]}"; do
    local base
    base="$(basename "$p")"

    # Allowlist override: exact path match means "eligible leftover" even if small or not bundle-id.
    local is_allowlisted="false"
    if [[ -n "$allowlist_norm_file" && -f "$allowlist_norm_file" ]]; then
      if grep -qFx -- "$p" "$allowlist_norm_file" 2>/dev/null; then
        is_allowlisted="true"
      fi
    fi

    # Control skip explanation verbosity for Preferences scan in explain mode.
    local explain_skips="true"
    if [[ "$report_only" == "true" && "$is_allowlisted" != "true" ]]; then
      if ! _leftovers_looks_like_bundle_id "$base"; then
        explain_skips="false"
      fi
    fi

    # Protect Apple/system containers from being flagged (unless explicitly allowlisted).
    if [[ "$is_allowlisted" != "true" ]] && _leftovers_is_protected_owner "$base"; then
      if [[ "$explain" == "true" && "$explain_skips" == "true" ]]; then
        explain_log "Leftovers: skip (protected Apple/system owner): ${p}"
      fi
      continue
    fi

    # Installed-match rule: if the folder name can be linked to an installed app, skip.
    # This must run BEFORE the bundle-id shape gate, because many Group Container folders
    # use short tokens (e.g. "BQR82RBBHL.slack") that do not look like full bundle IDs.
    # This is safe: it only reduces false positives (i.e., fewer leftovers flagged).
    if [[ "$is_allowlisted" != "true" ]] && _leftovers_matches_installed "$base" "$installed_index_keys_file"; then
      if [[ "$explain" == "true" && "$explain_skips" == "true" ]]; then
        if [[ -n "${LEFTOVERS_INSTALLED_MATCH_KEY:-}" ]]; then
          explain_log "Leftovers: skip (installed-match): ${base} (matched: ${LEFTOVERS_INSTALLED_MATCH_KEY} via ${LEFTOVERS_INSTALLED_MATCH_METHOD})"
        else
          explain_log "Leftovers: skip (installed-match): ${base}"
        fi
      fi
      continue
    fi

    # Heuristic: only consider bundle-id looking names (or TeamID-prefixed container ids) unless allowlisted.
    # (com.vendor.App, net.vendor.App, org.vendor.App, etc)
    if [[ "$is_allowlisted" != "true" ]] && ! _leftovers_looks_like_bundle_id "$base"; then
      if [[ "$explain" == "true" && "$explain_skips" == "true" ]]; then
        explain_log "Leftovers: skip (non bundle-id name): ${p}"
      fi
      continue
    fi

    # Size threshold (bypass if allowlisted).
    local mb
    mb="$(_leftovers_to_int "$(_dir_mb "$p")")"
    if [[ "$is_allowlisted" != "true" ]] && [[ "$mb" -lt "$min_mb" ]]; then
      if [[ "$explain" == "true" && "$explain_skips" == "true" ]]; then
        explain_log "Leftovers: skip (below threshold ${min_mb}MB): ${mb}MB | ${p}"
      fi
      continue
    fi

    local mtime
    mtime="$(_path_mtime_human "$p")"

    any_in_target="true"

    log "LEFTOVER? ${mb}MB | modified: ${mtime} | owner: ${base} | path: ${p}"

    # Track for end-of-run summary.
    LEFTOVERS_FLAGGED_ITEMS+=("${mb}MB | modified: ${mtime} | owner: ${base} | ${p}")
    LEFTOVERS_FLAGGED_COUNT=$(( ${LEFTOVERS_FLAGGED_COUNT:-0} + 1 ))

    # Append to newline-delimited identifiers list (paths).
    LEFTOVERS_FLAGGED_IDS_LIST+="${p}"$'\n'

    if [[ "$explain" == "true" ]]; then
      if [[ "$is_allowlisted" == "true" ]]; then
        explain_log "  reason: explicit allowlist match"
      else
        explain_log "  reason: folder name resembles bundle id; bundle id not found among installed apps"
        if [[ "$report_only" == "true" ]]; then
          explain_log "  note: Preferences is report-only in v1.4.0 (no moves)"
        fi
      fi
    fi

    # Optional relocation:
    # - By default, Preferences is report-only (no moves).
    # - Allowlisted paths are treated as explicit opt-in and may be relocated even from Preferences.
    if [[ "$apply" == "true" ]]; then
      if [[ "$report_only" == "true" && "$is_allowlisted" != "true" ]]; then
        :
      else
        if _leftovers_confirm_move "${p}"; then
          _leftovers_move_to_backup "$p" "$backup_dir" || true
        else
          if [[ "$explain" == "true" ]]; then
            explain_log "Leftovers: user declined move: ${p}"
          fi
        fi
      fi
    fi
  done

  if [[ -n "$allowlist_norm_file" && -f "$allowlist_norm_file" ]]; then
    tmpfile_cleanup "$allowlist_norm_file"
  fi

  [[ "$any_in_target" == "true" ]]
}
