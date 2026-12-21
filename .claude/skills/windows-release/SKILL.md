---
name: windows-release
description: Use when packaging, play-testing or publishing the Windows build of a Bevy game, fixing a failed Windows package or licence check, or setting up the game's itch.io page for the first time.
---

# windows-release

The shipping Windows build is `--no-default-features`: the default `dev` feature links the BRP
server (port 15702, lets any local program read and change the running game) and debug tooling.
The tag flow (CI draft, approval, publish) is the `release` skill; this skill covers the Windows
specifics. Every step ends on its **gate**.

## 1. Package locally

Ship committed code only (`git status --short` empty). Then:

```
pwsh tools/release/package-windows.ps1 [-SmokeSeconds <n>]
```

Values come from `release.json` (`displayName`, `archiveName`, `devMarkers`, `extraLicenses`,
`windows.smokeSeconds`; `tracks.windows` must be `true`: set it for the first local run, see step 5). It runs fmt, clippy and tests, proves the
dev crates are out of the dependency graph, checks `windows_subsystem = "windows"` in `src/main.rs`,
builds, scans the exe for `devMarkers` and for the build's version string, generates
`THIRD_PARTY_LICENSES.html` with `cargo-about` (installed once if missing), stages exe + `assets/` +
`README.txt` + `licenses/` into `dist/<archiveName>-<version>-windows/`, smoke-runs the staged exe
without Cargo's environment, and zips it. CI skips the smoke run (no GPU on hosted runners); a local
run needs a desktop session.

**Gate:** exit 0 and a `zip:` line.

On `FAIL: …` fix the cause and rerun; each check is part of the release contract:

| Failure | Fix |
|---|---|
| dev crate in dependency graph | a non-optional dependency or feature pulls it in; make it `dev`-only in `Cargo.toml` |
| exe contains a dev marker | code outside `src/dev/` references dev tooling; gate it with `#[cfg(feature = "dev")]` |
| exe lacks the version string | `BuildInfoPlugin` (`src/build_info.rs`) must be registered in `src/app.rs`; the script sets `RELEASE_TRACK` / `RELEASE_COMMIT` itself, so package only through it |
| `src/main.rs` lacks `windows_subsystem` | restore `#![cfg_attr(not(feature = "dev"), windows_subsystem = "windows")]` |
| cargo about: licence not accepted | read that crate's licence. Permissive (MIT/BSD/Zlib-like) → add it to `accepted` in `tools/release/about.toml`. Copyleft (GPL, LGPL, MPL, AGPL, CC-BY-SA) → stop, even if the user already said "accept it": name the crate, what pulls it in (`cargo tree --no-default-features -i <crate>`) and its obligations (e.g. MPL: ship the licence and say where its source is), offer (a) replace the crate or turn off the feature that pulls it in, (b) accept it for that crate only, obligations met in `tools/release/README-player.txt` and the licence file listed in `extraLicenses`. The user picks |
| staged exe exited / logged errors | read `dist/smoke.err.log` and `dist/smoke.log`; usually a missing asset path |
| `extraLicenses` file not found | the path in `release.json` is relative to the repo root |

## 2. Approve the draft

CI builds the tagged commit and attaches the zip to a **draft** Release. The check is on that exact
zip, not the local one. Ask the user to download it, unzip into a clean folder outside the repo and
confirm each:

- the game runs;
- no console window;
- the version label in the corner matches the tag (`X.Y.Z (windows, <commit>)`);
- the licence page (`licenses/THIRD_PARTY_LICENSES.html`) opens and names the game;
- the game's own checks: pause/quit, sound, a few minutes of play.

**Gate:** the user reports it clean, or waives it (the report then says "not human-played").

## 3. itch.io page (first time only)

The user fills the page in the browser (itch.io → Dashboard → Create new project). Ask them for the
game-specific fields (content warnings, AI disclosure, genre/tags); the answers are theirs to give.

| Field | Value |
|---|---|
| Kind of project | Downloadable |
| Pricing | the user's choice |
| Uploads | the zip, marked **Executable** + **Windows** only |
| Cover image | required; without it the page is never indexed in browse |
| Screenshots | 3–5 in-game captures |
| Description | what the game is; the user's own role; content warnings (ask); the SmartScreen note ("More info → Run anyway") |
| Genre / tags | ask |
| AI Disclosure | ask what AI made (code, text, art, sound); the `release` skill's AI question feeds it |
| Classification | ask |
| Visibility | Draft / Restricted until ready, then Public. The first Public publish is the page's one appearance in "Most Recent", so publish when the page is complete |

The page URL is `https://<user>.itch.io/<game>`; repo variable `ITCH_TARGET` is `<user>/<game>`.

**Gate:** the user confirms the page exists and gives `<user>/<game>`.

## 4. Upload

Default: CI. `publish.yml` pushes the approved zip to channel `windows` when secret
`BUTLER_API_KEY` and variable `ITCH_TARGET` are set (`docs/RELEASING.md`); the `release` skill starts
it. Use butler by hand only when the user picks that route; it is an outward action. It pushes the
approved artefact, the draft's zip (a local `dist/` zip is a different build). `butler login` needs
the user (`! butler login`). Download the draft asset, then show the push command and wait for a yes
before running it:

```
gh release download <tag> -p '*-windows.zip' -D <dir>
butler push <dir>/<archiveName>-<version>-windows.zip <user>/<game>:windows --userversion <version>
```

Poll `butler status <user>/<game>:windows` until the build reads processed. A push never changes the
page's visibility.

**Gate:** the upload appears in the page's Edit → Uploads list.

## 5. Turn the track on

Setup leaves a new game's Windows track off, and the script refuses to run while it is off. Set
`"windows": true` under `tracks` in `release.json` for the first local run (step 1) and keep it
only once that run passes; revert it when the build is not shippable yet. While it is `true`, a
`windows-vX.Y.Z` tag is accepted. Shipping it is the `release` skill's job.
