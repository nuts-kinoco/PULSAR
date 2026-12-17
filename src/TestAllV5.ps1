$ErrorActionPreference='Stop'
try {
    # -Regression includes the common V4 suite and the comparison with the original EXE.
    & (Join-Path $PSScriptRoot 'TestAppV5.ps1') -Regression
    & (Join-Path $PSScriptRoot 'TestLadderV5.ps1')
    & (Join-Path $PSScriptRoot 'TestIntegrationV5.ps1')
    'PASS TestAllV5'
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message+" "+$_.ScriptStackTrace)
    exit 1
}
