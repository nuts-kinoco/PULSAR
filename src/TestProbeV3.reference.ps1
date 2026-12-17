
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$OutputEncoding=[Console]::OutputEncoding
$probe=Join-Path $PSScriptRoot 'PulsarProbeV3.exe'
$previous=Join-Path $PSScriptRoot 'PulsarProbeNext.exe'
$root=Join-Path $PSScriptRoot 'fixture\distinct'
$lad=Join-Path $root 'plc'; $app=Join-Path $root 'application'
$utf8=[Text.UTF8Encoding]::new($false); $u16=[Text.Encoding]::Unicode
$nonce=[Guid]::NewGuid().ToString('N')
$made=[Collections.Generic.List[string]]::new()
foreach($d in @($root,$lad,$app)){
  $f=Get-Item -LiteralPath $d
  if(-not $f.PSIsContainer -or ($f.Attributes -band [IO.FileAttributes]::ReparsePoint)){
    throw "UNSAFE_FIXTURE_DIRECTORY"
  }
}
function New-TestFile([string]$path,[string]$content,[Text.Encoding]$encoding){
  $stream=[IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
  $made.Add($path)
  $writer=[IO.StreamWriter]::new($stream,$encoding)
  try{$writer.Write($content)}finally{$writer.Dispose()}
}
function Drop-TestFile([string]$path){
  if($made.Contains($path) -and (Test-Path -LiteralPath $path -PathType Leaf)){
    $parent=Split-Path -Parent ([IO.Path]::GetFullPath($path))
    if($parent -notin @($lad,$app)){throw 'UNSAFE_FIXTURE_FILE'}
    Remove-Item -LiteralPath $path
  }
}
function Run([string]$exe){
  $timeline=Get-Date -Format o
  $lines=@(& $exe --ladder $lad --app $app 2>&1)
  if($LASTEXITCODE){throw ('HEADLESS_EXIT_'+$LASTEXITCODE)}
  $all=$lines -join ([char]10)
  $s=[regex]::Match($all,'(?m)^MATCH=(\d+); LADDER_ONLY=(\d+); APP_ONLY=(\d+)')
  $ts=[regex]::Match($all,'(?m)^TYPE_CHECK=(\d+); BASE_CHECK=(\d+)')
  $u=[regex]::Match($all,'(?m)^PLC: .*unparsed=(\d+); skipped')
  if(-not $s.Success -or -not $u.Success){throw 'METRICS_MISSING'}
  [pscustomobject]@{
    Text=$all; M=[int]$s.Groups[1].Value; L=[int]$s.Groups[2].Value; A=[int]$s.Groups[3].Value
    Ty=[int]$ts.Groups[1].Value; Ba=[int]$ts.Groups[2].Value; U=[int]$u.Groups[1].Value
    At=$timeline
  }
}
function Check([bool]$ok,[string]$case){
  if(-not $ok){throw ('FAIL '+$case)}
  'PASS '+$case
}
function Class([object]$r,[string]$kind,[string]$key){
  [regex]::IsMatch($r.Text,('(?m)^'+$kind+' '+[regex]::Escape($key)+'(?= |$)'))
}
function UnknownLine([object]$r,[string]$file,[int]$line){
  [regex]::IsMatch($r.Text,('(?m)^APP UNRESOLVED_[A-Z_]+ '+[regex]::Escape($file)+':'+$line+'$'))
}
function FindLine([string]$body,[string]$needle){
  $lines=$body -split '\r?\n'
  for($i=0;$i -lt $lines.Length;$i++){if($lines[$i].Contains($needle)){return $i+1}}
  throw 'CONTROL_LINE_MISSING'
}
$ladder=@'
; Synthetic freezer telemetry, not production input
MOV DM19411 DM19412
MOV K42 DM19421
LD DM19431.2
OUT MR741
MOV DM19441 DM19442
MOV K1 DM19451
MOV K1 EM19461
MOV K1 EM19471
MOV K1 DM19481
MOV K1 DM19491
END
'@
$source=@'
Public Class FreezerReader
  Private ReadOnly TagBank As String() = {"19461"}
  Public Sub Inspect(bus As IBus)
    bus.WriteDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, "19411", 7)
    bus.ReadDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, "19421")
    bus.WriteDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, "19431", 1)
    bus.WriteDevice(OtherVendor.DBPlcDevice.DKV7K_DM, "19441", 9)
    bus.ReadBit("DM19451")
    bus.ReadDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_EM, TagBank(0))
    bus.ReadText(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_EM, "19471", 8)
    bus.ReadDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_BOGUS, "19481")
    bus.ReadText("DM19491", 8)
  End Sub
End Class
'@
try {
  $baseline=Run $probe
  $f=Join-Path $lad ("v3-freezer-$nonce.mnemonic")
  $v=Join-Path $app ("v3-freezer-$nonce.vb")
  New-TestFile $f $ladder $u16; New-TestFile $v $source $utf8
  $v2=Run $previous
  $v3=Run $probe
  Check ((Class $v3 'MATCH' 'DM19411') -and (Class $v3 'MATCH' 'DM19421') -and (Class $v3 'MATCH' 'EM19471')) 'fully qualified API: numeric and text proven'
  Check ((Class $v3 'BASE_CHECK' 'DM19431') -and -not (Class $v3 'MATCH' 'DM19431') -and -not (Class $v3 'MATCH' 'DM19431.2')) 'word versus addressed bit stays separate'
  Check ([regex]::IsMatch($v3.Text,'(?m)^BASE_CHECK DM19431 .+担当.*確認.*[？?]$')) 'base check shows a concrete question, not an unqualified match'
  Check ((Class $v3 'TYPE_CHECK' 'DM19451') -and -not (Class $v3 'MATCH' 'DM19451') -and (Class $v2 'MATCH' 'DM19451')) 'same spelling with conflicting API/PLC shape is not a match'
  $bas=[IO.Path]::GetFileName($v)
  $anchors=@('OtherVendor','TagBank(0)','DKV7K_BOGUS','ReadText("DM19491"')
  $suspicious=@('DM19441','EM19461','DM19481','DM19491')
  for($i=0;$i -lt $anchors.Count;$i++){
    Check ((UnknownLine $v3 $bas (FindLine $source $anchors[$i])) -and -not (Class $v3 'MATCH' $suspicious[$i]) -and -not (Class $v3 'APP_ONLY' $suspicious[$i])) ('negative '+($i+1)+' unresolved, no static address')
  }
  Check (($v3.M-$baseline.M -eq 3) -and ($v3.Ty-$baseline.Ty -eq 1) -and ($v3.Ba-$baseline.Ba -eq 1)) 'fixture contributed 3 exact, 1 type, 1 base'
  Drop-TestFile $f;Drop-TestFile $v
  $f2=Join-Path $lad ("v3-kiln-$nonce.mnemonic")
  $v2path=Join-Path $app ("v3-kiln-$nonce.vb")
  $l2=$ladder.Replace('194','285').Replace('MR741','MR861').Replace('freezer','kiln')
  $a2=$source.Replace('194','285').Replace('FreezerReader','KilnInspector').Replace('TagBank','IndirectTable').Replace('Inspect','ReadEvidence')
  New-TestFile $f2 $l2 $u16; New-TestFile $v2path $a2 $utf8
  $rename=Run $probe
  Check (($rename.M,$rename.Ty,$rename.Ba,$rename.L,$rename.A -join ',') -eq ($v3.M,$v3.Ty,$v3.Ba,$v3.L,$v3.A -join ',')) 'renamed machine/device/variables/filenames preserve evidence counts'
  [IO.File]::AppendAllText($f2,([string][char]10+'FUTURE_VENDOR_OPCODE DM28511'),$u16)
  $add=Run $probe
  Check ($add.U -eq $rename.U+1 -and $add.M -eq $rename.M -and $add.Ba -eq $rename.Ba -and $add.Ty -eq $rename.Ty) 'one unsupported line makes unparsed +1 without another match'
  'BASELINE exact={0} type={1} base={2}; V2 exact={3}; V3 exact={4} type={5} base={6}; RENAMED exact={7} type={8} base={9}' -f $baseline.M,$baseline.Ty,$baseline.Ba,$v2.M,$v3.M,$v3.Ty,$v3.Ba,$rename.M,$rename.Ty,$rename.Ba
  'SYNTHETIC_DONE '+(Get-Date -Format o)
}finally{
  foreach($owned in $made){Drop-TestFile $owned}
}
if(@($made | Where-Object {Test-Path -LiteralPath $_}).Count -ne 0){throw 'OWN_FIXTURE_REMAINS'}
'OWN_FIXTURE_REMAINS=0'
