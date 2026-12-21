<#
.SYNOPSIS
  Turn a fresh clone of the Bevy skeleton into a new project. Run once, from the repo root.
.EXAMPLE
  git clone <skeleton> my_game; cd my_game; pwsh scripts/setup.ps1
.PARAMETER Name         Crate name (default: folder name).
.PARAMETER KeepHistory  Keep the skeleton's git history/remote instead of starting fresh.
.PARAMETER KeepSmoke    Keep tools/brp_smoke (tooling test fixture).
.PARAMETER SkipBuild    Skip the initial `cargo check` (first Bevy build takes minutes).
.PARAMETER Yes          Don't ask for confirmation.
#>
param(
    [string] $Name,
    [switch] $KeepHistory,
    [switch] $KeepSmoke,
    [switch] $SkipBuild,
    [switch] $Yes
)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..')
Set-Location $root

$cargo = Join-Path $root 'Cargo.toml'
if ((Get-Content $cargo -Raw) -notmatch 'name = "bevy_skeleton"') {
    throw 'Cargo.toml no longer names "bevy_skeleton": project already set up.'
}

if (-not $Name) { $Name = Split-Path $root -Leaf }
$crate = ($Name.ToLower() -replace '[^a-z0-9_]', '_').Trim('_')
if ($crate -notmatch '^[a-z]') { $crate = "app_$crate" }

$historyNote = if ($KeepHistory) { 'keep git history' } else { 'DELETE .git and start fresh history' }
if (-not $Yes) {
    $answer = Read-Host "Set up project '$crate' in $root ($historyNote)? [y/N]"
    if ($answer -notmatch '^[yY]') { Write-Host 'Aborted.'; exit 1 }
}

# Prerequisites: warn only, so setup still works on a partially provisioned machine.
function Warn($msg) { Write-Warning "$msg (see docs/SETUP.md)" }
if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) { throw 'cargo not found: install rustup first.' }
if (-not (Get-Command bevy_brp_mcp -ErrorAction SilentlyContinue)) { Warn 'bevy_brp_mcp not installed' }
if (-not (Test-Path (Join-Path $HOME '.claude/skills/bevy/SKILL.md'))) { Warn 'Bevy skills not installed' }
if (Get-Command claude -ErrorAction SilentlyContinue) {
    claude mcp get brp *> $null
    if ($LASTEXITCODE -ne 0) { Warn 'MCP server "brp" not registered: claude mcp add --scope user brp -- bevy_brp_mcp' }
}

(Get-Content $cargo -Raw) -replace 'name = "bevy_skeleton"', "name = `"$crate`"" | Set-Content $cargo -NoNewline
$lock = Join-Path $root 'Cargo.lock'
if (Test-Path $lock) {
    (Get-Content $lock -Raw) -replace 'name = "bevy_skeleton"', "name = `"$crate`"" | Set-Content $lock -NoNewline
    # Re-sort the renamed entry; dependency pins stay unchanged.
    cargo update --workspace --offline *> $null
    if ($LASTEXITCODE -ne 0) { cargo update --workspace }
}

if (-not $KeepSmoke) { Remove-Item tools/brp_smoke -Recurse -Force -ErrorAction SilentlyContinue }
if (-not (Get-ChildItem tools -Force -ErrorAction SilentlyContinue)) { Remove-Item tools -Force -ErrorAction SilentlyContinue }

# Generated files are written with LF endings and no BOM (setup.sh produces the same bytes).
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Write-Lf($path, $text) {
    [IO.File]::WriteAllText((Join-Path $root $path), (($text -replace "`r`n", "`n").TrimEnd("`n") + "`n"), $utf8)
}

Write-Lf README.md @"
# $crate

Bevy 0.19 project. Agent rules: [AGENTS.md](AGENTS.md). Tooling docs: [docs/](docs/KIT.md).
Releasing: docs/RELEASING.md (/release)

``````
cargo run                                   # dev build, BRP on 127.0.0.1:15702
cargo test
cargo build --release --no-default-features # shipping build without dev tooling
``````
"@

# Release config: name the game, switch the web track off (turn it on after porting with `bevy-web-release`).
# Edits only the known lines, so key order and layout stay as in the skeleton.
$archive = $Name -replace '[^A-Za-z0-9]', ''
if (-not $archive) { $archive = $crate }
$relPath = Join-Path $root 'release.json'
$rel = [IO.File]::ReadAllText($relPath)
$edits = @(
    @{ Pattern = '("displayName":\s*)"[^"]*"'; Value = (ConvertTo-Json -InputObject $Name -Compress) },
    @{ Pattern = '("archiveName":\s*)"[^"]*"'; Value = (ConvertTo-Json -InputObject $archive -Compress) },
    @{ Pattern = '("web":\s*)true(\s*\})'; Value = 'false' }
)
foreach ($edit in $edits) {
    $value = $edit.Value
    $next = [regex]::Replace($rel, $edit.Pattern, { param($m) $m.Groups[1].Value + $value + $m.Groups[2].Value })
    if ($next -ceq $rel) { throw "release.json: pattern not found: $($edit.Pattern)" }
    $rel = $next
}
[IO.File]::WriteAllText($relPath, $rel, $utf8)
$null = $rel | ConvertFrom-Json   # still valid JSON

# Skeleton-only files: the kit self-test and the design history.
Remove-Item .github/workflows/kit-selftest.yml -Force -ErrorAction SilentlyContinue
Remove-Item docs/superpowers -Recurse -Force -ErrorAction SilentlyContinue

Write-Lf CHANGELOG.md @"
# Changelog

Newest first. One ``## vX.Y.Z`` section per release, matching ``version`` in Cargo.toml; the
release notes are this section. Add a ``Web only:`` / ``Windows only:`` line where the tracks differ.

## v0.1.0
"@

# One-shot: remove setup scripts so they can't be re-run against the real project.
Remove-Item scripts/setup.ps1, scripts/setup.sh -Force -ErrorAction SilentlyContinue
if (-not (Get-ChildItem scripts -Force -ErrorAction SilentlyContinue)) { Remove-Item scripts -Force }

if (-not $KeepHistory) {
    Remove-Item .git -Recurse -Force -ErrorAction SilentlyContinue
    git init -q
}
git add -A
git commit -q -m "Initial commit from Bevy skeleton"

if (-not $SkipBuild) {
    cargo fmt
    cargo check
}

Write-Host "Ready: $crate. Next: cargo run"
