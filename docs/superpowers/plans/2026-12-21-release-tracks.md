# Release Tracks Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give every Bevy project made from bevy-skely a Windows and a web release track: one version in `Cargo.toml`, a tag per track, CI that builds a draft GitHub Release, a person who approves the exact zips, and a publish workflow, plus the version shown inside the game and the skills that drive it.

**Architecture:** PowerShell scripts in `tools/release/` do all real work (config, tag checks, packaging) and run the same locally and in GitHub Actions; workflows only call them. A small Rust plugin compiles the version, track and commit into the game. Three skills in `.claude/skills/` (`release`, `windows-release`, `bevy-web-release`) guide agents; `docs/RELEASING.md` guides people.

**Tech Stack:** Rust / Bevy 0.19.1, PowerShell 7, Node 24 (+ Playwright for the web check), GitHub Actions, gh CLI, cargo-about, wasm-bindgen-cli, Binaryen `wasm-opt`, itch.io butler.

**Spec:** `docs/superpowers/specs/2026-12-21-release-tracks-design.md`

## Global Constraints

- Bevy `0.19.1`, Rust stable, edition 2024. No new crates in the game except where a task names one.
- Version source: `version` in `Cargo.toml` only. Tags: `windows-vX.Y.Z`, `web-vX.Y.Z`. CHANGELOG sections: `## vX.Y.Z`.
- Shipping builds: `--no-default-features`. Dev crates that must never ship: `bevy_remote`, `bevy_brp_extras`, `bevy-agent-feedback-plugin`.
- Display string: shipped `X.Y.Z (<track>, <commit>)`, dev `X.Y.Z+dev`. Commit = `git rev-parse --short=7 HEAD`, suffixed `-dirty` when `git status --porcelain` is non-empty.
- Compile-time env vars set only by the packaging scripts: `RELEASE_TRACK` (`windows`|`web`), `RELEASE_COMMIT`, `RELEASE_NAME` (display name).
- Zip names: `dist/<archiveName>-<version>-windows.zip`, `dist/<archiveName>-<version>-web.zip`.
- Web glue is always generated as `build/app.js` + `build/app_bg.wasm` (`wasm-bindgen --out-name app`), so `web/index.html` never depends on the crate name.
- itch channels: `windows`, `html5`. Secret `BUTLER_API_KEY`, repo variable `ITCH_TARGET` (`user/game`). Both optional.
- Outward-facing actions (tag push, publish, itch upload) only after the user's explicit yes, in skills.
- PowerShell tests use a dependency-free assert helper (the local Pester is 3.4); one runner: `pwsh tools/release/tests/run.ps1`.
- Every commit ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Git identity in this repo is `babak-ss`.

## Review Focus

- A tag whose version differs from `Cargo.toml`, has no CHANGELOG section, sits off `main`, or names a disabled track must fail `verify` with a message that says which and how to fix (Task 2 tests).
- Re-running the release workflow after a failure replaces the draft's assets; a tag whose Release is already public is refused, never overwritten (Task 5, `Publish-Draft` tests with a fake `gh`).
- A local rehearsal from a dirty tree must not look like a clean release: the commit reads `-dirty` and the version check still passes (Task 2 test, Task 3/4 smoke).
- A project whose `assets/` holds only `.gitkeep` (the skeleton) or has no `assets/` at all packages without error (Tasks 3 and 4 run on the skeleton; Task 3 test for a missing folder).
- A crate name with underscores or hyphens resolves to the right exe (`cargo metadata` target name, not a guess) (Task 3 test).

---

## File Structure

| Path | Responsibility |
|---|---|
| `src/build_info.rs` | `BuildInfo` resource, display string, startup log, window title, corner label |
| `src/main.rs`, `src/app.rs` | console-less shipping build, wasm canvas/meta-check/dev guard, register `BuildInfoPlugin` |
| `Cargo.toml` | `[profile.web-release]` |
| `release.json` | per-game release config |
| `tools/release/ReleaseLib.psm1` | config, version, commit, tag checks, changelog section, draft/publish helpers |
| `tools/release/package-windows.ps1` | Windows track packaging |
| `tools/release/package-web.ps1` | web track packaging |
| `tools/release/{about.toml,about.hbs,README-player.txt}` | licence config/template, player readme template |
| `tools/release/{web-audit.sh,wasm-size.cjs,cross-browser-check.mjs}` | web tools from the `bevy-web-release` skill |
| `tools/release/tests/` | `run.ps1`, `Assert.ps1`, `ReleaseLib.Tests.ps1`, fixtures |
| `web/index.html`, `web/cross-browser-steps.json` | browser shell, skeleton's cross-browser session |
| `.github/workflows/{ci,release,publish,kit-selftest}.yml` | CI |
| `.claude/skills/{release,windows-release,bevy-web-release}/` | skills |
| `docs/RELEASING.md`, `AGENTS.md`, `docs/KIT.md`, `docs/NEW_PROJECT.md`, `README.md` | docs |
| `scripts/setup.ps1`, `scripts/setup.sh` | new-project setup changes |

---

### Task 1: Build info in the game, shipping `main.rs`, web profile

**Files:**
- Create: `src/build_info.rs`
- Modify: `src/main.rs`, `src/app.rs`, `Cargo.toml`

**Interfaces:**
- Produces:
  - `pub struct BuildInfo { pub name: &'static str, pub version: &'static str, pub track: Option<&'static str>, pub commit: Option<&'static str> }` (`Resource`, `Reflect`, `#[reflect(Resource)]`, `Clone`, `Debug`)
  - `impl BuildInfo { pub const fn compiled() -> Self; pub fn display(&self) -> String; pub fn title(&self) -> String }`
    - `compiled()`: `name` = `option_env!("RELEASE_NAME")` else `env!("CARGO_PKG_NAME")`; `version` = `env!("CARGO_PKG_VERSION")`; `track`/`commit` from `option_env!`.
    - `display()`: `"0.3.0 (web, a1b2c3d)"` when both track and commit are `Some`, else `"0.3.0+dev"`.
    - `title()`: `"<name> <version>"`, plus `+dev` for dev builds.
  - `pub struct BuildInfoPlugin { pub show_label: bool }` (`Default` = `show_label: true`); inserts `BuildInfo::compiled()`, logs `info!("{name} {display}")` once in `Startup`, sets every `Window.title` to `title()` in `Startup`, spawns `Name::new("VersionLabel")` text node (bottom-right, 12 px, 40 % alpha) when `show_label`.
  - Log line format used by Tasks 3/4: `<name> <display>`.

- [ ] **Step 1: Write the failing tests** in `src/build_info.rs` `#[cfg(test)] mod tests`:

```rust
#[test]
fn shipped_display_names_track_and_commit() {
    let b = BuildInfo { name: "game", version: "0.3.0", track: Some("web"), commit: Some("a1b2c3d") };
    assert_eq!(b.display(), "0.3.0 (web, a1b2c3d)");
    assert_eq!(b.title(), "game 0.3.0");
}
#[test]
fn dev_display_is_plus_dev() {
    let b = BuildInfo { name: "game", version: "0.3.0", track: None, commit: None };
    assert_eq!(b.display(), "0.3.0+dev");
    assert_eq!(b.title(), "game 0.3.0+dev");
}
#[test]
fn plugin_sets_resource_title_and_label() {
    // MinimalPlugins + a Window entity; run one update.
    // assert: resource BuildInfo exists; window title == BuildInfo::compiled().title();
    //         exactly one entity named "VersionLabel".
}
#[test]
fn label_off_spawns_no_label() { /* BuildInfoPlugin { show_label: false } -> zero "VersionLabel" */ }
```

- [ ] **Step 2: Run** `cargo test build_info` → FAIL (module missing).
- [ ] **Step 3: Implement** `src/build_info.rs` per Interfaces; `mod build_info;` in `main.rs`, `app.add_plugins(build_info::BuildInfoPlugin::default())` in `AppPlugin::build`.
- [ ] **Step 4: Shipping and web lines in `src/main.rs`:**
  - first line: `#![cfg_attr(not(feature = "dev"), windows_subsystem = "windows")]`;
  - `#[cfg(all(target_arch = "wasm32", feature = "dev"))] compile_error!("web builds use --no-default-features");`
  - on wasm: `Window { canvas: Some("#bevy".into()), .. }` and `.set(AssetPlugin { meta_check: AssetMetaCheck::Never, ..default() })`; native unchanged.
- [ ] **Step 5: `Cargo.toml`:** add

```toml
[profile.web-release]
inherits = "release"
opt-level = "z"
lto = "fat"
codegen-units = 1
strip = true
```

- [ ] **Step 6: Verify:** `cargo test` PASS; `cargo clippy --all-targets -- -D warnings` clean; `rustup target add wasm32-unknown-unknown`; `cargo check --target wasm32-unknown-unknown --release --no-default-features` OK; `cargo check --target wasm32-unknown-unknown` (dev on) fails with the `compile_error!` text.
- [ ] **Step 7: Runtime check:** `cargo build`, `brp_launch`, `world_get_resources BuildInfo` shows `+dev`-less fields as `None`; screenshot shows the corner label; `brp_shutdown`.
- [ ] **Step 8: Commit** `feat: build info (version/track/commit) in log, title and corner label; shipping main.rs; web-release profile`.

---

### Task 2: `release.json` and the release library

**Files:**
- Create: `release.json`, `tools/release/ReleaseLib.psm1`, `tools/release/tests/run.ps1`, `tools/release/tests/Assert.ps1`, `tools/release/tests/ReleaseLib.Tests.ps1`, `tools/release/tests/fixtures/` (sample `Cargo.toml`, `CHANGELOG.md`, `release.json`)

**Interfaces:**
- Produces (exported from `ReleaseLib.psm1`, all take `-Root <repo dir>` defaulting to the repo root):
  - `Get-ReleaseConfig -> [pscustomobject]` (parsed `release.json`; throws naming the missing key: `displayName`, `archiveName`, `tracks.windows`, `tracks.web`)
  - `Get-CargoVersion -> [string]` (`[package] version`)
  - `Get-BinaryName -> [string]` (bin target name from `cargo metadata --no-deps --format-version 1`)
  - `Get-ReleaseCommit -> [string]` (`a1b2c3d` or `a1b2c3d-dirty`)
  - `Get-ChangelogSection -Version <string> -> [string]` (body under `## v<Version>` up to the next `## `; `$null` when absent)
  - `Test-ReleaseTag -Tag <string> [-DryRun] -> [pscustomobject]{ Track; Version; Errors[] }`: errors (exact texts) for bad format (`tag must be windows-vX.Y.Z or web-vX.Y.Z`), version mismatch (`tag says X, Cargo.toml says Y`), missing changelog (`CHANGELOG.md has no '## vX' section`), track disabled (`track '<t>' is off in release.json`), not on main (`tagged commit is not on origin/main`). `-DryRun` skips the changelog and main checks.
  - `Set-ReleaseBuildEnv -Track <string>`: sets `RELEASE_TRACK`, `RELEASE_COMMIT`, `RELEASE_NAME` for the current process.
- `release.json` (skeleton values):

```json
{
  "displayName": "Bevy Skeleton",
  "archiveName": "BevySkeleton",
  "tracks": { "windows": true, "web": true },
  "devMarkers": ["bevy_remote", "bevy_brp_extras", "brp_extras"],
  "extraLicenses": [],
  "web": { "budgetMB": 50, "maxFiles": 1000, "crossBrowser": true },
  "windows": { "smokeSeconds": 20 }
}
```

- [ ] **Step 1: Write the failing tests** in `ReleaseLib.Tests.ps1` (helpers `Assert-Equal`, `Assert-True`, `Assert-Throws` from `Assert.ps1`; `run.ps1` dot-sources every `*.Tests.ps1`, prints pass/fail per test, exits 1 on any failure). Cases, against fixtures:
  - `Get-CargoVersion` → `0.3.0`; `Get-ChangelogSection 0.3.0` returns the fixture's two lines; `0.9.9` → `$null`.
  - `Test-ReleaseTag web-v0.3.0 -DryRun` → Track `web`, Version `0.3.0`, no errors.
  - `web-v0.3.1` → error `tag says 0.3.1, Cargo.toml says 0.3.0`; `mac-v0.3.0` and `v0.3.0` → format error; with fixture `tracks.web=false` → `track 'web' is off in release.json`; non-dry-run with a version lacking a section → changelog error.
  - `Get-ReleaseConfig` on a fixture without `archiveName` throws naming `archiveName`.
  - `Get-ReleaseCommit` in a temp git repo: clean → 7 hex chars; after touching a file → ends with `-dirty`.
- [ ] **Step 2: Run** `pwsh tools/release/tests/run.ps1` → FAIL (module missing).
- [ ] **Step 3: Implement** `ReleaseLib.psm1` per Interfaces; "on main" = `git merge-base --is-ancestor <tag commit> origin/main`.
- [ ] **Step 4: Run** the tests → all PASS.
- [ ] **Step 5: Commit** `feat(release): release.json and ReleaseLib (config, version, commit, tag checks, changelog)`.

---

### Task 3: Windows track packaging

**Files:**
- Create: `tools/release/package-windows.ps1`, `tools/release/about.toml`, `tools/release/about.hbs` (copy from `~/WS/Lab/schicht/tools/release/`), `tools/release/README-player.txt`
- Modify: `.gitignore` (`/dist`), `tools/release/tests/ReleaseLib.Tests.ps1`

**Interfaces:**
- Consumes: Task 2 functions; Task 1 log line and display string.
- Produces: `package-windows.ps1 [-SmokeSeconds <int>]` (default from `release.json windows.smokeSeconds`; `0` skips), exit 0 and a final line `zip: <path>`; on failure `FAIL: <reason>` and exit 1. Also `Get-StageAssetsCopy -Source <dir> -Dest <dir>` in `ReleaseLib.psm1` (copies `assets/` minus `.gitkeep`; no-op when `assets/` is absent).

Steps of the script, in order (the schicht contract, generalised):
1. Native gate: `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `cargo test`.
2. Each dev crate absent: `cargo tree --no-default-features -e normal --target x86_64-pc-windows-msvc -i <crate>` must fail.
3. `windows_subsystem = "windows"` present in `src/main.rs`.
4. `Set-ReleaseBuildEnv windows`; `cargo build --release --no-default-features`; exe = `target/release/<Get-BinaryName>.exe`.
5. Exe contains none of `devMarkers` and does contain `BuildInfo.display` for this build (`<version> (windows, <commit>)`).
6. `cargo about generate --fail --no-default-features --target x86_64-pc-windows-msvc -c about.toml about.hbs` (install `cargo-about --locked --features cli` once if missing).
7. Stage `dist/<archiveName>-<version>-windows/`: exe, assets (via `Get-StageAssetsCopy`), `README.txt` from `README-player.txt` with `{{displayName}}`, `{{exe}}`, `{{version}}` replaced, `licenses/THIRD_PARTY_LICENSES.html` + each `extraLicenses` file.
8. Smoke run (when `SmokeSeconds > 0`): as schicht, without `BEVY_ASSET_ROOT`/`CARGO_MANIFEST_DIR`; fail on early exit or `ERROR|panicked|Path not found`; fail unless the log has `<displayName> <display>`; delete files the run wrote into the stage.
9. Zip; print `zip: <path> (<MB> MB)` and the file count.

`README-player.txt`: `{{displayName}} {{version}}`, how to run `{{exe}}` next to `assets`, the SmartScreen note ("More info" → "Run anyway"), a `Content notes` placeholder line for the game to fill, credits pointer to `licenses/`.

- [ ] **Step 1: Failing tests** in `ReleaseLib.Tests.ps1`: `Get-StageAssetsCopy` on a temp dir with `assets/.gitkeep` + `assets/a.png` copies only `a.png`; on a dir with no `assets/` creates nothing and does not throw. `Get-BinaryName` on the repo returns `bevy_skeleton`.
- [ ] **Step 2: Run** tests → FAIL. **Step 3:** implement. **Step 4:** tests PASS.
- [ ] **Step 5: Run** `pwsh tools/release/package-windows.ps1` on the skeleton (desktop session) → exit 0, `zip: dist/BevySkeleton-0.1.0-windows.zip`; unzip to a temp folder, list files (exe, README.txt, licenses/…), confirm README has the version.
- [ ] **Step 6: Commit** `feat(release): Windows track packaging (gate, dev checks, licences, smoke run, zip)`.

---

### Task 4: Web track packaging and the web shell

**Files:**
- Create: `tools/release/package-web.ps1`, `web/index.html` (from `~/.claude/skills/bevy-web-release/assets/index.html`, `ENTRY = "./build/app.js"`, title from `release.json` filled at package time), `web/cross-browser-steps.json`, `tools/release/web-audit.sh`, `tools/release/wasm-size.cjs`, `tools/release/cross-browser-check.mjs` (copies from the skill's `scripts/`)
- Modify: `tools/release/wasm-size.cjs` (add `--json`), `tools/release/cross-browser-check.mjs` (add `expectLog` step), `tools/release/tests/ReleaseLib.Tests.ps1`

**Interfaces:**
- Consumes: Task 2 functions, Task 3 `Get-StageAssetsCopy`, Task 1 log line.
- Produces: `package-web.ps1 [-SkipCrossBrowser]`, exit 0 and `zip: <path>`; artifacts dir `dist/web-check/` (screenshots + `report.json`). `Get-WasmBindgenVersion -> [string]` in `ReleaseLib.psm1` (version of `wasm-bindgen` in `Cargo.lock`).
- `wasm-size.cjs --json` prints `{"rawBytes":n,"gzipBytes":n,"brotliBytes":n,"strippedBrotliBytes":n}`.
- checker step `{"expectLog": "<regex>"}`: fails the run unless a collected console message matches.

Script steps:
1. Native gate as Task 3, plus `cargo check --target wasm32-unknown-unknown --release --no-default-features` and `cargo clippy --target wasm32-unknown-unknown --no-default-features -- -D warnings`.
2. `Set-ReleaseBuildEnv web`; `cargo build --profile web-release --target wasm32-unknown-unknown --no-default-features`.
3. `wasm-bindgen` CLI == `Get-WasmBindgenVersion` (else `cargo install wasm-bindgen-cli --version <v> --locked`); `wasm-bindgen --target web --out-name app --out-dir <stage>/build target/wasm32-unknown-unknown/web-release/<bin>.wasm`.
4. `wasm-opt -Oz` in place when on PATH; else print `WARN: wasm-opt not found (install Binaryen); wasm not optimised`.
5. `build/app_bg.wasm` contains `<version> (web, <commit>)` and none of `devMarkers`; stage
   `index.html` (title = `displayName`), `build/`, assets.
6. Budget: `node wasm-size.cjs --json`; fail when `brotliBytes` + other staged files > `web.budgetMB` MiB or file count > `web.maxFiles`; print the size line either way.
7. Cross-browser (unless `-SkipCrossBrowser` or `web.crossBrowser` false or no `web/cross-browser-steps.json`): `npm i --prefix dist/.playwright playwright@1.56` and `npx --prefix dist/.playwright playwright install --with-deps chromium firefox webkit` (CI) / without `--with-deps` (local); run the checker from `dist/.playwright` against the stage dir with `--steps web/cross-browser-steps.json --out dist/web-check --dpr 1,2`; non-zero → FAIL.
8. Zip with `index.html` at the zip root.

`web/cross-browser-steps.json` for the skeleton: `{"frames": 30}`, `{"expectLog": "<displayName regex> \\d+\\.\\d+\\.\\d+ \\(web, [0-9a-f]{7}"}`, `{"probe": "title", "eval": "document.title"}`, `{"shot": "start"}`, `{"loseContext": true}`.

- [ ] **Step 1: Failing test:** `Get-WasmBindgenVersion` on a fixture `Cargo.lock` returns `0.2.129`.
- [ ] **Step 2–4:** run → FAIL, implement, PASS.
- [ ] **Step 5: Run** `pwsh tools/release/package-web.ps1` on the skeleton → exit 0; report shows Chromium, Firefox, WebKit `ok`, probes identical (title contains the version), `zip: dist/BevySkeleton-0.1.0-web.zip`. Read `dist/web-check/chromium-dpr1/start.png`: corner label shows `0.1.0 (web, …)`.
- [ ] **Step 6: Commit** `feat(release): web track packaging (wasm build, bindgen, budget, cross-browser check, zip)`.

---

### Task 5: Workflows

**Files:**
- Create: `.github/workflows/ci.yml`, `release.yml`, `publish.yml`, `kit-selftest.yml`
- Modify: `tools/release/ReleaseLib.psm1` (+ `Publish-Draft`, `Publish-Release`), `tools/release/tests/ReleaseLib.Tests.ps1`

**Interfaces:**
- Consumes: Tasks 2–4 scripts.
- Produces:
  - `Publish-Draft -Tag <string> -Assets <string[]> -NotesFile <string>`: no Release → `gh release create <tag> --draft --title <tag> --notes-file`; draft exists → `gh release upload --clobber` + `gh release edit --notes-file`; published exists → throw `release <tag> is already public; bump the version`.
  - `Publish-Release -Tag <string>`: refuses unless the Release exists and is a draft or already public; `gh release edit <tag> --draft=false`.
  - Both call `gh` through a `$script:Gh` scriptblock so tests can swap in a fake.
- Workflow contracts:
  - `ci.yml`: on `pull_request`, `push` to `main`; ubuntu; Rust cache; native gate; wasm check+clippy when `release.json tracks.web` is true; `pwsh tools/release/tests/run.ps1`.
  - `release.yml`: `on: push: tags: ['windows-v*','web-v*']` and `workflow_call: inputs: { tag: string, dry_run: boolean }`. Jobs: `verify` (ubuntu; `Test-ReleaseTag` with `-DryRun` when `dry_run`; outputs `track`, `version`), `windows` (`windows-latest`, if track == windows: `package-windows.ps1 -SmokeSeconds 0`, upload zip artifact), `web` (ubuntu, if track == web: install Binaryen, `package-web.ps1`, upload zip + `dist/web-check` artifact), `draft` (unless `dry_run`: download artifacts, notes from `Get-ChangelogSection`, `Publish-Draft`). `permissions: contents: write`.
  - `publish.yml`: `workflow_dispatch: inputs: tag`; verify again; `Publish-Release`; if `secrets.BUTLER_API_KEY` and `vars.ITCH_TARGET`: download the zip from the Release (`gh release download`), install butler, `butler push <zip> $ITCH_TARGET:<channel> --userversion <version>`, `butler status` until processed (10 min cap).
  - `kit-selftest.yml`: on `pull_request`/`push` with paths `tools/release/**`, `release.json`, `.github/workflows/**`, `src/main.rs`, `src/build_info.rs`, `web/**`, and `workflow_dispatch`; two calls to `release.yml` with `tag: windows-v<version>` / `web-v<version>` (version read in a small first job) and `dry_run: true`.

- [ ] **Step 1: Failing tests** with a fake `gh` recording calls: no Release → `create … --draft`; draft → `upload --clobber` + `edit`; public → throws the exact message; `Publish-Release` on a missing tag throws.
- [ ] **Step 2–4:** run → FAIL, implement, PASS.
- [ ] **Step 5: Lint** each workflow with `actionlint` if installed (else `npx --yes @action-validator/cli <file>`); fix findings.
- [ ] **Step 6: Commit** `ci: ci, release (draft), publish and kit self-test workflows`. (They first run in Task 8.)

---

### Task 6: Skills and docs

**Files:**
- Create: `.claude/skills/release/SKILL.md`, `.claude/skills/windows-release/SKILL.md`, `.claude/skills/bevy-web-release/` (moved from `~/.claude/skills/bevy-web-release/`, minus `scripts/` which now live in `tools/release/`), `docs/RELEASING.md`
- Modify: `AGENTS.md`, `docs/KIT.md`, `docs/NEW_PROJECT.md`, `README.md`
- Outside the repo (user decision: exactly one `bevy-web-release` skill, the skeleton's): delete `~/.claude/skills/bevy-web-release/`; in `~/.claude/skills/bevy/SKILL.md` and `~/.claude/skills/bevy-wasm-webgpu/SKILL.md` change its row/link to "`bevy-web-release` — project skill shipped by bevy-skely (`.claude/skills/` in projects made from it)".

**Interfaces:**
- Consumes: script names, flags, tags, secrets and variables from Tasks 2–5.

Content decisions:
- `release` (`disable-model-invocation: true`): questions (tracks, version, AI use since last release) → release-prep PR (`release/vX.Y.Z`: `Cargo.toml` + `Cargo.lock` + `CHANGELOG.md`) → after merge, show `git tag <track>-vX.Y.Z <sha>` + push commands, run only on yes → watch `release.yml` (`gh run watch`) → give the draft's zip(s) and the approval checks of the track skill → ask "publish `<tag>` to GitHub Releases[ and itch `<ITCH_TARGET>:<channel>`]?" → on yes `gh workflow run publish.yml -f tag=<tag>` → report (tags per track = current versions: `git tag -l "<track>-v*" --sort=-v:refname`).
- `windows-release` (model-invocable; description: "Use when packaging, play-testing or publishing the Windows build of a Bevy game…"): schicht's skill generalised: package locally, failure table (dev crate, dev marker, missing version string, cargo-about licence with the copyleft rule, smoke errors), playtest of the draft zip, first-time itch page checklist with game-specific fields asked from the user (content warnings, AI disclosure, genre/tags), no butler-by-hand unless the user picks it.
- `bevy-web-release`: tool paths → `tools/release/`; step 4 (build and package) → `pwsh tools/release/package-web.ps1`; new last step: set `tracks.web` to `true` in `release.json` once the matrix passes; the report template keeps every slot.
- `docs/RELEASING.md`: flow diagram from the spec, the version table ("where versions are recorded"), commands to see each track's version, secrets/variables, local rehearsal (`package-*.ps1`), re-run rules.
- `AGENTS.md`: a "Releases" line (`/release`, track skills, `docs/RELEASING.md`); the quality gate notes the wasm lines when the web track is on.
- `KIT.md` / `NEW_PROJECT.md`: new paths in the tables; `README.md`: one releasing line.

- [ ] **Step 1:** write the files.
- [ ] **Step 2: Check** every command, flag, file and secret named in the skills exists in Tasks 2–5 (grep each), and that `~/.claude/skills/bevy-web-release` no longer exists while `.claude/skills/bevy-web-release/SKILL.md` does.
- [ ] **Step 3: Commit** `docs(release): release, windows-release and bevy-web-release skills; RELEASING.md`.

---

### Task 7: New-project setup

**Files:**
- Modify: `scripts/setup.ps1`, `scripts/setup.sh`

Changes (both scripts, same behaviour):
- `release.json`: `displayName` = the project name as typed (`-Name`/folder), `archiveName` = it without non-alphanumerics, `tracks.web` = `false`.
- Delete `.github/workflows/kit-selftest.yml` and `docs/superpowers/` (skeleton-only design history).
- Create `CHANGELOG.md` with its header (section shape from the spec) and an empty `## v0.1.0` section.
- Generated `README.md` gains: `Releasing: docs/RELEASING.md (/release)`.
- Keep `tools/release/` (the existing "remove empty tools/" rule must not delete it).

- [ ] **Step 1: Run** `setup.ps1 -Name "Test Game" -Yes -SkipBuild` on a temp copy of the worktree (copy without `.git`, then `git init` + commit so setup has history to replace) → check: `release.json` displayName `Test Game`, archiveName `TestGame`, web `false`; no `kit-selftest.yml`; `CHANGELOG.md` present; `tools/release/` present; crate renamed `test_game`.
- [ ] **Step 2:** same with `bash scripts/setup.sh --name "Test Game" --yes --skip-build` on another copy → identical file results (diff the two trees, ignoring `.git`).
- [ ] **Step 3: Run** `pwsh tools/release/tests/run.ps1` and `cargo check` in the PowerShell copy → PASS.
- [ ] **Step 4: Commit** `feat(setup): release config, changelog and self-test cleanup for new projects`.

---

### Task 8: End-to-end on GitHub

- [ ] **Step 1:** push `feature/release-tracks` to `babak-ss/bevy-skely` (babak-ss credentials) and open a PR into `main` (body: summary, `No ADR`, test evidence; ends with the Claude Code line).
- [ ] **Step 2:** wait for `ci.yml` and `kit-selftest.yml` (both tracks, `dry_run`) → green; fix and push until green. Record run URLs and the web check artifact.
- [ ] **Step 3:** download the self-test's Windows zip artifact, unzip, run the exe for 20 s (local smoke of the CI binary): log shows `Bevy Skeleton 0.1.0 (windows, <sha>)`.
- [ ] **Step 4:** print the PR link and open it in the browser (`Start-Process <url>`). The user merges.

The full tag → draft → publish path is first exercised on a real game (Koen, next project), where the release has something to publish; the `Publish-Draft`/`Publish-Release` logic is covered by Task 5's tests.
