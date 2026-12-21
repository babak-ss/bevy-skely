<#
.SYNOPSIS
  Builds the shipping Windows build and packs it as dist/<archiveName>-<version>-windows.zip.

.DESCRIPTION
  Run from anywhere:  pwsh tools/release/package-windows.ps1
  Fails (exit 1, "FAIL: <reason>") on any check it cannot pass. On success the last line is "zip: <path>".

  1. Native gate: cargo fmt --check, clippy -D warnings, cargo test.
  2. Dev crates must be absent from the --no-default-features dependency graph.
  3. src/main.rs must carry windows_subsystem = "windows".
  4. cargo build --release --no-default-features (with the RELEASE_* build env).
  5. The exe must hold the build's commit and name, and none of the devMarkers.
  6. THIRD_PARTY_LICENSES.html via cargo-about (installed once if missing).
  7. Stage exe + assets + README + licences into dist/<name>/.
  8. Smoke run of the staged exe without Cargo env; checks the log.
  9. Zip.

.PARAMETER SmokeSeconds
  How long the staged exe must stay alive. Default: release.json windows.smokeSeconds. 0 skips the smoke run.
#>
param(
    [int]$SmokeSeconds = -1
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..' '..')).Path
$here = $PSScriptRoot
Set-Location $root
Import-Module (Join-Path $here 'ReleaseLib.psm1') -Force

function Fail([string]$msg) { Write-Host "FAIL: $msg" -ForegroundColor Red; exit 1 }
function Ok([string]$msg) { Write-Host "ok   $msg" -ForegroundColor Green }

try {
    try {
        $config = Get-ReleaseConfig -Root $root
        $version = Get-CargoVersion -Root $root
        $bin = Get-BinaryName -Root $root
    } catch { Fail $_.Exception.Message }
    if (-not $config.tracks.windows) { Fail "track 'windows' is off in release.json" }
    if ($SmokeSeconds -lt 0) {
        $SmokeSeconds = if ($config.windows -and $null -ne $config.windows.smokeSeconds) { [int]$config.windows.smokeSeconds } else { 20 }
    }

    $target = 'x86_64-pc-windows-msvc'
    $exeName = "$bin.exe"
    $name = "$($config.archiveName)-$version-windows"
    $dist = Join-Path $root 'dist'
    $stage = Join-Path $dist $name
    $zip = Join-Path $dist "$name.zip"

    # 1. Native gate.
    cargo fmt --check
    if ($LASTEXITCODE -ne 0) { Fail 'cargo fmt --check failed' }
    cargo clippy --all-targets -- -D warnings
    if ($LASTEXITCODE -ne 0) { Fail 'cargo clippy failed' }
    cargo test
    if ($LASTEXITCODE -ne 0) { Fail 'cargo test failed' }
    Ok 'fmt, clippy, tests'

    # 2. Dev tooling must not be in the shipping dependency graph.
    foreach ($crate in 'bevy_remote', 'bevy_brp_extras', 'bevy-agent-feedback-plugin') {
        $out = cargo tree --no-default-features -e normal --target $target -i $crate 2>&1
        if ($LASTEXITCODE -eq 0) { Fail "$crate is in the --no-default-features dependency graph:`n$out" }
    }
    Ok 'dev crates absent from the shipping dependency graph'

    # 3. No console window in shipping builds.
    if (-not (Select-String -Path src/main.rs -SimpleMatch 'windows_subsystem = "windows"' -Quiet)) {
        Fail 'src/main.rs lacks windows_subsystem = "windows"'
    }
    Ok 'console window attribute present'

    # 4. Shipping build.
    try { Set-ReleaseBuildEnv -Track windows -Root $root } catch { Fail $_.Exception.Message }
    cargo build --release --no-default-features
    if ($LASTEXITCODE -ne 0) { Fail 'cargo build --release --no-default-features failed' }
    $exe = Join-Path $root "target/release/$exeName"
    if (-not (Test-Path $exe)) { Fail "built exe not found at $exe" }
    Ok "built $exe"

    # 5. Exe holds this build's commit and name (compiled in via option_env!) and no dev markers.
    # The full display string is built at runtime, so the smoke run (step 8) proves that.
    $latin1 = [System.Text.Encoding]::Latin1
    $text = $latin1.GetString([System.IO.File]::ReadAllBytes($exe))
    foreach ($expected in $env:RELEASE_COMMIT, $env:RELEASE_NAME) {
        if (-not $text.Contains($latin1.GetString([System.Text.Encoding]::UTF8.GetBytes($expected)))) { Fail "exe does not contain '$expected'" }
    }
    foreach ($marker in $config.devMarkers) {
        if ($text.Contains($latin1.GetString([System.Text.Encoding]::UTF8.GetBytes($marker)))) { Fail "exe contains dev marker '$marker'" }
    }
    Ok 'exe has this build''s commit and name, and no dev-tooling markers'

    # 6. Third-party licences.
    cargo about --version *> $null
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'cargo-about missing; installing (one time)...'
        cargo install cargo-about --locked --features cli
        if ($LASTEXITCODE -ne 0) { Fail 'cargo install cargo-about failed' }
    }
    $licDir = Join-Path $dist 'licenses-tmp'
    New-Item -ItemType Directory -Force $licDir | Out-Null
    $licHtml = Join-Path $licDir 'THIRD_PARTY_LICENSES.html'
    cargo about generate --fail --no-default-features --target $target -c (Join-Path $here 'about.toml') -o $licHtml (Join-Path $here 'about.hbs')
    if ($LASTEXITCODE -ne 0) { Fail 'cargo about generate failed (a crate with a licence not in tools/release/about.toml? read it before accepting it)' }
    Ok 'third-party licences generated'

    # 7. Stage.
    if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
    if (Test-Path $zip) { Remove-Item -Force $zip }
    New-Item -ItemType Directory -Force (Join-Path $stage 'licenses') | Out-Null
    Copy-Item $exe $stage
    Get-StageAssetsCopy -Source $root -Dest $stage
    (Get-Content (Join-Path $here 'README-player.txt') -Raw).
        Replace('{{displayName}}', $config.displayName).Replace('{{exe}}', $exeName).Replace('{{version}}', $version) |
        Set-Content (Join-Path $stage 'README.txt') -NoNewline
    $page = (Get-Content $licHtml -Raw -Encoding UTF8).Replace('@@DISPLAY_NAME@@', [System.Net.WebUtility]::HtmlEncode($config.displayName))
    Set-Content (Join-Path $stage 'licenses/THIRD_PARTY_LICENSES.html') $page -Encoding UTF8 -NoNewline
    foreach ($extra in @($config.extraLicenses)) {
        $src = Join-Path $root $extra
        if (-not (Test-Path $src)) { Fail "extraLicenses file not found: $extra" }
        Copy-Item $src (Join-Path $stage 'licenses')
    }
    Remove-Item -Recurse -Force $licDir
    Ok "staged $stage"

    # 8. Smoke run from the staged folder, without Cargo's env, so assets resolve the way players get them.
    if ($SmokeSeconds -gt 0) {
        $log = Join-Path $dist 'smoke.log'
        $err = Join-Path $dist 'smoke.err.log'
        $saved = @{}
        foreach ($v in 'BEVY_ASSET_ROOT', 'CARGO_MANIFEST_DIR') {
            $saved[$v] = [Environment]::GetEnvironmentVariable($v)
            [Environment]::SetEnvironmentVariable($v, $null)
        }
        $p = Start-Process -FilePath (Join-Path $stage $exeName) -WorkingDirectory $stage -PassThru `
            -RedirectStandardOutput $log -RedirectStandardError $err
        foreach ($v in $saved.Keys) { [Environment]::SetEnvironmentVariable($v, $saved[$v]) }
        Start-Sleep -Seconds $SmokeSeconds
        $alive = -not $p.HasExited
        if ($alive) { Stop-Process -Id $p.Id -Force; $p.WaitForExit() }
        $logText = (Get-Content $log, $err -Raw -ErrorAction SilentlyContinue) -join "`n"
        # Files written during the run must not ship.
        Get-ChildItem $stage -Force | Where-Object { $_.Name -notin $exeName, 'README.txt', 'assets', 'licenses' } | Remove-Item -Recurse -Force
        if (-not $alive) { Fail "staged exe exited within $SmokeSeconds s (exit $($p.ExitCode)). Log: $log, $err" }
        $bad = $logText -split "`n" | Where-Object { $_ -cmatch '\bERROR\b|panicked|Path not found' }
        if ($bad) { Fail "staged exe logged errors:`n$($bad -join "`n")" }
        $display = "$version (windows, $($env:RELEASE_COMMIT))"
        if (-not $logText.Contains("$($config.displayName) $display")) {
            Fail "log lacks '$($config.displayName) $display'. Log: $log, $err"
        }
        Ok "staged exe ran $SmokeSeconds s with no errors, logged '$($config.displayName) $display'"
    }

    # 9. Zip.
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip
    $mb = [math]::Round((Get-Item $zip).Length / 1MB, 1)
    Write-Host ''
    Write-Host 'Contents:'
    Get-ChildItem $stage -Recurse -File | ForEach-Object { '  ' + $_.FullName.Substring($stage.Length + 1) } | Select-Object -First 12
    Write-Host "  ($((Get-ChildItem $stage -Recurse -File).Count) files)"
    Write-Host "zip: $zip ($mb MB)"
} catch {
    Fail $_.Exception.Message
}
