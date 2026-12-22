# Release tracks for Bevy projects: design

- **Date:** 2026-12-21
- **Repo:** babak-ss/bevy-skely (the Bevy project skeleton)
- **Status:** draft, awaiting approval (builder check done; publish gate chosen by the user: CI drafts, a person approves, a second workflow publishes)

## Intent

Every game made from this skeleton can ship on two **tracks**, Windows and web, each on its
own schedule, without a hand-made release process per project. The skeleton already makes a
new Bevy repo agent-ready (BRP, skills, rules); this adds the last mile: a version, release
notes, a tested build per platform, a GitHub Release, and an optional itch.io upload.

It is modelled on the release flow of `azury-funnel` (version in one file, a release-prep PR
with a `CHANGELOG.md` section, an automated publish step), made simpler: no production branch,
no issue automation, no checklist workflow.

It also brings two existing skills into the skeleton so they travel with every new game:

- `bevy-web-release` (user-level today, `~/.claude/skills/bevy-web-release`): porting a Bevy
  game to the browser and proving it behaves like native and the same in every browser.
- `itch-windows-release` (project-level in `~/WS/Lab/schicht`): the shipping Windows build,
  packed with licences, smoke-run, play-tested and published to itch.io. Written for one game
  (names, warnings, debug keys); generalised here.

## Goals

- One version source per project: `version` in `Cargo.toml`.
- A release of a track is one git tag: `windows-vX.Y.Z` or `web-vX.Y.Z`. Pushing it makes CI
  check, build, package and publish that track. Tracks ship independently: web can be at
  `0.4.0` while Windows last shipped `0.3.0`; the same number always means the same code.
- The same packaging scripts run locally and in CI, so a release can be rehearsed on a laptop.
- Works for any Bevy 0.19 project made from the skeleton: nothing game-specific in scripts or
  skills; per-game values live in one config file.
- Agents can run a release end to end through skills; people can follow `docs/RELEASING.md`.

## Non-goals

- macOS and Linux tracks (dropped by the user; the design leaves room for another track).
- Code signing (Windows SmartScreen) and notarisation.
- Issue/PR automation (labels, closing issues on release) and a release-checklist workflow.
- Steam or other stores. itch.io is the only store integration.
- Automatic version bumps from commit messages.

## Anti-goals (would make it a failure even if it works)

- Long-lived per-platform branches that drift apart.
- A release that ships dev tooling (BRP server on port 15702, debug panels) to players.
- A web build published without the parity checks of `bevy-web-release`.
- Anything outward-facing (tag push, GitHub Release, itch upload) done by an agent without the
  user saying yes to that specific action.
- Per-project copies of logic that should be config (game names hard-coded in scripts).

## Constraints

- Bevy 0.19.1, Rust stable, Windows 11 dev machine with PowerShell 7; the skeleton's `dev`
  feature is default-on, shipping builds use `--no-default-features`.
- `scripts/setup.ps1|sh` turns a clone into a new project (renames the crate, fresh history,
  deletes kit-only files). Everything added here must survive setup and be renamed by it.
- Repos may be private: GitHub Actions minutes are limited, Windows runners count 2×. Builds
  are cached; nothing runs a release build on every PR.
- A fat-LTO web build of a full-feature Bevy app takes ~12 min; a Bevy wasm is tens of MB raw
  (measured on Koen: 56 MB raw, 7.2 MB Brotli with debug names, 5.7 MB without).
- The bevy CLI (0.1.0-alpha.2) copies a custom `web/index.html` as-is and installs a matching
  `wasm-bindgen`, but runs `wasm-opt` only when Binaryen is installed.
- PowerShell 7 exists on GitHub's Windows and Ubuntu runners, so one script language covers
  local and CI.

## Approaches

- **A. Tag per track, CI builds and publishes (chosen).** `windows-vX.Y.Z` / `web-vX.Y.Z` tags
  trigger a release workflow. Reproducible, independently verified, each track on its own
  schedule; the scripts it calls also run locally.
- **B. Local scripts only.** Simplest and free of CI minutes, but a release depends on the
  state of one machine and nothing checks it independently.
- **C. Branch promotion (azury-style `main` → `release/<track>`).** Familiar, but per-track
  branches drift and every fix must be merged into each; a game build is a commit, which a tag
  already names.

The user picked **A**.

## Design

### Flow

```
feature/* --PR--> main --(release-prep PR: version + CHANGELOG)--> main
                                  |
                   git tag windows-vX.Y.Z / web-vX.Y.Z, push
                                  |
     release workflow: verify -> build + package (+ automated checks) -> DRAFT GitHub Release
                                  |
           person plays / checks the exact zips of the draft, says yes
                                  |
     publish workflow (started by hand, input: tag): Release public -> itch upload (optional)
```

1. **Release prep** (one PR into `main`, branch `release/vX.Y.Z`): bump `version` in
   `Cargo.toml` (and `Cargo.lock`), add `## vX.Y.Z` on top of `CHANGELOG.md`. Skipped when the
   version already exists and only another track ships it.
2. **Tag** the merge commit on `main` per track to ship, and push the tag(s).
3. **CI release workflow**, per tag:
   - **verify**: the tag's version equals `Cargo.toml`'s; `CHANGELOG.md` has its section; the
     tagged commit is on `main`; the track is enabled (below).
   - **build + package** with the track's script (below), including the native quality gate.
   - **draft**: a **draft** GitHub Release named after the tag (visible to repo collaborators
     only), notes = the `CHANGELOG.md` section, assets = the track's zip plus, for web, the
     cross-browser screenshots and `report.json`.
   - Re-running a failed workflow is safe: an existing draft and its assets are replaced, not
     duplicated. A tag whose Release is already published is refused.
4. **Approval** (person): download the draft's zip and check that exact build.
   - Windows: unzip outside the repo and play it (the smoke run CI cannot do, plus the
     playtest).
   - Web: serve the unzipped folder locally (`cross-browser-check.mjs` serves a folder) and do
     the by-hand checks of `bevy-web-release` (audio heard, real wheel/trackpad, hidden tab),
     review the CI screenshots side by side.
   - The first time a track goes to itch, the itch page is set up (checklist in the skills).
5. **Publish** (`publish.yml`, `workflow_dispatch`, input: the tag): only after the user's yes,
   which the `/release` skill asks for explicitly. It re-runs `verify`, takes the zip from the
   draft (no rebuild), makes the Release public, then, if `BUTLER_API_KEY` (secret) and
   `ITCH_TARGET` (`user/game`, repo variable) are set, `butler push` to channel `windows` or
   `html5` with `--userversion X.Y.Z`. A push never changes the itch page's visibility.
   Re-running it is safe (publishing an already public Release and pushing the same zip again
   are no-ops for players).

A hotfix is a normal fix merged into `main` plus a patch release; no hotfix branches (solo
projects keep `main` releasable).

### Version and notes

- Semver `X.Y.Z`, chosen by hand in the release-prep PR: patch for fixes, minor for new
  features, major by hand for a relaunch. One `CHANGELOG.md` for both tracks; a section may
  have a `Web only:` / `Windows only:` line where tracks differ.
- `version` in `Cargo.toml` is the only place a version is typed. Recorded, never hand-edited:
  `CHANGELOG.md` (what changed), the track tags (which track shipped which version, from which
  commit: the release record), the GitHub Releases (the zips), itch `--userversion`. "Which
  version is each track on" = the newest `windows-v*` / `web-v*` tag; `docs/RELEASING.md` shows
  the command and `/release` prints it.

### The version inside the game

Every build knows what it is, so a player's screenshot or log identifies the exact build.

- **Build info**, compiled in: version from `CARGO_PKG_VERSION`; track and commit from
  `option_env!("RELEASE_TRACK")` / `option_env!("RELEASE_COMMIT")`, which only the packaging
  scripts set. A build without them is a dev build. Display string:
  - shipped: `0.3.0 (windows, a1b2c3d)` / `0.3.0 (web, a1b2c3d)`;
  - anything else: `0.3.0+dev`.
- A `BuildInfoPlugin` in the skeleton (`src/build_info.rs`, registered in `app.rs`):
  - a `BuildInfo` resource (`Reflect`, readable over BRP);
  - one startup log line: `<displayName> 0.3.0 (web, a1b2c3d)`; on the web it lands in the
    browser console, so bug reports with a console log carry it;
  - the native window title gets the version (`My Game 0.3.0`); the web page title too;
  - a small, low-contrast version label in a screen corner, on by default. Games move it into
    their own menu or credits screen later and turn the corner label off with one setting.
- The packaging scripts check the result: the built exe/wasm must contain the display string
  (so a release can never ship reading `+dev`), and the Windows smoke run and the cross-browser
  run look for the startup log line.

### Per-game config: `release.json`

One file at the repo root, read by both scripts and the skills (PowerShell and Node parse JSON
natively; no TOML parser needed):

```json
{
  "displayName": "My Game",
  "archiveName": "MyGame",
  "tracks": { "windows": true, "web": false },
  "devMarkers": ["bevy_remote", "bevy_brp_extras", "brp_extras"],
  "extraLicenses": [],
  "web": { "budgetMB": 50, "maxFiles": 1000, "crossBrowser": true },
  "windows": { "smokeSeconds": 20 }
}
```

`setup.ps1|sh` fills `displayName`/`archiveName` from the project name. In the skeleton both
tracks are on (the self-test needs them); setup turns the web track off for the new project:
it is switched on once the game has been ported with `bevy-web-release` (a game that uses
threads or `std::fs` must not get a broken web release by default).

### Windows track: `tools/release/package-windows.ps1`

Generalised from schicht's `package.ps1`; same contract, values from `release.json`:

1. Native quality gate: `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`,
   `cargo test`.
2. Dev crates (`bevy_remote`, `bevy_brp_extras`, `bevy-agent-feedback-plugin`) absent from the
   `--no-default-features` dependency graph.
3. `#![cfg_attr(not(feature = "dev"), windows_subsystem = "windows")]` present in
   `src/main.rs` (the skeleton's `main.rs` gains this line).
4. `cargo build --release --no-default-features`; scan the exe for `devMarkers`.
5. Third-party licences with `cargo-about` (`tools/release/about.toml`: permissive allow-list;
   copyleft is a per-crate decision of the user, never automatic).
6. Stage exe + `assets/` + `README.txt` (from `tools/release/README-player.txt`, a template with
   the display name) + `licenses/` (generated HTML + `extraLicenses`).
7. Smoke-run the staged exe without Cargo's environment for `smokeSeconds`; fail on exit or on
   `ERROR` / `panicked` / `Path not found` in its output. Locally only when a desktop session
   exists; in CI the smoke run is skipped (no reliable GPU/window on hosted runners) and the
   report says so.
8. Zip `dist/<archiveName>-<version>-windows.zip`.

### Web track: `tools/release/package-web.ps1`

Implements step 4 of `bevy-web-release`, with its tools copied into the repo
(`tools/release/web-audit.sh`, `wasm-size.cjs`, `cross-browser-check.mjs`):

1. Native quality gate (as above) plus
   `cargo check --target wasm32-unknown-unknown --release --no-default-features` and the wasm
   clippy line.
2. `cargo build --profile web-release --target wasm32-unknown-unknown --no-default-features`
   (`[profile.web-release]` added to the skeleton's `Cargo.toml`: `opt-level = "z"`,
   `lto = "fat"`, `codegen-units = 1`, `strip = true`).
3. `wasm-bindgen --target web` with the CLI version taken from `Cargo.lock` (installed if
   missing or different); `wasm-opt -Oz` when Binaryen is on PATH (CI installs it), else a
   warning.
4. Stage `web/index.html` (the shell from `bevy-web-release`, with `ENTRY` pointing at the
   generated glue), the glue + wasm, and `assets/`.
5. Size report (`wasm-size.cjs`) and budget check: Brotli size and file count against
   `web.budgetMB` / `web.maxFiles`.
6. If `web.crossBrowser` and `web/cross-browser-steps.json` exist: serve the stage and run
   `cross-browser-check.mjs` in Chromium, Firefox and WebKit (Playwright, installed on demand);
   any error or probe difference fails the build. Screenshots and `report.json` are uploaded
   as a workflow artifact for side-by-side review.
7. Zip `dist/<archiveName>-<version>-web.zip` with `index.html` at the zip root.

The skeleton's `src/main.rs` gains the wasm `Window.canvas = "#bevy"` and
`AssetMetaCheck::Never` lines under `cfg(target_arch = "wasm32")`, and a
`compile_error!` when `dev` is enabled on wasm. The skeleton itself (a blank app) must pass the
web track, which is how the scripts are tested.

### CI: `.github/workflows/`

- `ci.yml` (PRs and pushes to `main`): the native quality gate on `ubuntu-latest`; the wasm
  `check`/`clippy` lines too when `tracks.web` is true. No release builds. Rust cache.
- `release.yml` (tags `windows-v*`, `web-v*`, and `workflow_call` with `dry_run`): `verify` on
  ubuntu, then the track job (`windows-latest` for Windows, `ubuntu-latest` for web), then the
  draft Release (skipped when `dry_run`). Rust cache per track. Needs `contents: write`.
- `publish.yml` (`workflow_dispatch`, input `tag`): verify, undraft, optional itch push.
- `kit-selftest.yml` (skeleton only; `setup.ps1|sh` deletes it): on PRs and pushes that touch
  `tools/release/`, `release.json`, `.github/workflows/` or `src/main.rs`, and by hand. Calls
  `release.yml` with `dry_run` for both tracks on the blank skeleton, with a generated
  throwaway `CHANGELOG.md` section, so both packaging scripts and the workflow are exercised
  before any game depends on them. The skeleton repo is public, so its Actions minutes are
  free; game repos never run it.

### Skills, in `.claude/skills/` of the skeleton

| Skill | Invocation | Role |
|---|---|---|
| `release` | user (`/release`) | The whole flow: ask which track(s) and version; release-prep PR; after merge, show the exact tag commands and push only on the user's yes; watch the release workflow; hand the user the draft's zips and the track's approval checks; ask for the yes to publish (naming exactly what goes public and where); start `publish.yml`; report. Points to the track skills for track-specific steps. |
| `windows-release` | model + user | Generalised `itch-windows-release`: run `package-windows.ps1` locally, fix failures by its table (incl. the copyleft rule), human playtest, first-time itch page checklist (generic: no game-specific warnings; asks the user for content warnings and AI disclosure), upload via CI or local butler. |
| `bevy-web-release` | model + user | As today, plus: its build/package step points at `package-web.ps1`, its tools at `tools/release/`; enabling the web track in `release.json` is its last step. |

The user-level copy of `bevy-web-release` stays until the skeleton version is merged, then is
replaced by a pointer or removed (the user decides). schicht keeps its own skill.

### Docs

- `docs/RELEASING.md`: the flow for a person: prep PR, tags, what CI does, secrets/variables to
  set (`BUTLER_API_KEY`, `ITCH_TARGET`), local rehearsal commands, how to re-run.
- `AGENTS.md`: one line pointing at `/release` and the track skills; the quality gate gains the
  wasm lines when the web track is on.
- `docs/KIT.md` / `NEW_PROJECT.md`: list the new files; `README` generated by setup mentions
  releasing.
- `CHANGELOG.md` template (empty, with the section shape) created by setup for the new
  project, not for the skeleton itself.

## Left to the builder

- Exact YAML (actions versions, cache keys), script internals, error messages.
- How `setup.ps1|sh` rewrites `release.json` and creates `CHANGELOG.md`.
- The player README template's wording.
- Whether the web packaging calls `bevy build` or cargo + wasm-bindgen directly, as long as the
  same commands run locally and in CI and the wasm-bindgen version matches `Cargo.lock`.

## After this

Bring the system into Koen (it predates it): copy the release files, port Koen to the web with
`bevy-web-release`, then cut `windows-v0.1.0` and `web-v0.1.0`.
