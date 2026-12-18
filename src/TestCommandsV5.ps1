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
function Invoke-Case {
    Add-Line '}' 'End Class'
    $script:runs++
    $file=Join-Path $app "node.$lang"
    Add-File $file ($code -join "`n")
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
    $n=@($want -match ' \?$').Count
    $r=$want.Count-$n
    Assert-Result (@($rows -match "^APP: .*refs=$r; unsupported=0; unresolved=$n; .*skipped=0; cap=NO").Count -eq 1) 'application totals'
    Assert-Result ($rows -contains "UNRESOLVED_PATHS=$n") 'unresolved count'
    Assert-Result ($rows -contains 'PARTIAL=0') 'partial'
    Assert-Result (@($rows -match '^REGISTERED=0 ').Count -eq 1) 'unexpected registrations'
    Assert-Result (@($rows -match '^PLC: candidates=1; parsed=1; refs=1; unsupported=3; .*skipped=0; cap=NO').Count -eq 1) 'ladder totals'
    Assert-Result (@($rows -match '^PLC_REF DM481 panel\.MNM:1 ').Count -eq 1) 'mnemonic'
    foreach($line in 'UNSUPPORTED_EXTENSION_COUNT .old=2','UNSUPPORTED_EXTENSION_COUNT (none)=1',
        'UNSUPPORTED_EXTENSION map.OLD','UNSUPPORTED_EXTENSION two.old','UNSUPPORTED_EXTENSION README'){
        Assert-Result ($rows -ccontains "PLC $line") $line
    }
    $script:references+=$r
    $script:unknown+=$n
    Remove-Item -LiteralPath $file
    [void]$owned.Remove($file)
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
