param([switch]$IncludeV4)
$ErrorActionPreference='Stop'
$utf8=[Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding=$utf8
$OutputEncoding=$utf8
$out=Get-Item -LiteralPath (Join-Path $PSScriptRoot '..\out')
if($out.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'OUT_LINK'}
$exe=Join-Path $out.FullName 'PulsarProbeV5.exe'
$root=Join-Path $out.FullName ('test-ladder-'+[Guid]::NewGuid().ToString('N'))
$lad=Join-Path $root 'plc'
$app=Join-Path $root 'app'
$plcFile=Join-Path $lad 'mock.mnemonic'
$appFile=Join-Path $app 'mock.cs'
$owned=[Collections.Generic.List[string]]::new()
$checks=0
$runs=0
function Assert-Ladder([bool]$ok,[string]$why) {
    if(!$ok){throw "FAIL $why"}
    $script:checks++
}
function Invoke-LadderFixture([string[]]$lines,[string[]]$calls=@()) {
    $script:runs++
    [IO.File]::WriteAllLines($plcFile,$lines,[Text.Encoding]::Unicode)
    [IO.File]::WriteAllLines($appFile,$calls,$utf8)
    $before=@((Get-FileHash -LiteralPath $plcFile,$appFile).Hash)
    $script:rows=@(& $exe --ladder $lad --app $app)
    Assert-Ladder ($LASTEXITCODE -eq 0) "exit fixture $script:runs"
    Assert-Ladder (($before -join ',') -eq ((Get-FileHash -LiteralPath $plcFile,$appFile).Hash -join ',')) 'input unchanged'
    Assert-Ladder (!($script:rows -match 'cap=YES|skipped=[1-9]')) 'complete scan'
    Assert-ClassTotals
}
function Assert-Row([string]$pattern) {
    Assert-Ladder (@($script:rows -cmatch $pattern).Count -eq 1) "missing or duplicate $pattern"
}
function Assert-List([string[]]$actual,[string[]]$expected) {
    Assert-Ladder ($actual.Count -eq $expected.Count) "length $($actual.Count) expected $($expected.Count)"
    for($i=0;$i -lt $expected.Count;$i++){
        Assert-Ladder ($actual[$i] -ceq $expected[$i]) "row $i got '$($actual[$i])' expected '$($expected[$i])'"
    }
}
function Assert-ClassTotals {
    $names='MATCH','TYPE_CHECK','BASE_CHECK','MENTION_CHECK','RANGE_CHECK','NO_DIRECT','LADDER_ONLY','APP_ONLY'
    $direct=@{PLC=@{};APP=@{}}
    $registered=@{}
    $primary=@{}
    $ladderStarted=$false
    foreach($row in $script:rows){
        if($row -cmatch '^(APP|PLC)_REF (\S+) '){$direct[$Matches[1]][$Matches[2]]=$true}
        if($row -cmatch '^REGISTERED (\S+) '){$registered[$Matches[1]]=$true}
    }
    foreach($row in $script:rows){
        if($row -cnotmatch '^([A-Z_]+) (\S+) ' -or $Matches[1] -notin $names){continue}
        $key=$Matches[2]
        Assert-Ladder (!$primary.ContainsKey($key)) "repeated primary $key"
        $primary[$key]=$Matches[1]
        if($direct.APP.ContainsKey($key)){
            Assert-Ladder (!$ladderStarted) "late application address $key"
        } else {
            Assert-Ladder ($direct.PLC.ContainsKey($key)) "non-direct key $key"
            if($registered.ContainsKey($key)){Assert-Ladder (!$ladderStarted) "late registered address $key"}
            else{$ladderStarted=$true}
        }
    }
    foreach($side in 'PLC','APP'){
        $keys=$direct[$side]
        $expected="CLASS_TOTAL_$side=$($keys.Count); addresses=$($keys.Count); ok=YES"
        $sum=0
        foreach($kind in $names){
            $n=@($keys.Keys | Where-Object {$primary[$_] -ceq $kind}).Count
            $sum+=$n
            $expected+="; $kind=$n"
        }
        Assert-Ladder ($sum -eq $keys.Count) "missing primary on $side"
        Assert-Row ('^'+[regex]::Escape($expected)+'$')
    }
    Assert-Ladder (!($script:rows -cmatch 'INDEX_CHECK')) 'retired class'
    $n=@($script:rows -cmatch '^NO_DIRECT ').Count
    Assert-Row "^NO_DIRECT=$n$"
    if($n){Assert-Row '^近いことは対応の証明ではありません。$'}
}
$program=[Collections.Generic.List[string]]::new()
$expectedRefs=[Collections.Generic.List[string]]::new()
$ops=[Collections.Generic.HashSet[string]]::new()
function Add-Case([string]$line,[string]$want='', [string]$op='') {
    $program.Add($line)
    if(!$op){$op=($line -split ' ')[0]}
    [void]$ops.Add(($op.TrimStart('@') -split '\.')[0])
    if(!$want){return}
    foreach($item in $want.Split(',')){
        $expectedRefs.Add("$($program.Count) $op $item")
    }
}
function Assert-Program {
    Invoke-LadderFixture $program.ToArray()
    $actual=foreach($row in ($script:rows -cmatch '^(PLC_REF|INDEX|RANGE|MENTION) ')){
        if($row -cnotmatch '^(\w+) (\S+) mock\.mnemonic:(\d+) \[(\w+) (\S+).*? width=(\S+?)(?: (?:end|max)=(\S+))?\]$'){throw "bad evidence $row"}
        "$($Matches[3]) $($Matches[5]) $($Matches[1]) $($Matches[2]) $($Matches[4]) $($Matches[6]) $($Matches[7])".TrimEnd()
    }
    Assert-List @($actual) $expectedRefs.ToArray()
    Assert-Row '^PLC: .*unparsed=0;'
    Assert-Row '^MENTION=0$'
}
try {
    foreach($d in $root,$lad,$app){
        [void](New-Item -ItemType Directory -Path $d)
        $owned.Add($d)
    }
    Assert-Ladder ((& $exe --version) -ceq '0.5.1-probe') 'version'
    foreach($op in 'LD','LDB','AND','ANB','OR','ORB','LDP','LDF','ANP','ANF','ORP','ORF','LDPB','LDFB','ANPB','ANFB','ORPB','ORFB'){
        Add-Case "$op B00a" 'PLC_REF BA read bit'
    }
    foreach($op in 'OUT','OUB','SET','RES','RST','DIFU','DIFD'){
        Add-Case "$op MR003" 'PLC_REF MR3 write bit'
    }
    foreach($prefix in 'LD','AND','OR'){
        foreach($rel in '=','<>','<','>','<=','>='){
            foreach($type in '', '.U','.S'){
                Add-Case "$prefix$rel$type DM010 EM20" 'PLC_REF DM10 read 1word,PLC_REF EM20 read 1word'
            }
            foreach($type in '.D','.L','.F'){
                Add-Case "$prefix$rel$type DM30 DM41" 'PLC_REF DM30 read 2word,PLC_REF DM31 read 2word,PLC_REF DM41 read 2word,PLC_REF DM42 read 2word'
            }
        }
    }
    Add-Case 'N22 @mov.d w0f,dm200' 'PLC_REF WF read 2word,PLC_REF W10 read 2word,PLC_REF DM200 write 2word,PLC_REF DM201 write 2word' '@MOV.D'
    Add-Case '33: MOV $BEEF DM8' 'PLC_REF DM8 write 1word' 'MOV'
    foreach($op in 'LDA','ADD','SUB','MUL','DIV','CMP'){
        Add-Case "@$op.L EM18" 'PLC_REF EM18 read 2word,PLC_REF EM19 read 2word'
    }
    Add-Case 'STA.S FM51' 'PLC_REF FM51 write 1word'
    foreach($op in 'CAL+','CAL-','CAL&','CAL|','CAL^'){
        Add-Case "@$op.D DM10 EM12 WFF" 'PLC_REF DM10 read 2word,PLC_REF DM11 read 2word,PLC_REF EM12 read 2word,PLC_REF EM13 read 2word,PLC_REF WFF write 2word,PLC_REF W100 write 2word'
    }
    foreach($op in 'CAL*','CAL/'){
        Add-Case "$op DM10 DM11 DM12" 'PLC_REF DM10 read 1word,PLC_REF DM11 read 1word,PLC_REF DM12 write 2word,PLC_REF DM13 write 2word'
        Add-Case "$op.L #3 DM20 DM30" 'PLC_REF DM20 read 2word,PLC_REF DM21 read 2word,PLC_REF DM30 write 4word,PLC_REF DM31 write 4word,PLC_REF DM32 write 4word,PLC_REF DM33 write 4word'
        Add-Case "$op.F DM10 +1.5 DM15" 'PLC_REF DM10 read 2word,PLC_REF DM11 read 2word,PLC_REF DM15 write 2word,PLC_REF DM16 write 2word'
    }
    Add-Case 'CAL~ DM20 DM30' 'PLC_REF DM20 read 1word,PLC_REF DM30 write 1word'
    foreach($op in 'CAL<<','CAL>>'){
        Add-Case "$op.L DM81 CM40" 'PLC_REF DM81 both 2word,PLC_REF DM82 both 2word,PLC_REF CM40 read 1word'
    }
    foreach($op in 'INC','DEC'){
        Add-Case "@$op.S DM28" 'PLC_REF DM28 both 1word'
        Add-Case "$op.D DM29" 'PLC_REF DM29 both 2word,PLC_REF DM30 both 2word'
    }
    Add-Case 'BMOV.D DM100 EM110 #3' 'RANGE DM100 read 2word*3 DM105,RANGE EM110 write 2word*3 EM115'
    Add-Case 'FMOV.L DM8 W0F $10' 'PLC_REF DM8 read 2word,PLC_REF DM9 read 2word,RANGE WF write 2word*16 W2E'
    Add-Case 'BMOV DM1 EM2 DM10' 'RANGE DM1 read 1word*? DM65535,RANGE EM2 write 1word*? EM65536,PLC_REF DM10 read 1word'
    Add-Case 'SMOV "DM1 ; // DM2" DM40 ; DM41' 'PLC_REF DM40 write string DM46'
    Add-Case '@SADD DM1 EM2 DM3' 'PLC_REF DM1 read string DM1000,PLC_REF EM2 read string EM1001,PLC_REF DM3 write string DM1002'
    Add-Case 'SCMP "W0" DM5' 'PLC_REF DM5 read string DM1004'
    foreach($op in 'TMR','TMH','TMS'){
        Add-Case "$op #7 DM22" 'PLC_REF T7 write 2word,PLC_REF DM22 read 2word,PLC_REF DM23 read 2word'
    }
    Add-Case 'TMR T32 #100' 'PLC_REF T32 write 2word'
    Add-Case 'FOR.D DM40' 'PLC_REF DM40 read 2word,PLC_REF DM41 read 2word'
    Add-Case 'MOV DM100:Z1 EM90' 'INDEX DM100 read 1word,PLC_REF Z1 read 32bit,PLC_REF EM90 write 1word'
    foreach($op in 'END','ENDH','NOP','MPS','MRD','MPP','ANL','ORL','CON','INV','MEP','MEF','MC','MCR','RET','NEXT','BREAK','RETURN'){Add-Case $op}
    foreach($op in 'CALL','SBN','CJ','NCJ','GOTO','LABEL','SCJ','FOR'){Add-Case "$op #3"}
    $program.Add('DEVICE: KV-8000')
    $program.Add('MODULE:')
    Assert-Program
    Assert-Row '^HEADER=2; STRUCTURE=26$'
    Assert-Row '^PLC_REF DM201 mock.mnemonic:\d+ \[write @MOV.D from=DM200 offset=1 width=2word\]$'

    $random=[Random]::new(8301)
    $unknown=@()
    $mentions=@()
    foreach($n in 1..120){
        $op='@FUTURE_'+$random.Next().ToString('X')+'.D'
        $unknown+=$op+' ("DM90 // ; ""B1""",DM0'+$n+', W0a, $BADA) // EM8'
        $mentions+="MENTION DM$n mock.mnemonic:$n [unknown $op raw=DM0$n]"
        $mentions+="MENTION WA mock.mnemonic:$n [unknown $op raw=W0A]"
    }
    Invoke-LadderFixture $unknown @('bus.ReadWord("DM120");','bus.ReadWord("WA");','bus.ReadBit("DM1.3");')
    Assert-List @($rows -cmatch '^MENTION ') $mentions
    Assert-Row '^PLC: .*unparsed=120;'
    Assert-Row '^MATCH=0; LADDER_ONLY=0; APP_ONLY=1$'
    Assert-Row '^TYPE_CHECK=0; BASE_CHECK=0$'
    Assert-Row '^MENTION_CHECK=2; RANGE_CHECK=0$'
    Assert-Row '^APP_ONLY DM1\.3 .*unparsed=120;'
    Assert-Row '^  PLC mock.mnemonic:120 \[unknown @FUTURE_'

    Invoke-LadderFixture @('BMOV DM100 EM100 #3','FMOV $A WFE #3','@MOV.D #1 DM200','INC DM201','LD B0A','LD DM400.1','OUT MR2','LD DM405') @(
        'bus.ReadWord("DM99");','bus.ReadWord("DM100");','bus.ReadWord("DM102");','bus.ReadWord("DM103");',
        'bus.WriteWord("EM101",0);','bus.ReadWord("EM103");','bus.ReadWord("W100");','bus.ReadWord("W101");',
        'bus.WriteWord("DM201",1);','bus.ReadBit("B10");','bus.ReadBit("B000a");','bus.ReadWord("DM400");',
        'bus.ReadWord("MR2");','bus.ReadWord("DM405");','bus.ReadWord("EM200");','bus.WriteWord("DM102",1);')
    Assert-Row '^MATCH=2; LADDER_ONLY=1; APP_ONLY=6$'
    Assert-Row '^TYPE_CHECK=2; BASE_CHECK=2$'
    Assert-Row '^BASE_CHECK DM400 '
    Assert-Row '^BASE_CHECK DM400\.1 '
    Assert-Row '^MENTION_CHECK=0; RANGE_CHECK=4$'
    Assert-Row '^RANGE=3$'
    Assert-Row '^WRITE_BOTH=2 '
    Assert-Ladder (($rows -join [char]10) -cmatch '(?m)^WRITE_BOTH DM201 .*\n  PLC mock.mnemonic:3 .*from=DM200.*\| mock.mnemonic:4 .*both INC') 'both PLC writers'
    foreach($key in 'DM201','EM101'){Assert-Row "^WRITE_BOTH $key "}
    foreach($key in 'DM100','DM102','EM101','W100'){Assert-Row "^RANGE_CHECK $key "}
    foreach($key in 'DM99','DM103','EM103','W101','B10','EM200'){Assert-Row "^APP_ONLY $key .*unparsed=0;"}
    Assert-List @($rows -cmatch '^MATCH ' | ForEach-Object {($_ -split ' ')[1]}) @('BA','DM201')

    Invoke-LadderFixture @('MOV #3 DM100:Z1','FUTURE DM101','ODD WFF:Z3','MC EM20','DEVICE: EM30','CON EM40','LD=.Q EM50 #0','MOV "DM8" EM60') @(
        'bus.WriteWord("DM100",3);','bus.ReadWord("DM99");','bus.ReadWord("DM101");','bus.ReadWord("W00");','bus.ReadWord("EM100");','bus.ReadWord("EM20");')
    Assert-Row '^MATCH=0; LADDER_ONLY=1; APP_ONLY=1$'
    Assert-Row '^WRITE_BOTH=0 '
    Assert-Row '^HEADER=0; STRUCTURE=0$'
    Assert-Row '^PLC: .*unparsed=7;'
    Assert-Row '^MENTION_CHECK=2; RANGE_CHECK=0$'
    Assert-Row '^NO_DIRECT=3$'
    Assert-Row '^MENTION=8$'
    foreach($key in 'DM100','DM99','W0'){Assert-Row "^NO_DIRECT $key "}
    Assert-Row '^MENTION_CHECK DM101 also=NO_DIRECT '
    foreach($key in 'EM20','EM30','EM40','EM50','EM60'){Assert-Row "^MENTION $key "}
    Assert-Row '^LADDER_ONLY Z1 .*unparsed=7;'
    Assert-Row '^APP_ONLY EM100 .*unparsed=7;'
    Assert-Row '^INDEX DM100 mock.mnemonic:1 \[write MOV indexed=DM100:Z1 width=1word\]$'

    Invoke-LadderFixture @('SMOV "ABCDE" DM400','; DM90','// DM91',"' DM92",'(* LD B23','LD B25 *)','/* CAL+ DM1 DM2 DM3 */','FUTURE "$B0" $BEE $D0 $C0') @(
        'bus.WriteWord("DM402",0);','bus.ReadWord("DM403");','bus.ReadWord("DM90");','bus.ReadBit("B25");')
    Assert-Row '^MATCH=0; LADDER_ONLY=1; APP_ONLY=3$'
    Assert-Row '^MENTION=0$'
    Assert-Row '^PLC: .*unparsed=1;'
    Assert-Row '^WRITE_BOTH DM402 '
    Assert-Row '^RANGE_CHECK DM402 '
    Assert-Row '^APP_ONLY DM403 '

    Invoke-LadderFixture @('DMOV DM8 EM9','FMOV DM10 DM11 #0','BMOV DM12 EM12 #65536','LD DM13 DM14','CALL DM15','@NEW_OP DM16.2','CAL+.A DM17 #1 DM18') @(
        'bus.ReadWord("DM8");','bus.ReadWord("EM9");','bus.ReadBit("DM16.2");','bus.ReadWord("DM16");','bus.WriteWord("DM18",1);')
    Assert-Row '^MENTION=12$'
    Assert-Row '^PLC_REF=0$'
    Assert-Row '^PLC: .*unparsed=7;'
    Assert-Row '^MENTION_CHECK=4; RANGE_CHECK=0$'
    Assert-Row '^MATCH=0; LADDER_ONLY=0; APP_ONLY=1$'
    Assert-Row '^TYPE_CHECK=0; BASE_CHECK=0$'
    Assert-Row '^WRITE_BOTH=0 '
    Assert-Row '^MENTION EM9 mock.mnemonic:1 \[unknown DMOV\]$'
    Assert-Row '^APP_ONLY DM16 .*unparsed=7;'

    Invoke-LadderFixture @('BMOV.D ZF1 ZF140000 #65535','SMOV EM21 DM100','@FMOV #42 W10 CM1','FUTURE CM1','MOV #1 EM21') @(
        'bus.ReadWord("ZF131070");','bus.ReadWord("ZF131071");','bus.WriteWord("ZF271069",3);','bus.WriteWord("ZF271070",3);',
        'bus.WriteWord("DM1099",3);','bus.ReadWord("DM1100");','bus.WriteWord("W1A",4);','bus.ReadWord("CM1");','bus.WriteWord("EM21",1);')
    Assert-Row '^MATCH=2; LADDER_ONLY=1; APP_ONLY=3$'
    Assert-Row '^MENTION_CHECK=0; RANGE_CHECK=2$'
    Assert-Row '^NO_DIRECT=2$'
    Assert-Row '^NO_DIRECT DM1099 app=write-only-here '
    Assert-Row '^NO_DIRECT W1A app=write-only-here '
    Assert-Row '^APP_ONLY DM1100 '
    Assert-Row '^  PLC mock.mnemonic:2 .*start=DM100 distance=999$'
    Assert-Row '^  PLC mock.mnemonic:3 .*start=W10 distance=10$'
    Assert-Row '^WRITE_BOTH=2 '
    Assert-Row '^WRITE_BOTH ZF271069 '
    Assert-Row '^WRITE_BOTH EM21 '
    Assert-Row '^RANGE=3$'
    Assert-Row '^PLC_REF=4$'
    Assert-Row '^RANGE ZF140000 mock.mnemonic:1 \[write BMOV.D width=2word\*65535 end=ZF271069\]$'
    Assert-Row '^PLC_REF DM100 mock.mnemonic:2 \[write SMOV width=string max=DM1099\]$'
    Assert-Row '^RANGE W10 mock.mnemonic:3 \[write @FMOV width=1word\*\? max=W1000E\]$'

    # Same fixture run against 6ea9fa4 before rebuilding. One index used to yield INDEX_CHECK=3.
    Invoke-LadderFixture @('MOV #3 DM100:Z1') @('bus.ReadWord("DM5");','bus.WriteWord("DM100",7);','bus.ReadWord("DM65000");','bus.ReadWord("EM65000");')
    Assert-Row '^MATCH=0; LADDER_ONLY=1; APP_ONLY=1$'
    Assert-Row '^MENTION_CHECK=0; RANGE_CHECK=0$'
    Assert-Row '^NO_DIRECT=3$'
    Assert-Row '^NO_DIRECT DM100 app=write-only-here \| 直接の相手は読めた範囲で見つかりません。届く可能性のある行が 1 件あります$'
    Assert-Row '^NO_DIRECT DM5 app=read-only-here '
    Assert-Row '^NO_DIRECT DM65000 app=read-only-here '
    Assert-Row '^  PLC .*start=DM100 distance=0$'
    Assert-Row '^  PLC .*start=DM100 distance=95 \(先頭番地が対象より大きい\)$'
    Assert-Row '^  PLC .*start=DM100 distance=64900$'
    Assert-Row '^APP_ONLY EM65000 '
    Assert-Row '^CLASS_TOTAL_PLC=1; addresses=1; ok=YES;'
    Assert-Row '^CLASS_TOTAL_APP=4; addresses=4; ok=YES;'

    # Seven candidate lines, including two indexed operands on the same physical line.
    Invoke-LadderFixture @('MOV #1 DM103:Z1','SMOV EM7 DM94','FMOV #1 DM97 CM40',
        'MOV DM100:Z1 DM95:Z2','MOV DM102:Z2 DM106:Z1','MOV DM104:Z1 DM105:Z2',
        'MOV #1 DM350:Z1','MOV #1 EM100:Z1','BMOV DM90 EM300 #10') @('bus.ReadWord("DM100");')
    Assert-Row '^NO_DIRECT DM100 app=read-only-here .*行が 7 件あります$'
    Assert-Row '^MENTION_CHECK=0; RANGE_CHECK=0$'
    Assert-Row '^MATCH=0; LADDER_ONLY=5; APP_ONLY=0$'
    $near=foreach($row in ($rows -cmatch ' distance=')){
        if($row -cnotmatch '^  PLC mock\.mnemonic:(\d+) .* start=(\S+) distance=(\d+)(.*)$'){throw "bad distance $row"}
        "$($Matches[1]) $($Matches[2]) $($Matches[3])$($Matches[4])"
    }
    Assert-List @($near) @('4 DM100 0','3 DM97 3','2 DM94 6','5 DM102 2 (先頭番地が対象より大きい)','1 DM103 3 (先頭番地が対象より大きい)')

    # Six application keys exercise each precedence boundary. DM15 is both read and written.
    Invoke-LadderFixture @('MOV #1 DM10','LD DM10','LD DM10.1','LD DM11','LD DM11.1','LD DM12.1',
        'FUTURE DM10 DM11 DM12 DM13','FMOV #0 DM10 #5','MOV #2 DM1:Z1') @(
        'bus.ReadWord("DM10");','bus.ReadWord("DM11");','bus.ReadWord("DM12");',
        'bus.ReadWord("DM13");','bus.ReadWord("DM14");','bus.ReadWord("DM15");','bus.WriteWord("DM15",1);')
    Assert-Row '^MATCH DM10 also=TYPE_CHECK,BASE_CHECK,MENTION_CHECK,RANGE_CHECK,NO_DIRECT '
    Assert-Row '^TYPE_CHECK DM11 also=BASE_CHECK,MENTION_CHECK,RANGE_CHECK,NO_DIRECT '
    Assert-Row '^BASE_CHECK DM12 also=MENTION_CHECK,RANGE_CHECK,NO_DIRECT '
    Assert-Row '^MENTION_CHECK DM13 also=RANGE_CHECK,NO_DIRECT '
    Assert-Row '^RANGE_CHECK DM14 also=NO_DIRECT '
    Assert-Row '^NO_DIRECT DM15 \| .*行が 1 件あります$'
    Assert-Row '^MATCH=1; LADDER_ONLY=1; APP_ONLY=0$'
    Assert-Row '^TYPE_CHECK=1; BASE_CHECK=4$'
    Assert-Row '^MENTION_CHECK=1; RANGE_CHECK=1$'
    Assert-Row '^NO_DIRECT=1$'
    Assert-Row '^CLASS_TOTAL_PLC=6; addresses=6; ok=YES; MATCH=1; TYPE_CHECK=1; BASE_CHECK=3; MENTION_CHECK=0; RANGE_CHECK=0; NO_DIRECT=0; LADDER_ONLY=1; APP_ONLY=0$'
    Assert-Row '^CLASS_TOTAL_APP=6; addresses=6; ok=YES; MATCH=1; TYPE_CHECK=1; BASE_CHECK=1; MENTION_CHECK=1; RANGE_CHECK=1; NO_DIRECT=1; LADDER_ONLY=0; APP_ONLY=0$'

    # No implicit truncation of classifications above the legacy detail limits.
    $many=foreach($n in 1..220){'MOV #1 DM'+$n}
    $reads=foreach($n in 1..330){'bus.ReadWord("DM'+$n+'");'}
    Invoke-LadderFixture $many $reads
    Assert-Row '^MATCH=220; LADDER_ONLY=0; APP_ONLY=110$'
    Assert-Row '^CLASS_TOTAL_PLC=220; addresses=220; ok=YES;'
    Assert-Row '^CLASS_TOTAL_APP=330; addresses=330; ok=YES;'
    Invoke-LadderFixture @('MOV #1 DM1','MOV #2 DM999') @(
        'mgr.Add(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, "999");','bus.ReadWord("W20");')
    Assert-List @($rows -cmatch '^(APP_ONLY|LADDER_ONLY|MENTION_CHECK) ' | ForEach-Object {($_ -split ' ')[1]}) @('W20','DM999','DM1')
    Assert-Row '^MENTION_CHECK DM999 '
    Assert-Row '^CLASS_TOTAL_APP=1; addresses=1; ok=YES;'

    $indexed=foreach($n in 1..1000){'MOV #3 DM'+$n+':Z1'}
    $far=foreach($n in 63001..64000){'bus.ReadWord("DM'+$n+'");'}
    Invoke-LadderFixture $indexed $far
    Assert-Row '^INDEX=1000$'
    Assert-Row '^NO_DIRECT=1000$'
    Assert-Row '^MATCH=0; LADDER_ONLY=1; APP_ONLY=0$'
    Assert-Row '^NO_DIRECT DM64000 app=read-only-here .*行が 1000 件あります$'
    Assert-Ladder (@($rows -cmatch '^  PLC .* distance=').Count -eq 5000) 'five ranked lines per application address'
    "PASS V5 fixtures=$runs assertions=$checks instruction_cases=$($program.Count-2) opcodes=$($ops.Count) exact_refs=$($expectedRefs.Count) generated_unknown=120"
} finally {
    foreach($path in $plcFile,$appFile){
        if($owned.Contains((Split-Path -Parent $path)) -and (Test-Path -LiteralPath $path -PathType Leaf)){Remove-Item -LiteralPath $path}
    }
    for($i=$owned.Count-1;$i -ge 0;$i--){[IO.Directory]::Delete($owned[$i],$false)}
    if(Test-Path -LiteralPath $root){throw 'OWN_FIXTURE_REMAINS'}
    'OWN_FIXTURE_REMAINS=0'
}
if($IncludeV4){
    # Adapt the legacy harness in memory only. See V5_LADDER_NOTES.md for the registered-address change.
    $src=$PSScriptRoot
    $code=[IO.File]::ReadAllText((Join-Path $src 'TestProbeV4.ps1')).Replace('$PSScriptRoot','$src').Replace('PulsarProbeV4.exe','PulsarProbeV5.exe').Replace('0.4.1-probe','0.5.1-probe')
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
    & ([scriptblock]::Create($code.Replace($old,$new)))
}
