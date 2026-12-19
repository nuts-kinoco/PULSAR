param()
$ErrorActionPreference='Stop'
$utf8=[Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding=$utf8
$OutputEncoding=$utf8
$out=Get-Item -LiteralPath (Join-Path $PSScriptRoot '..\out')
if($out.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'OUT_LINK'}
$exe=Join-Path $out.FullName 'PulsarProbeV5.exe'
if((& $exe --version) -cne '0.5.3-probe'){throw 'version'}
$root=Join-Path ([IO.Path]::GetTempPath()) ('test-integration-'+[Guid]::NewGuid().ToString('N'))
$lad=Join-Path $root 'ladder'
$app=Join-Path $root 'app'
$plc=Join-Path $lad 'mock.mnemonic'
$owned=[Collections.Generic.List[string]]::new()
$checks=0
$runs=0
function Assert-Integration([bool]$condition,[string]$why){
    if(!$condition){throw "fixture $script:runs $why"}
    $script:checks++
}
function Assert-Lines([string]$pattern,[int]$count=1){
    $found=@($script:rows -cmatch $pattern)
    Assert-Integration ($found.Count -eq $count) "$pattern expected=$count actual=$($found.Count) $($found | Select-Object -First 3)"
}
function Invoke-Integration([string]$lang,[string[]]$code,[string[]]$ladder){
    $script:runs++
    $file=Join-Path $app "mock.$lang"
    [IO.File]::WriteAllLines($plc,$ladder,[Text.Encoding]::Unicode)
    try{
        [IO.File]::WriteAllLines($file,$code,$utf8)
        $before=(Get-FileHash -LiteralPath $plc,$file).Hash -join ','
        $script:rows=@(& $exe --ladder $lad --app $app)
        Assert-Integration ($LASTEXITCODE -eq 0) 'probe exit'
        Assert-Integration ($before -ceq ((Get-FileHash -LiteralPath $plc,$file).Hash -join ',')) 'input changed'
        Assert-Lines '^CLASS_TOTAL_(APP|PLC)=\d+; addresses=\d+; ok=YES;' 2
        Assert-Lines 'cap=YES|skipped=[1-9]|unsupported=[1-9]' 0
        Assert-Lines '^UNRESOLVED_PATHS=0$'
        Assert-Lines '^APP: .*unresolved=0;'
        Assert-Lines '^PARTIAL=0$'
    }finally{
        if([IO.File]::Exists($file)){Remove-Item -LiteralPath $file}
    }
}
function Test-Words([string]$lang){
    $cs=$lang -eq 'cs'
    $words='WEB','BAD','WED','BEEF','WFF','BEAD','BED','BEE','BADD','BE','BADE','BAA','BABE','BAFF','BABA','BEBE','BEEFCAFE','BEDE','WAD','WEE','WEED','WADE','WAF','WADD'
    $forms='map.SetStatus("@")','svc.ReadString("@")','bus.WriteWord("@",1)','bus.ReadDevice("@")','bank.Remember(tag#)','bus.ReadWord(tag#)','svc.ReadText("@",2)'
    $code=[Collections.Generic.List[string]]::new()
    $want=@()
    if($cs){$code.Add('class ScreenData { void Run() {')}else{$code.Add('Class ScreenData');$code.Add('Sub Run()')}
    $end=if($cs){';'}else{''}
    foreach($word in $words){
        $tag='tag'+$code.Count
        $decl=if($cs){'const string '}else{'Const '}
        $code.Add($decl+$tag+' = "'+$word+'"'+$end)
        foreach($form in $forms){
            $code.Add($form.Replace('@',$word).Replace('tag#',$tag)+$end)
            $mode=if($form -match '\.Read'){'read'}elseif($form -match '\.Write'){'write'}else{'registered'}
            $want+=@{key=$word;mode=$mode;line=$code.Count}
        }
    }
    if($cs){$code.Add('} }')}else{$code.Add('End Sub');$code.Add('End Class')}
    $known=foreach($word in $words){"MOV #1 $word"}
    foreach($hasPLC in $false,$true){
        $inputLines=if($hasPLC){$known}else{'MOV #1 DM9'}
        Invoke-Integration $lang $code $inputLines
        foreach($item in $want){
            $kind=if(!$hasPLC){'AMBIGUOUS_TEXT'}elseif($item.mode -eq 'registered'){'REGISTERED'}else{'APP_REF'}
            Assert-Lines "^$kind $($item.key) mock\.$lang`:$($item.line) \[$($item.mode) "
        }
        if($hasPLC){
            Assert-Lines '^AMBIGUOUS_TEXT=0$'
            Assert-Lines '^MATCH=24; LADDER_ONLY=0; APP_ONLY=0$'
            Assert-Lines '^APP_REF ' 120
            Assert-Lines '^REGISTERED ' 48
        }else{
            Assert-Lines '^AMBIGUOUS_TEXT=168$'
            Assert-Lines '^(APP_REF|REGISTERED) ' 0
            Assert-Lines '^APP: .* refs=0;'
            Assert-Lines '^CLASS_TOTAL_APP=0; addresses=0;'
        }
    }
    $code=if($cs){
@'
class Parts {
  void Run() {
    const string zone = "W";
    const string digits = "FF";
    bus.ReadWord(zone + digits);
    bus.ReadDevice(zone, digits);
    bus.ReadWord($"{zone}{digits}");
'@
    }else{
@'
Class Parts
  Sub Run()
    Const zone As String = "W"
    Const digits As String = "FF"
    bus.ReadWord(zone & digits)
    bus.ReadDevice(zone, digits)
    bus.ReadWord($"{zone}{digits}")
'@
    }
    $calls='bus.ReadDevice(Area.B,"AD")','bank.Remember("W","EB")','link.Send("RD WED.U")','link.Send("ST BEEF")',
        'link.Send("WR WFF 2")','bus.ReadWord("W1A")','bus.ReadWord("WF0")','bus.ReadBit("B0F")',
        'bus.ReadWord("WFF")','map.SetStatus("bad")','link.Send("RDS W0A 3")','bus.ReadWord("WFA")',
        'bus.ReadDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_W,"ED")','bus.ReadDevice("EEF",Area.B)',
        'bus.ReadDevice(Area.W,"1A")','link.Send("WR WEB " + payload)'
    if(!$cs){$calls[-1]='link.Send("WR WEB " & payload)'}
    $body=@($code -split "\r?\n")+@($calls | ForEach-Object {$_+$end})
    if($cs){$body+='} }'}else{$body+=@('End Sub','End Class')}
    Invoke-Integration $lang $body @('FUTURE WFF:Z3 BAD W0A DM4','MOV #1 W0FA')
    Assert-Lines '^APP_REF WFF .+ \[read ' 3
    Assert-Lines '^APP_REF BAD .+ \[read ReadDevice .*split-args'
    Assert-Lines '^REGISTERED WEB .*split-args'
    Assert-Lines '^APP_REF WED .+ \[read Send command=RD count=1'
    Assert-Lines '^APP_REF BEEF .+ \[write Send command=ST count=1'
    Assert-Lines '^APP_REF WFF .+ \[write Send command=WR count=1'
    Assert-Lines '^APP_REF WED .*read ReadDevice .*split-args'
    Assert-Lines '^APP_REF BEEF .*read ReadDevice .*split-args'
    Assert-Lines '^APP_REF WEB .*write Send command=WR count=1 dynamic-data'
    Assert-Lines '^APP_REF W1A ' 2
    foreach($k in 'WF0','BF','WA','WFA'){Assert-Lines "^APP_REF $k "}
    Assert-Lines '^MATCH WFA '
    Assert-Lines '^AMBIGUOUS_TEXT=4$'
    foreach($k in 'WFF','BAD'){
        Assert-Lines "^AMBIGUOUS_TEXT $k .*side=APP$"
        Assert-Lines "^AMBIGUOUS_TEXT $k .*side=PLC$"
        Assert-Lines "^MENTION $k " 0
    }
    foreach($k in 'Z3','WA','DM4'){Assert-Lines "^MENTION $k "}
    Assert-Lines '^NO_DIRECT=0$'
    Assert-Lines '^MENTION_CHECK WA '
    "PASS words $lang words=24 forms=7 presence=2"
}

function Test-Combined([string]$lang){
    $cs=$lang -eq 'cs'
    $ladder=@('FMOV #1 DM109 #3','MOV.D #1 EM210','MOV #1 W01A','MOV #1 ZF320:Z1','FUTURE FM444')
    $classes=[ordered]@{DM110='RANGE_CHECK';EM211='MATCH';W1A='MATCH';ZF333='NO_DIRECT';FM444='MENTION_CHECK'}
    $end=if($cs){';'}else{''}
    foreach($form in 'table','wrapper','conditional','command','combined'){
        $code=[Collections.Generic.List[string]]::new()
        function Add-Source([string]$c,[string]$v){if($cs){$code.Add($c)}else{$code.Add($v)}}
        Add-Source 'class Links {' 'Class Links'
        Add-Source 'bool ready;' 'Private ready As Boolean'
        if($form -in 'wrapper','combined'){
            Add-Source 'void Fetch(string key) {' 'Private Sub Fetch(key As String)'
            if($form -eq 'combined'){
                Add-Source 'wire.Send("RD " + key);' 'wire.Send("RD " & key)'
            }else{$code.Add('bus.ReadWord(key)'+$end)}
            Add-Source '}' 'End Sub'
        }
        Add-Source 'void Run() {' 'Sub Run()'
        if($form -in 'conditional','combined'){Add-Source 'if (ready) {' 'If ready Then'}
        if($form -in 'table','combined'){
            $names='"'+($classes.Keys -join '","')+'"'
            Add-Source ('var rows = new string[] {'+$names+'};') ('Dim rows = New String() {'+$names+'}')
            Add-Source 'foreach(var tag in rows) {' 'For Each tag In rows'
            if($form -eq 'combined'){$code.Add('Fetch(tag)'+$end)}else{$code.Add('bus.ReadWord(tag)'+$end)}
            Add-Source '}' 'Next'
        }else{
            foreach($k in $classes.Keys){
                $expr=switch($form){
                    'wrapper' {'Fetch("'+$k+'")'}
                    'conditional' {'bus.ReadWord("'+$k+'")'}
                    'command' {'wire.Send("RD '+$k+'")'}
                }
                $code.Add($expr+$end)
            }
        }
        if($form -in 'conditional','combined'){Add-Source '}' 'End If'}
        Add-Source '}' 'End Sub'
        Add-Source '}' 'End Class'
        try{
            Invoke-Integration $lang $code $ladder
            Assert-Lines '^AMBIGUOUS_TEXT=0$'
            Assert-Lines '^APP_REF ' 5
            Assert-Lines '^REGISTERED=0 '
            Assert-Lines '^CLASS_TOTAL_APP=5; addresses=5; ok=YES; MATCH=2; TYPE_CHECK=0; BASE_CHECK=0; MENTION_CHECK=1; RANGE_CHECK=1; NO_DIRECT=1; LADDER_ONLY=0; APP_ONLY=0$'
            foreach($k in $classes.Keys){
                Assert-Lines "^$($classes[$k]) $k "
                Assert-Lines "^APP_REF $k mock\.$lang`:\d+ \[read "
            }
            if($form -in 'table','combined'){Assert-Lines '^APP_REF .* table=mock\.' 5}
            if($form -in 'wrapper','combined'){Assert-Lines '^APP_REF .* caller=mock\.' 5}
            if($form -in 'conditional','combined'){Assert-Lines '^APP_REF .* conditional' 5}
            if($form -in 'command','combined'){Assert-Lines '^APP_REF .* command=RD count=1' 5}
            Assert-Lines '^RANGE DM109 mock.mnemonic:1 .*end=DM111\]$'
            Assert-Lines '^PLC_REF EM211 mock.mnemonic:2 .*from=EM210 offset=1 '
            Assert-Lines '^PLC_REF W1A mock.mnemonic:3 .*raw=W01A '
            Assert-Lines '^  PLC mock.mnemonic:4 .* start=ZF320 distance=13$'
            Assert-Lines '^MENTION FM444 mock.mnemonic:5 \[unknown FUTURE\]$'
        }catch{throw "$lang $form $($_.Exception.Message)"}
    }
    "PASS combined $lang forms=5 ladder=5"
}
function Test-Order {
    foreach($read in $true,$false){
        $call=if($read){'bus.ReadWord("DM100");'}else{'bus.WriteWord("DM100",2);'}
        $weak=foreach($n in 99..93){if($read){"MOV DM$n`:Z1 EM2"}else{"MOV #1 DM$n`:Z1"}}
        $far=if($read){'MOV #1 DM1:Z1'}else{'MOV DM1:Z1 EM2'}
        $counts=if($read){'write=1 read=7'}else{'write=7 read=1'}
        Invoke-Integration cs $call ($weak+@($far))
        Assert-Lines "^NO_DIRECT DM100 .* $counts .*行が 8 件あります$"
        $rank=@($script:rows -cmatch '^  PLC .* distance=')
        Assert-Integration ($rank.Count -eq 5) 'five slots'
        Assert-Integration ($rank[0] -cmatch ':8 .* start=DM1 distance=99$') 'far opposite direction missing'
        foreach($i in 1..4){Assert-Integration ($rank[$i] -cmatch ":$i .* start=DM$(100-$i) distance=$i$") "near rank $i"}
    }
    $ladder='MOV #1 DM96:Z1','MOV #2 DM96:Z2','MOV #3 DM96:Z3','STA DM96:Z1',
        'MOV DM100:Z2 DM95:Z1','INC DM94:Z1','MOV DM90:Z2 EM1','MOV DM89:Z1 EM2'
    Invoke-Integration cs 'bus.ReadWord("DM100");' $ladder
    Assert-Lines '^NO_DIRECT DM100 app=read-only-here \| write=6 read=4 .*行が 8 件あります$'
    $rank=@($script:rows -cmatch '^  PLC .* distance=')
    Assert-Integration ($rank.Count -eq 5) 'group before truncation'
    $expected='1,2,3 \[write MOV\] start=DM96 distance=4','4 \[write STA .* start=DM96 distance=4',
        '5 \[write MOV .* start=DM95 distance=5','6 \[both INC .* start=DM94 distance=6','7 \[read MOV .* start=DM90 distance=10'
    for($i=0;$i -lt 5;$i++){Assert-Integration ($rank[$i] -cmatch "^  PLC mock\.mnemonic:$($expected[$i])$") "group rank $i $($rank[$i])"}
    Invoke-Integration cs 'bus.WriteWord("DM100",1);' $ladder
    Assert-Lines '^NO_DIRECT DM100 app=write-only-here \| write=6 read=4 .*行が 8 件あります$'
    $rank=@($script:rows -cmatch '^  PLC .* distance=')
    Assert-Integration ($rank.Count -eq 5) 'reverse group before truncation'
    $expected='5 \[read MOV .* start=DM100 distance=0','6 \[both INC .* start=DM94 distance=6',
        '7 \[read MOV .* start=DM90 distance=10','8 \[read MOV .* start=DM89 distance=11','1,2,3 \[write MOV\] start=DM96 distance=4'
    for($i=0;$i -lt 5;$i++){Assert-Integration ($rank[$i] -cmatch "^  PLC mock\.mnemonic:$($expected[$i])$") "reverse rank $i $($rank[$i])"}
    'PASS direction, distance, physical counts, grouping, five slots'
}
try {
    foreach($dir in $root,$lad,$app){[void](New-Item -ItemType Directory -Path $dir);$owned.Add($dir)}
    foreach($lang in 'cs','vb'){
        Test-Words $lang
        Test-Combined $lang
    }
    Test-Order
    "PASS integration fixtures=$runs assertions=$checks"
}finally{
    if($owned.Contains($lad) -and [IO.File]::Exists($plc)){Remove-Item -LiteralPath $plc}
    for($i=$owned.Count-1;$i -ge 0;$i--){[IO.Directory]::Delete($owned[$i],$false)}
    if(Test-Path -LiteralPath $root){throw 'OWN_FIXTURE_REMAINS'}
    'OWN_FIXTURE_REMAINS=0'
}
