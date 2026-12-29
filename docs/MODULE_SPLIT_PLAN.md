# mc-leaner Module Splitting Plan

## Goal

Split the largest modules by concern without changing behavior, public function
names, global variable names, or the module output contract. Keep `npm`-style
checks (here: `bash scripts/ci.sh`) green at every step.

## Non-goals

- No logic changes, renames, or API changes.
- No splitting modules that are already single-concern (caches, intel, launchd,
  bins, disk, logs, permissions are each one `run_*_module` plus helpers).
- No changes to the end-of-run summary contract or JSON schema.

## Safety strategy

1. **Baseline first.** Run `bash scripts/ci.sh` and `bash tests/run.sh`. Save
   hashes of stdout/stderr for a representative invocation (e.g.
   `--mode permissions-only --json-file ... --no-gui --quiet`) to detect
   regressions.
2. **Loader pattern.** Keep `modules/<name>.sh` as a thin loader that sources
   `modules/<name>/*.sh` in original top-to-bottom order. `mc-leaner.sh`
   keeps sourcing `modules/<name>.sh`, so the entry point does not change.
3. **One module per commit.** Extract, run CI + tests, compare golden output,
   commit. Revert is one commit.
4. **Update CI globs** to also lint/test `modules/*/*.sh`.
5. **Preserve global init.** Move top-level variable initialization into a
   `state.sh` sourced first by the loader.

## Candidate modules (by size)

| Module | Lines | Split? | Reason |
|---|---|---|---|
| inventory.sh | 979 | Yes | Helpers, scan, lookup, run mixed |
| startup.sh | 804 | Yes | Helpers, scan, run mixed |
| leftovers.sh | 748 | Yes | Helpers, scan, run mixed |
| brew.sh | 613 | Optional | Helpers + run; smaller |
| caches.sh | 642 | No | Single `run_caches_module` |
| disk.sh | 508 | No | Single `run_disk_module` |
| others | < 540 | No | Already focused |

## Proposed split: inventory

Directory: `modules/inventory/`

- `state.sh` - INVENTORY_* globals (lines ~50-67).
- `core.sh` - _inventory_log, _inventory_debug, _inventory_redact_tmp_path,
  _inventory_tmpfile, _inventory_sanitize_tsv, _inventory_enable_cache_if_supported,
  _inventory_bundle_id_for_app, _inventory_add_row, _inventory_add_index,
  _inventory_normalize_app_key, _inventory_titlecase_token,
  _inventory_owner_from_domainish_name, inventory_normalize_owner_name.
- `scan.sh` - _inventory_scan_apps_root, _inventory_have_brew, _inventory_scan_brew,
  _inventory_build_brew_bins, _inventory_dedupe_index_file.
- `lookup.sh` - inventory_lookup, inventory_lookup_owner_by_bundle_id,
  inventory_lookup_owner_by_path, inventory_lookup_owner_by_name,
  inventory_lookup_brew_service_owner, resolve_owner_from_path.
- `build.sh` - inventory_build.
- `run.sh` - run_inventory_module.

Loader `modules/inventory.sh`:
```bash
source "$ROOT_DIR/modules/inventory/state.sh"
source "$ROOT_DIR/modules/inventory/core.sh"
source "$ROOT_DIR/modules/inventory/scan.sh"
source "$ROOT_DIR/modules/inventory/lookup.sh"
source "$ROOT_DIR/modules/inventory/build.sh"
source "$ROOT_DIR/modules/inventory/run.sh"
```

## Proposed split: startup

Directory: `modules/startup/`

- `state.sh` - (none currently; placeholder for future globals).
- `helpers.sh` - _startup_explain, _startup_is_system_domain_plist,
  _startup_is_apple_owner, _startup_label_prefix_owner,
  _startup_plist_extract_raw, _startup_plist_extract_xml,
  _startup_plist_to_xml, _startup_infer_timing_from_plist,
  _startup_plist_label, _startup_plist_exec, _startup_inventory_owner,
  _startup_lc, _startup_infer_impact, _startup_estimate_seconds,
  _startup_emit_item.
- `scan.sh` - _startup_scan_launchd_dir, _startup_scan_login_items.
- `run.sh` - run_startup_module.

## Proposed split: leftovers

Directory: `modules/leftovers/`

- `state.sh` - LEFTOVERS_* globals (lines ~50-69).
- `helpers.sh` - _leftovers_summary_emit, _leftovers_is_protected_owner,
  _leftovers_to_int, _leftovers_repo_root, _leftovers_expand_path,
  _leftovers_confirm_move, _leftovers_move_hint, _leftovers_move_to_backup,
  _leftovers_strip_team_prefix, _leftovers_matches_installed,
  _leftovers_looks_like_bundle_id, _dir_mb, _path_mtime_human.
- `scan.sh` - _leftovers_scan_target.
- `run.sh` - run_leftovers_module.

## Optional: brew

Directory: `modules/brew/`

- `state.sh` - BREW_* globals.
- `helpers.sh` - _brew_tmpfile, _brew_array_len, _brew_exists, _brew_prefix,
  _brew_kb_to_mb, _brew_dir_mb, _brew_sorted_unique_lines,
  _brew_display_path, _brew_list_formulae, _brew_list_casks, _brew_leaves,
  _brew_list_pinned_formulae, _brew_outdated_formulae, _brew_outdated_casks,
  _brew_top_n_largest_formulae, _brew_cache_downloads_summary.
- `run.sh` - run_brew_module.

## Execution order

1. inventory (largest, highest value).
2. startup.
3. leftovers.
4. brew (optional, only if review time permits).

Each step: extract -> update loader -> update CI globs -> run CI + tests ->
compare golden output -> commit.

## CI changes

In `scripts/ci.sh`, change:
```
shellcheck -x -e SC1091,SC2034,SC2329 mc-leaner.sh lib/*.sh modules/*.sh scripts/*.sh tests/*.sh
/bin/bash -n mc-leaner.sh lib/*.sh modules/*.sh scripts/*.sh tests/*.sh
```
to also include `modules/*/*.sh` (and `modules/*/*/*.sh` if nested).

## Verification checklist per module

- `bash scripts/ci.sh` exits 0.
- `bash tests/run.sh` passes.
- Golden stdout/stderr diff is empty for `--mode permissions-only`.
- No new shellcheck warnings in the new files.

## Rollback

Each module split is one commit. Revert that commit to restore the single file.
Keep the original file content in git history (no squashing until verified).

## Risks and mitigations

- **Source-order dependency.** Mitigation: keep original order within each file
  and source files in the same order functions originally appeared.
- **Global init timing.** Mitigation: put globals in `state.sh` sourced first.
- **CI glob gaps.** Mitigation: update globs in the same commit.
- **Hidden coupling (functions calling helpers defined later).** Mitigation:
  bash resolves functions at call time, so definition order is not strictly
  required; still preserve order for safety. Run full test suite after each split.
```

## Recommendation

Start with `inventory` only. Defer `startup`, `leftovers`, and `brew` until the
inventory split proves stable across one release cycle.