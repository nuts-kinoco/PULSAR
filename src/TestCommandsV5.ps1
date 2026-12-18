$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$exe=Join-Path $PSScriptRoot '..\out\PulsarProbeV5.exe'
if((& $exe --version) -cne '0.5.3-probe'){throw 'version'}
$root=Join-Path ([IO.Path]::GetTempPath()) ('test-commands-'+[Guid]::NewGuid().ToString('N'))
$lad=Join-Path $root 'ladder'
$app=Join-Path $root 'app'
$owned=[Collections.Generic.List[string]]::new()
$runs=$checks=$references=$unknown=0
function Assert-Result([bool]$ok,[string]$why){
    if(!$ok){throw "$lang case $script:runs $why"}
    $script:checks++
}
function Add-File([string]$path,[string]$text){
    $stream=[IO.File]::Open($path,'CreateNew','Write','None')
    $owned.Add($path)
    try{$bytes=[Text.Encoding]::UTF8.GetBytes($text);$stream.Write($bytes,0,$bytes.Length)}finally{$stream.Dispose()}
}
function Start-Case {
    $script:code=[Collections.Generic.List[string]]::new()
    $script:want=[Collections.Generic.List[string]]::new()
    Add-Line 'class Node {' 'Class Node'
}
function Add-Line([string]$c,[string]$v,[string[]]$expected=@()){
    $code.Add($(if($cs){$c}else{$v}))
    foreach($row in $expected){$want.Add("$($code.Count) $row")}
}
function Invoke-Case([string[]]$other=@(),[int]$viaFields=0,[switch]$paired,[switch]$ordinal,[string]$reason){
    Add-Line '}' 'End Class'
    $script:runs++
    $file=Join-Path $app "node.$lang"
    Add-File $file ($code -join "`n")
    $aux=Join-Path $app "relay.$lang"
    if($other.Count){Add-File $aux ($other -join [Environment]::NewLine)}
    if($ordinal){
        $extra=@('alpha.old','Zeta.old','last.a_','first.a0')
        foreach($name in $extra){Add-File (Join-Path $lad $name) 'MOV #7 DM968'}
    }
    if($paired){
        $addresses=@($want | Where-Object {$_ -match ' read '} | ForEach-Object {($_ -split ' ')[2]} | Sort-Object -Unique)
        $pairs=Join-Path $lad 'pairs.mnm'
        Add-File $pairs (($addresses | ForEach-Object {"MOV #7 $_"}) -join [Environment]::NewLine)
    }
    $hash=(Get-FileHash -LiteralPath $owned.ToArray()).Hash -join ','
    $rows=@(& $exe --ladder $lad --app $app)
    Assert-Result ($LASTEXITCODE -eq 0) 'CLI exit'
    Assert-Result ($hash -ceq ((Get-FileHash -LiteralPath $owned.ToArray()).Hash -join ',')) 'input changed'
    $actual=@(foreach($line in $rows){
        if($line -cmatch '^APP_REF (\S+) node\.(cs|vb):(\d+) \[(read|write) (.*)\]$'){
            $address,$number,$mode,$detail=$Matches[1,3,4,5]
            $tag=if($detail -match '\bconditional\b'){' conditional'}else{''}
            $count=if($detail -match ' count=(\d+)'){" x$($Matches[1])"}else{''}
            "$number $mode $address$count$tag"
        }elseif($line -cmatch '^APP UNRESOLVED_\w+ node\.(cs|vb):(\d+)$'){
            "$($Matches[2]) ?"
        }
    })
    $diff=Compare-Object $want.ToArray() $actual -CaseSensitive | Out-String
    Assert-Result (!$diff) "$diff $($rows -match '^(APP:|APP |APP_REF |REGISTERED |PARTIAL=)')"
    if($other.Count){
        Assert-Result (@($rows -match '^APP_REF .* via-field\b').Count -eq $viaFields) 'field trace'
        Assert-Result (@($rows -match '^APP UNRESOLVED_\w+ relay\.').Count -eq 0) 'inner failure instead of caller'
    }
    $n=@($want -match ' \?$').Count
    $r=$want.Count-$n
    Assert-Result (@($rows -match "^APP: .*refs=$r; unsupported=0; unresolved=$n; .*skipped=0; cap=NO").Count -eq 1) 'application totals'
    Assert-Result ($rows -contains "UNRESOLVED_PATHS=$n") 'unresolved count'
    if($reason){Assert-Result ($rows -ccontains "UNRESOLVED_$reason=$n") "$reason count $($rows -match '^UNRESOLVED_')"}
    Assert-Result ($rows -contains 'PARTIAL=0') 'partial'
    Assert-Result (@($rows -match '^REGISTERED=0 ').Count -eq 1) 'unexpected registrations'
    if($paired){
        $nLadder=$addresses.Count+1
        Assert-Result (@($rows -match "^PLC: candidates=2; parsed=2; refs=$nLadder; unsupported=3; .*skipped=0; cap=NO").Count -eq 1) 'paired ladder totals'
        Assert-Result ($rows -contains "MATCH=$($addresses.Count); LADDER_ONLY=1; APP_ONLY=0") 'paired classification'
        Assert-Result (@($rows -match '^LADDER_ONLY DM481 ').Count -eq 1) 'only unrelated panel address is unpaired'
        Assert-Result (!($rows -match '^APP_REF .*loop-enumerated')) 'iterator used for carried command'
    }elseif($ordinal){
        Assert-Result (@($rows -match '^PLC: candidates=1; parsed=1; refs=1; unsupported=7; .*skipped=0; cap=NO').Count -eq 1) 'ordinal ladder totals'
        $order=@('UNSUPPORTED_EXTENSION_COUNT (none)=1','UNSUPPORTED_EXTENSION README',
            'UNSUPPORTED_EXTENSION_COUNT .a0=1','UNSUPPORTED_EXTENSION first.a0',
            'UNSUPPORTED_EXTENSION_COUNT .a_=1','UNSUPPORTED_EXTENSION last.a_',
            'UNSUPPORTED_EXTENSION_COUNT .old=4','UNSUPPORTED_EXTENSION Zeta.old',
            'UNSUPPORTED_EXTENSION alpha.old','UNSUPPORTED_EXTENSION map.OLD','UNSUPPORTED_EXTENSION two.old')
        $found=@($rows -cmatch '^PLC UNSUPPORTED_EXTENSION' -creplace '^PLC ','')
        Assert-Result (($found -join '|') -ceq ($order -join '|')) "ordinal order $found"
        foreach($name in $extra){
            $path=Join-Path $lad $name
            Remove-Item -LiteralPath $path
            [void]$owned.Remove($path)
        }
    }else{
        Assert-Result (@($rows -match '^PLC: candidates=1; parsed=1; refs=1; unsupported=3; .*skipped=0; cap=NO').Count -eq 1) 'ladder totals'
    }
    Assert-Result (@($rows -match '^PLC_REF DM481 panel\.MNM:1 ').Count -eq 1) 'mnemonic'
    $oldCount=if($ordinal){4}else{2}
    foreach($line in "UNSUPPORTED_EXTENSION_COUNT .old=$oldCount",'UNSUPPORTED_EXTENSION_COUNT (none)=1',
        'UNSUPPORTED_EXTENSION map.OLD','UNSUPPORTED_EXTENSION two.old','UNSUPPORTED_EXTENSION README'){
        Assert-Result ($rows -ccontains "PLC $line") $line
    }
    $script:references+=$r
    $script:unknown+=$n
    Remove-Item -LiteralPath $file
    [void]$owned.Remove($file)
    if($paired){
        Remove-Item -LiteralPath $pairs
        [void]$owned.Remove($pairs)
    }
    if($other.Count){
        Remove-Item -LiteralPath $aux
        [void]$owned.Remove($aux)
    }
}
function Test-CustomCommands {
    Start-Case
    Add-Line 'void Run(int n) {' 'Sub Run(n As Integer)'
    $n=7200
    foreach($call in 'unit.SendAndReceive','unit.WriteRead','bus.SendString','channel.Ask','line.Send','channel.RoundTrip'){
        $expr=$call+'("RD DM'+(++$n)+'")'
        Add-Line ($expr+';') $expr "read DM$n x1"
    }
    Add-Line 'unit.Execute("WR EM7211 6");' 'unit.Execute("WR EM7211 6")' 'write EM7211 x1'
    Add-Line 'var request="RD FM7212";' 'Dim request="RD FM7212"'
    Add-Line 'bus.PollWire(request);' 'bus.PollWire(request)' 'read FM7212 x1'
    Add-Line 'bus.RoundTrip($"RD DM{n}");' 'bus.RoundTrip($"RD DM{n}")' '?'
    foreach($api in 'Add','StartsWith','EndsWith','Contains','Equals','Format','Append','AppendLine','IndexOf','Split','Concat'){
        $expr='history.'+$api+'("RD DM7291")'
        Add-Line ($expr+';') $expr
    }
    foreach($expr in 'text.Replace("RD DM7292","")','builder.Insert(0,"WR EM7293 1")','String.Join("RD DM7294",items)','String.Compare("RD DM7295",other)'){
        Add-Line ($expr+';') $expr
    }
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-OutputTypes {
    Start-Case
    Add-Line 'private System.IO.TextWriter field;' 'Private field As System.IO.TextWriter'
    Add-Line 'void Dump(TextWriter dst, Stream data, ILogger sink) {' 'Sub Dump(dst As TextWriter, data As Stream, sink As ILogger)'
    Add-Line 'var sw = new StreamWriter("events.txt");' 'Dim sw = New StreamWriter("events.txt")'
    Add-Line 'var mem = new System.IO.StringWriter();' 'Dim mem = New System.IO.StringWriter()'
    Add-Line 'var fs = File.OpenWrite("copy.bin");' 'Dim fs = File.OpenWrite("copy.bin")'
    Add-Line 'TextWriter local;' 'Dim local As TextWriter'
    foreach($name in 'sw','mem','fs','field','local','Console','Debug','Trace','LogBuffer','logger','sink'){
        $expr=$name+'.WriteLine("WR DM7301 1")'
        Add-Line ($expr+';') $expr
    }
    Add-Line 'dst.Write("RD EM7302");' 'dst.Write("RD EM7302")'
    Add-Line 'data.Write("RD EM7303");' 'data.Write("RD EM7303")'
    Add-Line 'this.field.Write("RD EM7304");' 'Me.field.Write("RD EM7304")'
    foreach($open in 'File.CreateText("a.txt")','System.IO.File.AppendText("b.txt")','new StreamWriter("c.txt")'){
        Add-Line "using (var w = $open) {" "Using w = $open"
        Add-Line 'w.WriteLine("RD DM7305");' 'w.WriteLine("RD DM7305")'
        Add-Line '}' 'End Using'
    }
    Add-Line 'output.WriteLine("RD DM7306");' 'output.WriteLine("RD DM7306")' 'read DM7306 x1'
    Add-Line '}' 'End Sub'
    Add-Line 'void Other() {' 'Sub Other()'
    Add-Line 'sw.WriteLine("RD DM7307");' 'sw.WriteLine("RD DM7307")' 'read DM7307 x1'
    Add-Line 'using (TextWriter tmp = Create()) {' 'Using tmp As TextWriter = Create()'
    Add-Line 'tmp.WriteLine("RD DM7308");' 'tmp.WriteLine("RD DM7308")'
    Add-Line '}' 'End Using'
    Add-Line 'var fileDst = new FileStream("trace.bin", FileMode.Create);' 'Dim fileDst As New FileStream("trace.bin", FileMode.Create)'
    Add-Line 'fileDst.Write("RD DM7309");' 'fileDst.Write("RD DM7309")'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-DeviceChain([int]$length,[switch]$cycle){
    Start-Case
    Add-Line 'int Fetch1(DeviceType kind,int pos) {' 'Function Fetch1(kind As DeviceType,pos As Integer) As Integer'
    Add-Line 'return rack.ReadDevice(kind,pos);' 'Return rack.ReadDevice(kind,pos)'
    Add-Line '}' 'End Function'
    for($j=2;$j -le $length;$j++){
        Add-Line "int Fetch$j(DeviceType area,int ix) {" "Function Fetch$j(area As DeviceType,ix As Integer) As Integer"
        if($cycle -and $j -eq $length){Add-Line "Fetch$j(area,ix);" "Fetch$j(area,ix)"}
        Add-Line "return Fetch$($j-1)(area,ix);" "Return Fetch$($j-1)(area,ix)"
        Add-Line '}' 'End Function'
    }
    foreach($arg in '317','Config.Index','Settings.Pos'){
        Add-Line "void Run$($code.Count)() {" "Sub Run$($code.Count)()"
        $result=if($arg -eq '317'){'read EM317'}else{'?'}
        $kind=if($arg -eq 'Settings.Pos'){'MR'}else{'EM'}
        Add-Line "Fetch$length(DeviceType.$kind,$arg);" "Fetch$length(DeviceType.$kind,$arg)" $result
        Add-Line '}' 'End Sub'
    }
    Invoke-Case
}
function Test-DeviceExpressions {
    Start-Case
    Add-Line 'void Save(int p,DeviceType t) {' 'Sub Save(p As Integer,t As DeviceType)'
    Add-Line 'OpStore(t,p+4);' 'OpStore(t,p+4)'
    Add-Line '}' 'End Sub'
    Add-Line 'void FixedArea(int p) {' 'Sub FixedArea(p As Integer)'
    Add-Line 'rack.ReadDevice(DeviceType.DM,p+21);' 'rack.ReadDevice(DeviceType.DM,p+21)'
    Add-Line '}' 'End Sub'
    foreach($op in 'Copy','Offset','Cast','Digits','Unknown','Store'){
        Add-Line "void Op$op(DeviceType bank,int number) {" "Sub Op$op(bank As DeviceType,number As Integer)"
        switch($op){
            'Copy' {
                Add-Line 'var alias=number;' 'Dim aliasNo As Integer = number'
                Add-Line 'rack.ReadDevice(bank,alias);' 'rack.ReadDevice(bank,aliasNo)'
            }
            'Offset' {Add-Line 'rack.ReadDevice(bank,number+17);' 'rack.ReadDevice(bank,number+17)'}
            'Cast' {Add-Line 'rack.ReadDevice(bank,(int)number);' 'rack.ReadDevice(bank,CInt(number))'}
            'Digits' {Add-Line 'rack.ReadDevice(bank,number.ToString());' 'rack.ReadDevice(bank,number.ToString())'}
            'Unknown' {Add-Line 'rack.ReadDevice(bank,Adjust(number));' 'rack.ReadDevice(bank,Adjust(number))'}
            'Store' {
                Add-Line 'int at; at=number+8;' 'Dim at As Integer : at=number+8'
                Add-Line 'rack.WriteDevice(bank,at,3);' 'rack.WriteDevice(bank,at,3)'
            }
        }
        Add-Line '}' 'End Sub'
    }
    Add-Line 'void Run() {' 'Sub Run()'
    Add-Line 'Save(451,DeviceType.EM);' 'Save(451,DeviceType.EM)' 'write EM463'
    Add-Line 'Save(Config.Index,DeviceType.MR);' 'Save(Config.Index,DeviceType.MR)' '?'
    Add-Line 'FixedArea(582);' 'FixedArea(582)' 'read DM603'
    Add-Line 'FixedArea(Settings.Pos);' 'FixedArea(Settings.Pos)' '?'
    foreach($op in 'Copy','Offset','Cast','Digits','Unknown','Store'){
        $result=switch($op){'Offset'{'read FM267'} 'Store'{'write FM258'} 'Unknown'{'?'} default{'read FM250'}}
        Add-Line "Op$op(DeviceType.FM,250);" "Op$op(DeviceType.FM,250)" $result
        Add-Line "Op$op(DeviceType.DM,Config.Index);" "Op$op(DeviceType.DM,Config.Index)" '?'
        Add-Line "Op$op(DeviceType.EM,Settings.Pos);" "Op$op(DeviceType.EM,Settings.Pos)" '?'
    }
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-SkippedReset {
    Start-Case
    Add-Line 'void Run(bool active,bool skip) {' 'Sub Run(active As Boolean, skip As Boolean)'
    Add-Line 'var packet="RD DM5";' 'Dim packet="RD DM5"'
    Add-Line 'while(active) {' 'While active'
    Add-Line 'if(skip) { packet+="3"; continue; }' 'If skip Then'
    if(!$cs){Add-Line '' 'packet &= "3" : Continue While : End If'}
    Add-Line 'sock.Send(packet);' 'sock.Send(packet)' '?'
    Add-Line 'packet="RD DM5";' 'packet="RD DM5"'
    Add-Line '}' 'End While'
    foreach($jump in 'continue','break','goto','return','throw','continueFor','exitFor'){
        $for=$jump -match 'For$'
        Add-Line 'packet="RD EM8";' 'packet="RD EM8"'
        if($for){Add-Line 'for(int j=0;j<4;j++) {' 'For j As Integer=0 To 3'}
        else{Add-Line 'while(active) {' 'While active'}
        Add-Line 'packet+="6";' 'packet &= "6"'
        switch($jump){
            'continue' {Add-Line 'if(skip) continue;' 'If skip Then Continue While'}
            'break' {Add-Line 'if(skip) break;' 'If skip Then Exit While'}
            'goto' {Add-Line 'if(skip) goto Done;' 'If skip Then GoTo Done'}
            'return' {Add-Line 'if(skip) return;' 'If skip Then Return'}
            'throw' {Add-Line 'if(skip) throw new Exception();' 'If skip Then Throw New Exception()'}
            'continueFor' {Add-Line 'if(skip) continue;' 'If skip Then Continue For'}
            'exitFor' {Add-Line 'if(skip) break;' 'If skip Then Exit For'}
        }
        Add-Line 'packet="RD EM8";' 'packet="RD EM8"'
        if($for){Add-Line '}' 'Next'}else{Add-Line '}' 'End While'}
        if($jump -eq 'goto'){Add-Line 'Done: ;' 'Done:'}
        Add-Line 'sock.Send(packet);' 'sock.Send(packet)' '?'
    }
    Add-Line 'packet="RD DM745";' 'packet="RD DM745"'
    Add-Line 'while(active) {' 'While active'
    Add-Line 'packet+="9";' 'packet &= "9"'
    Add-Line 'while(skip) { break; }' 'While skip : Exit While : End While'
    Add-Line 'packet="RD DM745";' 'packet="RD DM745"'
    Add-Line '}' 'End While'
    Add-Line 'sock.Send(packet);' 'sock.Send(packet)' 'read DM745 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case -reason LOOP_VALUE_UNKNOWN
}
function Test-OrdinaryWrapper([string]$api) {
    Start-Case
    Add-Line 'int Sample(DeviceType area, int slot) {' 'Function Sample(area As DeviceType, slot As Integer) As Integer'
    Add-Line "return rack.Read$api(area, slot);" "Return rack.Read$api(area, slot)"
    Add-Line '}' 'End Function'
    Add-Line 'void Push(DeviceType area, int slot, int data) {' 'Sub Push(area As DeviceType, slot As Integer, data As Integer)'
    Add-Line "rack.Write$api(area, slot, data);" "rack.Write$api(area, slot, data)"
    Add-Line '}' 'End Sub'
    Add-Line 'void First() {' 'Sub First()'
    Add-Line 'Sample(DeviceType.EM, 371);' 'Sample(DeviceType.EM, 371)' 'read EM371'
    Add-Line 'Sample(DeviceType.MR, cfg.Port);' 'Sample(DeviceType.MR, cfg.Port)' '?'
    Add-Line '}' 'End Sub'
    Add-Line 'void Second() {' 'Sub Second()'
    Add-Line 'Sample(DeviceType.DM, options.Start);' 'Sample(DeviceType.DM, options.Start)' '?'
    Add-Line 'Push(DeviceType.FM, 793, 1);' 'Push(DeviceType.FM, 793, 1)' 'write FM793'
    Add-Line 'Push(DeviceType.EM, IndexOfRow(), 0);' 'Push(DeviceType.EM, IndexOfRow(), 0)' '?'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-AfterLoop {
    Start-Case
    Add-Line 'void Run(bool active, int limit) {' 'Sub Run(active As Boolean, limit As Integer)'
    Add-Line 'var cmd = "RD EM8";' 'Dim cmd = "RD EM8"'
    Add-Line 'while(active) { cmd += "4"; }' 'While active : cmd &= "4" : End While'
    Add-Line 'port.Send(cmd);' 'port.Send(cmd)' '?'
    Add-Line 'cmd = "RD DM7";' 'cmd = "RD DM7"'
    Add-Line 'for(int j=0;j<limit;j++) { cmd += "2"; }' 'For j As Integer = 1 To limit : cmd += "2" : Next'
    Add-Line 'port.Send(cmd);' 'port.Send(cmd)' '?'
    Add-Line 'cmd = "RD LR3";' 'cmd = "RD LR3"'
    Add-Line 'do { cmd = cmd + "6"; } while(active);' 'Do : cmd = cmd & "6" : Loop While active'
    Add-Line 'port.Send(cmd);' 'port.Send(cmd)' '?'
    Add-Line 'cmd = "RD MR4";' 'cmd = "RD MR4"'
    Add-Line 'for(int k=1;k<=3;k++) { cmd += "5"; }' 'For k As Integer = 1 To 3 : cmd &= "5" : Next'
    Add-Line 'port.Send(cmd);' 'port.Send(cmd)' '?'
    Add-Line 'cmd = "RD DM811";' 'cmd = "RD DM811"'
    Add-Line 'while(false) { cmd += "0"; }' 'While False : cmd &= "0" : End While'
    Add-Line 'port.Send(cmd);' 'port.Send(cmd)' 'read DM811 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-NonTransport {
    Start-Case
    Add-Line 'void Run(int value) {' 'Sub Run(value As Integer)'
    Add-Line 'var hint = "RDS ZF881 4";' 'Dim hint = "RDS ZF881 4"'
    foreach($expr in 'entries.Add("RD MR851")','text.StartsWith("WR FM852 1")','text.Contains(hint)',
        'text.Equals("ST MR854")','String.Format("RD DM855")','builder.Append("RD DM856")',
        'Remember("WR EM857 7")','entries.Add($"WR DM858 {value}")','Console.WriteLine("RD DM859")',
        'Log.WriteLine("RD DM860")','File.Write("RD DM861")','pane.Preview(hint)',
        'entries.Add($"RD DM{value}")','pane.Preview($"WR DM{value} 1")','text.Contains($"RD {config.Address}")'){
        Add-Line ($expr+';') $expr
    }
    Add-Line 'port.WriteLine("RD DM862");' 'port.WriteLine("RD DM862")' 'read DM862 x1'
    Add-Line 'port.Write("WR EM863 7");' 'port.Write("WR EM863 7")' 'write EM863 x1'
    Add-Line 'port.Send("RD FM864");' 'port.Send("RD FM864")' 'read FM864 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-TrimCalls {
    Start-Case
    $forms=if($cs){'msg.Trim()','msg.TrimStart()','msg.TrimEnd()'}else{'Trim(msg)','LTrim(msg)','RTrim(msg)','msg.Trim','msg.TrimEnd()','msg.Trim()'}
    for($i=0;$i -lt $forms.Count;$i++){
        Add-Line "void Clean$i(string msg) {" "Sub Clean$i(msg As String)"
        Add-Line "socket.Send($($forms[$i]));" "socket.Send($($forms[$i]))"
        Add-Line '}' 'End Sub'
    }
    Add-Line 'void Run() {' 'Sub Run()'
    for($i=0;$i -lt $forms.Count;$i++){
        foreach($n in 913,937){
            $addr='DM'+($n+$i)
            $arg=if($forms[$i] -match 'LTrim|TrimStart'){"  RD $addr"}else{"RD $addr  "}
            $expr='Clean'+$i+'("'+$arg+'")'
            Add-Line ($expr+';') $expr "read $addr x1"
        }
    }
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-UncalledStores {
    Start-Case
    Add-Line 'DeviceType bank;' 'Private bank As DeviceType'
    Add-Line 'int address;' 'Private address As Integer'
    Add-Line 'void Poll() {' 'Sub Poll()'
    Add-Line 'rack.ReadDevice(bank,address);' 'rack.ReadDevice(bank,address)' '?'
    Add-Line '}' 'End Sub'
    foreach($name in 'Init','Restore'){
        Add-Line "void $name(DeviceType area, int slot) {" "Sub $name(area As DeviceType, slot As Integer)"
        Add-Line 'this.bank = area;' 'Me.bank = area'
        Add-Line 'this.address = slot;' 'Me.address = slot'
        Add-Line 'Poll();' 'Poll()'
        Add-Line '}' 'End Sub'
    }
    Invoke-Case
}
function Test-Verbatim {
    Start-Case
    Add-Line 'void Run(int speed) {' ''
    Add-Line 'port.Send($@"WR FM00415 {speed}");' '' 'write FM415 x1'
    Add-Line 'port.Send(@$"WR FM00416 {speed}");' '' 'write FM416 x1'
    Add-Line 'var body = @$"WRS EM00417 1 {speed}";' ''
    Add-Line 'port.Send(body);' '' 'write EM417 x1'
    Add-Line 'port.Send(@$"WR FM004{speed} 0");' '' '?'
    Add-Line '}' ''
    Invoke-Case
}
function Test-Ordinal {
    Start-Case
    Add-Line 'void Run() {' 'Sub Run()'
    Add-Line 'port.Send("RD DM481");' 'port.Send("RD DM481")' 'read DM481 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case -ordinal
}
function Test-Carried([string]$form){
    Start-Case
    Add-Line 'void Run(bool more) {' 'Sub Run(more As Boolean)'
    Add-Line 'string request = "RD DM6231";' 'Dim request As String = "RD DM6231"'
    switch($form){
        'while' {Add-Line 'while(more) {' 'While more'}
        'do' {Add-Line 'do {' 'Do'}
        'once' {Add-Line 'for(int k=0;k<1;k++) {' 'For k As Integer = 0 To 0'}
        default {Add-Line 'for(int k=0;k<4;k++) {' 'For k As Integer = 0 To 3'}
    }
    if($form -eq 'before'){
        Add-Line 'if(k==2) request="RD DM6234";' 'If k=2 Then request="RD DM6234"'
    }
    $expected=if($form -eq 'once'){'read DM6231 x1'}else{@('read DM6231 x1 conditional','read DM6234 x1 conditional')}
    Add-Line 'link.Send(request);' 'link.Send(request)' $expected
    if($form -ne 'before'){
        Add-Line 'request = "RD DM6234";' 'request = "RD DM6234"'
    }
    switch($form){
        'while' {Add-Line '}' 'End While'}
        'do' {Add-Line '} while(more);' 'Loop While more'}
        default {Add-Line '}' 'Next'}
    }
    Add-Line '}' 'End Sub'
    Invoke-Case -paired
}
function Test-LoopLimits {
    Start-Case
    Add-Line 'void Run() {' 'Sub Run()'
    Add-Line 'string query = "RD DM751";' 'Dim query As String = "RD DM751"'
    Add-Line 'for(int k=0;k<5;k++) {' 'For k As Integer = 0 To 4'
    Add-Line 'link.Send(query);' 'link.Send(query)' '?'
    Add-Line 'query += "7";' 'query &= "7"'
    Add-Line '}' 'Next'
    Add-Line 'query = "RD DM859";' 'query = "RD DM859"'
    Add-Line 'while(false) {' 'While False'
    Add-Line 'query = "RD DM860";' 'query = "RD DM860"'
    Add-Line '}' 'End While'
    Add-Line 'link.Send(query);' 'link.Send(query)' 'read DM859 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case -paired
}
function Test-Blocks {
    Start-Case
    Add-Line 'void Run() {' 'Sub Run()'
    Add-Line 'var text = "RD DM6430";' 'Dim text = "RD DM6430"'
    Add-Line 'lock(gate) {' 'SyncLock gate'
    Add-Line 'text = "RD DM6431";' 'text = "RD DM6431"'
    Add-Line '}' 'End SyncLock'
    Add-Line 'link.Send(text);' 'link.Send(text)' 'read DM6431 x1'
    Add-Line 'using(var r=Open()) {' 'Using r = Open()'
    Add-Line 'text = "RD DM6432";' 'text = "RD DM6432"'
    Add-Line '}' 'End Using'
    Add-Line 'link.Send(text);' 'link.Send(text)' 'read DM6432 x1'
    Add-Line 'try {' 'Try'
    Add-Line 'text = "RD DM6433";' 'text = "RD DM6433"'
    Add-Line 'Work();' 'Work()'
    Add-Line '} catch {' 'Catch'
    Add-Line 'text = "RD DM6434";' 'text = "RD DM6434"'
    Add-Line '}' 'End Try'
    Add-Line 'link.Send(text);' 'link.Send(text)' @('read DM6433 x1 conditional','read DM6434 x1 conditional')
    Add-Line 'try { Work(); } finally {' 'Try : Work() : Finally'
    Add-Line 'text = "RD DM6435";' 'text = "RD DM6435"'
    Add-Line '}' 'End Try'
    Add-Line 'link.Send(text);' 'link.Send(text)' 'read DM6435 x1'
    Add-Line 'try { Work();' 'Try : Work()'
    Add-Line 'text = "RD DM6436";' 'text = "RD DM6436"'
    Add-Line '} catch {}' 'Catch : End Try'
    Add-Line 'link.Send(text);' 'link.Send(text)' @('read DM6435 x1 conditional','read DM6436 x1 conditional')
    Add-Line '}' 'End Sub'
    Invoke-Case -paired
}
function Test-Chain([int]$length){
    Start-Case
    Add-Line 'bool Hop1(string msg) {' 'Function Hop1(msg As String) As Boolean'
    Add-Line 'wire.Write(msg);' 'wire.Write(msg)'
    Add-Line 'return true;' 'Return True'
    Add-Line '}' 'End Function'
    for($i=2;$i -le $length;$i++){
        Add-Line "bool Hop$i(string arg$i) {" "Function Hop$i(arg$i As String) As Boolean"
        Add-Line "return Hop$($i-1)(arg$i);" "Return Hop$($i-1)(arg$i)"
        Add-Line '}' 'End Function'
    }
    Add-Line 'void Run() {' 'Sub Run()'
    $name="Hop$length"
    Add-Line ($name+'("RD DM6541");') ($name+'("RD DM6541")') 'read DM6541 x1'
    Add-Line "$name(Choose());" "$name(Choose())" '?'
    Add-Line ($name+'("RD DM6542");') ($name+'("RD DM6542")') 'read DM6542 x1'
    Add-Line "$name(config.Text);" "$name(config.Text)" '?'
    Add-Line '}' 'End Sub'
    Invoke-Case -paired
}
function Test-Choices([string]$form){
    Start-Case
    Add-Line 'void Run(int mode) {' 'Sub Run(mode As Integer)'
    Add-Line 'var line = "RD DM6700";' 'Dim line = "RD DM6700"'
    if($form -in 'group','jump','after','overwrite'){
        Add-Line 'switch(3) {' 'Select Case 3'
        if($form -eq 'after'){
            Add-Line 'case 3: Work(); goto case 6;' 'Case 4'
            Add-Line 'case 6:' 'Case 3, 6'
        }elseif($form -eq 'overwrite'){
            Add-Line 'case 3: line="RD DM6799"; goto default;' 'Case 4'
            Add-Line 'default:' 'Case Else'
        }elseif($form -eq 'jump'){
            Add-Line 'case 3: goto case 6;' 'Case 4'
            Add-Line 'case 6:' 'Case 3, 6'
        }else{
            Add-Line 'case 3: case 6:' 'Case 6, 3'
        }
        Add-Line 'line = "RD DM6701"; break;' 'line = "RD DM6701"'
        $expect='read DM6701 x1'
    }else{
        Add-Line 'switch(mode) {' 'Select Case mode'
        Add-Line 'case 1: line="RD DM6701"; break;' 'Case 1 : line = "RD DM6701"'
        Add-Line 'case 2: line="RD DM6702"; break;' 'Case 2 : line = "RD DM6702"'
        $expect=@('read DM6701 x1 conditional','read DM6702 x1 conditional')
        if($form -eq 'default'){
            Add-Line 'default: line="RD DM6703"; break;' 'Case Else : line = "RD DM6703"'
            $expect+='read DM6703 x1 conditional'
        }else{$expect+='read DM6700 x1 conditional'}
    }
    Add-Line '}' 'End Select'
    Add-Line 'link.Send(line);' 'link.Send(line)' $expect
    Add-Line '}' 'End Sub'
    Invoke-Case -paired
}
function Test-Assembly {
    Start-Case
    Add-Line 'void Run(int n, int m, bool flag) {' 'Sub Run(n As Integer, m As Integer, flag As Boolean)'
    Add-Line 'string q;' 'Dim q As String'
    Add-Line 'q = "WR DM00481 ";' 'q = "WR DM00481 "'
    Add-Line 'q += n.ToString();' 'q += n.ToString()'
    Add-Line 'line.Send(q);' 'line.Send(q)' 'write DM481 x1'
    Add-Line 'q = "WRS FM712 2";' 'q = "WRS FM712 2"'
    Add-Line 'q += " " + n + " " + m;' 'q &= " " & n & " " & m'
    Add-Line 'line.Send(q);' 'line.Send(q)' 'write FM712 x2'
    Add-Line 'if(flag) {' 'If flag Then'
    Add-Line 'q = "WR MR630";' 'q = "WR MR630"'
    Add-Line '} else {' 'Else'
    Add-Line 'q = "WR LR631";' 'q = "WR LR631"'
    Add-Line '}' 'End If'
    Add-Line 'q += " 0";' 'q &= " 0"'
    Add-Line 'line.Send(q);' 'line.Send(q)' @('write MR630 x1 conditional','write LR631 x1 conditional')
    Add-Line 'q = "RD ZF0801.L";' 'q = "RD ZF0801.L"'
    Add-Line 'q = q + "\r";' 'q = q & vbCr'
    Add-Line 'line.Send(q);' 'line.Send(q)' 'read ZF801 x1'
    Add-Line 'var answer = line.Send("RDS EM0056 3");' 'Dim answer = line.Send("RDS EM0056 3")' 'read EM56 x3'
    Add-Line 'var z = "RD R0064";' 'Dim z = "RD R0064"'
    Add-Line 'if(flag) z = "RD R0065";' 'If flag Then z = "RD R0065"'
    Add-Line 'line.Send(z);' 'line.Send(z)' @('read R64 x1 conditional','read R65 x1 conditional')
    Add-Line 'for(int j=0;j<2;j++) {' 'For j As Integer = 0 To 1'
    Add-Line 'q = "WR DM" + (720+j) + " ";' 'q = "WR DM" & (720+j) & " "'
    Add-Line 'q = q + n.ToString();' 'q = q + n.ToString()'
    Add-Line 'line.Send(q);' 'line.Send(q)' @('write DM720 x1','write DM721 x1')
    Add-Line '}' 'Next'
    Add-Line 'line.Send($"WRS EM00065 1 {m}");' 'line.Send($"WRS EM00065 1 {m}")' 'write EM65 x1'
    Add-Line 'var p = $"WRS DM00742 2 {m} {n}";' 'Dim p = $"WRS DM00742 2 {m} {n}"'
    Add-Line 'line.Send(p);' 'line.Send(p)' 'write DM742 x2'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-Paths {
    Start-Case
    Add-Line 'void Run(bool busy, int limit, int amount) {' 'Sub Run(busy As Boolean, limit As Integer, amount As Integer)'
    Add-Line 'var q = "RD EM904";' 'Dim q = "RD EM904"'
    Add-Line 'if(busy) {' 'If busy Then'
    Add-Line 'Log.Info("waiting");' 'Log.Info("waiting")'
    Add-Line '} else {' 'Else'
    Add-Line 'q = "RD EM905";' 'q = "RD EM905"'
    Add-Line '}' 'End If'
    Add-Line 'link.Send(q);' 'link.Send(q)' @('read EM904 x1 conditional','read EM905 x1 conditional')
    Add-Line 'if(false) q = "RD EM906"; else q = "RD EM907";' 'If False Then q = "RD EM906" Else q = "RD EM907"'
    Add-Line 'link.Send(q);' 'link.Send(q)' 'read EM907 x1'
    Add-Line 'for(int k=0;k<limit;k++) {' 'For k As Integer = 0 To limit'
    Add-Line 'q = "WR DM909 ";' 'q = "WR DM909 "'
    Add-Line 'q += amount.ToString();' 'q &= amount.ToString()'
    Add-Line 'link.Send(q);' 'link.Send(q)' 'write DM909 x1 conditional'
    Add-Line '}' 'Next'
    Add-Line 'q = "RD LR910";' 'q = "RD LR910"'
    Add-Line 'link.Send(q);' 'link.Send(q)' 'read LR910 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-Forward([bool]$bytes) {
    Start-Case
    Add-Line 'int Dispatch(string frame) {' 'Function Dispatch(frame As String) As Integer'
    if($bytes){
        Add-Line 'var data = Encoding.ASCII.GetBytes(frame + "\r");' 'Dim data = Encoding.ASCII.GetBytes(frame & vbCr)'
        Add-Line 'netStream.Write(data, 0, data.Length);' 'netStream.Write(data, 0, data.Length)'
    }else{
        Add-Line 'socket.Send(frame);' 'socket.Send(frame)'
    }
    Add-Line 'return 0;' 'Return 0'
    Add-Line '}' 'End Function'
    Add-Line 'void Run(int n, bool fast) {' 'Sub Run(n As Integer, fast As Boolean)'
    Add-Line 'var text = "WR DM0823 ";' 'Dim text = "WR DM0823 "'
    Add-Line 'text += n.ToString();' 'text &= n.ToString()'
    Add-Line 'Dispatch(text);' 'Dispatch(text)' 'write DM823 x1'
    Add-Line 'text = "RD FM92";' 'text = "RD FM92"'
    Add-Line 'Dispatch(text);' 'Dispatch(text)' 'read FM92 x1'
    Add-Line 'Dispatch(config.Text);' 'Dispatch(config.Text)' '?'
    Add-Line 'Dispatch(Generate());' 'Dispatch(Generate())' '?'
    Add-Line 'var a = Dispatch("RDS ZF0046 6");' 'Dim a = Dispatch("RDS ZF0046 6")' 'read ZF46 x6'
    Add-Line 'if(fast) text="RD EM50"; else text="RD EM51";' 'If fast Then text="RD EM50" Else text="RD EM51"'
    Add-Line 'Dispatch(text);' 'Dispatch(text)' @('read EM50 x1 conditional','read EM51 x1 conditional')
    Add-Line 'Dispatch($"WRS DM0082 1 {n}");' 'Dispatch($"WRS DM0082 1 {n}")' 'write DM82 x1'
    if(!$bytes){
        foreach($i in 1..81){Add-Line "Dispatch(config.Text$i);" "Dispatch(config.Text$i)" '?'}
    }
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-Copy([string]$style){
    Start-Case
    Add-Line 'bool Post(string payload, int port=7) {' 'Private Function Post(ByVal payload As String, Optional ByVal port As Integer = 7) As Boolean'
    if($style -in 'local','replace'){
        if($style -eq 'replace'){Add-Line 'string cache = "";' 'Dim cache As String = ""'}
        else{Add-Line 'string cache;' 'Dim cache As String'}
        Add-Line 'cache = payload + "\r";' 'cache = payload + vbCr'
    }elseif($style -eq 'init'){
        Add-Line 'var cache = payload + "\r\n";' 'Dim cache = payload & vbCrLf'
    }else{
        Add-Line 'var cache = payload.Trim() + "\r";' 'Dim cache = payload.Trim() & vbCr'
    }
    Add-Line 'byte[] packet = System.Text.Encoding.ASCII.GetBytes(cache);' 'Dim packet() As Byte = System.Text.Encoding.ASCII.GetBytes(cache)'
    $expected=if($style -eq 'open'){'?'}
    Add-Line 'wire.Write(packet, 0, packet.Length);' 'wire.Write(packet, 0, packet.Length)' $expected
    Add-Line 'return true;' 'Return True'
    Add-Line '}' 'End Function'
    if($style -eq 'open'){Invoke-Case;return}
    Add-Line 'void Run(int speed) {' 'Sub Run(speed As Integer)'
    Add-Line 'var payload = "RD DM998";' 'Dim payload = "RD DM998"'
    Add-Line 'var cache = "WR ZF00432 ";' 'Dim cache = "WR ZF00432 "'
    Add-Line 'cache += speed.ToString();' 'cache &= speed.ToString()'
    Add-Line 'Post(cache);' 'Post(cache)' 'write ZF432 x1'
    Add-Line 'cache = "RD LR063";' 'cache = "RD LR063"'
    Add-Line 'Post(cache);' 'Post(cache)' 'read LR63 x1'
    Add-Line 'Post("RDS EM081 2", 3);' 'Post("RDS EM081 2", 3)' 'read EM81 x2'
    Add-Line 'Post(config.Text);' 'Post(config.Text)' '?'
    Add-Line 'Post(Build());' 'Post(Build())' '?'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-External([bool]$callers,[bool]$spaces=$false){
    Start-Case
    Add-Line 'bool SetLimit(int level) {' 'Function SetLimit(level As Integer) As Boolean'
    $message=if($spaces){'$"WRS FM00076 1 { level }"'}else{'$"WRS FM00076 1 {level}"'}
    Add-Line "string message = $message;" "Dim message As String = $message"
    $expected=if(!$callers){'write FM76 x1'}
    Add-Line 'var reply = line.WriteData(message);' 'Dim reply = line.WriteData(message)' $expected
    Add-Line 'return reply == "OK";' 'Return reply = "OK"'
    Add-Line '}' 'End Function'
    if($callers){
        Add-Line 'void Run() {' 'Sub Run()'
        Add-Line 'SetLimit(config.Speed);' 'SetLimit(config.Speed)' 'write FM76 x1'
        Add-Line 'SetLimit(17);' 'SetLimit(17)' 'write FM76 x1'
        Add-Line '}' 'End Sub'
    }
    Add-Line 'void Bad(int x) {' 'Sub Bad(x As Integer)'
    Add-Line 'line.WriteData($"WRS FM0007{x} 1 0");' 'line.WriteData($"WRS FM0007{x} 1 0")' '?'
    Add-Line 'Log.WriteData($"WRS FM0099 1 {x}");' 'Log.WriteData($"WRS FM0099 1 {x}")'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-Field([string]$mode){
    $script:code=[Collections.Generic.List[string]]::new()
    Add-Line 'class Adapter {' 'Class Adapter'
    Add-Line 'private DATABUILDERAXLib.DBPlcDevice bank;' 'Private bank As DATABUILDERAXLib.DBPlcDevice'
    Add-Line 'private string digits;' 'Private digits As String'
    Add-Line 'private dynamic bus;' 'Private bus As Object'
    Add-Line 'public bool Put(DATABUILDERAXLib.DBPlcDevice area, string key, int data) {' 'Public Overloads Function Put(area As DATABUILDERAXLib.DBPlcDevice, key As String, data As Integer) As Boolean'
    Add-Line 'bank = area;' 'bank = area'
    Add-Line 'this.digits = key;' 'Me.digits = key'
    if($mode -eq 'interrupted'){Add-Line 'Reset();' 'Reset()'}
    Add-Line 'return Put(data);' 'Return Put(data)'
    Add-Line '}' 'End Function'
    Add-Line 'private bool Put(int data) {' 'Private Overloads Function Put(data As Integer) As Boolean'
    if($mode -eq 'read'){
        Add-Line 'bus.ReadDevice(this.bank, this.digits);' 'bus.ReadDevice(Me.bank, Me.digits)'
    }else{
        Add-Line 'bus.WriteDevice(bank, digits, data);' 'bus.WriteDevice(bank, digits, data)'
    }
    Add-Line 'return true;' 'Return True'
    Add-Line '}' 'End Function'
    Add-Line 'void Reset() {' 'Sub Reset()'
    if($mode -eq 'straight'){
        Add-Line 'string digits = "999";' 'Dim digits As String = "999"'
        Add-Line 'digits = "987";' 'digits = "987"'
    }elseif($mode -eq 'read'){
        Add-Line 'digits += "8";' 'digits &= "8"'
    }else{
        Add-Line 'digits = "988";' 'digits = "988"'
    }
    Add-Line '}' 'End Sub'
    Add-Line '}' 'End Class'
    $other=$code.ToArray()
    Start-Case
    Add-Line 'private Adapter device;' 'Private device As Adapter'
    Add-Line 'void Run(int n) {' 'Sub Run(n As Integer)'
    $tag=if($mode -eq 'writer'){' conditional'}else{''}
    $first="write CM463$tag"
    $second="write MR84$tag"
    $count=2
    if($mode -eq 'read'){$first='read CM463 conditional';$second='read MR84 conditional'}
    if($mode -eq 'interrupted'){$first=$second='?';$count=0}
    Add-Line 'device.Put(DATABUILDERAXLib.DBPlcDevice.DKV5000_CM, "00463", n);' 'device.Put(DATABUILDERAXLib.DBPlcDevice.DKV5000_CM, "00463", n)' $first
    Add-Line 'device.Put(DATABUILDERAXLib.DBPlcDevice.DKVNano_MR, "084", 7);' 'device.Put(DATABUILDERAXLib.DBPlcDevice.DKVNano_MR, "084", 7)' $second
    Add-Line 'device.Put(DATABUILDERAXLib.DBPlcDevice.DKV8K_DM, config.Id, n);' 'device.Put(DATABUILDERAXLib.DBPlcDevice.DKV8K_DM, config.Id, n)' '?'
    Add-Line 'device.Put(config.Kind, "86", n);' 'device.Put(config.Kind, "86", n)' '?'
    Add-Line '}' 'End Sub'
    Invoke-Case $other $count
}
function Test-Devices {
    Start-Case
    Add-Line 'void Store(object kind, string id) {' 'Sub Store(kind As Object, id As String)'
    Add-Line 'plc.WriteDevice(kind, id, 4);' 'plc.WriteDevice(kind, id, 4)'
    Add-Line '}' 'End Sub'
    Add-Line 'int Fetch(object kind, string id) {' 'Function Fetch(kind As Object, id As String) As Integer'
    Add-Line 'return plc.ReadDevice(kind, id);' 'Return plc.ReadDevice(kind, id)'
    Add-Line '}' 'End Function'
    Add-Line 'void Run() {' 'Sub Run()'
    $i=0
    foreach($kind in 'DM','EM','FM','ZF','MR','LR','CR','CM','R','B','W','T','C','TM'){
        $model=@('Nano','3000','5000','8K','7K')[$i%5]
        $lib=if($i%2){'DATABUILDERAXLibLB'}else{'DATABUILDERAXLib'}
        $key="$lib.DBPlcDevice.DKV${model}_$kind"
        $id=36+$i
        $argsText=$key+', "000'+$id+'"'
        Add-Line "plc.WriteDevice($argsText, 1);" "plc.WriteDevice($argsText, 1)" "write $kind$id"
        Add-Line "var v$i = plc.ReadDevice($argsText);" "Dim v$i = plc.ReadDevice($argsText)" "read $kind$id"
        Add-Line "Store($argsText);" "Store($argsText)" "write $kind$id"
        Add-Line "Fetch($argsText);" "Fetch($argsText)" "read $kind$id"
        $i++
    }
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-Unknown {
    Start-Case
    Add-Line 'void Run(string suffix) {' 'Sub Run(suffix As String)'
    Add-Line 'var msg = "WR DM811 ";' 'Dim msg = "WR DM811 "'
    Add-Line 'msg += suffix;' 'msg &= suffix'
    Add-Line 'Console.WriteLine(msg);' 'Console.WriteLine(msg)'
    Add-Line '// line.Send("RD DM812");' "' line.Send(`"RD DM812`")"
    Add-Line '/* line.Send("RD DM813"); */' 'REM line.Send("RD DM813")'
    Add-Line 'var note = "RD DM814";' 'Dim note = "RD DM814"'
    Add-Line 'Log.Info("WRS DM815 1 1");' 'Log.Info("WRS DM815 1 1")'
    Add-Line 'line.Send("BAD");' 'line.Send("BAD")'
    Add-Line 'msg = "RD ZF80";' 'msg = "RD ZF80"'
    Add-Line 'msg += suffix;' 'msg &= suffix'
    Add-Line 'line.Send(msg);' 'line.Send(msg)' '?'
    Add-Line 'msg = config.Text;' 'msg = config.Text'
    Add-Line 'line.Send(msg);' 'line.Send(msg)' '?'
    Add-Line 'line.Send($"WR DM88{suffix} 0");' 'line.Send($"WR DM88{suffix} 0")' '?'
    Add-Line 'line.Send($"WRS DM089 {suffix} 1");' 'line.Send($"WRS DM089 {suffix} 1")' '?'
    Add-Line 'plc.ReadDevice(Other.DBPlcDevice.DKVNano_CM,"88");' 'plc.ReadDevice(Other.DBPlcDevice.DKVNano_CM,"88")' '?'
    Add-Line 'plc.ReadDevice(DATABUILDERAXLib.DBPlcDevice.DKV8K_BOX,"19");' 'plc.ReadDevice(DATABUILDERAXLib.DBPlcDevice.DKV8K_BOX,"19")' '?'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
try {
    foreach($dir in $root,$lad,$app){[void](New-Item -ItemType Directory -Path $dir)}
    Add-File (Join-Path $lad 'panel.MNM') "MOV #7 DM00481`nEND"
    foreach($name in 'map.OLD','two.old','README'){Add-File (Join-Path $lad $name) 'MOV #7 DM999'}
    foreach($lang in 'cs','vb'){
        $cs=$lang -eq 'cs'
        Test-Assembly
        Test-Paths
        Test-Forward $false
        Test-Forward $true
        Test-Devices
        Test-Unknown
        foreach($style in 'local','init','trim','replace','open'){Test-Copy $style}
        Test-External $false
        Test-External $true
        Test-External $true $true
        foreach($mode in 'straight','writer','interrupted','read'){Test-Field $mode}
        foreach($form in 'for','before','while','do','once'){Test-Carried $form}
        Test-LoopLimits
        Test-Blocks
        Test-Chain 2
        Test-Chain 4
        Test-Chain 9
        foreach($form in 'multiple','default','group','jump'){Test-Choices $form}
        if($cs){Test-Choices 'after';Test-Choices 'overwrite'}
        Test-OrdinaryWrapper 'Device'
        Test-OrdinaryWrapper 'Word'
        Test-AfterLoop
        Test-NonTransport
        Test-TrimCalls
        Test-UncalledStores
        if($cs){Test-Verbatim}
        Test-Ordinal
        Test-CustomCommands
        Test-OutputTypes
        Test-DeviceChain 2
        Test-DeviceChain 45
        Test-DeviceChain 3 -cycle
        Test-DeviceExpressions
        Test-SkippedReset
        "PASS $lang commands, senders, devices and negatives"
    }
    "PASS commands fixtures=$runs assertions=$checks refs=$references unresolved=$unknown"
}finally{
    foreach($file in $owned){
        if((Split-Path -Parent $file) -notin $lad,$app){throw 'UNSAFE_PATH'}
        if([IO.File]::Exists($file)){Remove-Item -LiteralPath $file}
    }
    foreach($dir in $app,$lad,$root){if([IO.Directory]::Exists($dir)){[IO.Directory]::Delete($dir,$false)}}
    if(Test-Path -LiteralPath $root){throw 'OWN_FIXTURE_REMAINS'}
    'OWN_FIXTURE_REMAINS=0'
}
