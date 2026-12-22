#Requires -Version 7
# Runs every *.Tests.ps1 next to this file. Exit code 1 if any test failed.
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
. (Join-Path $here 'Assert.ps1')

$script:Results = @{ Pass = 0; Fail = 0 }

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        $script:Results.Pass++
        Write-Host "PASS $Name"
    } catch {
        $script:Results.Fail++
        Write-Host "FAIL ${Name}: $($_.Exception.Message)"
    }
}

foreach ($file in Get-ChildItem -Path $here -Filter '*.Tests.ps1' | Sort-Object Name) {
    try { . $file.FullName } catch {
        $script:Results.Fail++
        Write-Host "FAIL $($file.Name): $($_.Exception.Message)"
    }
}

Write-Host "$($script:Results.Pass) passed, $($script:Results.Fail) failed"
if ($script:Results.Fail -gt 0) { exit 1 }
exit 0
