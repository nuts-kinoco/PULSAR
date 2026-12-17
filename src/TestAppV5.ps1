param([switch]$Regression)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$OutputEncoding=[Console]::OutputEncoding
$out=(Get-Item -LiteralPath (Join-Path $PSScriptRoot '..\out')).FullName
if((Get-Item -LiteralPath $out).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'OUT_LINK'}
$exe=Join-Path $out 'PulsarProbeV5.exe'
if((& $exe --version) -cne '0.5.1-probe'){throw 'version'}
if($Regression){
    # Both binaries see the very same files, before Invoke-Fixture removes them.
    $sourceRoot=$PSScriptRoot
    $probeDir=Join-Path $out ('test-baseline-'+[Guid]::NewGuid().ToString('N'))
    $baseSource=Join-Path $probeDir 'V4.cs'
    $baseExe=Join-Path $probeDir 'V4.exe'
    $comparison=@{Fixtures=0; References=0; Missing=0}
    function Get-RefCounts([string]$reportText){
        $counts=@{}
        foreach($row in ($reportText -split "\r?\n")){
            if($row -cmatch '^APP_REF (\S+) (.+:\d+) \[(read|write) (\w+)'){
                $key=$Matches[1,2,3,4] -join ' '
                $counts[$key]++
            }elseif($row.StartsWith('APP_REF ')){throw "unparsed comparison row $row"}
        }
        return $counts
    }
    function Compare-Baseline([string]$candidate,[string]$plcRoot,[string]$appRoot){
        $original=(& $baseExe --ladder $plcRoot --app $appRoot) -join "`n"
        if($LASTEXITCODE -or $original -notmatch '(?m)^APP: .*skipped=0; cap=NO'){throw 'V4 comparison failed'}
        $before=Get-RefCounts $original
        $after=Get-RefCounts $candidate
        $comparison.Fixtures++
        foreach($key in $before.Keys){
            $comparison.References+=$before[$key]
            if($before[$key] -gt $after[$key]){
                $comparison.Missing+=$before[$key]-$after[$key]
                throw "lost V4 APP_REF fixture $($comparison.Fixtures) $key"
            }
        }
    }
    [void](New-Item -ItemType Directory -Path $probeDir)
    try{
        $blob=& git -C $sourceRoot rev-parse '0de82af:src/PulsarProbeV4.cs'
        if($LASTEXITCODE -or $blob -notmatch '^[0-9a-f]{40}$'){throw 'V4 blob'}
        $read=[Diagnostics.ProcessStartInfo]::new('git.exe',"cat-file blob $blob")
        $read.WorkingDirectory=$sourceRoot
        $read.UseShellExecute=$false
        $read.CreateNoWindow=$true
        $read.RedirectStandardOutput=$true
        $fileStream=[IO.File]::Open($baseSource,'CreateNew','Write','None')
        try{
            $proc=[Diagnostics.Process]::Start($read)
            try{$proc.StandardOutput.BaseStream.CopyTo($fileStream);$proc.WaitForExit();if($proc.ExitCode){throw 'V4 source'}}
            finally{$proc.Dispose()}
        }finally{$fileStream.Dispose()}
        if((& git -C $sourceRoot hash-object --no-filters $baseSource) -ne $blob){throw 'V4 source mismatch'}
        & "$env:windir\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /langversion:5 "/out:$baseExe" $baseSource
        if($LASTEXITCODE -or (& $baseExe --version) -cne '0.4.1-probe'){throw 'V4 build'}
        $suite=[IO.File]::ReadAllText((Join-Path $sourceRoot 'TestProbeV4.ps1'))
        $suite=$suite.Replace('PulsarProbeV4.exe','PulsarProbeV5.exe').Replace('0.4.1-probe','0.5.1-probe')
        $hook='    foreach($path in $hashes.Keys){'
        $suite=$suite.Replace($hook,'    Compare-Baseline $script:report $lad $app'+"`n"+$hook)
        & ([scriptblock]::Create($suite.Replace('$PSScriptRoot','$sourceRoot')))
        if($comparison.Fixtures -ne 182 -or !$comparison.References -or $comparison.Missing){throw 'incomplete V4 comparison'}
        "V4_COMPARE fixtures=$($comparison.Fixtures) APP_REF=$($comparison.References) missing=$($comparison.Missing)"
    }finally{
        foreach($file in $baseExe,$baseSource){
            if([IO.File]::Exists($file)){Remove-Item -LiteralPath $file}
        }
        [IO.Directory]::Delete($probeDir,$false)
    }
}
$root=Join-Path $out ('test-app-'+[Guid]::NewGuid().ToString('N'))
$lad=Join-Path $root 'plc'
$app=Join-Path $root 'app'
$owned=[Collections.Generic.List[string]]::new()
$script:runs=0
$script:rows=0
$script:unknown=0
function Add-Input([string]$path,[string]$data) {
    $stream=[IO.File]::Open($path,'CreateNew','Write','None')
    $owned.Add($path)
    $writer=[IO.StreamWriter]::new($stream,[Text.UTF8Encoding]::new($true))
    try{$writer.Write($data)}finally{$writer.Dispose()}
}
function Test-Source([string]$lang,[string]$source,[string[]]$expected,[string]$aux='', [hashtable]$table=@{}, [string]$structure='') {
    $script:runs++
    $path=Join-Path $app "sample.$lang"
    $other=Join-Path $app "part.$lang"
    Add-Input $path $source
    if($aux){Add-Input $other $aux}
    $hash=(Get-FileHash -LiteralPath $path).Hash
    $report=@(& $exe --ladder $lad --app $app)
    if($LASTEXITCODE -or (Get-FileHash -LiteralPath $path).Hash -ne $hash){throw 'run or input changed'}
    $actual=@(foreach($line in $report){
        if($line -match '^(APP_REF|REGISTERED) (\S+) (\S+):(\d+) \[(read|write|registered) (.*)\]$'){
            $kind,$addr,$file,$number,$mode,$detail=$Matches[1,2,3,4,5,6]
            if(($kind -eq 'REGISTERED') -ne ($mode -eq 'registered')){throw $line}
            $count=if($detail -match ' count=(\d+)'){" x$($Matches[1])"}else{''}
            "$file $number $mode $addr$count"
            if($table.ContainsKey($addr)){
                $anchor=[regex]::Escape("table=sample.$lang`:$($table[$addr])")
                if($detail -notmatch "$anchor\b"){throw "missing row $addr $anchor $detail"}
            }
            if($addr -match '^DM(?:121[012]|61[01]|62[0-3])$' -and $detail -notmatch '\bconditional\b'){throw "missing conditional $line"}
            if($structure -and (($detail -match '\bconditional\b') -ne ($structure -ne 'bare'))){throw "trace $structure $line"}
            $script:rows++
        }elseif($line -match '^APP UNRESOLVED_(\w+) (\S+):(\d+)$'){
            "$($Matches[2]) $($Matches[3]) ?"
            $script:unknown++
        }
    })
    if($structure){$script:signature=($actual | ForEach-Object {$_ -replace '^\S+ \d+ ',''} | Sort-Object) -join '|'}
    $n=@($expected | Where-Object {$_ -like '* [?]'}).Count
    $r=$expected.Count-$n
    if(!($report -match '^MATCH=0;')){throw 'unexpected ladder match (registered or negative)'}
    if((($actual | Sort-Object) -join '|') -cne (($expected | Sort-Object) -join '|') -or
        !($report -match "^APP: .* refs=$r; .*unresolved=$n; .*skipped=0; cap=NO") -or
        ($report -notcontains 'UNRESOLVED_PATHS='+$n) -or ($report -notcontains 'PARTIAL=0')){
        $diff=Compare-Object @($expected) @($actual) | Select-Object -First 24 | Out-String
        throw "case $script:runs $lang $diff $($report -match '^(APP:|UNRESOLVED_|APP UNRESOLVED_|PARTIAL=)' | Select-Object -First 18)"
    }
    foreach($p in @($path,$other)){
        if($owned.Contains($p)){
            Remove-Item -LiteralPath $p
            [void]$owned.Remove($p)
        }
    }
}
# One logical step emits a line in each language. Expected tuples are built
# alongside the scenario, without parsing source text or consulting probe output.
function New-Scenario([string]$lang,[int]$base,[bool]$array,[string]$variant='') {
    $lines=[Collections.Generic.List[string]]::new()
    $want=[Collections.Generic.List[string]]::new()
    $origins=@{}
    $cs=$lang -eq 'cs'
    function Add-Step([string]$c,[string]$v,[string[]]$refs=@()){
        $line=if($cs){$c}else{$v}
        if(!$line){return}
        if($variant -eq 'layout'){
            $line=$line.Replace('plc.','plc  .  ').Replace('ReadWord(', "ReadWord( `n    ").Replace('WriteWord(',"WriteWord( `n    ")
        }
        $anchor=1+$lines.Count
        foreach($part in ($line -split "`n")){$lines.Add($part)}
        foreach($ref in $refs){$want.Add("sample.$lang $anchor $ref")}
    }
    Add-Step 'using System.Collections.Generic;' 'Imports System.Collections.Generic'
    Add-Step 'enum Bank { DM, EM, MR }' "Enum Bank`n DM`n EM`n MR`nEnd Enum"
    Add-Step 'class Route {' 'Class Route'
    Add-Step ' public string Tag;' ' Public Tag As String'
    Add-Step ' public bool Active;' ' Public Active As Boolean'
    Add-Step ' public Route() {}' " Public Sub New()`n End Sub"
    Add-Step ' public Route(string id, bool ok) {' ' Public Sub New(id As String, ok As Boolean)'
    Add-Step '   Tag = id;' '   Tag = id'
    Add-Step '   Active = ok;' '   Active = ok'
    Add-Step ' }' ' End Sub'
    Add-Step '}' 'End Class'
    Add-Step 'partial class Recorder {' 'Partial Class Recorder'
    Add-Step ' dynamic plc, channel, config;' ' Private plc, channel, config As Object'
    Add-Step " const int Start = $base;" " Private Const Start As Integer = $base"
    Add-Step ' static readonly string Prefix = "DM";' ' Private Shared ReadOnly Prefix As String = "DM"'
    Add-Step ' string live = "DM99999";' ' Private live As String = "DM99999"'
    $split=$lines.Count
    $wrapper=$lines.Count+1
    Add-Step ' private int Fetch(string label) => plc.ReadWord(label);' ' Private Function Fetch(label As String) As Integer'
    if(!$cs){$wrapper++; Add-Step '' '    Return plc.ReadWord(label)' ; Add-Step '' ' End Function'}
    foreach($zone in 1..6){
        $offset=100*$zone
        $origin=$base+$offset
        Add-Step " public void Station$zone() {" " Public Sub Station$zone()"
        Add-Step "   var first = Start + $offset;" "   Dim first As Integer = Start + $offset"
        Add-Step '   var sensor = Prefix + first;' '   Dim sensor = Prefix & first'
        Add-Step '   var reading = Fetch(sensor);' '   Dim reading = Fetch(sensor)'
        $want.Add("sample.$lang $wrapper read DM$origin")
        if($array){
            Add-Step '   for (var step=2; step>=0; --step) {' '   For stepIndex As Integer = 2 To 0 Step -1'
            Add-Step '     var i = 2 * step;' '     Dim i = 2 * stepIndex'
        }else{
            Add-Step '   for (int i=0; i<6; i+=2) {' '   For i As Integer = 0 To 5 Step 2'
        }
        Add-Step '     plc.ReadWord($"DM{first + i + 1}");' '     plc.ReadWord($"DM{first + i + 1}")' @("read DM$($origin+1)","read DM$($origin+3)","read DM$($origin+5)")
        Add-Step '     plc.WriteWord(Bank.EM, first + i*2, reading);' '     plc.WriteWord(Bank.EM, first + i*2, reading)' @("write EM$origin","write EM$($origin+4)","write EM$($origin+8)")
        Add-Step '   }' '   Next'
        if($array){
            Add-Step '   Route[] routes = new Route[] {' '   Dim routes = New Route() {'
        }else{
            Add-Step '   var routes = new List<Route> {' '   Dim routes As New List(Of Route) From {'
        }
        $firstRow=1+$lines.Count
        if($variant -eq 'split'){$firstRow+=2-$split}
        $origins["DM$($origin+10)"]=$firstRow
        $origins["DM$($origin+11)"]=$firstRow+1
        $origins["EM$($origin+12)"]=$firstRow+2
        Add-Step ('     new Route("DM'+($origin+10)+'", true),') ('     New Route("DM'+($origin+10)+'", True),')
        Add-Step ('     new Route("DM'+($origin+11)+'", false),') ('     New Route("DM'+($origin+11)+'", False),')
        Add-Step ('     new Route { Tag = "EM'+($origin+12)+'", Active = true }') ('     New Route With {.Tag = "EM'+($origin+12)+'", .Active = True}')
        Add-Step '   };' '   }'
        if($array){
            Add-Step '   for(int idx = 0; idx < routes.Length; ++idx) {' '   For idx As Integer = 0 To routes.Length - 1'
            Add-Step '     var row = routes[idx];' '     Dim row = routes(idx)'
        }else{
            Add-Step '   foreach(var row in routes) {' '   For Each row As Route In routes'
        }
        Add-Step '     if (row.Active) {' '     If row.Active Then'
        Add-Step '       plc.ReadWord(row.Tag);' '       plc.ReadWord(row.Tag)' @("read DM$($origin+10)","read EM$($origin+12)")
        Add-Step '     } else {' '     Else'
        Add-Step '       channel.Remember(row.Tag);' '       channel.Remember(row.Tag)' "registered DM$($origin+11)"
        Add-Step '     }' '     End If'
        Add-Step '   }' '   Next'
        Add-Step '   switch (first) {' '   Select Case first'
        Add-Step "     case $origin`:" "     Case $origin"
        Add-Step '       channel.Send($"RDS DM{first+20}.U 4\r");' '       channel.Send($"RDS DM{first+20}.U 4" & vbCr)' "read DM$($origin+20) x4"
        Add-Step '       break;' ''
        Add-Step '     default:' '     Case Else'
        Add-Step '       plc.WriteWord("DM99991", 0);' '       plc.WriteWord("DM99991", 0)'
        Add-Step '       break;' ''
        Add-Step '   }' '   End Select'
        Add-Step ('   channel.Send(@"ST MR'+$zone+'");') ('   channel.Send("ST MR'+$zone+'")') "write MR$zone x1"
        Add-Step ('   channel.Send("""RS MR'+$zone+'""");') ('   channel.Send("RS MR'+$zone+'")') "write MR$zone x1"
        Add-Step '   channel.Send($"WRS EM{first+22} 2 1 0");' '   channel.Send($"WRS EM{first+22} 2 1 0")' "write EM$($origin+22) x2"
        Add-Step '   channel.Index(Bank.DM, first+30);' '   channel.Index(Bank.DM, first+30)' "registered DM$($origin+30)"
        Add-Step '   plc.ReadWord(config.Address);' '   plc.ReadWord(config.Address)' '?'
        Add-Step '   plc.ReadWord(live);' '   plc.ReadWord(live)' '?'
        Add-Step ' }' ' End Sub'
    }
    Add-Step '}' 'End Class'
    $body=$lines -join "`n"
    if($lines.Count -lt 200){throw "short scenario $($lines.Count)"}
    $aux=''
    if($variant -eq 'rename'){
        $body=$body.Replace('Recorder','Sampler').Replace('Fetch','Acquire').Replace('row','recording').Replace('routes','plan').Replace('first','origin').Replace('Bank','Region').Replace('Prefix','Stem').Replace('Start','Seed')
    }elseif($variant -eq 'split'){
        $aux=($lines.GetRange(0,$split) -join "`n")+"`n"+$lines[$lines.Count-1]
        $header=if($cs){'partial class Recorder {'}else{'Partial Class Recorder'}
        $body=$lines[0]+"`n"+$header+"`n"+($lines.GetRange($split,$lines.Count-$split) -join "`n")
        $want=@($want | ForEach-Object {$cols=$_ -split ' ';$cols[1]=2-$split+[int]$cols[1];$cols -join ' '})
    }
    Test-Source $lang $body $want $aux $origins
    "PASS $lang lines=$($lines.Count) array=$array $variant tuples=$($want.Count)"
}

function Test-Edges([string]$lang) {
    $cs=@'
class Monitor {
    enum Family { DM, EM }
    static readonly string[] tags = { "DM0101", "DM102", "MR5" };
    static readonly int lower = 110;
    int Poll(string z) => pipe.ReadWord(z);
    int Next(int n) => Poll($"DM{n+1}");
    void Run(int value) {
        for(int j=0;j<tags.Length;j++)
            pipe.ReadWord(tags[j]);
        for(int j=3;j>0;j--)
            pipe.WriteWord("EM"+(lower+j),value);
        if(false) pipe.ReadWord("DM9000");
        else pipe.ReadWord(
             @"DM114");
        Next(120);
        pipe.Commission(1,"DM130");
        pipe.Reserve(Family.EM, 131);
        pipe.Send("RD DM132\r");
        pipe.Send("WR DM133 " + value);
        pipe.Send("STS MR2 4");
        pipe.Send("RSS MR6 3");
        pipe.Send("FETCH DM134");
        pipe.WriteWord("DM135",value);
        string raw = """
            DM136
            """;
        pipe.ReadWord(raw);
        pipe.Send(System.Text.Encoding.ASCII.GetBytes("RDS DM137 3\r"));
        pipe.Send($"WR EM140 {value}\r");
        pipe.Collect(config.Address);
        pipe.Sample("DM141");
        pipe.ReadWord("DM142"); pipe.ReadWord("DM143");
    }
}
'@
    $vb=@'
Class Monitor
    Enum Family
        DM
        EM
    End Enum
    Private Shared ReadOnly tags As String() = {"DM0101", "DM102", "MR5"}
    Private Shared ReadOnly lower As Integer = 110
    Private Function Poll(z As String) As Integer
        Return pipe.ReadWord(z)
    End Function
    Private Function NextTag(n As Integer) As Integer
        Return Poll($"DM{n+1}")
    End Function
    Sub Run(value As Integer)
        For Each item In tags
            pipe.ReadWord(item)
        Next
        For j As Integer = 3 To 1 Step -1
            pipe.WriteWord("EM" & (lower+j),value)
        Next
        If False Then
            pipe.ReadWord("DM9000")
        Else
            pipe.ReadWord(
                "DM114")
        End If
        NextTag(120)
        pipe.Commission(1,"DM130")
        pipe.Reserve(Family.EM, 131)
        pipe.Send("RD DM132" & vbCr)
        pipe.Send("WR DM133 " & value)
        pipe.Send("STS MR2 4")
        pipe.Send("RSS MR6 3")
        pipe.Send("FETCH DM134")
        pipe.WriteWord("DM135",value)
        Dim raw = "DM136"
        pipe.ReadWord(raw)
        pipe.Send(System.Text.Encoding.ASCII.GetBytes("RDS DM137 3" & vbCr))
        pipe.Send($"WR EM140 {value}" & vbCr)
        pipe.Collect(config.Address)
        pipe.Sample("DM141")
        pipe.ReadWord("DM142") : pipe.ReadWord("DM143")
    End Sub
End Class
'@
    $expected=@(
        '9 16 read DM101','9 16 read DM102','9 16 read MR5',
        '11 19 write EM113','11 19 write EM112','11 19 write EM111',
        '13 24 read DM114','5 9 read DM121','16 28 registered DM130','17 29 registered EM131',
        '18 30 read DM132 x1','19 31 write DM133 x1','20 32 write MR2 x4','21 33 write MR6 x3',
        '22 34 registered DM134','23 35 write DM135','27 37 read DM136','28 38 read DM137 x3',
        '29 39 write EM140 x1','30 40 ?','31 41 registered DM141','32 42 read DM142','32 42 read DM143'
    )
    $ix=if($lang -eq 'cs'){0}else{1}
    $tuples=foreach($row in $expected){
        $fields=$row.Split(' ',3)
        "sample.$lang $($fields[$ix]) $($fields[2])"
    }
    Test-Source $lang @($cs,$vb)[$ix] $tuples
}
function Test-DependentGuard([string]$lang){
    $cs=$lang -eq 'cs'
    $lines=[Collections.Generic.List[string]]::new()
    $want=[Collections.Generic.List[string]]::new()
    function Add-Line([string]$c,[string]$v,[string]$expected=''){
        $text=if($cs){$c}else{$v}
        if(!$text){return}
        $lines.Add($text)
        if($expected){$want.Add("sample.$lang $($lines.Count) $expected")}
    }
    Add-Line 'class Filter {' 'Class Filter'
    Add-Line 'bool ready;' 'Private ready As Boolean'
    Add-Line 'void Forward(int k) {' 'Private Sub Forward(k As Integer)'
    Add-Line ' if (Allow(k)) {' ' If Allow(k) Then'
    Add-Line '  bus.ReadWord($"DM{200+k}");' '  bus.ReadWord($"DM{200+k}")' '?'
    Add-Line ' }' ' End If'
    Add-Line '}' 'End Sub'
    Add-Line 'void OnSignal(object s, EventArgs e) {' 'Private Sub OnSignal(s As Object, e As EventArgs)'
    Add-Line ' bus.ReadWord("DM611");' ' bus.ReadWord("DM611")' 'read DM611'
    Add-Line '}' 'End Sub'
    Add-Line 'void Fixed() {' 'Private Sub Fixed()'
    Add-Line ' bus.ReadWord("DM610");' ' bus.ReadWord("DM610")' 'read DM610'
    Add-Line '}' 'End Sub'
    Add-Line 'void Run() {' 'Sub Run()'
    Add-Line ' Changed += OnSignal;' ' AddHandler Changed, AddressOf OnSignal'
    Add-Line ' if(ready) Fixed();' ' If ready Then Fixed()'
    Add-Line ' for(int i=0;i<4;i++) {' ' For i As Integer = 0 To 3'
    Add-Line '  Forward(i);' '  Forward(i)'
    Add-Line '  var gate=ready;' '  Dim gate=ready'
    Add-Line '  gate=Check();' '  gate=Check()'
    Add-Line '  if(gate) {' '  If gate Then'
    Add-Line '   bus.ReadWord($"DM{620+i}");' '   bus.ReadWord($"DM{620+i}")' 'read DM620'
    foreach($id in 621..623){$want.Add("sample.$lang $($lines.Count) read DM$id")}
    Add-Line '  }' '  End If'
    Add-Line '  var ok=Allow(i);' '  Dim ok=Allow(i)'
    Add-Line '  if (ok) {' '  If ok Then'
    Add-Line '   bus.ReadWord($"DM{300+i}");' '   bus.ReadWord($"DM{300+i}")' '?'
    Add-Line '  }' '  End If'
    Add-Line '  if (ready && i>0) {' '  If ready AndAlso i>0 Then'
    Add-Line '   bus.ReadWord($"DM{400+i}");' '   bus.ReadWord($"DM{400+i}")' '?'
    Add-Line '  }' '  End If'
    Add-Line '  result = Allow(i) ? bus.ReadWord($"DM{500+i}") : 0;' '  result = If(Allow(i), bus.ReadWord($"DM{500+i}"), 0)' '?'
    Add-Line '  if (i==2) {' '  If i=2 Then'
    Add-Line '   bus.ReadWord($"DM{600+i}");' '   bus.ReadWord($"DM{600+i}")' 'read DM602'
    Add-Line '  }' '  End If'
    Add-Line ' }' ' Next'
    Add-Line ' var list=new Entry[]{new Entry{Tag="DM700"},new Entry{Tag="DM701"}};' ' Dim list=New Entry() {New Entry With {.Tag="DM700"},New Entry With {.Tag="DM701"}}'
    Add-Line ' foreach(var row in list) {' ' For Each row In list'
    Add-Line '  if(Keep(row)) {' '  If Keep(row) Then'
    Add-Line '   bus.ReadWord(row.Tag);' '   bus.ReadWord(row.Tag)' '?'
    Add-Line '  }' '  End If'
    Add-Line '  switch(Lookup(row)) {' '  Select Case Lookup(row)'
    Add-Line '   case 1:' '   Case 1'
    Add-Line '    bus.WriteWord(row.Tag,0);' '    bus.WriteWord(row.Tag,0)' '?'
    Add-Line '    break;' ''
    Add-Line '  }' '  End Select'
    Add-Line ' }' ' Next'
    Add-Line ' string address;' ' Dim address As String'
    Add-Line ' if (ready) {' ' If ready Then'
    Add-Line '  address="DM801";' '  address="DM801"'
    Add-Line ' } else {' ' Else'
    Add-Line '  address="DM802";' '  address="DM802"'
    Add-Line ' }' ' End If'
    Add-Line ' bus.ReadWord(address);' ' bus.ReadWord(address)' '?'
    Add-Line ' bus.ReadWord(ready?"DM803":"DM804");' ' bus.ReadWord(If(ready,"DM803","DM804"))' '?'
    Add-Line ' if(false && Check()) bus.ReadWord("DM808");' ' If False AndAlso Check() Then bus.ReadWord("DM808")'
    Add-Line ' if(false) bus.ReadWord("DM805");' ' If False Then bus.ReadWord("DM805")'
    Add-Line ' result=false?bus.ReadWord("DM806"):0;' ' result=If(False,bus.ReadWord("DM806"),0)'
    Add-Line ' if(true) {} else bus.ReadWord("DM807");' ' If True Then result=0 Else bus.ReadWord("DM807")'
    Add-Line '}' 'End Sub'
    Add-Line '}' 'End Class'
    Test-Source $lang ($lines -join "`n") $want
    "PASS guard controls $lang unresolved=8 static=1 conditional=6 false_refs=0"
}
function Test-ConditionalMatrix([string]$lang){
    $cs=$lang -eq 'cs'
    # % marks one complete expression, never part of an address argument.
    $cases=[ordered]@{}
    function Envelope([string]$name,[string]$c,[string]$v){
        $cases[$name]=if($cs){$c}else{$v.Replace('|',"`n")}
    }
    Envelope bare '%;' '%'
    Envelope field 'if (ready) { %; }' 'If ready Then|%|End If'
    Envelope inline 'if (mode == "1") %;' 'If mode = "1" Then %'
    Envelope elseif 'if (ready) {} else if (Check()) { %; }' 'If ready Then|ElseIf Check() Then|%|End If'
    Envelope alternate 'if (ready) {} else { %; }' 'If ready Then|Else|%|End If'
    Envelope select 'switch (mode) {case "1": %; break;}' 'Select Case mode|Case "1"|%|End Select'
    Envelope default 'switch (mode) {case "1": break; default: %; break;}' 'Select Case mode|Case "1"|Case Else|%|End Select'
    Envelope combined 'if (ready && Check()) { %; }' 'If ready AndAlso Check() Then|%|End If'
    Envelope shortCircuit 'if (ready && %) {}' 'If ready AndAlso % Then|End If'
    Envelope predicate 'if (Check()) { %; }' 'If Check() Then|%|End If'
    Envelope reassigned 'if (gate) { %; }' 'If gate Then|%|End If'
    Envelope ternary 'result = ready ? % : 0;' 'result = If(ready, %, 0)'
    Envelope ternaryElse 'result = ready ? 0 : %;' 'result = If(ready, 0, %)'
    Envelope optional '%;' '%'
    Envelope fallback 'result = prior ?? %;' 'result = If(prior, %)'
    Envelope try 'try { %; } catch {}' 'Try|%|Catch|End Try'
    Envelope catch 'try {} catch { %; }' 'Try|Catch|%|End Try'
    Envelope finally 'try {} finally { %; }' 'Try|Finally|%|End Try'
    Envelope using 'using (Open()) { %; }' 'Using stream = Open()|%|End Using'
    Envelope lock 'lock (gateLock) { %; }' 'SyncLock gateLock|%|End SyncLock'
    Envelope while 'while (ready) { %; }' 'While ready|%|End While'
    Envelope do 'do { %; } while (ready);' 'Do|%|Loop While ready'
    Envelope lambda 'action = () => %;' 'action = Sub() %'
    Envelope blockLambda 'action = () => { %; };' 'action = Sub()|%|End Sub'
    Envelope event 'Changed += (s,e) => { %; };' 'AddHandler Changed, Sub(s,e) %'
    Envelope nested 'if (ready) { switch(mode) {case "on": %; break;} }' 'If ready Then|Select Case mode|Case "on"|%|End Select|End If'
    Envelope nestedElse 'if (Check()) { if (ready) {} else { %; } }' 'If Check() Then|If ready Then|Else|%|End If|End If'
    Envelope outerLoop 'if (ready) { %; }' 'If ready Then|%|End If'
    $baseline=''
    foreach($key in $cases.Keys){
        $lines=[Collections.Generic.List[string]]::new()
        $want=[Collections.Generic.List[string]]::new()
        function Put([string]$c,[string]$v){
            $fragment=if($cs){$c}else{$v.Replace('|',"`n")}
            foreach($line in ($fragment -split "`n")){$lines.Add($line)}
        }
        function Place([string]$expression,[string[]]$refs,[bool]$loop=$false){
            if($key -eq 'optional'){
                if($expression.Contains('.')){$expression=$expression -replace '^(\w+)\.','$1?.'}
                else{$expression=$(if($cs){'this?.'}else{'Me?.'})+$expression}
            }
            $template=$cases[$key]
            if($loop){
                $forStart=if($cs){'for(int i = 0; i < 3; i++) {'}else{'For i As Integer = 0 To 2'}
                $forEnd=if($cs){'}'}else{'Next'}
                if($key -eq 'outerLoop'){
                    $template=$template.Replace('%',"$forStart`n%"+$(if($cs){';'}else{''})+"`n$forEnd")
                }else{$template="$forStart`n$template`n$forEnd"}
            }
            $pos=$lines.Count+($template.Substring(0,$template.IndexOf('%')) -split "`n").Count
            foreach($ref in $refs){$want.Add("sample.$lang $pos $ref")}
            foreach($line in ($template.Replace('%',$expression) -split "`n")){$lines.Add($line)}
        }
        Put 'class Control {' 'Class Control'
        Put 'bool ready;' 'Private ready As Boolean'
        Put 'string mode;' 'Private mode As String'
        Put 'const string FixedTag = "DM501";' 'Private Const FixedTag As String = "DM501"'
        Put 'int Fetch(string tag) {' 'Private Function Fetch(tag As String) As Integer'
        $want.Add("sample.$lang $($lines.Count+1) read DM503")
        Put 'return bus.ReadWord(tag);' 'Return bus.ReadWord(tag)'
        Put '}' 'End Function'
        Put 'void Inner(string tag) {' 'Private Sub Inner(tag As String)'
        Put 'var gate=ready; gate=Check();' 'Dim gate=ready|gate=Check()'
        Place 'bus.ReadWord(tag)' 'read DM509'
        Put '}' 'End Sub'
        Put 'void Run() {' 'Sub Run()'
        Put 'var gate=ready; gate=Check();' 'Dim gate=ready|gate=Check()'
        Put 'Inner("DM509");' 'Inner("DM509")'
        Place 'bus.WriteWord("DM500", 1)' 'write DM500'
        Place 'bus.ReadWord(FixedTag)' 'read DM501'
        Place 'bus.ReadDevice(Area.DM, 502)' 'read DM502'
        Place 'Fetch("DM503")' @()
        $expr=if($cs){'bus.ReadWord("DM" + (504+i))'}else{'bus.ReadWord("DM" & (504+i))'}
        Place $expr @('read DM504','read DM505','read DM506') $true
        Place 'wire.Send("RDS DM507 3")' 'read DM507 x3'
        Place 'bank.Remember("DM508")' 'registered DM508'
        Put '}' 'End Sub'
        Put '}' 'End Class'
        try{Test-Source $lang ($lines -join "`n") $want '' @{} $key}
        catch{throw "matrix $lang $key $($_.Exception.Message)"}
        if($key -eq 'bare'){$baseline=$script:signature}
        elseif($baseline -cne $script:signature){throw "changed output $lang $key"}
    }
    "PASS matrix $lang structures=$($cases.Count-1) forms=7 + inner wrapper"
}
function Test-Controls([string]$lang){
    $cs=$lang -eq 'cs'
    $lines=[Collections.Generic.List[string]]::new()
    $want=[Collections.Generic.List[string]]::new()
    function Emit([string]$a,[string]$b,[string[]]$refs=@()){
        $code=if($cs){$a}else{$b}
        if(!$code){return}
        $line=$lines.Count+1
        foreach($ref in $refs){$want.Add("sample.$lang $line $ref")}
        foreach($s in ($code -split "`n")){$lines.Add($s)}
    }
    Emit 'class Other {' 'Class Other'
    Emit ' string open = "DM1100";' ' Private open As String = "DM1100"'
    Emit ' void Touch(ref string x) { x = config.Value; }' " Sub Touch(ByRef x As String)`n x = config.Value`n End Sub"
    Emit ' void Replace(out string x) { x = config.Value; }' " Sub Replace(ByRef x As String)`n x = config.Value`n End Sub"
    Emit ' void ReadWord(string msg) { Log.Info(msg); }' " Sub ReadWord(msg As String)`n Log.Info(msg)`n End Sub"
    Emit ' void WriteWord(string msg) { db.ExecuteQuery(msg); }' " Sub WriteWord(msg As String)`n db.ExecuteQuery(msg)`n End Sub"
    Emit ' void ReadBit(string msg) { screen.Show(msg); }' " Sub ReadBit(msg As String)`n screen.Show(msg)`n End Sub"
    foreach($j in 1..3){
        Emit " void Apply$j(string token) {" " Sub Apply$j(token As String)"
        Emit '    plc.ReadWord(token);' '    plc.ReadWord(token)' '?'
        Emit ' }' ' End Sub'
    }
    Emit ' void Run(bool flag, string input) {' ' Sub Run(flag As Boolean, input As String)'
    Emit ' WriteWord("DM1101");' ' WriteWord("DM1101")'
    Emit ' ReadBit("DM1102");' ' ReadBit("DM1102")'
    Emit ' Apply1(config.Address);' ' Apply1(config.Address)'
    Emit ' Apply2(open);' ' Apply2(open)'
    Emit ' Apply3(flag ? "DM1103" : "DM1104");' ' Apply3(If(flag, "DM1103", "DM1104"))'
    Emit ' // plc.ReadWord("DM1111");' " ' plc.ReadWord(`"DM1111`")"
    Emit ' /* plc.WriteWord("DM1112",1); */' " REM plc.WriteWord(`"DM1112`",1)"
    Emit ' string note = """plc.ReadWord("DM1113")""";' ' Dim note = "plc.ReadWord(""DM1113"")"'
    Emit ' Log.Info("DM1121");' ' Log.Info("DM1121")'
    Emit ' Console.WriteLine("RD DM1122");' ' Console.WriteLine("RD DM1122")'
    Emit ' Debug.Write("DM1123");' ' Debug.Write("DM1123")'
    Emit ' db.ReadWord("DM1124");' ' db.ReadWord("DM1124")'
    Emit ' File.Write("DM1125",1);' ' File.Write("DM1125",1)'
    Emit ' screen.ReadBit("DM1126");' ' screen.ReadBit("DM1126")'
    Emit ' MessageBox.Show("DM1127");' ' MessageBox.Show("DM1127")'
    Emit ' ReadWord("DM1128");' ' ReadWord("DM1128")'
    Emit ' var a = "DM1131";' ' Dim a = "DM1131"'
    Emit ' plc.ReadWord(a);' ' plc.ReadWord(a)' '?'
    Emit ' a = config.Next;' ' a = config.Next'
    Emit ' var b = "DM1132";' ' Dim b = "DM1132"'
    Emit ' if(flag) b = "DM1133";' ' If flag Then b = "DM1133"'
    Emit ' plc.ReadWord(b);' ' plc.ReadWord(b)' '?'
    Emit ' var c = flag ? "DM1134" : "DM1135";' ' Dim c = If(flag, "DM1134", "DM1135")'
    Emit ' plc.WriteWord(c,1);' ' plc.WriteWord(c,1)' '?'
    Emit ' plc.ReadWord(open);' ' plc.ReadWord(open)' '?'
    Emit ' plc.ReadWord(input);' ' plc.ReadWord(input)' '?'
    Emit ' plc.ReadWord(config.Address);' ' plc.ReadWord(config.Address)' '?'
    Emit ' plc.ReadWord($"DM{input}");' ' plc.ReadWord($"DM{input}")' '?'
    Emit ' plc.ReadWord("DM" + config.N);' ' plc.ReadWord("DM" & config.N)' '?'
    Emit ' plc.ReadWord("DM" + (2147483647 + 2));' ' plc.ReadWord("DM" & (2147483647 + 2))' '?'
    foreach($i in 1..3){
        Emit " var t$i = `"DM114$i`";" " Dim t$i = `"DM114$i`""
        if($i -eq 2){Emit " Replace(out t$i);" " Replace(t$i)"}
        else{Emit " Touch(ref t$i);" " Touch(t$i)"}
        Emit " plc.ReadWord(t$i);" " plc.ReadWord(t$i)" '?'
    }
    Emit ' var list = new string[] {"DM1150","DM1151"};' ' Dim list = New String() {"DM1150","DM1151"}'
    foreach($op in 'break','continue','return'){
        Emit ' foreach(var cell in list) {' ' For Each cell In list'
        $vbop=@{break='Exit For';continue='Continue For';return='Return'}[$op]
        Emit "   if(flag) $op;" "   If flag Then $vbop"
        Emit '   plc.ReadWord(cell);' '   plc.ReadWord(cell)' '?'
        Emit ' }' ' Next'
    }
    Emit ' foreach(var cell in list.Take(1)) plc.ReadWord(cell);' " For Each cell In list.Take(1)"
    if(!$cs){Emit '' '   plc.ReadWord(cell)' '?'; Emit '' ' Next'}else{$want.Add("sample.cs $($lines.Count) ?")}
    Emit ' var altered = new List<string>{"DM1160"};' ' Dim altered As New List(Of String) From {"DM1160"}'
    Emit ' altered.Clear();' ' altered.Clear()'
    Emit ' foreach(var r in altered) {' ' For Each r In altered'
    Emit '   plc.ReadWord(r);' '   plc.ReadWord(r)' '?'
    Emit ' }' ' Next'
    Emit ' for(int k=0;k<300;k++) {' ' For k As Integer = 0 To 299'
    Emit '   plc.ReadWord($"DM{k}");' '   plc.ReadWord($"DM{k}")' '?'
    Emit ' }' ' Next'
    Emit ' for(int k=0;k<3;k+=0) {' ' For k As Integer = 0 To 2 Step 0'
    Emit '   plc.ReadWord($"EM{k}");' '   plc.ReadWord($"EM{k}")' '?'
    Emit ' }' ' Next'
    Emit ' for(int k=0;k<config.Limit;k++) {' ' For k As Integer = 0 To config.Limit'
    Emit '   plc.ReadWord($"MR{k}");' '   plc.ReadWord($"MR{k}")' '?'
    Emit ' }' ' Next'
    foreach($cmd in 'ST DM1181','RDS DM1182 0','WRS DM1183 2 4','RD DM1184.Z','WR DM1185','RS MR1186 1'){
        Emit " channel.Send(`"$cmd`");" " channel.Send(`"$cmd`")" '?'
    }
    Emit ' channel.Send($"RD {input}");' ' channel.Send($"RD {input}")' '?'
    Emit ' channel.Send($"RDS DM1190 {input}");' ' channel.Send($"RDS DM1190 {input}")' '?'
    Emit ' channel.Send(config.Command);' ' channel.Send(config.Command)' '?'
    Emit ' var copy = new List<string>{"DM1200"};' ' Dim copy As New List(Of String) From {"DM1200"}'
    Emit ' var aliasRows = copy;' ' Dim aliasRows = copy'
    Emit ' aliasRows.RemoveAt(0);' ' aliasRows.RemoveAt(0)'
    Emit ' foreach(var r in copy) {' ' For Each r In copy'
    Emit '   plc.ReadWord(r);' '   plc.ReadWord(r)' '?'
    Emit ' }' ' Next'
    Emit ' var slots = new string[] {"DM1201"};' ' Dim slots = New String() {"DM1201"}'
    Emit ' slots[0] = config.Address;' ' slots(0) = config.Address'
    Emit ' foreach(var r in slots) {' ' For Each r In slots'
    Emit '   plc.ReadWord(r);' '   plc.ReadWord(r)' '?'
    Emit ' }' ' Next'
    Emit ' if (flag) {' ' If flag Then'
    Emit '   plc.ReadWord("DM1210");' '   plc.ReadWord("DM1210")' 'read DM1210'
    Emit ' } else {' ' Else'
    Emit '   plc.ReadWord("DM1211");' '   plc.ReadWord("DM1211")' 'read DM1211'
    Emit ' }' ' End If'
    Emit ' switch(config.Key) {' ' Select Case config.Key'
    Emit '   case 1:' ' Case 1'
    Emit '     plc.ReadWord("DM1212");' '   plc.ReadWord("DM1212")' 'read DM1212'
    Emit '     break;' ''
    Emit ' }' ' End Select'
    Emit ' plc.ReadDevice(Area.DM, config.Number);' ' plc.ReadDevice(Area.DM, config.Number)' '?'
    Emit ' plc.ReadDevice(Area.DM, Area.EM);' ' plc.ReadDevice(Area.DM, Area.EM)' '?'
    Emit ' plc.ReadDevice(Colors.Red, 42);' ' plc.ReadDevice(Colors.Red, 42)' '?'
    Emit ' plc.ReadWord(@"DM1 x");' ' plc.ReadWord("DM1 x")' '?'
    Emit ' plc.ReadWord("""DM23x""");' ' plc.ReadWord("DM23x")' '?'
    Emit ' plc.ReadWord($"DM{config.Address}42");' ' plc.ReadWord($"DM{config.Address}42")' '?'
    Emit ' }' ' End Sub'
    Emit '}' 'End Class'
    Test-Source $lang ($lines -join "`n") $want
    "PASS $lang controls=$($want.Count-3) unresolved, 3 fixed conditional references"
}
try {
    foreach($dir in $root,$lad,$app){[void](New-Item -ItemType Directory -Path $dir);$owned.Add($dir)}
    Add-Input (Join-Path $lad 'synthetic.mnemonic') "MOV K1 DM99999`nMOV K1 DM130`nMOV K1 EM131`nMOV K1 DM141"
    foreach($language in 'cs','vb'){
        Test-DependentGuard $language
        Test-ConditionalMatrix $language
        Test-Edges $language
        Test-Controls $language
        New-Scenario $language 12000 $false
        New-Scenario $language 23000 $true
        foreach($change in 'rename','layout','split'){New-Scenario $language 12000 $false $change}
    }
    "PASS fixtures=$script:runs refs=$script:rows unresolved=$script:unknown"
}finally{
    for($i=$owned.Count-1;$i -ge 0;$i--){
        $item=$owned[$i]
        if($item -notin @($root,$lad,$app) -and (Split-Path -Parent $item) -notin @($lad,$app)){throw 'UNSAFE_PATH'}
        if([IO.File]::Exists($item)){Remove-Item -LiteralPath $item}
        elseif([IO.Directory]::Exists($item)){[IO.Directory]::Delete($item,$false)}
    }
    if(Test-Path -LiteralPath $root){throw 'OWN_FIXTURE_REMAINS'}
    'OWN_FIXTURE_REMAINS=0'
}
