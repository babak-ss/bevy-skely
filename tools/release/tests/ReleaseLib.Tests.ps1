Import-Module (Join-Path $PSScriptRoot '..' 'ReleaseLib.psm1') -Force

$fx = Join-Path $PSScriptRoot 'fixtures'
$fxNoKey = Join-Path $fx 'nokey'
$repoRoot = Resolve-Path (Join-Path $PSScriptRoot '..' '..' '..')

function New-TempDir([string]$Prefix) {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ($Prefix + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    $dir
}

function New-TempGitRepo {
    $dir = New-TempDir 'rl-test-'
    git -C $dir init -q 2>&1 | Out-Null
    git -C $dir config user.name 'Test' | Out-Null
    git -C $dir config user.email 'test@example.com' | Out-Null
    git -C $dir config commit.gpgsign false | Out-Null
    Set-Content -Path (Join-Path $dir 'a.txt') -Value 'one'
    git -C $dir add -A | Out-Null
    git -C $dir commit -q -m init 2>&1 | Out-Null
    $dir
}

function Copy-Fixtures([string]$To) {
    foreach ($f in 'Cargo.toml', 'CHANGELOG.md', 'release.json') {
        Copy-Item (Join-Path $fx $f) $To
    }
}

# --- Get-ReleaseConfig ---
Test-Case 'Get-ReleaseConfig reads fixture' {
    $c = Get-ReleaseConfig -Root $fx
    Assert-Equal 'Bevy Skeleton' $c.displayName
    Assert-Equal 'BevySkeleton' $c.archiveName
    Assert-True $c.tracks.web
}
Test-Case 'Get-ReleaseConfig throws naming archiveName' {
    Assert-Throws { Get-ReleaseConfig -Root $fxNoKey } 'archiveName'
}
Test-Case 'Get-ReleaseConfig accepts the real repo release.json' {
    Assert-True (-not [string]::IsNullOrWhiteSpace((Get-ReleaseConfig -Root $repoRoot).archiveName))
}

# --- Get-CargoVersion / Get-BinaryName ---
Test-Case 'Get-CargoVersion' {
    Assert-Equal '0.3.0' (Get-CargoVersion -Root $fx)
}
Test-Case 'Get-BinaryName from cargo metadata' {
    Assert-Equal 'fixture_game' (Get-BinaryName -Root $fx)
}

# --- Get-ChangelogSection ---
Test-Case 'Get-ChangelogSection returns the two lines' {
    $s = Get-ChangelogSection -Version '0.3.0' -Root $fx
    Assert-Equal "- Added the thing.`n- Fixed the other thing." $s
}
Test-Case 'Get-ChangelogSection absent -> null' {
    Assert-True ($null -eq (Get-ChangelogSection -Version '0.9.9' -Root $fx))
}

# --- Test-ReleaseTag ---
Test-Case 'Test-ReleaseTag web-v0.3.0 dry run is clean' {
    $r = Test-ReleaseTag -Tag 'web-v0.3.0' -DryRun -Root $fx
    Assert-Equal 'web' $r.Track
    Assert-Equal '0.3.0' $r.Version
    Assert-Equal 0 @($r.Errors).Count
}
Test-Case 'Test-ReleaseTag version mismatch' {
    $r = Test-ReleaseTag -Tag 'web-v0.3.1' -DryRun -Root $fx
    Assert-True ($r.Errors -contains 'tag says 0.3.1, Cargo.toml says 0.3.0')
}
Test-Case 'Test-ReleaseTag bad format: mac-v0.3.0' {
    $r = Test-ReleaseTag -Tag 'mac-v0.3.0' -DryRun -Root $fx
    Assert-True ($r.Errors -contains 'tag must be windows-vX.Y.Z or web-vX.Y.Z')
}
Test-Case 'Test-ReleaseTag bad format: v0.3.0' {
    $r = Test-ReleaseTag -Tag 'v0.3.0' -DryRun -Root $fx
    Assert-True ($r.Errors -contains 'tag must be windows-vX.Y.Z or web-vX.Y.Z')
}
Test-Case 'Test-ReleaseTag track off' {
    $tmp = New-TempDir 'rl-off-'
    try {
        Copy-Fixtures $tmp
        $c = Get-Content (Join-Path $fx 'release.json') -Raw | ConvertFrom-Json
        $c.tracks.web = $false
        $c | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $tmp 'release.json')
        $r = Test-ReleaseTag -Tag 'web-v0.3.0' -DryRun -Root $tmp
        Assert-True ($r.Errors -contains "track 'web' is off in release.json")
    } finally { Remove-Item $tmp -Recurse -Force }
}
Test-Case 'Test-ReleaseTag missing changelog section (not dry run)' {
    $tmp = New-TempGitRepo
    try {
        Copy-Fixtures $tmp
        (Get-Content (Join-Path $tmp 'Cargo.toml')) -replace 'version = "0.3.0"', 'version = "0.4.0"' |
            Set-Content (Join-Path $tmp 'Cargo.toml')
        $r = Test-ReleaseTag -Tag 'web-v0.4.0' -Root $tmp
        Assert-True ($r.Errors -contains "CHANGELOG.md has no '## v0.4.0' section")
    } finally { Remove-Item $tmp -Recurse -Force }
}
Test-Case 'Test-ReleaseTag empty changelog section (not dry run)' {
    $tmp = New-TempGitRepo
    try {
        Copy-Fixtures $tmp
        Set-Content (Join-Path $tmp 'CHANGELOG.md') "# Changelog`n`n## v0.3.0`n`n`n## v0.2.0`n- Older stuff.`n"
        $r = Test-ReleaseTag -Tag 'web-v0.3.0' -Root $tmp
        Assert-True ($r.Errors -contains "CHANGELOG.md section '## v0.3.0' is empty") ($r.Errors -join '|')
        Assert-True (-not ($r.Errors -contains "CHANGELOG.md has no '## v0.3.0' section"))
        # dry run does not look at the changelog
        $r = Test-ReleaseTag -Tag 'web-v0.3.0' -DryRun -Root $tmp
        Assert-Equal 0 @($r.Errors).Count
    } finally { Remove-Item $tmp -Recurse -Force }
}
Test-Case 'Test-ReleaseTag origin/main missing is an error naming it' {
    $tmp = New-TempGitRepo
    try {
        Copy-Fixtures $tmp
        git -C $tmp add -A 2>&1 | Out-Null
        git -C $tmp commit -q -m files 2>&1 | Out-Null
        git -C $tmp tag -a web-v0.3.0 -m rel
        $r = Test-ReleaseTag -Tag 'web-v0.3.0' -Root $tmp
        Assert-True (($r.Errors -join '|').Contains('origin/main'))
    } finally { Remove-Item $tmp -Recurse -Force }
}
Test-Case 'Test-ReleaseTag resolves a real annotated tag on an older commit' {
    $tmp = New-TempGitRepo
    try {
        Copy-Fixtures $tmp
        git -C $tmp add -A 2>&1 | Out-Null
        git -C $tmp commit -q -m files 2>&1 | Out-Null
        git -C $tmp tag -a web-v0.3.0 -m rel          # tag on the older commit
        Set-Content (Join-Path $tmp 'a.txt') 'later'
        git -C $tmp commit -q -am later 2>&1 | Out-Null  # HEAD moves on; HEAD != tag
        # origin/main = the commit before the tag: tagged commit NOT on it
        git -C $tmp update-ref refs/remotes/origin/main 'web-v0.3.0~1'
        $r = Test-ReleaseTag -Tag 'web-v0.3.0' -Root $tmp
        Assert-True ($r.Errors -contains 'tagged commit is not on origin/main')
        # origin/main = the tag commit (HEAD is ahead of it): tagged commit IS on it
        git -C $tmp update-ref refs/remotes/origin/main 'web-v0.3.0^{commit}'
        $r = Test-ReleaseTag -Tag 'web-v0.3.0' -Root $tmp
        Assert-Equal 0 @($r.Errors).Count
    } finally { Remove-Item $tmp -Recurse -Force }
}
Test-Case 'Test-ReleaseTag nonexistent tag: error unless dry run' {
    $tmp = New-TempGitRepo
    try {
        Copy-Fixtures $tmp
        git -C $tmp add -A 2>&1 | Out-Null
        git -C $tmp commit -q -m files 2>&1 | Out-Null
        git -C $tmp update-ref refs/remotes/origin/main HEAD
        $r = Test-ReleaseTag -Tag 'web-v0.3.0' -Root $tmp
        Assert-True ($r.Errors -contains "tag 'web-v0.3.0' does not exist")
        $r = Test-ReleaseTag -Tag 'web-v0.3.0' -DryRun -Root $tmp
        Assert-Equal 0 @($r.Errors).Count
    } finally { Remove-Item $tmp -Recurse -Force }
}
Test-Case 'Test-ReleaseTag is case sensitive' {
    $r = Test-ReleaseTag -Tag 'WEB-v0.3.0' -DryRun -Root $fx
    Assert-True ($r.Errors -contains 'tag must be windows-vX.Y.Z or web-vX.Y.Z')
}

# --- Get-ReleaseCommit ---
Test-Case 'Get-ReleaseCommit clean is 7 hex, dirty has suffix' {
    $tmp = New-TempGitRepo
    try {
        $c = Get-ReleaseCommit -Root $tmp
        Assert-True ($c -match '^[0-9a-f]{7}$') "clean commit was <$c>"
        Set-Content (Join-Path $tmp 'a.txt') 'two'
        $d = Get-ReleaseCommit -Root $tmp
        Assert-True ($d -match '^[0-9a-f]{7}-dirty$') "dirty commit was <$d>"
        Assert-Equal "$c-dirty" $d
    } finally { Remove-Item $tmp -Recurse -Force }
}

# --- Set-ReleaseBuildEnv ---
Test-Case 'Set-ReleaseBuildEnv sets the three vars' {
    $tmp = New-TempGitRepo
    $old = @{}
    foreach ($n in 'RELEASE_TRACK', 'RELEASE_COMMIT', 'RELEASE_NAME') { $old[$n] = [Environment]::GetEnvironmentVariable($n) }
    try {
        Copy-Item (Join-Path $fx 'release.json') $tmp
        git -C $tmp add -A 2>&1 | Out-Null
        git -C $tmp commit -q -m cfg 2>&1 | Out-Null
        Set-ReleaseBuildEnv -Track 'web' -Root $tmp
        Assert-Equal 'web' $env:RELEASE_TRACK
        Assert-Equal 'Bevy Skeleton' $env:RELEASE_NAME
        Assert-True ($env:RELEASE_COMMIT -match '^[0-9a-f]{7}(-dirty)?$')
    } finally {
        foreach ($n in $old.Keys) { [Environment]::SetEnvironmentVariable($n, $old[$n]) }
        Remove-Item $tmp -Recurse -Force
    }
}
Test-Case 'Set-ReleaseBuildEnv refuses a -dirty build on CI, allows it locally' {
    $tmp = New-TempGitRepo
    $oldCi = $env:CI
    $old = @{}
    foreach ($n in 'RELEASE_TRACK', 'RELEASE_COMMIT', 'RELEASE_NAME') { $old[$n] = [Environment]::GetEnvironmentVariable($n) }
    try {
        Copy-Item (Join-Path $fx 'release.json') $tmp   # untracked file -> dirty
        $env:CI = 'true'
        Assert-Throws { Set-ReleaseBuildEnv -Track 'web' -Root $tmp } 'refusing a -dirty build on CI'
        $env:CI = $null
        Set-ReleaseBuildEnv -Track 'web' -Root $tmp
        Assert-True ($env:RELEASE_COMMIT.EndsWith('-dirty')) $env:RELEASE_COMMIT
        # clean tree on CI is fine
        git -C $tmp add -A 2>&1 | Out-Null
        git -C $tmp commit -q -m cfg 2>&1 | Out-Null
        $env:CI = 'true'
        Set-ReleaseBuildEnv -Track 'web' -Root $tmp
        Assert-True (-not $env:RELEASE_COMMIT.EndsWith('-dirty')) $env:RELEASE_COMMIT
    } finally {
        $env:CI = $oldCi
        foreach ($n in $old.Keys) { [Environment]::SetEnvironmentVariable($n, $old[$n]) }
        Remove-Item $tmp -Recurse -Force
    }
}
Test-Case 'Set-ReleaseBuildEnv rejects a bad track' {
    Assert-Throws { Set-ReleaseBuildEnv -Track 'mac' -Root $fx } 'track'
}
Test-Case 'Set-ReleaseBuildEnv rejects an empty display name' {
    $tmp = New-TempGitRepo
    try {
        $c = Get-Content (Join-Path $fx 'release.json') -Raw | ConvertFrom-Json
        $c.displayName = ''
        $c | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $tmp 'release.json')
        Assert-Throws { Set-ReleaseBuildEnv -Track 'web' -Root $tmp } 'displayName'
    } finally { Remove-Item $tmp -Recurse -Force }
}
Test-Case 'Set-ReleaseBuildEnv rejects an empty commit (no git repo)' {
    $tmp = New-TempDir 'rl-nogit-'
    try {
        Copy-Item (Join-Path $fx 'release.json') $tmp
        Assert-Throws { Set-ReleaseBuildEnv -Track 'web' -Root $tmp } 'commit'
    } finally { Remove-Item $tmp -Recurse -Force }
}

# --- New-LicensePage ---
# A fake `cargo` function stands in for the real one (a real cargo-about run takes minutes): the test checks the
# arguments it is called with, the @@DISPLAY_NAME@@ substitution, and the failure path.
Test-Case 'New-LicensePage passes target/--fail/config, encodes the display name, fails on cargo error' {
    $tmp = New-TempDir 'rl-lic-'
    try {
        Copy-Item (Join-Path $fx 'release.json') $tmp
        $global:CargoCalls = [System.Collections.Generic.List[string]]::new()
        $global:CargoFail = $false
        $realCargo = & (Get-Module ReleaseLib) { $script:Cargo }
        $fake = {
            $global:CargoCalls.Add($args -join ' ')
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'about' -and $args[1] -eq 'generate') {
                if ($global:CargoFail) { $global:LASTEXITCODE = 1; return }
                $o = [array]::IndexOf($args, '-o') + 1
                Set-Content $args[$o] '<h1>@@DISPLAY_NAME@@</h1>' -NoNewline
            }
        }
        & (Get-Module ReleaseLib) { param($b) $script:Cargo = $b } $fake
        $out = Join-Path $tmp 'lic/page.html'
        New-LicensePage -Target 'wasm32-unknown-unknown' -OutFile $out -Root $tmp
        $gen = @($global:CargoCalls | Where-Object { $_ -like 'about generate*' })
        Assert-Equal 1 $gen.Count
        Assert-True ($gen[0].Contains('--fail') -and $gen[0].Contains('--target wasm32-unknown-unknown') -and $gen[0].Contains('about.toml') -and $gen[0].Contains('about.hbs')) $gen[0]
        Assert-Equal '<h1>Bevy Skeleton</h1>' (Get-Content $out -Raw)
        $global:CargoFail = $true
        Assert-Throws { New-LicensePage -Target 'wasm32-unknown-unknown' -OutFile $out -Root $tmp } 'cargo about generate failed'
    } finally {
        & (Get-Module ReleaseLib) { param($b) $script:Cargo = $b } $realCargo
        Remove-Variable CargoCalls, CargoFail -Scope Global -ErrorAction SilentlyContinue
        Remove-Item $tmp -Recurse -Force
    }
}

# --- Get-ReleaseConfig validation ---
function New-ConfigDir([scriptblock]$Mutate) {
    $tmp = New-TempDir 'rl-cfg-'
    $c = Get-Content (Join-Path $fx 'release.json') -Raw | ConvertFrom-Json
    & $Mutate $c
    $c | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $tmp 'release.json')
    $tmp
}
Test-Case 'Get-ReleaseConfig rejects non-boolean tracks.web' {
    $tmp = New-ConfigDir { param($c) $c.tracks.web = 'yes' }
    try { Assert-Throws { Get-ReleaseConfig -Root $tmp } 'tracks.web' } finally { Remove-Item $tmp -Recurse -Force }
}
Test-Case 'Get-ReleaseConfig rejects non-boolean tracks.windows' {
    $tmp = New-ConfigDir { param($c) $c.tracks.windows = 1 }
    try { Assert-Throws { Get-ReleaseConfig -Root $tmp } 'tracks.windows' } finally { Remove-Item $tmp -Recurse -Force }
}
Test-Case 'Get-ReleaseConfig rejects empty displayName' {
    $tmp = New-ConfigDir { param($c) $c.displayName = '' }
    try { Assert-Throws { Get-ReleaseConfig -Root $tmp } 'displayName' } finally { Remove-Item $tmp -Recurse -Force }
}
Test-Case 'Get-ReleaseConfig rejects empty archiveName' {
    $tmp = New-ConfigDir { param($c) $c.archiveName = '  ' }
    try { Assert-Throws { Get-ReleaseConfig -Root $tmp } 'archiveName' } finally { Remove-Item $tmp -Recurse -Force }
}

# --- Get-StageAssetsCopy / repo binary name ---
Test-Case 'Get-BinaryName on the repo is the Cargo.toml package name' {
    $pkg = [regex]::Match((Get-Content (Join-Path $repoRoot 'Cargo.toml') -Raw), '(?m)^name\s*=\s*"([^"]+)"').Groups[1].Value
    Assert-Equal $pkg (Get-BinaryName -Root $repoRoot)
}
Test-Case 'Get-StageAssetsCopy copies assets minus .gitkeep' {
    $src = New-TempDir 'rl-src-'
    $dst = New-TempDir 'rl-dst-'
    try {
        New-Item -ItemType Directory (Join-Path $src 'assets/sub') | Out-Null
        Set-Content (Join-Path $src 'assets/.gitkeep') ''
        Set-Content (Join-Path $src 'assets/a.png') 'x'
        Set-Content (Join-Path $src 'assets/sub/.gitkeep') ''
        Set-Content (Join-Path $src 'assets/sub/b.png') 'y'
        Get-StageAssetsCopy -Source $src -Dest $dst
        $files = @(Get-ChildItem (Join-Path $dst 'assets') -Recurse -File -Force | ForEach-Object Name | Sort-Object)
        Assert-Equal 'a.png,b.png' ($files -join ',')
    } finally { Remove-Item $src, $dst -Recurse -Force }
}
Test-Case 'Get-StageAssetsCopy is a no-op without assets/' {
    $src = New-TempDir 'rl-src-'
    $dst = New-TempDir 'rl-dst-'
    try {
        Get-StageAssetsCopy -Source $src -Dest $dst
        Assert-True (-not (Test-Path (Join-Path $dst 'assets'))) 'assets/ was created'
    } finally { Remove-Item $src, $dst -Recurse -Force }
}

# --- review edge cases ---
Test-Case 'Get-StageAssetsCopy with only .gitkeep stages nothing and leaves no assets/' {
    $src = New-TempDir 'rl-src-'
    $dst = New-TempDir 'rl-dst-'
    try {
        New-Item -ItemType Directory (Join-Path $src 'assets') | Out-Null
        Set-Content (Join-Path $src 'assets/.gitkeep') ''
        Get-StageAssetsCopy -Source $src -Dest $dst
        Assert-True (-not (Test-Path (Join-Path $dst 'assets'))) 'empty assets/ was left in the stage'
    } finally { Remove-Item $src, $dst -Recurse -Force }
}
Test-Case 'Get-BinaryName keeps the hyphen of an implicit bin' {
    Assert-Equal 'my-game' (Get-BinaryName -Root (Join-Path $fx 'hyphen'))
}
Test-Case 'Get-ReleaseConfig defaults a missing extraLicenses to an empty array' {
    $tmp = New-ConfigDir { param($c) $c.PSObject.Properties.Remove('extraLicenses') }
    try {
        $c = Get-ReleaseConfig -Root $tmp
        Assert-Equal 0 @($c.extraLicenses).Count
    } finally { Remove-Item $tmp -Recurse -Force }
}

# --- web track helpers ---
Test-Case 'Get-WasmBindgenVersion reads the exact wasm-bindgen package' {
    Assert-Equal '0.2.129' (Get-WasmBindgenVersion -Root (Join-Path $fx 'lock'))
}
Test-Case 'Get-WasmBindgenVersion throws when Cargo.lock has no wasm-bindgen' {
    Assert-Throws { Get-WasmBindgenVersion -Root (Join-Path $fx 'nolock') } 'wasm-bindgen'
}
Test-Case 'Get-BinaryStringProblems reports missing and forbidden strings (UTF-8 safe)' {
    $tmp = New-TempDir 'rl-bin-'
    try {
        $f = Join-Path $tmp 'x.bin'
        [System.IO.File]::WriteAllBytes($f, [System.Text.Encoding]::UTF8.GetBytes("junk Café 1a2b3c4 bevy_remote junk"))
        Assert-Equal 0 @(Get-BinaryStringProblems -Path $f -Required 'Café', '1a2b3c4').Count
        $p = @(Get-BinaryStringProblems -Path $f -Required 'missing' -Forbidden 'bevy_remote', 'fine')
        Assert-Equal 2 $p.Count
        Assert-True ($p[0] -like "*does not contain 'missing'*") $p[0]
        Assert-True ($p[1] -like "*dev marker 'bevy_remote'*") $p[1]
    } finally { Remove-Item $tmp -Recurse -Force }
}
Test-Case 'Test-DevCratesAbsent: reports a crate that is in the graph, ignores one that is not' {
    $p = @(Test-DevCratesAbsent -Target 'x86_64-pc-windows-msvc' -Crates 'bevy_ecs', 'no_such_crate_zz')
    Assert-Equal 1 $p.Count
    Assert-True ($p[0] -like 'bevy_ecs is in the*') $p[0]
}
Test-Case 'Test-DevCratesAbsent: shipping graph of the skeleton is clean' {
    Assert-Equal 0 @(Test-DevCratesAbsent -Target 'wasm32-unknown-unknown').Count
}
Test-Case 'Expand-CheckSteps pins version, commit, name; output stays valid JSON; regex metachars escaped' {
    $t = '[{"expectLog":"@@DISPLAY_NAME@@ @@VERSION@@ \\(web, @@COMMIT@@\\)"},{"until":"document.title.includes(\"@@VERSION@@\")"}]'
    $out = Expand-CheckSteps -Text $t -Version '0.1.0' -Commit 'abc1234-dirty' -DisplayName 'A+B "C"'
    $j = $out | ConvertFrom-Json
    $re = [regex]$j[0].expectLog
    Assert-True $re.IsMatch('A+B "C" 0.1.0 (web, abc1234-dirty)') $j[0].expectLog
    Assert-True (-not $re.IsMatch('A+B "C" 9.9.0 (web, abc1234-dirty)')) 'wrong version matched'
    Assert-True (-not $re.IsMatch('A+B "C" 0x1y0 (web, abc1234-dirty)')) 'dot not escaped'
    Assert-True ($j[1].until -ceq 'document.title.includes("0\.1\.0")') $j[1].until
}

# --- Publish-Draft / Publish-Release (fake gh) ---
# Fake gh: records every call in $global:GhCalls; `release view` answers from $global:GhState
# ('none' -> exit 1, 'draft' / 'public' -> {"isDraft":...}); everything else succeeds.
$origGh = & (Get-Module ReleaseLib) { $script:Gh }
function Use-FakeGh([string]$State) {
    $global:GhCalls = [System.Collections.Generic.List[string]]::new()
    $global:GhState = $State
    $fake = {
        $global:GhCalls.Add($args -join ' ')
        $global:LASTEXITCODE = 0
        if ($args[0] -eq 'release' -and $args[1] -eq 'view') {
            if ($global:GhState -eq 'none') { $global:LASTEXITCODE = 1; return 'HTTP 404: Release Not Found' }
            if ($global:GhState -eq 'error') { $global:LASTEXITCODE = 1; return 'HTTP 401: Bad credentials' }
            return ('{{"isDraft":{0}}}' -f ($(if ($global:GhState -eq 'draft') { 'true' } else { 'false' })))
        }
    }
    & (Get-Module ReleaseLib) { param($b) $script:Gh = $b } $fake
}

Test-Case 'Publish-Draft: no Release -> gh release create --draft with title and notes file' {
    Use-FakeGh 'none'
    Publish-Draft -Tag 'web-v1.2.3' -Assets 'a.zip', 'b.zip' -NotesFile 'notes.md'
    $create = @($global:GhCalls | Where-Object { $_ -like 'release create*' })
    Assert-Equal 1 $create.Count
    Assert-Equal 'release create web-v1.2.3 a.zip b.zip --draft --title web-v1.2.3 --notes-file notes.md' $create[0]
}
Test-Case 'Publish-Draft: draft exists -> upload --clobber + edit --notes-file, no create' {
    Use-FakeGh 'draft'
    Publish-Draft -Tag 'web-v1.2.3' -Assets 'a.zip' -NotesFile 'notes.md'
    Assert-True ($global:GhCalls -contains 'release upload web-v1.2.3 a.zip --clobber') ($global:GhCalls -join ' | ')
    Assert-True ($global:GhCalls -contains 'release edit web-v1.2.3 --notes-file notes.md') ($global:GhCalls -join ' | ')
    Assert-Equal 0 @($global:GhCalls | Where-Object { $_ -like 'release create*' }).Count
}
Test-Case 'Publish-Draft: public Release -> throws, touches nothing' {
    Use-FakeGh 'public'
    Assert-Throws { Publish-Draft -Tag 'web-v1.2.3' -Assets 'a.zip' -NotesFile 'n.md' } 'release web-v1.2.3 is already public; bump the version'
    Assert-Equal 0 @($global:GhCalls | Where-Object { $_ -notlike 'release view*' }).Count
}
Test-Case 'Publish-Release: missing Release -> throws, no edit' {
    Use-FakeGh 'none'
    Assert-Throws { Publish-Release -Tag 'web-v1.2.3' } 'does not exist'
    Assert-Equal 0 @($global:GhCalls | Where-Object { $_ -like 'release edit*' }).Count
}
Test-Case 'Publish-Release: draft -> gh release edit --draft=false' {
    Use-FakeGh 'draft'
    Publish-Release -Tag 'web-v1.2.3'
    Assert-True ($global:GhCalls -contains 'release edit web-v1.2.3 --draft=false') ($global:GhCalls -join ' | ')
}
Test-Case 'Publish-Release: already public -> ok (rerun for itch.io), still sets --draft=false' {
    Use-FakeGh 'public'
    Publish-Release -Tag 'web-v1.2.3'
    Assert-True ($global:GhCalls -contains 'release edit web-v1.2.3 --draft=false') ($global:GhCalls -join ' | ')
}
Test-Case 'Publish-Draft / Publish-Release: a gh failure other than "not found" throws with gh message, no create/edit' {
    Use-FakeGh 'error'
    Assert-Throws { Publish-Draft -Tag 'web-v1.2.3' -Assets 'a.zip' -NotesFile 'n.md' } 'Bad credentials'
    Assert-Throws { Publish-Release -Tag 'web-v1.2.3' } 'Bad credentials'
    Assert-Equal 0 @($global:GhCalls | Where-Object { $_ -notlike 'release view*' }).Count
}
# Put the real gh back so later tests / callers never see the fake.
& (Get-Module ReleaseLib) { param($b) $script:Gh = $b } $origGh
Remove-Variable GhCalls, GhState -Scope Global -ErrorAction SilentlyContinue
