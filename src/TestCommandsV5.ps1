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
function Invoke-Case([string[]]$other=@(),[int]$viaFields=0,[switch]$paired,[switch]$ordinal,[string]$reason,[switch]$declarationsOnly,[switch]$recursive,[string]$outputLadder){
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
    if($outputLadder){
        $panel=Join-Path $lad 'output.mnm'
        Add-File $panel "MOV K7 $outputLadder"
    }
    $hash=(Get-FileHash -LiteralPath $owned.ToArray()).Hash -join ','
    $rows=@(& $exe --ladder $lad --app $app)
    Assert-Result ($LASTEXITCODE -eq 0) 'CLI exit'
    if($outputLadder){
        $again=@(& $exe --ladder $lad --app $app)
        Assert-Result ($LASTEXITCODE -eq 0 -and (($rows -notmatch '^parse_and_report_ms=') -join "|") -ceq (($again -notmatch '^parse_and_report_ms=') -join "|")) 'unstable output'
        Assert-Result (@($rows -match "^PLC_REF $outputLadder output\.mnm:1 ").Count -eq 1) 'output ladder'
        Assert-Result (@($rows -match '^CLASS_TOTAL_(PLC|APP)=.*ok=YES').Count -eq 2) 'classification totals'
        if($outputLadder -eq 'DM1'){
            Assert-Result ($rows -contains 'MATCH=0; LADDER_ONLY=1; APP_ONLY=0') 'unrelated address'
        }else{
            Assert-Result ($rows -contains 'MATCH=0; LADDER_ONLY=0; APP_ONLY=0') 'ambiguous output counted as direct or unpaired'
            Assert-Result (@($rows -match "^MENTION_CHECK $outputLadder ").Count -eq 1) 'missing output candidate'
            Assert-Result ($rows -ccontains "  APP UNRESOLVED_LOG_OR_DISPLAY_UNKNOWN node.$($lang):14") 'wrong hint location'
        }
    }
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
    $unsupported=[int]$declarationsOnly.IsPresent
    if($declarationsOnly){Assert-Result ($rows -ccontains "APP NO_KNOWN_APP_CALLS relay.$lang") 'declaration file'}
    Assert-Result (@($rows -match "^APP: .*refs=$r; unsupported=$unsupported; unresolved=$n; .*skipped=0; cap=NO").Count -eq 1) 'application totals'
    Assert-Result ($rows -contains "UNRESOLVED_PATHS=$n") 'unresolved count'
    if($reason){Assert-Result ($rows -ccontains "UNRESOLVED_$reason=$n") "$reason count $($rows -match '^UNRESOLVED_')"}
    if($recursive){
        Assert-Result ($rows -contains "PARTIAL=$n") 'recursive partial'
        Assert-Result (@($rows -cmatch '^APP_REF .*\brecursive\b').Count -eq $r) 'recursive trace'
    }else{Assert-Result ($rows -contains 'PARTIAL=0') 'partial'}
    Assert-Result (@($rows -match '^REGISTERED=0 ').Count -eq 1) 'unexpected registrations'
    if($outputLadder){
        Remove-Item -LiteralPath $panel
        [void]$owned.Remove($panel)
    }elseif($paired){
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
    if(!$outputLadder){
        Assert-Result (@($rows -match '^PLC_REF DM481 panel\.MNM:1 ').Count -eq 1) 'mnemonic'
        $oldCount=if($ordinal){4}else{2}
        foreach($line in "UNSUPPORTED_EXTENSION_COUNT .old=$oldCount",'UNSUPPORTED_EXTENSION_COUNT (none)=1',
            'UNSUPPORTED_EXTENSION map.OLD','UNSUPPORTED_EXTENSION two.old','UNSUPPORTED_EXTENSION README'){
            Assert-Result ($rows -ccontains "PLC $line") $line
        }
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
function Test-WriterPaths {
    Start-Case
    Add-Line 'string TraceName(){ return "out.txt"; }' 'Function TraceName() As String : Return "out.txt" : End Function'
    Add-Line 'void Run(string folder,string name,Stream peer) {' 'Sub Run(folder As String,name As String,peer As Stream)'
    Add-Line 'var saved=Path.Combine(folder,"cache.log");' 'Dim saved=IO.Path.Combine(folder,"cache.log")'
    $paths=if($cs){
        'Path.Combine(folder,"run.txt")','folder + "\\run.txt"','saved','File.Open(name,FileMode.Append)','string.Format("{0}.log",name)','picker.FileName','picker.Path','TraceName()','new FileStream(name,FileMode.Create)'
    }else{
        'IO.Path.Combine(folder,"run.txt")','folder & "\run.txt"','saved','IO.File.Open(name,FileMode.Append)','String.Format("{0}.log",name)','picker.FileName','picker.Path','TraceName()','New FileStream(name,FileMode.Create)'
    }
    $j=0
    foreach($path in $paths){
        $j++
        Add-Line "var dest$j=new StreamWriter($path);" "Dim dest$j As New StreamWriter($path)"
        $send='dest'+$j+'.WriteLine("RD DM93'+$j+'")'
        Add-Line ($send+';') $send
    }
    Add-Line 'var live=new StreamWriter(peer);' 'Dim live As New StreamWriter(peer)'
    Add-Line 'live.WriteLine("RD DM940");' 'live.WriteLine("RD DM940")' 'read DM940 x1'
    Add-Line 'var wire=new StreamWriter(client.GetStream());' 'Dim wire As New StreamWriter(client.GetStream())'
    Add-Line 'wire.Write("RD DM941");' 'wire.Write("RD DM941")' 'read DM941 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-WriterFlow {
    Start-Case
    Add-Line 'StreamWriter route=new StreamWriter("old.txt");' 'Private route As New StreamWriter("old.txt")'
    Add-Line 'TextWriter sink;' 'Private sink As TextWriter'
    Add-Line 'TextWriter auditCopy;' 'Private auditCopy As TextWriter'
    Add-Line 'void Open() {' 'Sub Open()'
    Add-Line 'this.route=new StreamWriter(peer.GetStream());' 'Me.route=New StreamWriter(peer.GetStream())'
    Add-Line 'sink=new StreamWriter(peer.GetStream());' 'sink=New StreamWriter(peer.GetStream())'
    Add-Line 'auditCopy=File.CreateText("log.txt");' 'auditCopy=File.CreateText("log.txt")'
    Add-Line '}' 'End Sub'
    Add-Line 'void Offline(){ route=File.AppendText("old.txt"); auditCopy=File.AppendText("log.txt"); }' 'Sub Offline() : route=File.AppendText("old.txt") : auditCopy=File.AppendText("log.txt") : End Sub'
    foreach($type in 'TextWriter','StreamWriter','Stream'){
        Add-Line "void Out$type($type target, string msg) {" "Sub Out$type(target As $type,msg As String)"
        Add-Line 'target.WriteLine(msg);' 'target.WriteLine(msg)'
        Add-Line '}' 'End Sub'
    }
    Add-Line 'void Free(TextWriter target){' 'Sub Free(target As TextWriter)'
    Add-Line 'target.WriteLine("RD EM950");' 'target.WriteLine("RD EM950")' 'read EM950 x1'
    Add-Line '}' 'End Sub'
    Add-Line 'void FixedText(TextWriter target){' 'Sub FixedText(target As TextWriter)'
    Add-Line 'target.WriteLine("RD EM968");' 'target.WriteLine("RD EM968")'
    Add-Line '}' 'End Sub'
    Add-Line 'void Run(){' 'Sub Run()'
    Add-Line 'route.WriteLine("RD EM951");' 'route.WriteLine("RD EM951")' 'read EM951 x1'
    Add-Line 'sink.WriteLine("RD EM952");' 'sink.WriteLine("RD EM952")' 'read EM952 x1'
    Add-Line 'auditCopy.WriteLine("RD EM959");' 'auditCopy.WriteLine("RD EM959")'
    Add-Line 'var origin=new StreamWriter(peer.GetStream());' 'Dim origin As New StreamWriter(peer.GetStream())'
    Add-Line 'TextWriter alias=origin;' 'Dim proxy As TextWriter=origin'
    Add-Line 'alias.WriteLine("RD EM953");' 'proxy.WriteLine("RD EM953")' 'read EM953 x1'
    Add-Line 'TextWriter other=MakeWriter();' 'Dim other As TextWriter=MakeWriter()'
    Add-Line 'other.WriteLine("RD EM954");' 'other.WriteLine("RD EM954")' 'read EM954 x1'
    Add-Line 'var disk=File.CreateText("store.txt");' 'Dim disk=File.CreateText("store.txt")'
    Add-Line 'TextWriter copy=disk;' 'Dim copy As TextWriter=disk'
    Add-Line 'copy.WriteLine("RD EM958");' 'copy.WriteLine("RD EM958")'
    Add-Line 'OutTextWriter(origin,"RD EM955");' 'OutTextWriter(origin,"RD EM955")' 'read EM955 x1'
    Add-Line 'OutTextWriter(copy,"RD EM965");' 'OutTextWriter(copy,"RD EM965")'
    Add-Line 'OutStreamWriter(origin,"RD EM956");' 'OutStreamWriter(origin,"RD EM956")' 'read EM956 x1'
    Add-Line 'OutStreamWriter(disk,"RD EM966");' 'OutStreamWriter(disk,"RD EM966")'
    Add-Line 'OutStream(peer.GetStream(),"RD EM957");' 'OutStream(peer.GetStream(),"RD EM957")' 'read EM957 x1'
    Add-Line 'OutStream(File.OpenWrite("test.txt"),"RD EM967");' 'OutStream(File.OpenWrite("test.txt"),"RD EM967")'
    Add-Line 'FixedText(copy);' 'FixedText(copy)'
    Add-Line 'FixedText(origin);' 'FixedText(origin)' 'read EM968 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-ChangingCycle([string]$form) {
    Start-Case
    if($form -eq 'frame'){
        Add-Line 'void RepeatFrame(string cmd,int left){' 'Sub RepeatFrame(cmd As String,left As Integer)'
        Add-Line 'if(left>0) RepeatFrame(cmd+"0",left-1);' 'If left>0 Then RepeatFrame(cmd & "0",left-1)'
        Add-Line 'port.Send(cmd);' 'port.Send(cmd)'
        Add-Line '}' 'End Sub'
        Add-Line 'void Run(){' 'Sub Run()'
        Add-Line 'RepeatFrame("RD DM1",2);' 'RepeatFrame("RD DM1",2)' @('read DM1 x1 conditional','read DM10 x1 conditional','read DM100 x1 conditional','?')
    }else{
        $next=if($form -eq 'pair'){'Advance'}else{'ReadNext'}
        Add-Line 'int ReadNext(int n,int left){' 'Function ReadNext(n As Integer,left As Integer) As Integer'
        Add-Line "if(left>0) return $next(n+1,left-1);" "If left>0 Then Return $next(n+1,left-1)"
        Add-Line 'return rack.ReadDevice(DeviceType.DM,n);' 'Return rack.ReadDevice(DeviceType.DM,n)'
        Add-Line '}' 'End Function'
        if($form -eq 'pair'){
            Add-Line 'int Advance(int p,int count){' 'Function Advance(p As Integer,count As Integer) As Integer'
            Add-Line 'return ReadNext(p+1,count-1);' 'Return ReadNext(p+1,count-1)'
            Add-Line '}' 'End Function'
        }
        Add-Line 'void Run(){' 'Sub Run()'
        if($form -eq 'pair'){
            Add-Line 'ReadNext(100,4);' 'ReadNext(100,4)' @('read DM100 conditional','read DM102 conditional','read DM104 conditional','?')
        }else{
            Add-Line 'ReadNext(100,3);' 'ReadNext(100,3)' @('read DM100 conditional','read DM101 conditional','read DM102 conditional','read DM103 conditional','?')
        }
    }
    Add-Line '}' 'End Sub'
    Invoke-Case -recursive -reason PARAMETER_OPEN
}
function Test-EarlyExit {
    Start-Case
    Add-Line 'void Run(bool more,bool stopNow){' 'Sub Run(more As Boolean,stopNow As Boolean)'
    Add-Line 'string q="RD DM6";' 'Dim q As String="RD DM6"'
    foreach($op in 'try','sub','return'){
        Add-Line 'q="RD DM6";' 'q="RD DM6"'
        Add-Line 'while(more){' 'While more'
        Add-Line 'line.Send(q);' 'line.Send(q)' '?'
        Add-Line 'try {' 'Try'
        Add-Line 'q+="2";' 'q &= "2"'
        switch($op){
            'try' {Add-Line 'if(stopNow) continue;' 'If stopNow Then Exit Try'}
            'sub' {Add-Line 'if(stopNow) return;' 'If stopNow Then Exit Sub'}
            'return' {Add-Line 'if(stopNow) return;' 'If stopNow Then Return'}
        }
        Add-Line 'q="RD DM6";' 'q="RD DM6"'
        Add-Line '} catch {}' 'Catch : End Try'
        Add-Line '}' 'End While'
    }
    Add-Line '}' 'End Sub'
    Add-Line 'int NextValue(bool more,bool stopNow){' 'Function NextValue(more As Boolean,stopNow As Boolean) As Integer'
    Add-Line 'var text="RD MR9";' 'Dim text="RD MR9"'
    Add-Line 'while(more){' 'While more'
    Add-Line 'port.Send(text);' 'port.Send(text)' '?'
    Add-Line 'text+="4";' 'text &= "4"'
    Add-Line 'if(stopNow) return 0;' 'If stopNow Then Exit Function'
    Add-Line 'text="RD MR9";' 'text="RD MR9"'
    Add-Line '}' 'End While'
    Add-Line 'return 1; }' 'Return 1 : End Function'
    Invoke-Case -reason LOOP_VALUE_UNKNOWN
}
function Test-BackJump {
    Start-Case
    Add-Line 'void Run(bool more){' 'Sub Run(more As Boolean)'
    Add-Line 'var q="RD MR3";' 'Dim q="RD MR3"'
    Add-Line 'again:' 'again:'
    Add-Line 'wire.Send(q);' 'wire.Send(q)' '?'
    Add-Line 'wire.Send("RD EM975");' 'wire.Send("RD EM975")' 'read EM975 x1'
    Add-Line 'q+="6";' 'q &= "6"'
    Add-Line 'if(more) goto again;' 'If more Then GoTo again'
    Add-Line 'q="RD DM976";' 'q="RD DM976"'
    Add-Line 'wire.Send(q);' 'wire.Send(q)' 'read DM976 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case -reason LOOP_VALUE_UNKNOWN
}
function Test-FrameChoice {
    Start-Case
    Add-Line 'void Run(bool fast){' 'Sub Run(fast As Boolean)'
    Add-Line 'string q=fast ? "RD DM381" : "RD DM382";' 'Dim q As String=If(fast,"RD DM381","RD DM382")'
    Add-Line 'plc.Ask(q);' 'plc.Ask(q)' @('read DM381 x1 conditional','read DM382 x1 conditional')
    Add-Line 'var msg=fast ? "RD DM481" : "RD DM482";' 'Dim msg=If(fast,"RD DM481","RD DM482")'
    Add-Line 'wire.Send(msg);' 'wire.Send(msg)' @('read DM481 x1 conditional','read DM482 x1 conditional')
    Add-Line 'q=fast ? "RD DM581" : "RD DM582";' 'q=If(fast,"RD DM581","RD DM582")'
    Add-Line 'remote.RoundTrip(q);' 'remote.RoundTrip(q)' @('read DM581 x1 conditional','read DM582 x1 conditional')
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-OutputCalls([string]$address){
    Start-Case
    Add-Line 'void A(){' 'Sub A()'
    Add-Line 'LogHelper.WriteLog("RD DM701");' 'LogHelper.WriteLog("RD DM711")'
    Add-Line 'Logger.Instance.Write("RD DM702");' 'Logger.Instance.Write("RD DM712")'
    Add-Line 'LogManager.GetCurrentClassLogger().Debug("RD DM703");' 'LogManager.GetCurrentClassLogger().Debug("RD DM703")'
    Add-Line 'Console.Error.WriteLine("RD DM704");' 'Console.Error.WriteLine("RD DM713")'
    Add-Line 'Log("RD DM705");' 'Log("RD DM705")' '?'
    Add-Line 'ShowStatus("RD DM706");' 'ShowStatus("RD DM714")' '?'
    Add-Line 'mainForm.ShowLog("RD DM707");' 'mainForm.ShowLog("RD DM707")' '?'
    Add-Line 'PrintLog("RD DM708");' 'PrintLog("RD DM708")' '?'
    Add-Line 'DisplayMessage("RD DM709");' 'DisplayMessage("RD DM709")' '?'
    Add-Line 'var c="RD DM00715";' 'Dim c="RD DM00715"'
    Add-Line 'statusLabel.SetText(c);' 'statusLabel.SetText(c)'
    Add-Line 'WarnUser(c);' 'WarnUser(c)' '?'
    Add-Line 'Console.Out.WriteLine(c);' 'Console.Out.WriteLine(c)'
    Add-Line 'logWriter2.WriteLine(c);' 'logWriter2.WriteLine(c)'
    Add-Line 'plc.ReadLog("RD DM720");' 'plc.ReadLog("RD DM720")' '?'
    Add-Line 'ShowStatus("ready");' 'ShowStatus("ready")'
    Add-Line '}' 'End Sub'
    Invoke-Case -outputLadder $address -reason LOG_OR_DISPLAY_UNKNOWN
}
function Test-OutputBodies {
    Start-Case
    Add-Line 'void ShowStatus(string s){ lblStatus.Text=s; }' 'Sub ShowStatus(s As String) : lblStatus.Text=s : End Sub'
    Add-Line 'void Echo(string s){ Logger.Instance.Write(s); }' 'Sub Echo(s As String) : Logger.Instance.Write(s) : End Sub'
    Add-Line 'void Save(string s){ File.AppendAllText(path,s); }' 'Sub Save(s As String) : File.AppendAllText(path,s) : End Sub'
    Add-Line 'void SendLog(string s){ line.Send(s); }' 'Sub SendLog(s As String) : line.Send(s) : End Sub'
    Add-Line 'void ShowStatus(string s,int level){ Logger.Instance.Write(s); line.Send(s); }' 'Sub ShowStatus(s As String,level As Integer) : Logger.Instance.Write(s) : line.Send(s) : End Sub'
    Add-Line 'void A(){' 'Sub A()'
    Add-Line 'ShowStatus("RD DM731");' 'ShowStatus("RD DM731")'
    Add-Line 'Echo("RD DM732");' 'Echo("RD DM732")'
    Add-Line 'Save("RD DM733");' 'Save("RD DM733")'
    Add-Line 'SendLog("RD DM734");' 'SendLog("RD DM734")' 'read DM734 x1'
    Add-Line 'ShowStatus("RD DM735",1);' 'ShowStatus("RD DM735",1)' 'read DM735 x1'
    Add-Line 'DisplayMessage("RD DM735");' 'displaymessage("RD DM735")' '?'
    Add-Line 'GetChannel(logger).Send("RD DM736");' 'GetChannel(logger).Send("RD DM736")' 'read DM736 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case -paired -reason LOG_OR_DISPLAY_UNKNOWN
}
function Test-OutputContextFactory {
    Start-Case
    Add-Line 'void Run(){' 'Sub Run()'
    Add-Line 'Logger.ForContext("Subsystem", "device").Write("RD DM630");' 'Logger.ForContext("Subsystem", "device").Write("RD DM630")'
    Add-Line 'Serilog.Log.ForContext("Subsystem", "device").Information("RD DM631");' 'Serilog.Log.ForContext("Subsystem", "device").Information("RD DM631")'
    Add-Line 'Logger.Instance.ForContext("a", "b").ForContext("c", "d").Write("RD DM636");' 'Logger.Instance.ForContext("a", "b").ForContext("c", "d").Write("RD DM636")'
    Add-Line 'port.ForContext("Subsystem", "device").Send("RD DM632");' 'port.ForContext("Subsystem", "device").Send("RD DM632")' 'read DM632 x1'
    Add-Line 'dataLogger.Link.ForContext("Subsystem", "device").Send("RD DM633");' 'dataLogger.Link.ForContext("Subsystem", "device").Send("RD DM633")' 'read DM633 x1'
    Add-Line 'GetChannel(Logger).ForContext("Subsystem", "device").Send("RD DM634");' 'GetChannel(Logger).ForContext("Subsystem", "device").Send("RD DM634")' 'read DM634 x1'
    Add-Line 'Logger.ForContext.Send("RD DM635");' 'Logger.ForContext.Send("RD DM635")' 'read DM635 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case -paired
}
function Test-TypedSerilogContext {
    Start-Case
    Add-Line 'private Serilog.ILogger _logger = Serilog.Log.Logger;' 'Private _logger As Serilog.ILogger = Serilog.Log.Logger'
    Add-Line 'void Logs(){' 'Sub Logs()'
    Add-Line 'Serilog.ILogger appLogger = Serilog.Log.Logger;' 'Dim appLogger As Serilog.ILogger = Serilog.Log.Logger'
    Add-Line 'appLogger.ForContext("Machine", "demo").Information("RD DM655");' 'appLogger.ForContext("Machine", "demo").Information("RD DM655")'
    Add-Line '_logger.ForContext("Machine", "demo").Information("RD DM656");' '_logger.ForContext("Machine", "demo").Information("RD DM656")'
    Add-Line 'appLogger.ForContext("Machine", "demo").Send("RD DM657");' 'appLogger.ForContext("Machine", "demo").Send("RD DM657")' 'read DM657 x1'
    Add-Line '}' 'End Sub'
    Add-Line 'void Transport(){' 'Sub Transport()'
    Add-Line 'Vendor.IChannel appLogger = Connect();' 'Dim appLogger As Vendor.IChannel = Connect()'
    Add-Line 'Vendor.ILogger _logger = Connect();' 'Dim _logger As Vendor.ILogger = Connect()'
    Add-Line 'Vendor.Serilog.ILogger other = Connect();' 'Dim other As Vendor.Serilog.ILogger = Connect()'
    Add-Line 'appLogger.ForContext("Machine", "demo").Send("RD DM658");' 'appLogger.ForContext("Machine", "demo").Send("RD DM658")' 'read DM658 x1'
    Add-Line '_logger.ForContext("Machine", "demo").Information("RD DM659");' '_logger.ForContext("Machine", "demo").Information("RD DM659")' 'read DM659 x1'
    Add-Line 'other.ForContext("Machine", "demo").Information("RD DM660");' 'other.ForContext("Machine", "demo").Information("RD DM660")' 'read DM660 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case -paired
}
function Test-OutputReceiverChain {
    Start-Case
    Add-Line 'void Run(){' 'Sub Run()'
    Add-Line 'dataLogger.Link.Send("RD DM742");' 'dataLogger.Link.Send("RD DM742")' 'read DM742 x1'
    Add-Line 'console.Port.Send("RD DM744");' 'console.Port.Send("RD DM744")' 'read DM744 x1'
    Add-Line 'dataLogger.Link.Current.Send("RD DM746");' 'dataLogger.Link.Current.Send("RD DM746")' 'read DM746 x1'
    Add-Line 'console.Port.Default.Out.Send("RD DM748");' 'console.Port.Default.Out.Send("RD DM748")' 'read DM748 x1'
    Add-Line 'Logger.Instance.Current.Send("RD DM750");' 'Logger.Instance.Current.Send("RD DM750")'
    Add-Line 'Console.Error.Out.Send("RD DM752");' 'Console.Error.Out.Send("RD DM752")'
    Add-Line '}' 'End Sub'
    Invoke-Case -paired
}
function Test-ReceiverWords {
    Start-Case
    Add-Line 'void Run(){' 'Sub Run()'
    $n=8600
    foreach($call in 'logicPlc.Send','displayLink.Send','plc.SendWithTrace','screenPlc.Send','debugPort.Send','plc.WriteDisplay','trace_line.Send','logic.Send','plc.Localize'){
        $expr=$call+'("RD EM'+(++$n)+'")'
        Add-Line ($expr+';') $expr "read EM$n x1"
    }
    foreach($receiver in 'logWriter','traceLog','debugLogger','fileWriter','trace_writer','debug_writer','myLogger','my_console','Console','Debug','Trace'){
        $expr=$receiver+'.WriteLine("RD DM8620")'
        Add-Line ($expr+';') $expr
    }
    Add-Line 'MessageBox.Show("RD DM8621");' 'MsgBox("RD DM8621")'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-StreamOrigins {
    Start-Case
    Add-Line 'void SendAll(Stream incoming, string path) {' 'Sub SendAll(incoming As Stream, path As String)'
    Add-Line 'var pen = new StreamWriter(client.GetStream());' 'Dim pen As New StreamWriter(client.GetStream())'
    Add-Line 'pen.WriteLine("RD DM8101");' 'pen.WriteLine("RD DM8101")' 'read DM8101 x1'
    Add-Line 'StreamWriter writer = new StreamWriter(client.GetStream()) { AutoFlush=true };' 'Dim writer As New StreamWriter(client.GetStream()) With {.AutoFlush=True}'
    Add-Line 'writer.Write("RD DM8102\r");' 'writer.Write("RD DM8102" & vbCr)' 'read DM8102 x1'
    Add-Line 'using(var tx=new StreamWriter(client.GetStream())) {' 'Using tx As New StreamWriter(client.GetStream())'
    Add-Line 'tx.WriteLine("WR EM8103 1");' 'tx.WriteLine("WR EM8103 1")' 'write EM8103 x1 conditional'
    Add-Line '}' 'End Using'
    Add-Line 'Stream link=client.GetStream();' 'Dim link As Stream=client.GetStream()'
    Add-Line 'var wire=new StreamWriter(link);' 'Dim wire=New StreamWriter(link)'
    Add-Line 'wire.WriteLine("RD DM8104");' 'wire.WriteLine("RD DM8104")' 'read DM8104 x1'
    Add-Line 'var wrap=new StreamWriter(incoming);' 'Dim wrap=New StreamWriter(incoming)'
    Add-Line 'wrap.WriteLine("RD DM8105");' 'wrap.WriteLine("RD DM8105")' 'read DM8105 x1'
    Add-Line 'var secure=new StreamWriter(new SslStream(incoming));' 'Dim secure=New StreamWriter(New SslStream(incoming))'
    Add-Line 'secure.WriteLine("RD DM8106");' 'secure.WriteLine("RD DM8106")' 'read DM8106 x1'
    Add-Line 'var serial=new StreamWriter(port.BaseStream);' 'Dim serial=New StreamWriter(port.BaseStream)'
    Add-Line 'serial.WriteLine("RD DM8107");' 'serial.WriteLine("RD DM8107")' 'read DM8107 x1'
    Add-Line 'var disk=File.Create(path);' 'Dim disk=File.Create(path)'
    Add-Line 'var local=new StreamWriter(disk);' 'Dim local=New StreamWriter(disk)'
    Add-Line 'local.WriteLine("RD DM8110");' 'local.WriteLine("RD DM8110")'
    Add-Line 'var save=new StreamWriter(path);' 'Dim save As New StreamWriter(path)'
    Add-Line 'save.Write("RD DM8111");' 'save.Write("RD DM8111")'
    Add-Line 'var cache=new MemoryStream();' 'Dim cache As New MemoryStream()'
    Add-Line 'var cached=new StreamWriter(cache);' 'Dim cached=New StreamWriter(cache)'
    Add-Line 'cached.WriteLine("RD DM8112");' 'cached.WriteLine("RD DM8112")'
    Add-Line 'using(var tmp=new StreamWriter(File.OpenWrite(path))) {' 'Using tmp=New StreamWriter(File.OpenWrite(path))'
    Add-Line 'tmp.WriteLine("RD DM8113");' 'tmp.WriteLine("RD DM8113")'
    Add-Line '}' 'End Using'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-ReceiverScope([bool]$reverse){
    Start-Case
    Add-Line 'void Run(string path) {' 'Sub Run(path As String)'
    Add-Line 'var peer=new HostLink("example");' 'Dim peer As New HostLink("example")'
    foreach($disk in $reverse,(!$reverse)){
        if($disk){
            Add-Line 'if (Config.Trace) {' 'If Config.Trace Then'
            Add-Line 'var item=File.CreateText(path);' 'Dim item=File.CreateText(path)'
            Add-Line 'item.WriteLine("RD DM8120");' 'item.WriteLine("RD DM8120")'
            Add-Line '}' 'End If'
        }else{
            Add-Line 'for(int i=0;i<1;i++) {' 'For i As Integer=0 To 0'
            Add-Line 'var item=peer;' 'Dim item=peer'
            Add-Line 'item.WriteLine("RD DM8121");' 'item.WriteLine("RD DM8121")' 'read DM8121 x1'
            Add-Line '}' 'Next'
        }
    }
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-RecursiveCalls {
    Start-Case
    Add-Line 'int Sample(DeviceType a,int p,bool retry) {' 'Function Sample(a As DeviceType,p As Integer,retry As Boolean) As Integer'
    Add-Line 'if(retry) return Sample(a,0,false);' 'If retry Then Return Sample(a,0,False)' 'read EM0'
    Add-Line 'return rack.ReadDevice(a,p);' 'Return rack.ReadDevice(a,p)'
    Add-Line '}' 'End Function'
    Add-Line 'void Relay(string frame,bool first) {' 'Sub Relay(frame As String, first As Boolean)'
    Add-Line 'if(first) Relay("RD DM8131",false);' 'If first Then Relay("RD DM8131",False)' 'read DM8131 x1'
    Add-Line 'wire.Send(frame);' 'wire.Send(frame)'
    Add-Line '}' 'End Sub'
    Add-Line 'void Run() {' 'Sub Run()'
    Add-Line 'Sample(DeviceType.EM,8132,true);' 'Sample(DeviceType.EM,8132,True)' 'read EM8132'
    Add-Line 'Relay("RD DM8133",true);' 'Relay("RD DM8133",True)' 'read DM8133 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-VariableCommands {
    Start-Case
    Add-Line 'void Run() {' 'Sub Run()'
    Add-Line 'var cmd=$"RD DM{Config.Offset}";' 'Dim cmd=$"RD DM{Config.Offset}"'
    Add-Line 'bus.SendAndReceive(cmd);' 'bus.SendAndReceive(cmd)' '?'
    Add-Line 'wire.Send(cmd);' 'wire.Send(cmd)' '?'
    Add-Line 'string req="RD EM"+Settings.Pos;' 'Dim req As String="RD EM" & Settings.Pos'
    Add-Line 'bus.CustomPoll(req);' 'bus.CustomPoll(req)' '?'
    Add-Line 'string other="RD EM8141";' 'Dim other As String="RD EM8141"'
    Add-Line 'bus.Ask(other);' 'bus.Ask(other)' 'read EM8141 x1'
    Add-Line 'history.Add(cmd);' 'history.Add(cmd)'
    Add-Line '}' 'End Sub'
    Invoke-Case -reason COMMAND_ADDRESS
}
function Test-NestedExit {
    Start-Case
    Add-Line 'void Run(bool busy,bool skip,bool halt) {' 'Sub Run(busy As Boolean,skip As Boolean,halt As Boolean)'
    Add-Line 'var cmd="RD DM7";' 'Dim cmd="RD DM7"'
    foreach($jump in 'loop','exit','return','throw','local'){
        Add-Line 'cmd="RD DM7";' 'cmd="RD DM7"'
        Add-Line 'while(busy) {' 'While busy'
        Add-Line 'if(skip) cmd+="5";' 'If skip Then cmd &= "5"'
        Add-Line 'for(int n=0;n<2;n++) {' 'For n As Integer=0 To 1'
        switch($jump){
            'loop' {Add-Line 'if(halt) goto tail;' 'If halt Then Continue While'}
            'exit' {Add-Line 'if(halt) goto finish;' 'If halt Then Exit While'}
            'return' {Add-Line 'if(halt) return;' 'If halt Then Return'}
            'throw' {Add-Line 'if(halt) throw new Exception();' 'If halt Then Throw New Exception()'}
            'local' {Add-Line 'if(halt) break;' 'If halt Then Exit For'}
        }
        Add-Line '}' 'Next'
        $expect=if($jump -eq 'local'){@('read DM7 x1 conditional','read DM75 x1 conditional')}else{'?'}
        Add-Line 'wire.Send(cmd);' 'wire.Send(cmd)' $expect
        Add-Line 'cmd="RD DM7";' 'cmd="RD DM7"'
        if($cs -and $jump -eq 'loop'){Add-Line 'tail: ;' ''}
        Add-Line '}' 'End While'
        if($cs -and $jump -eq 'exit'){Add-Line 'finish: ;' ''}
    }
    Add-Line '}' 'End Sub'
    Invoke-Case -reason LOOP_VALUE_UNKNOWN
}
function Test-CatchValue {
    Start-Case
    Add-Line 'void Run(bool active) {' 'Sub Run(active As Boolean)'
    Add-Line 'var q="RD EM8";' 'Dim q="RD EM8"'
    foreach($form in 'call','throw','loop'){
        Add-Line 'q="RD EM8";' 'q="RD EM8"'
        if($form -eq 'loop'){Add-Line 'while(active) {' 'While active'}
        Add-Line 'try {' 'Try'
        Add-Line 'q+="6";' 'q &= "6"'
        if($form -eq 'throw'){Add-Line 'if(active) throw new Exception();' 'If active Then Throw New Exception()'}
        else{Add-Line 'Inspect();' 'Inspect()'}
        Add-Line 'q="RD EM8";' 'q="RD EM8"'
        Add-Line '} catch {}' 'Catch : End Try'
        $expected=if($form -eq 'loop'){'?'}else{@('read EM8 x1 conditional','read EM86 x1 conditional')}
        Add-Line 'wire.Send(q);' 'wire.Send(q)' $expected
        if($form -eq 'loop'){Add-Line '}' 'End While'}
    }
    Add-Line '}' 'End Sub'
    Invoke-Case -reason LOOP_VALUE_UNKNOWN
}
function Test-DisplayAndAssertions {
    Start-Case
    Add-Line 'void Run(string response) {' 'Sub Run(response As String)'
    foreach($expr in 'Assert.AreEqual("RD EM8201",response)','Assert.Equal("RD EM8202",response)',
        'Assert.That("RD EM8203")','history.AddLast("RD DM8204")','history.AddFirst("RD DM8205")',
        'cache.TryAdd("RD DM8206",1)','MsgBox("RD DM8207")','toolTip.SetToolTip(btn,"RD DM8208")',
        'MessageBox.Show("RD DM8209")','ShowMessage("RD DM8210")','label.Text="RD DM8211"','Debug.Assert("RD DM8212")'){
        Add-Line ($expr+';') $expr
    }
    Add-Line 'map.TryGetValue("RD DM8213",out var x);' 'map.TryGetValue("RD DM8213",x)'
    Add-Line 'int.TryParse("RD DM8214",out var y);' 'Integer.TryParse("RD DM8214",y)'
    Add-Line 'queue.Enqueue("RD DM8215");' 'queue.Enqueue("RD DM8215")' 'read DM8215 x1'
    Add-Line 'queue.Push("RD DM8216");' 'queue.Push("RD DM8216")' 'read DM8216 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-SharedOutputs([switch]$split) {
    Start-Case
    $code.Clear()
    Add-Line 'class Parent {' 'Class Parent'
    Add-Line 'protected StreamWriter pen=new StreamWriter("a.txt");' 'Protected pen As New StreamWriter("a.txt")'
    Add-Line '}' 'End Class'
    Add-Line 'static class Vault {' 'Module Vault'
    Add-Line 'public static StreamWriter sink=File.CreateText("b.txt");' 'Public sink As StreamWriter=File.CreateText("b.txt")'
    Add-Line 'public static StreamWriter net {get;set;} = new StreamWriter(client.GetStream());' 'Public Property net As StreamWriter=New StreamWriter(client.GetStream())'
    Add-Line 'public static StreamWriter disk {get;set;} = File.AppendText("c.txt");' 'Public Property disk As StreamWriter=File.AppendText("c.txt")'
    Add-Line 'public static StreamWriter copy { get { return sink; } }' 'Public ReadOnly Property copy As StreamWriter'
    if(!$cs){
        Add-Line '' 'Get'
        Add-Line '' 'Return sink'
        Add-Line '' 'End Get'
        Add-Line '' 'End Property'
    }
    Add-Line 'public static StreamWriter unknown;' 'Public unknown As StreamWriter'
    Add-Line '}' 'End Module'
    if($split){$members=$code.ToArray();$code.Clear()}
    Add-Line 'class Node : Parent {' 'Class Node'
    if(!$cs){Add-Line '' 'Inherits Parent'}
    Add-Line 'static StreamWriter local=File.AppendText("d.txt");' 'Private Shared local As StreamWriter=File.AppendText("d.txt")'
    Add-Line 'void Run() {' 'Sub Run()'
    Add-Line 'pen.WriteLine("RD DM8220");' 'pen.WriteLine("RD DM8220")'
    Add-Line 'Vault.sink.WriteLine("RD DM8221");' 'Vault.sink.WriteLine("RD DM8221")'
    if(!$cs){Add-Line '' 'sink.WriteLine("RD DM8222")'}
    Add-Line 'Node.local.Write("RD DM8223");' 'Node.local.Write("RD DM8223")'
    Add-Line 'var syn=TextWriter.Synchronized(local);' 'Dim syn=TextWriter.Synchronized(local)'
    Add-Line 'syn.WriteLine("RD DM8224");' 'syn.WriteLine("RD DM8224")'
    Add-Line 'Vault.disk.Write("RD DM8225");' 'Vault.disk.Write("RD DM8225")'
    Add-Line 'Vault.net.WriteLine("RD DM8226");' 'Vault.net.WriteLine("RD DM8226")' 'read DM8226 x1'
    Add-Line 'var live=TextWriter.Synchronized(Vault.net);' 'Dim live=TextWriter.Synchronized(Vault.net)'
    Add-Line 'live.WriteLine("RD DM8227");' 'live.WriteLine("RD DM8227")' 'read DM8227 x1'
    Add-Line 'Vault.copy.WriteLine("RD DM8228");' 'Vault.copy.WriteLine("RD DM8228")'
    Add-Line 'Vault.unknown.WriteLine("RD DM8229");' 'Vault.unknown.WriteLine("RD DM8229")' 'read DM8229 x1'
    Add-Line '}' 'End Sub'
    if($split){Invoke-Case $members -declarationsOnly}else{Invoke-Case}
}
function Test-OneLine {
    Start-Case
    Add-Line 'void A(){ rack.ReadDevice(DeviceType.FM,8231); }' 'Sub A() : rack.ReadDevice(DeviceType.FM,8231) : End Sub' 'read FM8231'
    Add-Line 'int B(){ return rack.ReadDevice(DeviceType.EM,8232); }' 'Function B() As Integer : Return rack.ReadDevice(DeviceType.EM,8232) : End Function' 'read EM8232'
    Add-Line 'void C(){ wire.Send("RD DM8233"); }' 'Sub C() : wire.Send("RD DM8233") : End Sub' 'read DM8233 x1'
    Invoke-Case
}
function Test-CustomRelay {
    Start-Case
    Add-Line 'string QueryNode(string msg){' 'Function QueryNode(msg As String) As String'
    Add-Line 'return plc.SendAndReceive(msg);' 'Return plc.SendAndReceive(msg)'
    Add-Line '}' 'End Function'
    Add-Line 'void Run(){' 'Sub Run()'
    Add-Line 'QueryNode("RD EM8241");' 'QueryNode("RD EM8241")' 'read EM8241 x1'
    Add-Line 'QueryNode("WR FM8242 5");' 'QueryNode("WR FM8242 5")' 'write FM8242 x1'
    Add-Line 'QueryNode(Pick());' 'QueryNode(Pick())' '?'
    Add-Line '}' 'End Sub'
    Invoke-Case
}
function Test-Predicates {
    Start-Case
    Add-Line 'void Run(string response){' 'Sub Run(response As String)'
    foreach($expr in 'Regex.IsMatch(response,"RD DM8251")','Regex.Match(response,"RD DM8252")','Regex.Replace(response,"RD DM8253","")'){
        Add-Line ($expr+';') $expr
    }
    Add-Line 'list.Exists(t=>t=="RD DM8254");' 'list.Exists(Function(t) t="RD DM8254")'
    Add-Line 'list.Any(t=>t.Equals("RD DM8255"));' 'list.Any(Function(t) t.Equals("RD DM8255"))'
    Add-Line 'wire.Send("RD DM8256");' 'wire.Send("RD DM8256")' 'read DM8256 x1'
    Add-Line '}' 'End Sub'
    Invoke-Case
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
        # R7 keeps unknown TextWriter destinations and names with a log prefix.
        if($name -in 'field','local','LogBuffer'){Add-Line ($expr+';') $expr 'write DM7301 x1'}
        else{Add-Line ($expr+';') $expr}
    }
    Add-Line 'dst.Write("RD EM7302");' 'dst.Write("RD EM7302")' 'read EM7302 x1'
    # An unbound Stream can be a connection. A known file is still excluded.
    Add-Line 'data.Write("RD EM7303");' 'data.Write("RD EM7303")' 'read EM7303 x1'
    Add-Line 'Stream saved=File.OpenWrite("copy2.bin");' 'Dim saved As Stream=File.OpenWrite("copy2.bin")'
    Add-Line 'saved.Write("RD EM7303");' 'saved.Write("RD EM7303")'
    Add-Line 'this.field.Write("RD EM7304");' 'Me.field.Write("RD EM7304")' 'read EM7304 x1'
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
    Add-Line 'tmp.WriteLine("RD DM7308");' 'tmp.WriteLine("RD DM7308")' 'read DM7308 x1 conditional'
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
    foreach($lang in 'cs','vb'){
        $cs=$lang -eq 'cs'
        Test-OutputCalls DM1
        Test-OutputCalls DM715
    }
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
        Test-StreamOrigins
        Test-ReceiverScope $false
        Test-ReceiverScope $true
        Test-RecursiveCalls
        Test-VariableCommands
        Test-NestedExit
        Test-CatchValue
        Test-DisplayAndAssertions
        Test-SharedOutputs
        Test-SharedOutputs -split
        Test-OneLine
        Test-CustomRelay
        Test-Predicates
        Test-WriterPaths
        Test-WriterFlow
        foreach($form in 'self','frame','pair'){Test-ChangingCycle $form}
        Test-EarlyExit
        Test-BackJump
        Test-FrameChoice
        Test-ReceiverWords
        Test-OutputBodies
        Test-OutputReceiverChain
        Test-OutputContextFactory
        Test-TypedSerilogContext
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
