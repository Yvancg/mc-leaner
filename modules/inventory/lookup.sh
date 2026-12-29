# shellcheck shell=bash

inventory_lookup() {
  # Public: lookup by key in index.
  # Usage: inventory_lookup "com.apple.Safari"
  # Output: name\tsource\tapp_path (empty if not found)
  local key="$1"
  # Defensive: ignore empty keys and sanitize tabs/newlines to keep TSV/awk safe.
  if [[ -z "$key" ]]; then
    return 1
  fi
  key="${key//$'\t'/ }"
  key="${key//$'\n'/ }"
  key="${key//$'\r'/ }"

  if [[ "${INVENTORY_READY}" != "true" || -z "${INVENTORY_INDEX_FILE}" || ! -f "${INVENTORY_INDEX_FILE}" ]]; then
    return 1
  fi

  if [[ "$INVENTORY_CACHE_READY" == "true" ]]; then
    if [[ -n "${INVENTORY_CACHE_HITS["$key"]+x}" ]]; then
      printf '%s\n' "${INVENTORY_CACHE_HITS["$key"]}"
      return 0
    fi
  fi

  local line
  line="$(awk -F'\t' -v k="$key" '$1==k {print $2"\t"$3"\t"$4; found=1; exit} END{exit(found?0:1)}' "$INVENTORY_INDEX_FILE" 2>/dev/null)" || return 1

  # Normalize display name when we have strong static signals (vendor subfolder or explicit bundle prefix).
  if declare -F inventory_normalize_owner_name >/dev/null 2>&1; then
    local hit_name hit_source hit_path
    IFS=$'\t' read -r hit_name hit_source hit_path <<< "$line"
    hit_name="$(inventory_normalize_owner_name "$hit_name" "$key" "$hit_path" 2>/dev/null || printf '%s' "$hit_name")"
    line="${hit_name}"$'\t'"${hit_source}"$'\t'"${hit_path}"
  fi

  if [[ "$INVENTORY_CACHE_READY" == "true" ]]; then
    INVENTORY_CACHE_HITS["$key"]="$line"
  fi

  printf '%s\n' "$line"
}

inventory_lookup_owner_by_bundle_id() {
  # Public: return owner name for a bundle id (best-effort)
  local bundle_id="${1:-}"
  [[ -n "$bundle_id" ]] || return 1

  local hit
  if hit="$(inventory_lookup "$bundle_id" 2>/dev/null)"; then
    local hit_name hit_source hit_path
    IFS=$'\t' read -r hit_name hit_source hit_path <<< "$hit"
    [[ -n "$hit_name" ]] || return 1
    printf '%s' "$hit_name"
    return 0
  fi

  return 1
}

inventory_lookup_owner_by_path() {
  # Public: return owner name for an app path or path inside an app bundle
  local p="${1:-}"
  [[ -n "$p" ]] || return 1

  local hit
  if hit="$(inventory_lookup "path:$p" 2>/dev/null)"; then
    local hit_name hit_source hit_path
    IFS=$'\t' read -r hit_name hit_source hit_path <<< "$hit"
    [[ -n "$hit_name" ]] || return 1
    printf '%s' "$hit_name"
    return 0
  fi

  if [[ "$p" == *".app/"* ]]; then
    local app_dir
    app_dir="${p%%.app/*}.app"
    if [[ -n "$app_dir" ]] && hit="$(inventory_lookup "path:$app_dir" 2>/dev/null)"; then
      local hit_name hit_source hit_path
      IFS=$'\t' read -r hit_name hit_source hit_path <<< "$hit"
      [[ -n "$hit_name" ]] || return 1
      printf '%s' "$hit_name"
      return 0
    fi
  fi

  return 1
}

inventory_lookup_owner_by_name() {
  # Public: return owner name for a fuzzy app name
  local name="${1:-}"
  [[ -n "$name" ]] || return 1

  local hit
  if hit="$(inventory_lookup "$name" 2>/dev/null)"; then
    local hit_name hit_source hit_path
    IFS=$'\t' read -r hit_name hit_source hit_path <<< "$hit"
    [[ -n "$hit_name" ]] || return 1
    printf '%s' "$hit_name"
    return 0
  fi

  local key
  key="$(_inventory_normalize_app_key "$name")"
  if [[ -n "$key" ]] && hit="$(inventory_lookup "$key" 2>/dev/null)"; then
    local hit_name hit_source hit_path
    IFS=$'\t' read -r hit_name hit_source hit_path <<< "$hit"
    [[ -n "$hit_name" ]] || return 1
    printf '%s' "$hit_name"
    return 0
  fi

  return 1
}

inventory_lookup_brew_service_owner() {
  # Public: return owner name for a Homebrew service label
  local label="${1:-}"
  [[ -n "$label" ]] || return 1

  local formula=""
  case "$label" in
    homebrew.mxcl.*)
      formula="${label#homebrew.mxcl.}"
      ;;
    *)
      return 1
      ;;
  esac

  [[ -n "$formula" ]] || return 1

  local hit
  if hit="$(inventory_lookup "brew:formula:$formula" 2>/dev/null)"; then
    local hit_name hit_source hit_path
    IFS=$'\t' read -r hit_name hit_source hit_path <<< "$hit"
    [[ -n "$hit_name" ]] || return 1
    printf '%s' "$hit_name"
    return 0
  fi

  return 1
}

resolve_owner_from_path() {
  # Public: best-effort owner resolution.
  # Prints: owner_name|owner_key|owner_source|installed(true/false)
  local p="$1"
  local owner_name="Unknown"
  local owner_key=""
  local owner_source=""
  local installed="false"

  if [[ "${INVENTORY_READY}" != "true" ]]; then
    echo "${owner_name}|${owner_key}|${owner_source}|${installed}"
    return 0
  fi

  # 0) If the path is inside an app bundle, try a direct path-based lookup first.
  # This helps when we are given deep paths like:
  #   /Applications/Foo.app/Contents/...
  # Inventory indexes both the visible app path and the resolved target for symlinked apps.
  if [[ "$p" == *".app/"* ]]; then
    local app_dir
    app_dir="${p%%.app/*}.app"
    if [[ -n "$app_dir" ]]; then
      local hit
      if hit="$(inventory_lookup "path:$app_dir" 2>/dev/null)"; then
        local hit_name hit_source hit_path
        IFS=$'\t' read -r hit_name hit_source hit_path <<< "$hit"
        owner_name="$hit_name"
        owner_key="path:$app_dir"
        owner_source="$hit_source"
        installed="true"
        echo "${owner_name}|${owner_key}|${owner_source}|${installed}"
        return 0
      fi
    fi
  fi

  # 1) Bundle-id like paths (Containers, Group Containers, bundle-id cache folders)
  # Containers: ~/Library/Containers/<bundle-id>/...
  if [[ "$p" == *"/Library/Containers/"* ]]; then
    local rest
    rest="${p#*/Library/Containers/}"
    owner_key="${rest%%/*}"
  elif [[ "$p" == *"/Library/Group Containers/"* ]]; then
    local rest
    rest="${p#*/Library/Group Containers/}"
    owner_key="${rest%%/*}"
  else
    # ~/Library/Caches/<something>
    if [[ "$p" == "$HOME/Library/Caches/"* ]]; then
      local rest
      rest="${p#"$HOME/Library/Caches/"}"
      owner_key="${rest%%/*}"
    fi
  fi

  if [[ -n "$owner_key" ]]; then
    # If key contains path separators, ignore
    if [[ "$owner_key" == *"/"* ]]; then
      owner_key=""
    fi
  fi

  # Normalize common bundle-id variants so we can match inventory keys.
  # Examples:
  #   EQHXZ8M8AV.group.com.google.drivefs -> com.google.drivefs
  #   group.net.whatsapp.WhatsApp.shared -> net.whatsapp.WhatsApp.shared
  #   6N38VWS5BX.ru.keepcoder.Telegram -> ru.keepcoder.Telegram
  local owner_key_norm1=""
  local owner_key_norm2=""
  if [[ -n "$owner_key" ]]; then
    # Strip Team ID prefix if present (10 chars + dot)
    if [[ "$owner_key" =~ ^[A-Z0-9]{10}\.(.+)$ ]]; then
      owner_key_norm1="${BASH_REMATCH[1]}"
    fi
    # Strip leading group.
    if [[ "$owner_key" == group.* ]]; then
      owner_key_norm2="${owner_key#group.}"
    elif [[ -n "$owner_key_norm1" && "$owner_key_norm1" == group.* ]]; then
      owner_key_norm2="${owner_key_norm1#group.}"
    fi
  fi

  # 2) If not found, infer app from /Applications/<Name>.app
  if [[ -z "$owner_key" && "$p" == /Applications/*".app"* ]]; then
    local app_base after
    after="${p#/Applications/}"
    app_base="${after%%/*}"
    owner_key="$(_inventory_normalize_app_key "$app_base")"
  fi

  if [[ -n "$owner_key" ]]; then
    local hit

    # Try exact key first.
    if hit="$(inventory_lookup "$owner_key" 2>/dev/null)"; then
      local hit_name hit_source hit_path
      IFS=$'\t' read -r hit_name hit_source hit_path <<< "$hit"
      owner_name="$hit_name"
      owner_source="$hit_source"
      installed="true"
    # Then try normalized variants.
    elif [[ -n "$owner_key_norm1" ]] && hit="$(inventory_lookup "$owner_key_norm1" 2>/dev/null)"; then
      local hit_name hit_source hit_path
      IFS=$'\t' read -r hit_name hit_source hit_path <<< "$hit"
      owner_name="$hit_name"
      owner_key="$owner_key_norm1"
      owner_source="$hit_source"
      installed="true"
    elif [[ -n "$owner_key_norm2" ]] && hit="$(inventory_lookup "$owner_key_norm2" 2>/dev/null)"; then
      local hit_name hit_source hit_path
      IFS=$'\t' read -r hit_name hit_source hit_path <<< "$hit"
      owner_name="$hit_name"
      owner_key="$owner_key_norm2"
      owner_source="$hit_source"
      installed="true"
    else
      # If it looks like a bundle id, report it (sanitized/capped for display).
      local display
      display="$(_inventory_sanitize_tsv "$owner_key")"
      if [[ ${#display} -gt 120 ]]; then
        display="${display:0:117}..."
      fi
      owner_name="$display"
      owner_source="unknown"
      installed="false"
    fi
  fi

  echo "${owner_name}|${owner_key}|${owner_source}|${installed}"
}
