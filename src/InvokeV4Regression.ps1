param([switch]$CompareV4)
$ErrorActionPreference='Stop'
$src=$PSScriptRoot
# Run the original V4 fixtures unchanged, adapting only the V5 classification contract.
$code=[IO.File]::ReadAllText((Join-Path $src 'TestProbeV4.ps1')).Replace('$PSScriptRoot','$src').Replace('PulsarProbeV4.exe','PulsarProbeV5.exe').Replace('0.4.1-probe','0.5.3-probe')
$code=$code.Replace('$root=Join-Path $out ', '$root=Join-Path ([IO.Path]::GetTempPath()) ')
$code=$code.Replace('^MATCH=3; LADDER_ONLY=8; APP_ONLY=1$','^MATCH=3; LADDER_ONLY=7; APP_ONLY=0$')
$baseChecks=@'
Assert-Report '^TYPE_CHECK=1; BASE_CHECK=2$'
    Assert-Report '^BASE_CHECK DM19431\.2 '
'@
$code=$code.Replace("Assert-Report '^TYPE_CHECK=1; BASE_CHECK=1$'",$baseChecks)
$old="Assert-Report '^MATCH=0; LADDER_ONLY=3; APP_ONLY=0$'"
$new=@'
Assert-Report '^MATCH=0; LADDER_ONLY=0; APP_ONLY=0$'
    Assert-Report '^MENTION_CHECK=3; RANGE_CHECK=0$'
    foreach($key in 'DM38000','DM38002','EM38003'){Assert-Report "^MENTION_CHECK $key "}
'@
if(!$code.Contains($old)){throw 'V4_EXPECTATION_CHANGED'}
$code=$code.Replace($old,$new)
if($CompareV4){
    $hook='    foreach($path in $hashes.Keys){'
    if(!$code.Contains($hook)){throw 'V4_COMPARISON_HOOK_CHANGED'}
    $code=$code.Replace($hook,'    Compare-Baseline $script:report $lad $app'+"`n"+$hook)
}
& ([scriptblock]::Create($code))
if($script:runs -ne 182 -or $script:checks -ne 2225 -or $script:negative -ne 66){throw 'V4_COVERAGE_CHANGED'}
