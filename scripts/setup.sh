#!/usr/bin/env bash
# Turn a fresh clone of the Bevy skeleton into a new project. Run once, from anywhere in the repo.
# Usage: scripts/setup.sh [--name NAME] [--keep-history] [--keep-smoke] [--skip-build] [--yes]
set -euo pipefail

name="" keep_history=0 keep_smoke=0 skip_build=0 yes=0
while [ $# -gt 0 ]; do
    case "$1" in
        --name) name="$2"; shift ;;
        --keep-history) keep_history=1 ;;
        --keep-smoke) keep_smoke=1 ;;
        --skip-build) skip_build=1 ;;
        --yes|-y) yes=1 ;;
        *) echo "unknown option: $1" >&2; exit 1 ;;
    esac
    shift
done

cd "$(dirname "$0")/.."
grep -q 'name = "bevy_skeleton"' Cargo.toml || { echo 'Cargo.toml no longer names "bevy_skeleton": project already set up.' >&2; exit 1; }

[ -n "$name" ] || name="$(basename "$PWD")"
crate="$(echo "$name" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_]/_/g; s/^_*//; s/_*$//')"
case "$crate" in [a-z]*) ;; *) crate="app_$crate" ;; esac

if [ "$yes" = 0 ]; then
    note="DELETE .git and start fresh history"; [ "$keep_history" = 1 ] && note="keep git history"
    read -r -p "Set up project '$crate' in $PWD ($note)? [y/N] " answer
    case "$answer" in [yY]*) ;; *) echo "Aborted."; exit 1 ;; esac
fi

# Prerequisites: warn only.
warn() { echo "warning: $1 (see docs/SETUP.md)" >&2; }
command -v cargo >/dev/null || { echo "cargo not found: install rustup first." >&2; exit 1; }
command -v bevy_brp_mcp >/dev/null || warn "bevy_brp_mcp not installed"
[ -f "$HOME/.claude/skills/bevy/SKILL.md" ] || warn "Bevy skills not installed"
if command -v claude >/dev/null; then
    claude mcp get brp >/dev/null 2>&1 || warn 'MCP server "brp" not registered: claude mcp add --scope user brp -- bevy_brp_mcp'
fi

sed -i.bak "s/name = \"bevy_skeleton\"/name = \"$crate\"/" Cargo.toml && rm Cargo.toml.bak
if [ -f Cargo.lock ]; then
    sed -i.bak "s/name = \"bevy_skeleton\"/name = \"$crate\"/" Cargo.lock && rm Cargo.lock.bak
    # Re-sort the renamed entry; dependency pins stay unchanged.
    cargo update --workspace --offline >/dev/null 2>&1 || cargo update --workspace
fi

[ "$keep_smoke" = 1 ] || rm -rf tools/brp_smoke
rmdir tools 2>/dev/null || true

cat > README.md <<EOF
# $crate

Bevy 0.19 project. Agent rules: [AGENTS.md](AGENTS.md). Tooling docs: [docs/](docs/KIT.md).
Releasing: docs/RELEASING.md (/release)

\`\`\`
cargo run                                   # dev build, BRP on 127.0.0.1:15702
cargo test
cargo build --release --no-default-features # shipping build without dev tooling
\`\`\`
EOF

# Release config: name the game, switch the web track off (turn it on after porting with `bevy-web-release`).
# Edits only the known lines (plain sed, no JSON tool needed), so key order and layout stay as in the skeleton.
archive="$(printf '%s' "$name" | tr -cd 'A-Za-z0-9')"
[ -n "$archive" ] || archive="$crate"
# JSON-escape, then escape sed-replacement specials (& | \).
json_str() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | sed 's/[&|\\]/\\&/g'; }
display_json="$(json_str "$name")"
archive_json="$(json_str "$archive")"
sed -i.bak \
    -e "s|\(\"displayName\":[[:space:]]*\)\"[^\"]*\"|\1\"$display_json\"|" \
    -e "s|\(\"archiveName\":[[:space:]]*\)\"[^\"]*\"|\1\"$archive_json\"|" \
    -e 's|\("web":[[:space:]]*\)true\([[:space:]]*}\)|\1false\2|' \
    release.json && rm release.json.bak
grep -q '"tracks": { "windows": true, "web": false }' release.json || { echo "release.json: could not switch the web track off" >&2; exit 1; }

# Skeleton-only files: the kit self-test and the design history.
rm -f .github/workflows/kit-selftest.yml
rm -rf docs/superpowers

cat > CHANGELOG.md <<'EOF'
# Changelog

Newest first. One `## vX.Y.Z` section per release, matching `version` in Cargo.toml; the
release notes are this section. Add a `Web only:` / `Windows only:` line where the tracks differ.

## v0.1.0
EOF

# One-shot: remove setup scripts so they can't be re-run against the real project.
rm -f scripts/setup.ps1 scripts/setup.sh
rmdir scripts 2>/dev/null || true

if [ "$keep_history" = 0 ]; then rm -rf .git; git init -q; fi
git add -A
git commit -q -m "Initial commit from Bevy skeleton"

if [ "$skip_build" = 0 ]; then cargo fmt; cargo check; fi
echo "Ready: $crate. Next: cargo run"
