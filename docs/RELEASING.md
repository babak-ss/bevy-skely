# Releasing

Two tracks, Windows and web, each shipped by its own git tag: `windows-vX.Y.Z`, `web-vX.Y.Z`.
Tracks ship independently (web may be at `0.4.0` while Windows last shipped `0.3.0`); the same
number always means the same code. Agents run it with the `/release` skill; this page is the same
flow for a person. Per-game values live in `release.json`.

## Flow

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

1. **Release prep**: PR from `release/vX.Y.Z` into `main`: `version` in `Cargo.toml` (+ `Cargo.lock`)
   and a `## vX.Y.Z` section on top of `CHANGELOG.md` (a `Web only:` / `Windows only:` line where
   tracks differ). Skip when the version exists and only the other track ships it. Semver, chosen by
   hand: patch for fixes, minor for features, major for a relaunch.
2. **Tag** the merge commit on `main`, per track, and push:
   `git tag windows-vX.Y.Z <sha>; git push origin windows-vX.Y.Z`. A real tag needs the
   `CHANGELOG.md` section and a commit that is on `origin/main`. (The skeleton repo itself is never
   tagged; only games made from it. Setup creates their `CHANGELOG.md`.)
3. **`release.yml`** runs per tag: `verify` (tag version = `Cargo.toml`, changelog section, commit
   on `main`, track on in `release.json`), then the track job (Windows on `windows-latest`, web on
   `ubuntu-24.04` (pinned: Playwright browser support); both run the track's `package-*.ps1`), then a **draft** Release named after the
   tag, notes = the changelog section, assets = the zip (web: also the cross-browser `report.json`,
   attached as `<archiveName>-<version>-web-check.json`; the screenshots stay in the workflow
   artifact `web-check`). The web zip carries `licenses/THIRD_PARTY_LICENSES.html`, linked from the page footer.
4. **Approve**: download the draft's zip. Windows: unzip into a clean folder, run it, no console
   window, the corner label reads the tag's version, the licence page names the game
   (`.claude/skills/windows-release`). Web: serve the unzipped folder and do the by-hand checks
   (`.claude/skills/bevy-web-release`, "By hand, per browser").
5. **Publish**: Actions → `publish` → Run workflow, input `tag`, or
   `gh workflow run publish.yml -f tag=<tag>`. It re-verifies, takes the zip from the draft (no
   rebuild), makes the Release public, then pushes to itch.io when configured (below).

A hotfix is a normal fix merged into `main` plus a patch release; no hotfix branches.

## Where versions are recorded

| What | Where | Edited by hand? |
|---|---|---|
| The version | `version` in `Cargo.toml` | the only place a version is typed |
| What changed | `CHANGELOG.md` | in the release-prep PR |
| Which track shipped which version, from which commit | the tags `windows-v*`, `web-v*` | never; created by the tag step |
| The zips | the GitHub Releases | never |
| What itch.io shows | `butler push --userversion X.Y.Z` | never; `publish.yml` sets it |

Version of each track = its newest tag:

```
git tag -l "windows-v*" --sort=-v:refname
git tag -l "web-v*" --sort=-v:refname
```

Inside the game the same version shows as `X.Y.Z (windows|web, <commit>)` in the startup log line,
the window / page title and a corner label; a build outside the scripts reads `X.Y.Z+dev`
(`src/build_info.rs`). Turn the corner label off with `BuildInfoPlugin { show_label: false }` and
show `BuildInfo` in your own menu.

## Secrets and variables

Only for the itch.io push; without them `publish.yml` makes the Release public and skips itch.

| Name | Kind | Value |
|---|---|---|
| `BUTLER_API_KEY` | repo secret | itch.io API key (itch.io → Settings → API keys) |
| `ITCH_TARGET` | repo variable | `user/game` |

Channels: `windows` for the Windows track, `html5` for web. A push never changes the itch page's
visibility.

## Rehearse locally

Same scripts as CI; no tag, no network side effects. Output lands in `dist/`.

```
pwsh tools/release/package-windows.ps1 [-SmokeSeconds <n>]   # -> dist/<archiveName>-<version>-windows.zip
pwsh tools/release/package-web.ps1 [-SkipCrossBrowser]       # -> dist/<archiveName>-<version>-web.zip
```

Each prints `FAIL: <reason>` and exits 1 on a failed check, and ends with `zip: <path>` on success.
`wasm-opt` (Binaryen) is optional locally (a warning); CI installs a pinned Binaryen release. The web build takes
over ten minutes. `web/cross-browser-steps.json` holds `@@VERSION@@`, `@@COMMIT@@`,
`@@DISPLAY_NAME@@` placeholders that `package-web.ps1` fills in; run
`tools/release/cross-browser-check.mjs` directly only on an expanded copy.

The skeleton's own `kit-selftest.yml` runs both scripts through `release.yml` with `dry_run`;
it is removed by setup.

## Re-running

- A failed `release.yml` run: re-run it. The existing draft and its assets are replaced, not
  duplicated.
- A tag whose Release is already public is refused: fix, bump the version, release again.
- `publish.yml` is safe to re-run (a public Release stays public; pushing the same zip to itch
  again changes nothing for players), e.g. after a failed itch push.
- Never move or reuse a pushed tag.

## Workflows

| File | Trigger | Does |
|---|---|---|
| `ci.yml` | PRs, pushes to `main` | native gate; wasm check/clippy when `tracks.web` is `true` |
| `release.yml` | tags `windows-v*`, `web-v*` | verify, package, draft Release |
| `publish.yml` | by hand, input `tag` | verify, make public, optional itch push |
| `kit-selftest.yml` | skeleton only | dry-run of both tracks |
