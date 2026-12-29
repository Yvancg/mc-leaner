# shellcheck shell=bash
#
# ----------------------------
# Logging Helpers
# ----------------------------
_inventory_log() {
  # Purpose: Centralize inventory logging.
  # Safety: Logging only.
  if command -v log >/dev/null 2>&1; then
    # shellcheck disable=SC2154
    log "$@"
  else
    # Ignore EPIPE when downstream closes early.
    { printf '%s\n' "$*"; } 2>/dev/null || true
  fi
}

_inventory_debug() {
  # Purpose: Best-effort verbose logging when --explain is enabled.
  # Safety: Logging only.
  if [[ "${EXPLAIN:-false}" == "true" ]]; then
    _inventory_log "Inventory (explain): $*"
  fi
}

_inventory_redact_tmp_path() {
  # Purpose: Avoid printing raw temp paths in logs.
  # Behavior:
  #   - When EXPLAIN=true: return a redacted form using only the basename, prefixed with ".../".
  #   - Otherwise: return the literal string "redacted".
  # Safety: Logging-only helper.
  redact_path_for_log "${1:-}" "${EXPLAIN:-false}"
}

#
# ----------------------------
# Temp Files
# ----------------------------
_inventory_tmpfile() {
  # Purpose: Create a temp file (template first, then fallback).
  local f=""
  f="$(tmpfile_new "mc-leaner.inventory")"
  echo "$f"
}

# ----------------------------
# TSV Helpers
# ----------------------------
_inventory_sanitize_tsv() {
  # Purpose: Sanitize a field so it is safe to write into a TSV.
  local s="$1"
  s="${s//$'\t'/ }"
  s="${s//$'\n'/ }"
  s="${s//$'\r'/ }"
  echo "$s"
}

# ----------------------------
# Lookup Cache
# ----------------------------
_inventory_enable_cache_if_supported() {
  # Purpose: Enable an associative-array lookup cache when Bash supports it (>= 4).
  if [[ -n "${BASH_VERSINFO:-}" && "${BASH_VERSINFO[0]:-0}" -ge 4 ]]; then
    # Re-declare each time to ensure correct type, then clear.
    unset -v INVENTORY_CACHE_HITS 2>/dev/null || true
    # shellcheck disable=SC2034
    declare -gA INVENTORY_CACHE_HITS
    INVENTORY_CACHE_READY="true"
  else
    INVENTORY_CACHE_READY="false"
  fi
}

# ----------------------------
# App Metadata
# ----------------------------
_inventory_bundle_id_for_app() {
  # Purpose: Return the bundle id for an app bundle (best-effort).
  # Performance: Prefer a direct Info.plist read (cheap) and only fall back to mdls (heavier).
  local app_path="$1"
  local bid=""

  local plist="${app_path}/Contents/Info.plist"
  if [[ -f "${plist}" ]]; then
    bid="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${plist}" 2>/dev/null || true)"
  fi

  if [[ -z "${bid}" ]]; then
    bid="$(mdls -name kMDItemCFBundleIdentifier -raw "${app_path}" 2>/dev/null || true)"
    if [[ "${bid}" == "(null)" ]]; then
      bid=""
    fi
  fi

  printf '%s' "${bid}"
}

# ----------------------------
# Index Writers
# ----------------------------
_inventory_add_row() {
  # kind source name bundle_id app_path brew_id
  local kind="$1"; shift
  local source="$1"; shift
  local name="$1"; shift
  local bundle_id="$1"; shift
  local app_path="$1"; shift
  local brew_id="$1"; shift

  name="$(_inventory_sanitize_tsv "$name")"
  bundle_id="$(_inventory_sanitize_tsv "$bundle_id")"
  app_path="$(_inventory_sanitize_tsv "$app_path")"
  brew_id="$(_inventory_sanitize_tsv "$brew_id")"

  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$kind" "$source" "$name" "$bundle_id" "$app_path" "$brew_id" >> "$INVENTORY_FILE"
}

_inventory_add_index() {
  # key name source app_path
  local key="$1"; shift
  local name="$1"; shift
  local source="$1"; shift
  local app_path="$1"; shift

  key="$(_inventory_sanitize_tsv "$key")"
  name="$(_inventory_sanitize_tsv "$name")"
  app_path="$(_inventory_sanitize_tsv "$app_path")"

  # Defensive: `name` must be human-readable. If it accidentally carries a path key,
  # normalize it back to an app-like display name.
  if [[ "$name" == path:* ]]; then
    local p_from_name base_from_name
    p_from_name="${name#path:}"
    base_from_name="$(basename "$p_from_name" 2>/dev/null || true)"
    base_from_name="${base_from_name%.app}"
    if [[ -n "$base_from_name" ]]; then
      name="$base_from_name"
    fi
  fi

  if [[ -z "$key" ]]; then
    return 0
  fi

  printf '%s\t%s\t%s\t%s\n' "$key" "$name" "$source" "$app_path" >> "$INVENTORY_INDEX_FILE"
}

_inventory_normalize_app_key() {
  # Purpose: Normalize an app name into a conservative inventory key.
  # Safety: Conservative normalization reduces false-positive ownership matches.
  local s="$1"
  s="${s%.app}"
  # lowercase
  s="$(printf '%s' "$s" | tr '[:upper:]' '[:lower:]')"
  # strip spaces
  s="${s// /}"
  echo "$s"
}

# ----------------------------
# Owner Normalization Helpers
# ----------------------------
_inventory_titlecase_token() {
  # Purpose: Title-case a single token (ascii letters).
  # Example: "zoom" -> "Zoom"
  local t="${1:-}"
  [[ -n "${t}" ]] || { printf '%s' "${t}"; return 0; }
  local first rest
  first="$(printf '%s' "${t}" | cut -c1 | tr '[:lower:]' '[:upper:]')"
  rest="$(printf '%s' "${t}" | cut -c2- | tr '[:upper:]' '[:lower:]')"
  printf '%s' "${first}${rest}"
}

_inventory_owner_from_domainish_name() {
  # Purpose: Convert domain-like or reverse-DNS-like names into a stable vendor token.
  # Examples:
  #   "zoom.us" -> "Zoom"
  #   "com.bitdefender.agent" -> "Bitdefender"
  # Safety: Conservative; only transforms when there are no spaces and a dot is present.
  local s="${1:-}"

  # Trim
  s="$(printf '%s' "${s}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [[ -n "${s}" ]] || { printf '%s' ""; return 0; }

  # Preserve sentinel values
  if [[ "${s}" == "Unknown" || "${s}" == "Apple (system)" ]]; then
    printf '%s' "${s}"
    return 0
  fi

  # Only treat as domain-ish when there are no spaces and it contains at least one dot.
  if [[ "${s}" == *" "* || "${s}" != *.* ]]; then
    printf '%s' "${s}"
    return 0
  fi

  local token="${s}"

  # Drop common reverse-DNS prefixes.
  case "${token}" in
    com.*|org.*|net.*|io.*|app.*|co.*)
      token="${token#*.}"
      ;;
    *)
      :
      ;;
  esac

  # Take first segment.
  token="${token%%.*}"

  # Replace separators with spaces and take the first word.
  token="$(printf '%s' "${token}" | tr '_-' '  ' | awk '{print $1}')"

  if [[ -n "${token}" ]]; then
    _inventory_titlecase_token "${token}"
    return 0
  fi

  printf '%s' "${s}"
}

inventory_normalize_owner_name() {
  # Purpose: Normalize inventory display names to stable vendor-like owners when signals are strong.
  # Safety: Conservative; only normalizes when we can infer vendor from static paths or well-known bundle-id prefixes.
  # Contract:
  #   inventory_normalize_owner_name <name> <key> <app_path>
  # Output: normalized name (or original name when no safe normalization applies).

  local name="${1:-}"
  local key="${2:-}"
  local app_path="${3:-}"

  [[ -n "$name" ]] || { printf '%s' "$name"; return 0; }

  # 0) Generic normalization for domain-like or reverse-DNS-like names.
  # This handles cases like "zoom.us" without adding vendor-specific rules.
  name="$(_inventory_owner_from_domainish_name "${name}")"

  # 1) Strong signal: apps installed in a vendor subfolder under /Applications.
  # Example: /Applications/Bitdefender/AntivirusforMac.app -> vendor=Bitdefender
  if [[ "$app_path" == /Applications/*/*.app ]]; then
    local vendor_dir=""
    vendor_dir="$(basename "$(dirname "$app_path" 2>/dev/null)" 2>/dev/null || true)"
    if [[ -n "$vendor_dir" && "$vendor_dir" != "Applications" && "$vendor_dir" != "$name" ]]; then
      printf '%s' "$(_inventory_owner_from_domainish_name "${vendor_dir}")"
      return 0
    fi
  fi

  # 2) Targeted bundle-id prefixes where the on-disk name is often a component rather than the vendor.
  # Keep this list small and explicit; do not attempt to generalize all vendors.
  case "$key" in
    com.bitdefender.*)
      printf '%s' "Bitdefender"
      return 0
      ;;
    com.malwarebytes.*)
      printf '%s' "Malwarebytes"
      return 0
      ;;
    us.zoom.*)
      printf '%s' "Zoom"
      return 0
      ;;
    com.google.keystone.*|com.google.GoogleUpdater.*)
      printf '%s' "Google Keystone"
      return 0
      ;;
  esac

  printf '%s' "$name"
  return 0
}

