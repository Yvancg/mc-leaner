# shellcheck shell=bash
# ----------------------------
# Explain helper
# ----------------------------
_startup_explain() {
  local explain="$1"; shift || true
  [[ "${explain}" == "true" ]] || return 0

  # Runner is expected to provide explain_log; fall back to log when needed.
  if command -v explain_log >/dev/null 2>&1; then
    explain_log "$@"
  else
    log "EXPLAIN: $*"
  fi
}

# ----------------------------
# System domain detection helper
# ----------------------------
_startup_is_system_domain_plist() {
  # System domain: Apple-managed launchd surfaces under /System/Library.
  # Safety: read-only classification.
  local plist="$1"
  [[ "${plist}" == /System/Library/LaunchDaemons/* || "${plist}" == /System/Library/LaunchAgents/* ]]
}

# ----------------------------
# Attribution helpers
# ----------------------------
_startup_is_apple_owner() {
  # Apple-owned identifiers (best-effort).
  # Keep this strict to avoid mis-attributing third-party items that merely contain "apple".
  local label="$1"
  [[ "${label}" == com.apple.* ]] && return 0
  [[ "${label}" == group.com.apple.* ]] && return 0
  return 1
}

# Conservative static owner attribution for known label prefixes (no fuzzy matching)
_startup_label_prefix_owner() {
  # Purpose: Conservative static owner attribution when inventory cannot resolve a label.
  # Safety: Explicit mapping only (no fuzzy matching). Intended to reduce Unknown for common vendors.
  # Output: "<owner>|label-prefix-map|medium" or empty string when no match.
  local label="$1"

  case "$label" in
    com.dropbox.*)
      echo "Dropbox|label-prefix-map|medium"
      return 0
      ;;
    us.zoom.*)
      echo "Zoom|label-prefix-map|medium"
      return 0
      ;;
    com.malwarebytes.*)
      echo "Malwarebytes|label-prefix-map|medium"
      return 0
      ;;
    com.bitdefender.*)
      echo "Bitdefender|label-prefix-map|medium"
      return 0
      ;;
    com.google.keystone.*|com.google.GoogleUpdater.*)
      echo "Google Keystone|label-prefix-map|medium"
      return 0
      ;;
    *)
      :
      ;;
  esac

  echo ""
}

_startup_plist_extract_raw() {
  # Usage: _startup_plist_extract_raw <plist> <keypath>
  # Returns the value as a raw scalar when possible, otherwise empty.
  local plist="$1" keypath="$2"
  /usr/bin/plutil -extract "${keypath}" raw -o - "${plist}" 2>/dev/null || true
}

_startup_plist_extract_xml() {
  # Usage: _startup_plist_extract_xml <plist> <keypath>
  # Returns an XML representation (useful for dict/array/bool presence checks), otherwise empty.
  local plist="$1" keypath="$2"
  /usr/bin/plutil -extract "${keypath}" xml1 -o - "${plist}" 2>/dev/null || true
}

# Conservative full-plist XML fallback helpers
_startup_plist_to_xml() {
  # Usage: _startup_plist_to_xml <plist>
  # Purpose: Convert a plist to XML for fallback parsing.
  # Safety: Read-only.
  local plist="$1"
  /usr/bin/plutil -convert xml1 -o - "${plist}" 2>/dev/null || true
}


_startup_infer_timing_from_plist() {
  # Heuristic timing: boot | login | on-demand.
  local plist="$1"

  if [[ "${plist}" == /Library/LaunchDaemons/* || "${plist}" == /System/Library/LaunchDaemons/* ]]; then
    echo "boot"
    return 0
  fi

  # Agents are usually login unless clearly on-demand.
  # Infer on-demand when BOTH RunAtLoad and KeepAlive keys are absent.
  local runatload="" keepalive_xml=""
  runatload="$(_startup_plist_extract_raw "${plist}" RunAtLoad | tr -d '[:space:]')"
  keepalive_xml="$(_startup_plist_extract_xml "${plist}" KeepAlive)"

  if [[ -z "${runatload}" && -z "${keepalive_xml}" ]]; then
    echo "on-demand"
  else
    echo "login"
  fi
}

_startup_plist_label() {
  # Best-effort: Label key or plist basename.
  local plist="$1"
  local label=""

  label="$(_startup_plist_extract_raw "${plist}" Label | sed 's/^\s*//;s/\s*$//')"
  if [[ -n "${label}" ]]; then
    { printf '%s\n' "${label}"; } 2>/dev/null || true
  else
    { basename "${plist}" | sed 's/\.plist$//'; } 2>/dev/null || true
  fi
}

_startup_plist_exec() {
  # Best-effort: Program or first ProgramArguments element.
  # Performance: keep raw plutil extracts on the fast path; only convert to full XML once if needed.
  local plist="$1"
  local program="" argv0="" xml=""

  program="$(_startup_plist_extract_raw "${plist}" Program | sed 's/^\s*//;s/\s*$//')"
  if [[ -n "${program}" ]]; then
    { printf '%s\n' "${program}"; } 2>/dev/null || true
    return 0
  fi

  # Use ProgramArguments[0] when present.
  argv0="$(_startup_plist_extract_raw "${plist}" ProgramArguments.0 | sed 's/^\s*//;s/\s*$//')"
  if [[ -n "${argv0}" ]]; then
    { printf '%s\n' "${argv0}"; } 2>/dev/null || true
    return 0
  fi

  # Fallback: some plists use BundleProgram.
  program="$(_startup_plist_extract_raw "${plist}" BundleProgram | sed 's/^\s*//;s/\s*$//')"
  if [[ -n "${program}" ]]; then
    { printf '%s\n' "${program}"; } 2>/dev/null || true
    return 0
  fi

  # Fallback: XPC services sometimes declare a ServiceExecutable.
  program="$(_startup_plist_extract_raw "${plist}" XPCService.ServiceExecutable | sed 's/^\s*//;s/\s*$//')"
  if [[ -n "${program}" ]]; then
    { printf '%s\n' "${program}"; } 2>/dev/null || true
    return 0
  fi

  # Next fallback: targeted XML extraction for ProgramArguments (avoid full-plist conversion when possible).
  # Behavior: best-effort only; preserves existing precedence and outputs.
  local pa_xml=""
  pa_xml="$(_startup_plist_extract_xml "${plist}" ProgramArguments)"
  if [[ -n "${pa_xml}" ]]; then
    argv0="$({ printf '%s' "${pa_xml}"; } 2>/dev/null | sed -n 's/.*<string>\([^<]*\)<\/string>.*/\1/p; q' 2>/dev/null || true)"
    argv0="$(printf '%s' "${argv0}" | sed 's/^\s*//;s/\s*$//')"
    if [[ -n "${argv0}" ]]; then
      { printf '%s\n' "${argv0}"; } 2>/dev/null || true
      return 0
    fi
  fi

  # Final fallback: convert the plist to XML once and do best-effort parsing.
  xml="$(_startup_plist_to_xml "${plist}")"
  if [[ -n "${xml}" ]]; then
    program="$({ printf '%s' "${xml}"; } 2>/dev/null \
      | sed -n 's/.*<key>Program<\/key>[[:space:]]*<string>\([^<]*\)<\/string>.*/\1/p; q' 2>/dev/null \
      || true)"
    program="$(printf '%s' "${program}" | sed 's/^\s*//;s/\s*$//')"
    if [[ -n "${program}" ]]; then
      { printf '%s\n' "${program}"; } 2>/dev/null || true
      return 0
    fi

    argv0="$({ printf '%s' "${xml}"; } 2>/dev/null \
      | tr '\n' ' ' 2>/dev/null \
      | sed -n 's/.*<key>ProgramArguments<\/key>[[:space:]]*<array>\(.*\)<\/array>.*/\1/p' 2>/dev/null \
      | sed -n 's/.*<string>\([^<]*\)<\/string>.*/\1/p; q' 2>/dev/null \
      || true)"
    argv0="$(printf '%s' "${argv0}" | sed 's/^\s*//;s/\s*$//')"
    if [[ -n "${argv0}" ]]; then
      { printf '%s\n' "${argv0}"; } 2>/dev/null || true
      return 0
    fi

    program="$({ printf '%s' "${xml}"; } 2>/dev/null \
      | sed -n 's/.*<key>ServiceExecutable<\/key>[[:space:]]*<string>\([^<]*\)<\/string>.*/\1/p; q' 2>/dev/null \
      || true)"
    program="$(printf '%s' "${program}" | sed 's/^\s*//;s/\s*$//')"
    if [[ -n "${program}" ]]; then
      { printf '%s\n' "${program}"; } 2>/dev/null || true
      return 0
    fi
  fi

  { printf '%s\n' ""; } 2>/dev/null || true
}

_startup_inventory_owner() {
  # Attribution (inventory-first when available).
  # Output: "<owner>|<how>|<confidence>".
  local label="$1"
  local exec_path="$2"

  if _startup_is_apple_owner "${label}"; then
    { printf '%s\n' "Apple (system)|label-prefix|high"; } 2>/dev/null || true
    return 0
  fi

  local meta=""
  if declare -F inventory_owner_lookup_meta >/dev/null 2>&1; then
    meta="$(inventory_owner_lookup_meta "${label}" "${exec_path}" "${INVENTORY_INDEX_FILE:-}" 2>/dev/null || true)"
  fi

  if [[ -n "$meta" ]]; then
    local owner="" how="" conf=""
    owner="${meta%%$'\t'*}"
    how="${meta#*$'\t'}"; how="${how%%$'\t'*}"
    conf="${meta##*$'\t'}"
    if [[ -n "$owner" && "$owner" != "Unknown" ]]; then
      { printf '%s\n' "${owner}|${how}|${conf}"; } 2>/dev/null || true
      return 0
    fi
  fi

  if declare -F inventory_lookup_brew_service_owner >/dev/null 2>&1; then
    local brew_owner=""
    brew_owner="$(inventory_lookup_brew_service_owner "${label}" 2>/dev/null || true)"
    if [[ -n "${brew_owner}" ]]; then
      { printf '%s\n' "Homebrew (${brew_owner})|brew-service|medium"; } 2>/dev/null || true
      return 0
    fi
  fi

  # Fallback: explicit label-prefix owner map (static; not inventory-backed).
  local mapped=""
  mapped="$(_startup_label_prefix_owner "${label}")"
  if [[ -n "$mapped" ]]; then
    { printf '%s\n' "$mapped"; } 2>/dev/null || true
    return 0
  fi

  { printf '%s\n' "Unknown|none|low"; } 2>/dev/null || true
}

# ----------------------------
# Impact scoring (v2.2.0)
# ----------------------------
_startup_lc() {
  # Lowercase helper (bash 3.2 compatible)
  { printf '%s\n' "$1"; } 2>/dev/null | tr '[:upper:]' '[:lower:]'
}

_startup_infer_impact() {
  # Best-effort impact attribution. Output: low | medium | high
  # Inputs: timing label exec_path owner conf
  local timing="$1" label="$2" exec_path="$3" owner="$4" conf="$5"

  local score=0

  # Timing
  case "${timing}" in
    boot) score=$((score + 3)) ;;
    login) score=$((score + 2)) ;;
    on-demand) score=$((score + 0)) ;;
    *) score=$((score + 0)) ;;
  esac

  # Ownership / trust
  if [[ "${owner}" == "Apple (system)" && "${conf}" == "high" ]]; then
    score=$((score - 4))
  elif [[ "${owner}" == "Unknown" ]]; then
    score=$((score + 3))
  else
    case "${conf}" in
      low) score=$((score + 2)) ;;
      medium) score=$((score + 1)) ;;
      *) : ;;
    esac
  fi

  # Binary location (exec path)
  if [[ -z "${exec_path}" || "${exec_path}" == "-" ]]; then
    score=$((score + 1))
  elif [[ "${exec_path}" == /System/* || "${exec_path}" == /usr/libexec/* ]]; then
    score=$((score - 2))
  elif [[ "${exec_path}" == /Applications/* ]]; then
    score=$((score + 1))
  elif [[ "${exec_path}" == /Users/* || "${exec_path}" == /Library/* ]]; then
    score=$((score + 2))
  fi

  # Known heavy categories (take max; do not sum)
  local hay
  hay="$( _startup_lc "${label} ${exec_path}" )"
  local cat=0

  # virtualization
  if grep -Eq '(vmware|virtualbox|parallels|qemu|utm)' <<< "${hay}"; then
    cat=3
  # sync / backup / cloud drive
  elif grep -Eq '(dropbox|onedrive|google drive|googledrive|box|nextcloud|sync)' <<< "${hay}"; then
    cat=2
  # security / endpoint / vpn
  elif grep -Eq '(crowdstrike|falcon|sentinelone|carbonblack|defender|symantec|sophos|antivirus|malware|vpn|zscaler|globalprotect|paloalto)' <<< "${hay}"; then
    cat=2
  # dev tooling
  elif grep -Eq '(docker|k8s|kubernetes|colima|rancher|homebrew|brew)' <<< "${hay}"; then
    cat=1
  fi

  score=$((score + cat))

  # Map score to impact
  local impact="low"
  if [[ ${score} -ge 6 ]]; then
    impact="high"
  elif [[ ${score} -ge 2 ]]; then
    impact="medium"
  fi

  # Caps and overrides
  if [[ "${timing}" == "on-demand" && "${impact}" == "high" ]]; then
    impact="medium"
  fi

  if [[ ( -z "${exec_path}" || "${exec_path}" == "-" ) && "${owner}" != "Unknown" && "${impact}" == "high" ]]; then
    impact="medium"
  fi

  if [[ "${owner}" == "Apple (system)" && "${conf}" == "high" && "${impact}" == "high" ]]; then
    impact="medium"
  fi

  if [[ "${owner}" == "Unknown" && "${timing}" == "boot" ]]; then
    impact="high"
  fi

  echo "${impact}"
}

_startup_estimate_seconds() {
  # Best-effort seconds estimate based on timing + impact.
  # Output: integer seconds as a string.
  local timing="$1" impact="$2"

  case "${timing}" in
    boot)
      case "${impact}" in
        high) echo "6" ;;
        medium) echo "3" ;;
        low|*) echo "1" ;;
      esac
      ;;
    login)
      case "${impact}" in
        high) echo "4" ;;
        medium) echo "2" ;;
        low|*) echo "1" ;;
      esac
      ;;
    on-demand|*)
      echo "0"
      ;;
  esac
}

# ----------------------------
# Output
# ----------------------------
_startup_emit_item() {
  # Inputs: explain timing source label exec_path owner how conf impact impact_s
  local explain="$1" timing="$2" source="$3" label="$4" exec_path="$5" owner="$6" how="$7" conf="$8" impact="$9" impact_s="${10:-}"

  if [[ -z "${exec_path}" ]]; then
    exec_path="-"
  fi

  if [[ -z "${impact}" ]]; then
    impact="low"
  fi

  if [[ -z "${impact_s}" ]]; then
    impact_s="0"
  fi

  log "STARTUP? ${timing} | source: ${source} | owner: ${owner} | conf: ${conf} | impact: ${impact} | impact_s: ${impact_s} | label: ${label} | exec: ${exec_path}"
  _startup_explain "${explain}" "Startup item | timing=${timing} | source=${source} | label=${label} | exec=${exec_path} | attribution=${how} | confidence=${conf} | impact_s=${impact_s}"
}
