#Requires -Version 7
# Shared release helpers. Every function takes -Root (repo dir), default = the repo root.
# One function per concern; later tasks add more below.

if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'tools/release needs PowerShell 7+ (pwsh)' }

$script:CargoAboutVersion = '0.9.3'
$script:DefaultRoot = (Resolve-Path (Join-Path $PSScriptRoot '..' '..')).Path

function Get-ReleaseConfig {
    param([string]$Root = $script:DefaultRoot)
    $path = Join-Path $Root 'release.json'
    if (-not (Test-Path $path)) { throw "release.json not found at $path" }
    $c = Get-Content $path -Raw | ConvertFrom-Json
    foreach ($key in 'displayName', 'archiveName') {
        if ($null -eq $c.PSObject.Properties[$key]) { throw "release.json is missing '$key'" }
        $v = $c.$key
        if ($v -isnot [string] -or [string]::IsNullOrWhiteSpace($v)) {
            throw "release.json '$key' must be a non-empty string"
        }
    }
    $tracks = $c.PSObject.Properties['tracks']
    foreach ($t in 'windows', 'web') {
        if ($null -eq $tracks -or $null -eq $tracks.Value.PSObject.Properties[$t]) {
            throw "release.json is missing 'tracks.$t'"
        }
        if ($tracks.Value.$t -isnot [bool]) { throw "release.json 'tracks.$t' must be true or false" }
    }
    if ($null -eq $c.PSObject.Properties['extraLicenses']) {
        $c | Add-Member -NotePropertyName extraLicenses -NotePropertyValue @()
    }
    $c
}

function Get-CargoVersion {
    param([string]$Root = $script:DefaultRoot)
    $inPackage = $false
    foreach ($line in Get-Content (Join-Path $Root 'Cargo.toml')) {
        if ($line -match '^\s*\[(.+?)\]\s*$') { $inPackage = ($Matches[1] -eq 'package'); continue }
        if ($inPackage -and $line -match '^\s*version\s*=\s*"([^"]+)"') { return $Matches[1] }
    }
    throw "no [package] version in $(Join-Path $Root 'Cargo.toml')"
}

function Get-BinaryName {
    param([string]$Root = $script:DefaultRoot)
    $json = & cargo metadata --no-deps --format-version 1 --manifest-path (Join-Path $Root 'Cargo.toml')
    if ($LASTEXITCODE -ne 0) { throw 'cargo metadata failed' }
    $bins = @(($json | ConvertFrom-Json).packages.targets | Where-Object { $_.kind -contains 'bin' })
    if ($bins.Count -ne 1) { throw "expected exactly one bin target, found $($bins.Count)" }
    $bins[0].name
}

# 'a1b2c3d' or 'a1b2c3d-dirty'; $null when Root is not a git repo with a commit.
function Get-ReleaseCommit {
    param([string]$Root = $script:DefaultRoot)
    $sha = git -C $Root rev-parse --short=7 HEAD 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $sha) { return $null }
    $dirty = git -C $Root status --porcelain 2>$null
    if ($dirty) { return "$sha-dirty" }
    "$sha"
}

# Body under '## v<Version>' up to the next '## ' heading, trimmed; $null when absent.
function Get-ChangelogSection {
    param([Parameter(Mandatory)][string]$Version, [string]$Root = $script:DefaultRoot)
    $path = Join-Path $Root 'CHANGELOG.md'
    if (-not (Test-Path $path)) { return $null }
    $body = $null
    foreach ($line in Get-Content $path) {
        if ($null -eq $body) {
            if ($line.TrimEnd() -eq "## v$Version") { $body = @() }
        } elseif ($line -match '^## ') {
            break
        } else {
            $body += $line
        }
    }
    if ($null -eq $body) { return $null }
    ($body -join "`n").Trim()
}

function Test-ReleaseTag {
    param(
        [Parameter(Mandatory)][string]$Tag,
        [switch]$DryRun,
        [string]$Root = $script:DefaultRoot
    )
    $errors = [System.Collections.Generic.List[string]]::new()
    $track = $null
    $version = $null
    if ($Tag -cmatch '^(windows|web)-v(\d+\.\d+\.\d+)$') {
        $track = $Matches[1]
        $version = $Matches[2]
    } else {
        $errors.Add('tag must be windows-vX.Y.Z or web-vX.Y.Z')
    }

    if ($version) {
        $cargo = Get-CargoVersion -Root $Root
        if ($cargo -ne $version) { $errors.Add("tag says $version, Cargo.toml says $cargo") }

        $config = Get-ReleaseConfig -Root $Root
        if (-not $config.tracks.$track) { $errors.Add("track '$track' is off in release.json") }

        if (-not $DryRun) {
            $section = Get-ChangelogSection -Version $version -Root $Root
            if ($null -eq $section) {
                $errors.Add("CHANGELOG.md has no '## v$version' section")
            } elseif ([string]::IsNullOrWhiteSpace($section)) {
                $errors.Add("CHANGELOG.md section '## v$version' is empty")
            }
            # Tagged commit: the real tag; a missing tag is an error (dry run falls back to HEAD below).
            $commit = git -C $Root rev-parse --verify --quiet "$Tag^{commit}" 2>$null
            if ($LASTEXITCODE -ne 0 -or -not $commit) {
                $commit = $null
                $errors.Add("tag '$Tag' does not exist")
            }
            git -C $Root rev-parse --verify --quiet 'refs/remotes/origin/main' 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) {
                $errors.Add('origin/main does not exist; cannot check that the tagged commit is on main')
            } elseif ($commit) {
                git -C $Root merge-base --is-ancestor $commit origin/main 2>$null
                if ($LASTEXITCODE -ne 0) { $errors.Add('tagged commit is not on origin/main') }
            }
        }
    }

    [pscustomobject]@{ Track = $track; Version = $version; Errors = $errors.ToArray() }
}

# Sets RELEASE_TRACK / RELEASE_COMMIT / RELEASE_NAME for this process. Never sets an empty value
# (an empty option_env! value would show as "0.3.0 (, )" in the game).
function Set-ReleaseBuildEnv {
    param([Parameter(Mandatory)][string]$Track, [string]$Root = $script:DefaultRoot)
    if ($Track -cnotin 'windows', 'web') { throw "track must be 'windows' or 'web', got '$Track'" }
    $commit = Get-ReleaseCommit -Root $Root
    if ([string]::IsNullOrWhiteSpace($commit)) { throw "cannot determine the git commit in $Root" }
    $display = (Get-ReleaseConfig -Root $Root).displayName
    if ([string]::IsNullOrWhiteSpace($display)) { throw 'release.json displayName is empty' }
    # A real release must come from a clean checkout; a local rehearsal may be dirty.
    if ($env:CI -and $commit.EndsWith('-dirty')) { throw "refusing a -dirty build on CI ($commit)" }
    $env:RELEASE_TRACK = $Track
    $env:RELEASE_COMMIT = $commit
    $env:RELEASE_NAME = $display
}

# Copies <Source>/assets to <Dest>/assets without .gitkeep files. No-op when there is no assets/;
# directories that would hold only .gitkeep are not created (an assets/ with nothing real stages nothing).
function Get-StageAssetsCopy {
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Dest)
    $from = Join-Path $Source 'assets'
    if (-not (Test-Path $from)) { return }
    $fromFull = (Resolve-Path $from).Path
    foreach ($file in Get-ChildItem $fromFull -Recurse -File -Force) {
        if ($file.Name -eq '.gitkeep') { continue }
        $target = Join-Path (Join-Path $Dest 'assets') $file.FullName.Substring($fromFull.Length).TrimStart('\', '/')
        New-Item -ItemType Directory -Force (Split-Path $target -Parent) | Out-Null
        Copy-Item $file.FullName $target
    }
}

# Version of the `wasm-bindgen` package in Cargo.lock (the CLI must match it exactly).
function Get-WasmBindgenVersion {
    param([string]$Root = $script:DefaultRoot)
    $path = Join-Path $Root 'Cargo.lock'
    if (-not (Test-Path $path)) { throw "Cargo.lock not found at $path" }
    $isIt = $false
    foreach ($line in Get-Content $path) {
        if ($line -match '^name = "(.+)"$') { $isIt = ($Matches[1] -eq 'wasm-bindgen'); continue }
        if ($isIt -and $line -match '^version = "([^"]+)"$') { return $Matches[1] }
    }
    throw "no wasm-bindgen package in $path"
}

# Problems found in a built binary (empty array = fine): every -Required string must be present, no
# -Forbidden one may be. Compares UTF-8 bytes (read as Latin1 so bytes map 1:1 to chars).
function Get-BinaryStringProblems {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$Required = @(),
        [string[]]$Forbidden = @(),
        [string]$Label = 'binary'
    )
    $latin1 = [System.Text.Encoding]::Latin1
    $text = $latin1.GetString([System.IO.File]::ReadAllBytes($Path))
    $has = { param($s) $text.Contains($latin1.GetString([System.Text.Encoding]::UTF8.GetBytes($s))) }
    $problems = [System.Collections.Generic.List[string]]::new()
    foreach ($s in $Required) { if (-not (& $has $s)) { $problems.Add("$Label does not contain '$s'") } }
    foreach ($s in $Forbidden) { if (& $has $s) { $problems.Add("$Label contains dev marker '$s'") } }
    $problems.ToArray()
}

# Runs the native quality gate (fmt, clippy, tests) from the current directory; throws on the first failure.
function Invoke-NativeGate {
    cargo fmt --check | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'cargo fmt --check failed' }
    cargo clippy --all-targets --locked -- -D warnings | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'cargo clippy failed' }
    cargo test --locked | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'cargo test failed' }
}

# New-LicensePage runs cargo through this scriptblock so tests can swap in a fake.
$script:Cargo = { cargo @args }

# Writes the third-party licence page for -Target to -OutFile via cargo-about (installed once if missing).
# Fails on any crate whose licence is not in tools/release/about.toml. @@DISPLAY_NAME@@ in the page becomes
# the HTML-encoded displayName. Run from the repo root (cargo-about reads the current directory's manifest).
function New-LicensePage {
    param(
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][string]$OutFile,
        [string]$Root = $script:DefaultRoot
    )
    $displayName = (Get-ReleaseConfig -Root $Root).displayName
    $here = $PSScriptRoot
    & $script:Cargo about --version *> $null
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'cargo-about missing; installing (one time)...'
        & $script:Cargo install cargo-about --version $script:CargoAboutVersion --locked --features cli
        if ($LASTEXITCODE -ne 0) { throw 'cargo install cargo-about failed' }
    }
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("licpage-" + [guid]::NewGuid().ToString('N') + '.html')
    try {
        & $script:Cargo about generate --fail --no-default-features --target $Target -c (Join-Path $here 'about.toml') -o $tmp (Join-Path $here 'about.hbs')
        if ($LASTEXITCODE -ne 0) { throw 'cargo about generate failed (a crate with a licence not in tools/release/about.toml? read it before accepting it)' }
        $page = (Get-Content $tmp -Raw -Encoding UTF8).Replace('@@DISPLAY_NAME@@', [System.Net.WebUtility]::HtmlEncode($displayName))
        New-Item -ItemType Directory -Force (Split-Path $OutFile -Parent) | Out-Null
        Set-Content $OutFile $page -Encoding UTF8 -NoNewline
    } finally { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
}

# Dev-tooling crates that must not be in the shipping dependency graph for -Target. Returns problem strings.
function Test-DevCratesAbsent {
    param([Parameter(Mandatory)][string]$Target, [string[]]$Crates = @('bevy_remote', 'bevy_brp_extras', 'bevy-agent-feedback-plugin'))
    foreach ($crate in $Crates) {
        $out = cargo tree --no-default-features -e normal --target $Target -i $crate 2>&1
        if ($LASTEXITCODE -eq 0) { "$crate is in the --no-default-features dependency graph:`n$out" }
    }
}

# Fills @@VERSION@@, @@COMMIT@@, @@DISPLAY_NAME@@ in a cross-browser steps file with regex-escaped,
# JSON-escaped values, so the checker pins the session to this exact release.
function Expand-CheckSteps {
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Version,
          [Parameter(Mandatory)][string]$Commit, [Parameter(Mandatory)][string]$DisplayName)
    $values = [ordered]@{ VERSION = $Version; COMMIT = $Commit; DISPLAY_NAME = $DisplayName }
    foreach ($key in $values.Keys) {
        $quoted = ConvertTo-Json ([regex]::Escape($values[$key])) -Compress
        $json = $quoted.Substring(1, $quoted.Length - 2)
        $Text = $Text.Replace("@@$key@@", $json)
    }
    $Text
}

# gh goes through this scriptblock so tests can swap in a fake.
$script:Gh = { gh @args }

# 'none' (gh says "not found"), 'draft' or 'public'. Any other gh failure (auth, network) throws with gh's message.
function Get-ReleaseState {
    param([Parameter(Mandatory)][string]$Tag)
    $out = & $script:Gh release view $Tag --json isDraft 2>&1
    if ($LASTEXITCODE -ne 0) {
        $msg = ($out | Out-String).Trim()
        if ($msg -match '(?i)not found') {
            # An answer, not a failure: a runner ends each pwsh step with `exit $LASTEXITCODE`.
            $global:LASTEXITCODE = 0
            return 'none'
        }
        throw "gh release view $Tag failed: $msg"
    }
    if (($out | Out-String | ConvertFrom-Json).isDraft) { 'draft' } else { 'public' }
}

# Creates the draft Release for $Tag, or refreshes an existing draft (assets overwritten, notes replaced).
# A public Release is never touched: bump the version instead.
function Publish-Draft {
    param(
        [Parameter(Mandatory)][string]$Tag,
        [Parameter(Mandatory)][string[]]$Assets,
        [Parameter(Mandatory)][string]$NotesFile
    )
    switch (Get-ReleaseState -Tag $Tag) {
        'public' { throw "release $Tag is already public; bump the version" }
        'none' {
            & $script:Gh release create $Tag @Assets --draft --title $Tag --notes-file $NotesFile
            if ($LASTEXITCODE -ne 0) { throw "gh release create $Tag failed" }
        }
        'draft' {
            & $script:Gh release upload $Tag @Assets --clobber
            if ($LASTEXITCODE -ne 0) { throw "gh release upload $Tag failed" }
            & $script:Gh release edit $Tag --notes-file $NotesFile
            if ($LASTEXITCODE -ne 0) { throw "gh release edit $Tag failed" }
        }
    }
}

# Makes the Release public. Allowed on a draft, and on an already-public one (so a failed itch.io push can be re-run).
function Publish-Release {
    param([Parameter(Mandatory)][string]$Tag)
    if ((Get-ReleaseState -Tag $Tag) -eq 'none') { throw "release $Tag does not exist; run the release workflow first" }
    & $script:Gh release edit $Tag --draft=false
    if ($LASTEXITCODE -ne 0) { throw "gh release edit $Tag --draft=false failed" }
}

Export-ModuleMember -Function Get-ReleaseConfig, Get-CargoVersion, Get-BinaryName, Get-ReleaseCommit,
    Get-ChangelogSection, Test-ReleaseTag, Get-ReleaseState, Set-ReleaseBuildEnv, Get-StageAssetsCopy,
    Get-WasmBindgenVersion, Get-BinaryStringProblems, Invoke-NativeGate, New-LicensePage, Test-DevCratesAbsent, Expand-CheckSteps, Publish-Draft, Publish-Release
