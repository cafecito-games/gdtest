# Godot 4.7 Editor Workspace (`gdtest_editor`)

The optional `gdtest_editor` plugin adds a native **Tests** bottom dock and expandable testing workspace (`Explorer`, `Summary`, `Benchmarks`, and `Settings`) inside Godot 4.7.

`addons/gdtest_editor/` is intentionally packaged and distributed **separately** from `addons/gdtest/`:

- **CLI-only projects** install only `gdtest` (`addons/gdtest/`). They never download, stage, or load editor UI code.
- **Editor workspace projects** install both `gdtest` and `gdtest_editor` pinned to the **same release version**, then enable **gdtest Tests** in Project Settings.
- All test execution still runs out-of-process through the warm `gdtest` CLI and daemon. Opening the editor never mutates `addons/gdtest/`, never edits `addons.lock`, and never auto-starts tests or watch processes.

---

## Install with `gpm`

### 1. Install the `gdtest` runtime and host binary (required)

If your project does not already install `gdtest`, add it as a host tool first:

```sh
gpm init  # only when addons.toml does not exist
gpm add --name gdtest \
  --source github-release \
  --repo cafecito-games/gdtest \
  --version v<version> \
  --host-tool
```

### 2. Install the optional `gdtest_editor` companion (matching version)

Install the pure-GDScript editor companion from the **exact same release tag**:

```sh
gpm add --name gdtest_editor \
  --source archive \
  --url "https://github.com/cafecito-games/gdtest/releases/download/v<version>/gdtest_editor-<version>-core.zip" \
  --version "v<version>"
```

<details>
<summary>Alternative: indexed archive entry in <code>addons.toml</code></summary>

Each GitHub release also publishes `gdtest_editor-gpm-index.toml` beside `gdtest_editor-<version>-core.zip`. You can pin it explicitly in `addons.toml` and run `gpm install`:

```toml
[addons.gdtest_editor]
source = "archive"
url = "https://github.com/cafecito-games/gdtest/releases/download/v<version>/gdtest_editor-<version>-core.zip"
index = "https://github.com/cafecito-games/gdtest/releases/download/v<version>/gdtest_editor-gpm-index.toml"
version = "<version>"
platforms = []
```

</details>

Commit `addons.toml` and `addons.lock`. Never commit `.gpm-state.toml` and never hand-edit `addons.lock`.

### 3. Enable the plugin in Godot 4.7

1. Open your project in Godot 4.7.
2. Open **Project → Project Settings → Plugins**.
3. Enable **gdtest Tests** (`res://addons/gdtest_editor/plugin.cfg`).
4. Click the **Tests** tab in the bottom panel beside **Output**.

---

## Walkthrough: Compact Runner to Expanded Workspace

### Compact runner (edit–run–fix loop)

The compact **Tests** dock sits beside **Output** so your GDScript source remains visible above while you iterate:

- Click **Run all**, **Run file** (active script in Script Editor), or **Rerun failed**.
- If any open script or scene has unsaved changes, gdtest prompts explicitly with **Save and run**, **Run saved version**, or **Cancel**.
- Click any failing test in the tree to inspect its `Expected` vs `Actual` values, warnings, and captured output, then click the source link (`path:line`) to jump directly to the failing assertion in Script Editor.
- After fixing the bug and running **Rerun failed**, unaffected cases stay visible with a `prior` badge so you can see both the fresh result and the last known state of the rest of the suite.

![Compact Tests dock showing a failing assertion beside Script Editor in Godot 4.7](assets/editor/compact-failure.png)

After fixing `src/combat_math.gd` and clicking **Rerun failed**, only `applies armor damage` reruns while unaffected tests stay marked `prior`:

![Compact Tests dock after fixing src/combat_math.gd and running Rerun failed, showing Failed (1) with 1 passed and unrelated tests marked prior](assets/editor/compact-fixed.png)

### Expanded workspace (`Expand` / `Restore dock`)

Click **Expand** in the compact toolbar to switch into the full four-tab workspace, and click **Restore dock** (or close/disable the dock) to return cleanly to your previous bottom-panel height:

1. **Explorer** — Browse by directory, canonical nested suite (duplicate suite names across files are disambiguated automatically), named `gdtest.json` profile, and tri-state tags (`○` off / `＋` include / `−` exclude, `Match any` or `Match all`). Previews are backed authoritatively by `gdtest list --json`, and you can save portable filter combinations back into `gdtest.json` with **Save profile...**.

   ![Expanded Explorer workspace filtering by tags and suites in Godot 4.7](assets/editor/expanded-explorer.png)

2. **Summary** — Inspect an immutable session history of recent test runs (capped at 25 runs), outcome counts, slowest tests, phase timings (`Static discovery`, `Dynamic discovery`, `Selection`, `Worker startup`, `Execution` sub-phases, `Worker reset`, plus `project_bootstrap_import` on fresh checkouts), and fail-closed **Rerun selection** / per-case rerun actions.

   ![Expanded Summary workspace showing recent session runs, outcome KPIs, slowest tests, and phase timings in Godot 4.7](assets/editor/expanded-summary.png)

3. **Benchmarks** — Run `*.bench.gd` suites isolated from test counts and history, adjust warmups/samples/iterations, visualize per-iteration sample distributions, save trusted baseline JSON artifacts with overwrite confirmation, and compare against a baseline with informational deltas and comparability warnings.

   ![Expanded Benchmarks workspace showing measured sample bars, dashed baseline median line, KPIs, and results table in Godot 4.7](assets/editor/expanded-benchmarks.png)

4. **Settings** — Inspect effective configuration across **Project (`gdtest.json`)**, **User (`config.json`, read-only)**, and **Editor (local, read-only)** tabs with per-field provenance badges (`Project` / `User` / `Default` / `Modified`), live validation (`gdtest config validate --patch`), per-field **Reset** overrides, minimal JSON preview, and atomic **Apply** with external-edit conflict detection.

   ![Expanded Settings workspace showing configuration ownership rail, precedence order, provenance badges, and live gdtest.json preview in Godot 4.7](assets/editor/expanded-settings.png)

### Opt-in Watch, Shortcuts, and Context Menus

- **Watch bar**: Starts in **Manual** mode by default (zero background watch processes). Switch to **Watch affected** (`gdtest watch --watch-mode affected`) or **Watch all** (`--watch-mode full`) scoped to your current selection, and click **Stop** at any time to return cleanly to **Manual**.
- **Shortcuts**: Open **Shortcuts** from the Watch bar or **Project → Tools → gdtest** to inspect or rebind keyboard shortcuts (`Run All`, `Run File`, `Run Under Cursor`, `Rerun Failed`, `Stop`, `Toggle Expand`) with Godot conflict detection.
- **FileSystem context menu**: Right-click any `*.test.gd` file or test directory in the FileSystem dock to run that file or directory directly.

---

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| **gdtest runtime not found** banner in Tests dock | `res://addons/gdtest/version.gd` is missing (only `gdtest_editor` was installed or `gpm install` was not run). | Run `gpm install` (or `gdtest init` for standalone installs), then click **Re-check runtime**. |
| **Incompatible gdtest runtime version** banner | `addons/gdtest/version.gd` and `addons/gdtest_editor` are pinned to different product or protocol versions. | Align both `[addons.gdtest]` and `[addons.gdtest_editor]` in `addons.toml` to the same release version, run `gpm update gdtest gdtest_editor` (or `gpm install`), then click **Re-check runtime**. |
| **Incompatible gdtest CLI version** banner | The located `gdtest` binary reports a different product version than the installed runtime/editor (for example, a stale global binary on `PATH` or `GDTEST_EDITOR_BIN`). | Run `gpm install` to refresh `addons/gdtest/bin/<host>/gdtest`, clear any stale `GDTEST_EDITOR_BIN` / `GDTEST_BIN` override, and click **Retry**. |
| **gdtest CLI executable not found** banner | The host architecture slice was not materialized (for example, `addons/gdtest/bin/<host>/gdtest` is missing or not executable). | Run `gpm install` (without excluding your host architecture) or place a matching `gdtest` executable on `PATH`, then click **Retry**. |
| Fresh checkout discovery takes a moment on first run | Godot's `.godot/` global-class and import cache has not been built yet. | Wait for the one-time `project_bootstrap_import` phase to finish; subsequent warm runs reuse the daemon and finish in milliseconds. Run `./addons/gdtest/gdtest doctor` to verify `import_cache_ready: true`. |
| Settings **Apply** refuses to save (`gdtest.json` is a symlink or modified externally) | `gdtest config apply` refuses symlinked config files and guards against concurrent disk edits with `expected_revision`. | Replace a symlinked `gdtest.json` with a regular file, or click **Reload from disk** in the conflict banner before re-applying changes. |
| Shortcut conflict warning in **Shortcuts** dialog | A chosen keybinding collides with a built-in Godot Editor shortcut or another gdtest action. | Pick a non-conflicting chord or click **Reset defaults** in the **Shortcuts** dialog; conflicts are never silently overwritten. |
| Want CLI-only runs without the editor plugin | You only need headless CLI/CI execution, or want to temporarily turn off the dock. | Disable **gdtest Tests** in **Project → Project Settings → Plugins** (or remove `gdtest_editor` with `gpm remove gdtest_editor`). `./addons/gdtest/gdtest run` continues working with zero editor code loaded. |

---

## Differences from Initial Concept Mockups

The real Godot 4.7 plugin faithfully implements the compact-runner and four-tab workspace flow from the initial HTML design mockups while making concrete improvements for native Godot 4.7 controls, fail-closed safety, and real CLI contracts:

- **Native Godot 4.7 theme & HiDPI scaling**: All controls inherit Godot's live `EditorTheme` (dark and light themes) and `EditorInterface.get_editor_scale()` (`1.0x`, `1.5x`, `2.0x`), including native `TabBar` font sizing on workspace tabs, instead of fixed CSS colors or pixel sizes.
- **Fail-closed preflight & diagnostics**: Adds `SetupGuidancePanel`, `CliDiagnosisBanner`, explicit unsaved-changes confirmation (`Save and run` / `Run saved version` / `Cancel`), non-clickable unavailable-location diagnostics, and exact 3-way version checks across editor plugin, runtime, and CLI binary.
- **Authoritative Explorer & Profiles**: Adds a **Profile** picker backed by `gdtest profiles --json`, a **Save profile...** modal with atomic overwrite confirmation into `gdtest.json`, authoritative `gdtest list --json` previews with preflight verification, disambiguated duplicate suite names (`suite_id`), and distinct `Run shown` vs `Run entire directory / suite` actions.
- **Immutable Summary history**: Retains up to 25 frozen session runs with non-blocking error/canceled/empty-scope banners, live `project_bootstrap_import` phase timing when present, and fail-closed historical rerun preflight instead of simulated replay.
- **Isolated Benchmarks & trusted baselines**: Adds editable `Warmups`/`Samples`/`Iterations` controls, **Choose...** and **Save baseline...** dialogs with overwrite confirmation, informational **Baseline ID changes** (`Added`/`Removed`) and **Comparability warnings** banners when sampling parameters differ, and strict isolation from `TestResultStore` and `RunHistoryStore`.
- **Multi-scope Settings ownership**: Adds read-only **User (`config.json`)** and **Editor (local)** ownership tabs beside **Project (`gdtest.json`)**, per-field provenance badges (`Project` / `User` / `Default`), per-field **Reset** buttons that emit minimal `{"reset": [...]}` patches without flattening defaults, live CLI validation, and external-edit conflict recovery.
- **Opt-in Watch bar & Shortcuts**: Adds the compact/expanded **Watch** status bar (`Manual` / `Watch affected` / `Watch all`, scope pill, cycle status, explicit `Stop`), configurable **Shortcuts** dialog with Godot conflict detection, under-cursor execution, and FileSystem context menus.

---

## Maintainer Screenshot Recapture

All documentation screenshots live in a single canonical directory (`docs/assets/editor/`) and are referenced from both [`README.md`](../README.md) and this guide with zero duplicate copies. Never track these PNGs with Git LFS (Go module archives cannot safely carry LFS pointers).

### Canonical fixture & environment

- **Fixture:** The packaged **`Ember Vale`** project defined in [`scripts/test-package-addon`](../scripts/test-package-addon) (`src/combat_math.gd`, `tests/combat/weapons.test.gd`, `tests/inventory/items.test.gd`, `tests/inventory/combat_compat.test.gd`, `bench/combat.bench.gd`, and `gdtest.json` with the `Quick checks` and `Combat suite` profiles).
- **Tested engine:** **`Godot 4.7.2.stable`** (default dark `EditorTheme`, `gl_compatibility` renderer, isolated temporary `HOME`/`XDG_*` so local developer settings and caches are untouched).
- **Viewport & format:** `1440×956` logical pixels (no OS window chrome, no personal filesystem paths), saved as lossless optimized PNGs (~160–260 KB each).

### Repeatable recapture steps

1. **Stage and install the packaged addons into a fresh scratch `Ember Vale` project** (matching [`scripts/test-package-addon`](../scripts/test-package-addon)):
   - Run `scripts/package-addon <version> --out "$dist"` and serve `$dist` locally over HTTP so `gpm install --host-only` installs both `addons/gdtest/` (with the host binary) and `addons/gdtest_editor/` with zero `GDTEST_EDITOR_BIN` override.
   - Populate `project.godot` (`config/name="Ember Vale"`), `src/combat_math.gd` (with the initial `+ 3` defect), `tests/combat/weapons.test.gd`, `tests/inventory/items.test.gd`, `tests/inventory/combat_compat.test.gd`, `bench/combat.bench.gd`, and `gdtest.json`.
   - Run one headless import pass (`godot --headless --editor --path "$project" --quit`), then enable `res://addons/gdtest_editor/plugin.cfg` in `project.godot`.
2. **Open the project in Godot 4.7.2** at `1440×956` logical pixels (`Script` main screen active, bottom **Tests** dock open, left `res://addons` folder collapsed) and capture the six states in order from the viewport texture:
   1. `docs/assets/editor/compact-failure.png` — Click **Run all** (`8 passed · 1 failed`), select `applies armor damage`, and click `tests/combat/weapons.test.gd:14` so line 14 is highlighted above the compact dock.
   2. `docs/assets/editor/expanded-explorer.png` — Click **Expand**, stay on **Explorer**, include tag `smoke` (`+smoke`) and exclude tag `slow` (`-slow`) with `Match any` so `4 of 9 tests` (`3 passed · 1 failed`) match across `Combat / Edge cases` and `Inventory / Edge cases` with **Run 4 matching**.
   3. `docs/assets/editor/compact-fixed.png` — Return to the compact dock (**Restore dock**), fix `src/combat_math.gd` (`return health - damage`), save with `combat_math.gd` visible at line 5, click **Rerun failed** (`Failed (1) · 1 passed`, **Rerun failed** disabled, unrelated tests marked `prior`), and select `applies armor damage`.
   4. `docs/assets/editor/expanded-summary.png` — Click **Expand**, collapse side docks and expand the bottom panel for full multi-column visibility, open **Summary**, and select `All tests` (`RUN #1 / HISTORICAL`) in **RECENT RUNS** so both `Failed (1)` (1 test) and `All tests` (9 tests), KPIs, **Slowest tests** bars, and **Time by phase** are all visible without clipping.
   5. `docs/assets/editor/expanded-benchmarks.png` — Open **Benchmarks**, set `1 warmup · 10 samples · 10 iterations`, save `benchmark-baseline.json` (**Save baseline...**), toggle **Compare baseline**, run **Run all**, select `damage_calc`, and dismiss transient save notices so the toolbar, KPIs, 10-bar chart with dashed baseline median line, **Benchmark results** table, and environment card are all visible.
   6. `docs/assets/editor/expanded-settings.png` — Open **Settings**, type `2` in **Jobs**, and wait for live validation (`Unsaved changes`, `Minimal patch · set: jobs`) so the **CONFIGURATION** rail, **PRECEDENCE**, **Discovery**/**Execution** provenance badges (`Project`/`Default`/`Modified`) with **Reset**, and formatted **JSON preview** all show side-by-side.
3. **Optimize and verify before committing:**
   - Stop the temporary daemon (`"$project/addons/gdtest/gdtest" daemon stop`) and delete the scratch directory.
   - Visually inspect every PNG for sharp text, zero clipping, zero personal paths, and exact 1:1 parity with every count, filename, and label cited in [`README.md`](../README.md) and this guide.
   - Verify no PNG is filtered through Git LFS: `git check-attr filter docs/assets/editor/*.png` must report `unspecified` for every file.
