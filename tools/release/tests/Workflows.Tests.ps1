# Runs the PowerShell steps of release.yml / publish.yml the way a GitHub runner does (a fresh pwsh,
# stop on error, exit with the last $LASTEXITCODE), against a throwaway repo and a fake `gh` on PATH.
# The kit self-test is a dry run and never reaches the lines that only a real tag does; this does.
# Uses New-TempDir / New-TempGitRepo / Copy-Fixtures from ReleaseLib.Tests.ps1 (dot-sourced before it).

$workflows = Join-Path $repoRoot '.github' 'workflows'

# The `run: |` block of the step called $Name.
function Get-StepScript([string]$Workflow, [string]$Name) {
    $lines = Get-Content (Join-Path $workflows $Workflow)
    $at = [array]::IndexOf(@($lines | ForEach-Object { $_.Trim() }), "- name: $Name")
    if ($at -lt 0) { throw "$Workflow has no step '$Name'" }
    while ($lines[$at] -notmatch '^(\s*)run: \|\s*$') { $at++ }
    $indent = $Matches[1].Length + 2
    $body = foreach ($line in $lines[($at + 1)..($lines.Count - 1)]) {
        if ($line.Trim() -and $line -notmatch "^ {$indent}") { break }
        if ($line.Length -ge $indent) { $line.Substring($indent) } else { '' }
    }
    $body -join "`n"
}

# A tagged repo on origin/main with the release tooling, and a fake gh whose Release is in $State.
function New-RunnerDir([string]$State) {
    $dir = New-TempDir 'rl-runner-'
    $repo = New-TempGitRepo
    Copy-Fixtures $repo
    New-Item -ItemType Directory (Join-Path $repo 'tools' 'release') | Out-Null
    Copy-Item (Join-Path $repoRoot 'tools' 'release' 'ReleaseLib.psm1') (Join-Path $repo 'tools' 'release')
    git -C $repo add -A 2>&1 | Out-Null
    git -C $repo commit -q -m release 2>&1 | Out-Null
    git -C $repo update-ref refs/remotes/origin/main HEAD
    git -C $repo tag web-v0.3.0
    New-Item -ItemType Directory (Join-Path $dir 'bin'), (Join-Path $repo 'artifacts') | Out-Null
    Set-Content (Join-Path $repo 'artifacts' 'Game-0.3.0-web.zip') 'zip'
    Set-Content (Join-Path $dir 'state') $State -NoNewline
    Set-Content (Join-Path $dir 'calls') '' -NoNewline
    Set-Content (Join-Path $dir 'bin' 'gh.ps1') @'
$dir = Split-Path $PSScriptRoot
$state = Get-Content (Join-Path $dir 'state') -Raw
Add-Content (Join-Path $dir 'calls') ($args -join ' ')
if ("$args" -like 'release view*') {
    if ($state -eq 'none') { 'release not found'; exit 1 }
    if ($state -eq 'error') { 'HTTP 401: Bad credentials'; exit 1 }
    '{"isDraft":' + ($state -eq 'draft').ToString().ToLower() + '}'
}
exit 0
'@
    [pscustomobject]@{ Dir = $dir; Repo = $repo }
}

function Invoke-Step([object]$Runner, [string]$Workflow, [string]$Name, [hashtable]$Env = @{}) {
    $script = Join-Path $Runner.Dir 'step.ps1'
    $output = Join-Path $Runner.Dir 'output'
    Set-Content $output '' -NoNewline
    # First and last line: what the runner itself adds around a `shell: pwsh` step.
    Set-Content $script ("`$ErrorActionPreference = 'stop'`n" + (Get-StepScript $Workflow $Name) +
        "`nif ((Test-Path -LiteralPath variable:\LASTEXITCODE)) { exit `$LASTEXITCODE }")
    $vars = @{ TAG = 'web-v0.3.0'; VERSION = '0.3.0'; DRY_RUN = 'false'; GITHUB_OUTPUT = $output
        RUNNER_TEMP = $Runner.Dir
        PATH = (Join-Path $Runner.Dir 'bin') + [System.IO.Path]::PathSeparator + $env:PATH }
    foreach ($k in $Env.Keys) { $vars[$k] = $Env[$k] }
    $old = @{}
    foreach ($k in $vars.Keys) { $old[$k] = [Environment]::GetEnvironmentVariable($k) }
    Push-Location $Runner.Repo
    try {
        foreach ($k in $vars.Keys) { [Environment]::SetEnvironmentVariable($k, $vars[$k]) }
        $log = (pwsh -NoProfile -Command ". '$script'" 2>&1 | Out-String).Trim()
        $code = $LASTEXITCODE
    } finally {
        foreach ($k in $old.Keys) { [Environment]::SetEnvironmentVariable($k, $old[$k]) }
        Pop-Location
    }
    [pscustomobject]@{ Code = $code; Log = $log; Output = @(Get-Content $output)
        Calls = @(Get-Content (Join-Path $Runner.Dir 'calls')) }
}

function Remove-RunnerDir([object]$Runner) {
    Remove-Item $Runner.Dir, $Runner.Repo -Recurse -Force -ErrorAction SilentlyContinue
}

Test-Case 'release.yml verify: a new real tag passes and hands on track and version' {
    $run = New-RunnerDir 'none'
    try {
        $r = Invoke-Step $run 'release.yml' 'Verify tag'
        Assert-Equal 0 $r.Code $r.Log
        Assert-Equal 'track=web version=0.3.0' ($r.Output -join ' ')
        Assert-True ($r.Calls -contains 'release view web-v0.3.0 --json isDraft') 'the fake gh was not asked'
    } finally { Remove-RunnerDir $run }
}
Test-Case 'release.yml verify: an existing draft passes, a public Release and a gh failure do not' {
    foreach ($case in @('draft', 0, ''), @('public', 1, 'already public'), @('error', 1, 'Bad credentials')) {
        $run = New-RunnerDir $case[0]
        try {
            $r = Invoke-Step $run 'release.yml' 'Verify tag'
            Assert-Equal $case[1] $r.Code "$($case[0]): $($r.Log)"
            Assert-True ($r.Log.Contains($case[2])) $r.Log
        } finally { Remove-RunnerDir $run }
    }
}
Test-Case 'release.yml verify: a dry run never asks gh' {
    $run = New-RunnerDir 'error'
    try {
        $r = Invoke-Step $run 'release.yml' 'Verify tag' @{ DRY_RUN = 'true' }
        Assert-Equal 0 $r.Code $r.Log
        Assert-Equal 0 $r.Calls.Count
    } finally { Remove-RunnerDir $run }
}
Test-Case 'release.yml draft: creates the draft with the zip, the web report and the notes' {
    $run = New-RunnerDir 'none'
    try {
        New-Item -ItemType Directory (Join-Path $run.Repo 'web-check') | Out-Null
        Set-Content (Join-Path $run.Repo 'web-check' 'report.json') '{}'
        $r = Invoke-Step $run 'release.yml' 'Create or refresh the draft Release'
        Assert-Equal 0 $r.Code $r.Log
        $create = @($r.Calls | Where-Object { $_ -like 'release create web-v0.3.0 *--draft*' })
        Assert-Equal 1 $create.Count ($r.Calls -join ' | ')
        Assert-True ($create[0].Contains('Game-0.3.0-web.zip')) $create[0]
        Assert-True ($create[0].Contains('BevySkeleton-0.3.0-web-check.json')) $create[0]
        Assert-True ((Get-Content (Join-Path $run.Dir 'release-notes.md') -Raw).Contains('Added the thing')) 'notes'
    } finally { Remove-RunnerDir $run }
}
Test-Case 'publish.yml: verifies the tag, then makes the draft public' {
    $run = New-RunnerDir 'draft'
    try {
        $r = Invoke-Step $run 'publish.yml' 'Verify tag'
        Assert-Equal 0 $r.Code $r.Log
        Assert-Equal 'track=web version=0.3.0 channel=html5' ($r.Output -join ' ')
        $r = Invoke-Step $run 'publish.yml' 'Make the Release public'
        Assert-Equal 0 $r.Code $r.Log
        Assert-True ($r.Calls -contains 'release edit web-v0.3.0 --draft=false') ($r.Calls -join ' | ')
    } finally { Remove-RunnerDir $run }
}
