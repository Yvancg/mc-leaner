# shellcheck shell=bash
# ----------------------------
# Collectors
# ----------------------------
_startup_scan_launchd_dir() {
  # Inputs: explain explain_system dir source
  local explain="$1" explain_system="$2" dir="$3" source="$4"
  [[ -d "${dir}" ]] || return 0

  local plist="" label="" exec_path="" timing="" owner_meta="" owner="" how="" conf="" scope=""

  # Compute scope once per directory
  case "${dir}" in
    /Library/*|/System/Library/*)
      scope="system"
      ;;
    "${HOME}"/*)
      scope="user"
      ;;
    *)
      scope="user"
      ;;
  esac

  while IFS= read -r -d '' plist; do
    local is_system_domain="false"
    if _startup_is_system_domain_plist "${plist}"; then
      is_system_domain="true"
    fi

    if [[ "${is_system_domain}" == "true" ]]; then
      # Shallow system-domain path:
      # - avoid expensive plist parsing and exec resolution
      # - never flag
      # - only emit per-item output when explicitly requested
      label="$(basename "${plist}" | sed 's/\.plist$//')"
      exec_path="-"
      if [[ "${plist}" == /System/Library/LaunchDaemons/* ]]; then
        timing="boot"
      else
        timing="login"
      fi
      owner="Apple (system)"
      how="system-domain"
      conf="high"
      local impact="low"

      if [[ "${explain_system}" == "true" ]]; then
        _startup_emit_item "${explain}" "${timing}" "${source}" "${label}" "${exec_path}" "${owner}" "${how}" "${conf}" "${impact}"
      fi

      # Emit SERVICE? record even when per-item output is suppressed.
      service_emit_record "${scope}" "${timing}" "${owner}" "" "${label}"
      STARTUP_CHECKED=$((STARTUP_CHECKED + 1))
      continue
    fi

    # Non-system domain: full extraction and attribution.
    label="$(_startup_plist_label "${plist}")"
    exec_path="$(_startup_plist_exec "${plist}")"
    timing="$(_startup_infer_timing_from_plist "${plist}")"

    owner_meta="$(_startup_inventory_owner "${label}" "${exec_path}")"
    owner="${owner_meta%%|*}"
    how="${owner_meta#*|}"; how="${how%%|*}"
    conf="${owner_meta##*|}"

    local impact=""
    local impact_s=""
    impact="$(_startup_infer_impact "${timing}" "${label}" "${exec_path}" "${owner}" "${conf}")"
    impact_s="$(_startup_estimate_seconds "${timing}" "${impact}")"

    _startup_emit_item "${explain}" "${timing}" "${source}" "${label}" "${exec_path}" "${owner}" "${how}" "${conf}" "${impact}" "${impact_s}"

    # Emit SERVICE? v2.3.0 contract-lock record (shared emitter: scope persistence owner network_facing label)
    service_emit_record "${scope}" "${timing}" "${owner}" "" "${label}"

    STARTUP_CHECKED=$((STARTUP_CHECKED + 1))

    # Flagging rules (visibility only):
    # - Never flag Apple system
    # - Suppress unknown flags for /System/Library/LaunchDaemons
    # - Flag only Unknown owners
    if [[ "${owner}" == "Unknown" ]]; then
      if [[ "${plist}" == /System/Library/LaunchDaemons/* ]]; then
        _startup_explain "${explain}" "Startup flag suppressed | reason=system-domain | plist=${plist}"
      else
        STARTUP_FLAGGED=$((STARTUP_FLAGGED + 1))
        STARTUP_UNKNOWN=$((STARTUP_UNKNOWN + 1))
        STARTUP_FLAGGED_IDS+=("${label:-$plist}")

        if [[ "${impact}" == "high" ]]; then
          STARTUP_IMPACT_HIGH=$((STARTUP_IMPACT_HIGH + 1))
        fi

        # Surface breakdown for run summary
        # Treat "on-demand" as login surface for summary purposes.
        if [[ "${timing}" == "boot" ]]; then
          STARTUP_BOOT_FLAGGED=$((STARTUP_BOOT_FLAGGED + 1))
        else
          STARTUP_LOGIN_FLAGGED=$((STARTUP_LOGIN_FLAGGED + 1))
        fi
      fi
    fi

  done < <(find "${dir}" -maxdepth 1 -type f -name '*.plist' -print0 2>/dev/null)
}

_startup_scan_login_items() {
  # Best-effort: if osascript is unavailable or fails, skip.
  local explain="$1"

  if [[ ! -x /usr/bin/osascript ]]; then
    _startup_explain "${explain}" "Startup: Login Items: osascript not available; skipping"
    return 0
  fi

  local items
  items="$(/usr/bin/osascript 2>/dev/null <<'APPLESCRIPT'
try
  tell application "System Events"
    set loginItems to every login item
    repeat with li in loginItems
      set nm to the name of li
      if nm is not missing value then
        do shell script "echo " & quoted form of nm
      end if
    end repeat
  end tell
end try
APPLESCRIPT
)" || true

  [[ -n "${items}" ]] || return 0

  local line="" label="" exec_path="" timing="login" owner_meta="" owner="" how="" conf=""

  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue

    label="${line}"
    exec_path="" # Not reliably obtainable without additional calls.

    owner_meta="$(_startup_inventory_owner "${label}" "${exec_path}")"
    owner="${owner_meta%%|*}"
    how="${owner_meta#*|}"; how="${how%%|*}"
    conf="${owner_meta##*|}"

    # Conservative fallback for LoginItems: exact label mapping (explicit only).
    if [[ "${owner}" == "Unknown" ]]; then
      case "${label}" in
        Dropbox)
          owner="Dropbox"
          how="label-exact-map"
          conf="medium"
          ;;
        *)
          :
          ;;
      esac
    fi

    local impact=""
    local impact_s=""
    impact="$(_startup_infer_impact "${timing}" "${label}" "${exec_path}" "${owner}" "${conf}")"
    impact_s="$(_startup_estimate_seconds "${timing}" "${impact}")"

    _startup_emit_item "${explain}" "${timing}" "LoginItem" "${label}" "${exec_path}" "${owner}" "${how}" "${conf}" "${impact}" "${impact_s}"

    # Emit SERVICE? v2.3.0 contract-lock record for login items (shared emitter: scope persistence owner network_facing label)
    service_emit_record "user" "login" "${owner}" "" "${label}"

    STARTUP_CHECKED=$((STARTUP_CHECKED + 1))
    if [[ "${owner}" == "Unknown" ]]; then
      STARTUP_FLAGGED=$((STARTUP_FLAGGED + 1))
      STARTUP_UNKNOWN=$((STARTUP_UNKNOWN + 1))
      STARTUP_FLAGGED_IDS+=("${label}")
      STARTUP_LOGIN_FLAGGED=$((STARTUP_LOGIN_FLAGGED + 1))
      if [[ "${impact}" == "high" ]]; then
        STARTUP_IMPACT_HIGH=$((STARTUP_IMPACT_HIGH + 1))
      fi
    fi
  done <<<"${items}"
}
