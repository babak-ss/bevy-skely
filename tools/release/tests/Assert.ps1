# Tiny assertion helpers (Pester here is 3.x, so we avoid it).
function Assert-Equal {
    param($Expected, $Actual, [string]$Message = '')
    if ("$Expected" -cne "$Actual") {
        throw "expected <$Expected> but got <$Actual> $Message".TrimEnd()
    }
}

function Assert-True {
    param($Condition, [string]$Message = 'condition was false')
    if (-not $Condition) { throw $Message }
}

# Runs $Script; fails if it does not throw, or if $Match is given and not in the message.
function Assert-Throws {
    param([scriptblock]$Script, [string]$Match = '')
    $threw = $false
    $msg = ''
    try { & $Script | Out-Null } catch { $threw = $true; $msg = $_.Exception.Message }
    if (-not $threw) { throw 'expected an exception, none thrown' }
    if ($Match -and -not $msg.Contains($Match)) {
        throw "exception <$msg> does not contain <$Match>"
    }
}
