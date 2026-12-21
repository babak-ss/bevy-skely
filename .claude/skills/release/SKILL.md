---
name: release
description: Use when the user runs /release, or asks to cut, ship or publish a Windows or web release of this game.
disable-model-invocation: true
---

# release

Runs one release end to end. Tracks ship independently: a tag `windows-vX.Y.Z` or `web-vX.Y.Z`
makes CI build, package and draft that track; `publish.yml` makes it public. Background and
secrets: `docs/RELEASING.md`.

**Outward actions** are the tag push, `gh workflow run publish.yml` and any itch push. Before
each one, show the exact command and what it makes visible, then wait for a yes to that action.
A yes to an earlier step is no yes to this one. Invoking `/release` is the yes to pushing the
`release/vX.Y.Z` branch and opening its prep PR; it is no yes to anything else. Never merge a PR: the
user merges.

Every step ends on its **gate**.

## 1. Questions

Ask in one message, then wait:

- Which track(s): `windows`, `web`. A track with `false` under `tracks` in `release.json` is off:
  windows → skill `windows-release`; web → skill `bevy-web-release` (its last step enables it).
- Version `X.Y.Z`: patch for fixes, minor for features. Run `git fetch --tags`, then show where each track stands, newest first:
  `git tag -l "windows-v*" --sort=-v:refname` and `git tag -l "web-v*" --sort=-v:refname`.
  No tag for a track means it has never shipped (first release).
  The version may already be in `Cargo.toml` when the other track shipped it: then skip step 2.
- AI use since the last release (feeds the itch AI disclosure).

**Gate:** all three answered; the version is settled.

## 2. Release-prep PR

Work in a worktree on branch `release/vX.Y.Z` from `main`, with a clean tree. One commit:

- `Cargo.toml` `version = "X.Y.Z"`; refresh `Cargo.lock` (`cargo check`).
- `CHANGELOG.md`: `## vX.Y.Z` on top, user-facing notes; a `Web only:` / `Windows only:` line where
  the tracks differ. A tag without this section fails `verify`. Create the file when missing.

Run the native gate (`AGENTS.md`), push the branch, open the PR, print its link and open it in the
browser. Stop; the user reviews and merges.

**Gate:** the user says the PR is merged. `git fetch origin`; `git log -1 origin/main` is the merge
commit, `<sha>`. A real tag needs the `CHANGELOG.md` section and `<sha>` on `origin/main`. The
skeleton repo itself is never tagged, only games made from it.

## 3. Tag

Per track, show:

```
git tag <track>-vX.Y.Z <sha>
git push origin <track>-vX.Y.Z
```

Run them only on a yes (outward action). A rehearsal needs no tag:
`pwsh tools/release/package-windows.ps1` / `pwsh tools/release/package-web.ps1`.

**Gate:** tag on `origin`.

## 4. Watch CI

`gh run list --workflow release.yml --branch <tag> --limit 1` (the tag, so two tags don't mix), then `gh run watch <id> --exit-status`. On a red
run read `gh run view <id> --log-failed`: a code problem goes through a new PR and a new patch
version; a flaky one is `gh run rerun <id>`, after asking the user (a re-run replaces the draft and its assets). A tag
whose Release is already public is refused: bump the version.

**Gate:** run green and the draft exists (`gh release view <tag>`).

## 5. Approval

Hand the user the draft's zip(s) (`gh release download <tag> --dir <folder outside the repo>`, or
the Releases page) and the approval checks of the track skill: `windows-release` § *Approve the
draft*; `bevy-web-release` § *By hand, per browser* (the CI `report.json` is on the draft as
`<archiveName>-<version>-web-check.json`; screenshots are in the workflow artifact `web-check`). First time on itch: the page checklist in `windows-release`.

**Gate:** the user says the draft is approved.

## 6. Publish

Ask: "publish `<tag>` to GitHub Releases[ and itch `<ITCH_TARGET>:<channel>`]?" Name the itch part
only when variable `ITCH_TARGET` and secret `BUTLER_API_KEY` are set (`gh variable list`,
`gh secret list`); the channel is `windows` or `html5`. On yes:

```
gh workflow run publish.yml -f tag=<tag>
```

then `gh run watch` it. A push never changes the itch page's visibility.

**Gate:** run green; `gh release view <tag>` shows it public.

## 7. Report

Tag, version, commit, track(s), release URL, itch target and channel (or "not configured"), the
verification level reached (CI green, human-approved, published), and what was skipped.
