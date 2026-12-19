$ErrorActionPreference='Stop'
$previousTemp,$previousTmp=$env:TEMP,$env:TMP
try {
    $scratch='S:\Work\_tmp\PULSAR\codex'
    $dir=[IO.Directory]::CreateDirectory($scratch)
    if($dir.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'TEMP_LINK'}
    $env:TEMP=$env:TMP=$dir.FullName
    # -Regression includes the common V4 suite and the comparison with the original EXE.
    & (Join-Path $PSScriptRoot 'TestAppV5.ps1') -Regression
    & (Join-Path $PSScriptRoot 'TestLadderV5.ps1')
    & (Join-Path $PSScriptRoot 'TestIntegrationV5.ps1')
    & (Join-Path $PSScriptRoot 'TestCommandsV5.ps1')
    'PASS TestAllV5'
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message+" "+$_.ScriptStackTrace)
    exit 1
} finally {
    $env:TEMP,$env:TMP=$previousTemp,$previousTmp
}
