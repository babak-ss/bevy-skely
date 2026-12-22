<#
.SYNOPSIS
  Builds the web (wasm) build and packs it as dist/<archiveName>-<version>-web.zip, index.html at the zip root.

.DESCRIPTION
  Run from anywhere:  pwsh tools/release/package-web.ps1 [-SkipCrossBrowser]
  Fails (exit 1, "FAIL: <reason>") on any check it cannot pass. On success the last line is "zip: <path>".

  1. Native gate (fmt, clippy, tests) + wasm32 check and clippy without dev features.
  2. Tools: wasm-bindgen CLI (installed when missing or wrong version), node/npm.
  2b. cargo build --locked --profile web-release --target wasm32-unknown-unknown --no-default-features (RELEASE_* env set).
  3. wasm-bindgen (CLI version must equal the wasm-bindgen in Cargo.lock) -> <stage>/build/app.js + app_bg.wasm.
  4. wasm-opt -Oz in place when Binaryen is on PATH.
  5. The wasm must hold the build's commit and name, and none of the devMarkers.
  6. Stage web/index.html (title = displayName), build/, assets, licenses/THIRD_PARTY_LICENSES.html (cargo-about, wasm target).
  7. Size budget: brotli(wasm) + the other staged files <= web.budgetMB, file count <= web.maxFiles.
  8. Cross-browser run (Playwright: Chromium, Firefox, WebKit) of the staged folder; screenshots + report.json in dist/web-check.
  9. Zip.

.PARAMETER SkipCrossBrowser
  Skip step 8 (also skipped when release.json web.crossBrowser is false or web/cross-browser-steps.json is absent).
#>
#Requires -Version 7
param(
    [switch]$SkipCrossBrowser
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
        $bindgenVersion = Get-WasmBindgenVersion -Root $root
    } catch { Fail $_.Exception.Message }
    if (-not $config.tracks.web) { Fail "track 'web' is off in release.json" }
    $budgetMB = if ($config.web -and $null -ne $config.web.budgetMB) { [double]$config.web.budgetMB } else { 50 }
    $maxFiles = if ($config.web -and $null -ne $config.web.maxFiles) { [int]$config.web.maxFiles } else { 1000 }
    $crossBrowser = (-not $SkipCrossBrowser) -and (-not ($config.web -and $config.web.crossBrowser -eq $false)) -and
        (Test-Path (Join-Path $root 'web/cross-browser-steps.json'))

    $target = 'wasm32-unknown-unknown'
    $name = "$($config.archiveName)-$version-web"
    $dist = Join-Path $root 'dist'
    $stage = Join-Path $dist $name
    $zip = Join-Path $dist "$name.zip"
    $checkDir = Join-Path $dist 'web-check'

    # 1. Gates.
    Invoke-NativeGate
    cargo check --locked --target $target --release --no-default-features
    if ($LASTEXITCODE -ne 0) { Fail 'cargo check (wasm32, release, no dev features) failed' }
    cargo clippy --locked --target $target --no-default-features -- -D warnings
    if ($LASTEXITCODE -ne 0) { Fail 'cargo clippy (wasm32) failed' }
    Ok 'fmt, clippy, tests, wasm32 check and clippy'
    $leaks = @(Test-DevCratesAbsent -Target $target)
    if ($leaks) { Fail $leaks[0] }
    Ok 'dev crates absent from the shipping dependency graph'

    # 2. Tools first, so a missing one is installed or reported before the long build. wasm-bindgen must match Cargo.lock.
    $have = ''
    if (Get-Command wasm-bindgen -ErrorAction SilentlyContinue) {
        $have = (wasm-bindgen --version 2>$null) -replace '^wasm-bindgen\s+', ''
    }
    if ($have -ne $bindgenVersion) {
        Write-Host "wasm-bindgen CLI is '$have', need $bindgenVersion; installing..."
        cargo install wasm-bindgen-cli --version $bindgenVersion --locked
        if ($LASTEXITCODE -ne 0) { Fail "cargo install wasm-bindgen-cli $bindgenVersion failed" }
    }
    Ok "wasm-bindgen CLI $bindgenVersion"
    if ($crossBrowser) {
        foreach ($tool in 'node', 'npm', 'npx') {
            if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Fail "$tool not found on PATH (needed for the cross-browser check)" }
        }
    }
    if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Fail 'node not found on PATH (needed for wasm-size.cjs)' }

    # 2b. Shipping build.
    try { Set-ReleaseBuildEnv -Track web -Root $root } catch { Fail $_.Exception.Message }
    cargo build --locked --profile web-release --target $target --no-default-features
    if ($LASTEXITCODE -ne 0) { Fail 'cargo build --profile web-release failed' }
    $wasmIn = Join-Path $root "target/$target/web-release/$bin.wasm"
    if (-not (Test-Path $wasmIn)) { Fail "built wasm not found at $wasmIn" }
    Ok "built $wasmIn"

    if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
    if (Test-Path $zip) { Remove-Item -Force $zip }
    New-Item -ItemType Directory -Force (Join-Path $stage 'build') | Out-Null
    wasm-bindgen --target web --no-typescript --out-name app --out-dir (Join-Path $stage 'build') $wasmIn
    if ($LASTEXITCODE -ne 0) { Fail 'wasm-bindgen failed' }
    $wasm = Join-Path $stage 'build/app_bg.wasm'
    if (-not (Test-Path $wasm)) { Fail "wasm-bindgen did not produce $wasm" }
    Ok "wasm-bindgen $bindgenVersion"

    # 4. Optimise when Binaryen is available.
    if (Get-Command wasm-opt -ErrorAction SilentlyContinue) {
        wasm-opt -Oz --enable-bulk-memory --enable-nontrapping-float-to-int --enable-sign-ext --enable-mutable-globals --enable-reference-types --enable-multivalue -o $wasm $wasm
        if ($LASTEXITCODE -ne 0) { Fail 'wasm-opt failed' }
        Ok 'wasm-opt -Oz'
    } else {
        Write-Host 'WARN: wasm-opt not found (install Binaryen); wasm not optimised' -ForegroundColor Yellow
    }

    # 5. The wasm holds this build's commit and name (compiled in via option_env!) and no dev markers.
    # The full display string is built at runtime, so the cross-browser run (expectLog) proves that.
    $problems = @(Get-BinaryStringProblems -Path $wasm -Label 'wasm' -Required $env:RELEASE_COMMIT, $env:RELEASE_NAME -Forbidden @($config.devMarkers))
    if ($problems) { Fail $problems[0] }
    Ok 'wasm has this build''s commit and name, and no dev-tooling markers'

    # 6. Stage the page and assets.
    $title = [System.Net.WebUtility]::HtmlEncode($config.displayName)
    $page = (Get-Content (Join-Path $root 'web/index.html') -Raw -Encoding UTF8).Replace('@@DISPLAY_NAME@@', $title)
    Set-Content (Join-Path $stage 'index.html') $page -Encoding UTF8 -NoNewline
    Get-StageAssetsCopy -Source $root -Dest $stage
    New-LicensePage -Target $target -OutFile (Join-Path $stage 'licenses/THIRD_PARTY_LICENSES.html') -Root $root
    Ok "staged $stage (with third-party licences)"

    # 7. Size budget: what a player downloads is the Brotli'd wasm plus the other files as they are.
    $sizeJson = node (Join-Path $here 'wasm-size.cjs') $wasm --json
    if ($LASTEXITCODE -ne 0) { Fail 'wasm-size.cjs failed' }
    $size = $sizeJson | ConvertFrom-Json
    $files = @(Get-ChildItem $stage -Recurse -File)
    $wasmFull = (Resolve-Path $wasm).Path
    $otherBytes = ($files | Where-Object { $_.FullName -ne $wasmFull } | Measure-Object Length -Sum).Sum
    $totalMB = ($size.brotliBytes + $otherBytes) / 1MB
    $sizeLine = 'size: wasm {0:N1} MB raw, {1:N1} MB gzip, {2:N1} MB brotli; download {3:N1} MB of {4} MB budget; {5} files (max {6})' -f `
        ($size.rawBytes / 1MB), ($size.gzipBytes / 1MB), ($size.brotliBytes / 1MB), $totalMB, $budgetMB, $files.Count, $maxFiles
    Write-Host $sizeLine
    if ($totalMB -gt $budgetMB) { Fail ('download size {0:N1} MB exceeds web.budgetMB {1}' -f $totalMB, $budgetMB) }
    if ($files.Count -gt $maxFiles) { Fail "$($files.Count) files exceed web.maxFiles $maxFiles" }
    Ok 'within size budget'

    # 8. Same session in every engine.
    if ($crossBrowser) {
        $pw = Join-Path $dist '.playwright'
        New-Item -ItemType Directory -Force $pw | Out-Null
        # Exact version: it pins the three engines. WebKit 26.0 (Playwright 1.56) crashed about 1 run in 17
        # on Linux, inside its optimising wasm compiler.
        npm i --prefix $pw --no-audit --no-fund --loglevel error playwright@1.66.1
        if ($LASTEXITCODE -ne 0) { Fail 'npm install playwright failed' }
        Push-Location $pw
        try {
            $install = @('playwright', 'install')
            if ($env:CI) { $install += '--with-deps' }
            npx @install chromium firefox webkit
            if ($LASTEXITCODE -ne 0) { Fail 'playwright install failed' }
            if (Test-Path $checkDir) { Remove-Item -Recurse -Force $checkDir }
            # Pin the session to this release: @@VERSION@@, @@COMMIT@@, @@DISPLAY_NAME@@ become regex-escaped, JSON-escaped values.
            $steps = Join-Path $dist 'web-check-steps.json'
            $stepsText = Get-Content (Join-Path $root 'web/cross-browser-steps.json') -Raw -Encoding UTF8
            $stepsText = Expand-CheckSteps -Text $stepsText -Version $version -Commit $env:RELEASE_COMMIT -DisplayName $config.displayName
            Set-Content $steps $stepsText -Encoding UTF8 -NoNewline
            try {
                $checker = @((Join-Path $here 'cross-browser-check.mjs'), $stage, '--steps', $steps, '--out', $checkDir, '--dpr', '1,2')
                if ($IsLinux -and -not $env:DISPLAY) {
                    # Headless Firefox on Linux gets no WebGL2 without an X display (it does under Xvfb,
                    # software-rendered); --with-deps installs xvfb.
                    if (-not (Get-Command xvfb-run -ErrorAction SilentlyContinue)) { Fail 'xvfb-run not found (Firefox needs a display for WebGL2 on Linux)' }
                    xvfb-run -a node @checker
                } else {
                    node @checker
                }
                $code = $LASTEXITCODE
            } finally { Remove-Item $steps -Force -ErrorAction SilentlyContinue }
            if ($code -ne 0) { Fail "cross-browser check failed; see $checkDir" }
        } finally { Pop-Location }
        Ok "cross-browser check passed ($checkDir)"
    } else {
        Write-Host 'skipped: cross-browser check'
    }

    # 9. Zip, index.html at the root.
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip
    $mb = [math]::Round((Get-Item $zip).Length / 1MB, 1)
    Write-Host ''
    Write-Host 'Contents:'
    Get-ChildItem $stage -Recurse -File | ForEach-Object { '  ' + $_.FullName.Substring($stage.Length + 1) } | Select-Object -First 12
    Write-Host "  ($($files.Count) files)"
    Write-Host "zip: $zip ($mb MB)"
} catch {
    Fail $_.Exception.Message
}
