$ErrorActionPreference='Stop'
$utf8=[Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding=$utf8
$OutputEncoding=$utf8
$out=(Get-Item -LiteralPath (Join-Path $PSScriptRoot '..\out')).FullName
if((Get-Item -LiteralPath $out).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'OUT_LINK'}
$exe=Join-Path $out 'PulsarProbeV4.exe'
$root=Join-Path $out ('test-v4-'+[Guid]::NewGuid().ToString('N'))
$lad=Join-Path $root 'ladder'
$app=Join-Path $root 'app'
$created=[Collections.Generic.List[string]]::new()
$script:runs=0
$script:checks=0
$script:negative=0
function Assert-Probe([bool]$ok,[string]$label){
    if(!$ok){throw "FAIL $label`n$script:report"}
    $script:checks++
}
function Invoke-Fixture([string]$vb,[string]$plc='MOV K1 DM99999',[string]$cs='',[string]$catalogText=''){
    $script:runs++
    $inputs=@{'sample.vb'=$vb; 'sample.cs'=$cs; 'catalog.vb'=$catalogText; 'synthetic.mnemonic'=$plc}
    $hashes=@{}
    foreach($file in $inputs.Keys){
        $dir=if($file -like '*.mnemonic'){$lad}else{$app}
        $path=Join-Path $dir $file
        if($inputs[$file].Length -eq 0){continue}
        $enc=if($dir -eq $lad){[Text.Encoding]::Unicode}else{$utf8}
        $stream=[IO.File]::Open($path,[IO.FileMode]::CreateNew)
        $created.Add($path)
        $writer=[IO.StreamWriter]::new($stream,$enc)
        try{$writer.Write($inputs[$file])}finally{$writer.Dispose()}
        $hashes[$path]=(Get-FileHash -LiteralPath $path).Hash
    }
    $script:report=(& $exe --ladder $lad --app $app) -join "`n"
    Assert-Probe ($LASTEXITCODE -eq 0 -and $script:report.Contains('番地の表記一致・互換未確認')) "run $script:runs"
    foreach($path in $hashes.Keys){
        Assert-Probe ((Get-FileHash -LiteralPath $path).Hash -eq $hashes[$path]) 'unchanged input'
        Remove-Item -LiteralPath $path
        [void]$created.Remove($path)
    }
}
function Assert-Report([string]$pattern){
    Assert-Probe ([regex]::IsMatch($script:report,'(?m)'+$pattern)) $pattern
}
function Assert-Counts([int]$refs,[int]$unknown,[int]$registered=0){
    Assert-Report "^APP: .* refs=$refs; .*unresolved=$unknown; .*skipped=0; cap=NO"
    Assert-Report "^REGISTERED=$registered "
    Assert-Probe ([regex]::Matches($script:report,'(?m)^(?:APP_REF|REGISTERED) ').Count -eq $refs) 'reference count'
    if($script:report -match '(?m)^MATCH=0;'){Assert-Report '^MATCH=0;.*\n接続していない証明ではありません$'}
}
function Assert-Ref([string]$key,[string]$mode,[int]$line,[string]$trace='',[string]$file='sample.vb'){
    $type=if($mode -eq 'registered'){'REGISTERED'}else{'APP_REF'}
    $anchor=[regex]::Escape("$type $key ${file}:$line [$mode ")
    Assert-Report ("^"+$anchor+'.*'+$trace+'[^\n]*\]$')
}
function Assert-Negative([string]$body,[string]$reason,[int]$count=1,[int]$paths=$count){
    Invoke-Fixture $body
    Assert-Counts 0 $count
    Assert-Report "^UNRESOLVED_$reason=$paths$"
    $script:negative++
}
function Get-Line([string]$body,[string]$needle){
    $before=$body.IndexOf($needle,[StringComparison]::Ordinal)
    if($before -lt 0){throw "missing marker $needle"}
    return ($body.Substring(0,$before) -split "`n").Length
}
function Get-Signature {
    return ([regex]::Matches($script:report,'(?m)^(?:MATCH=|TYPE_CHECK=|REGISTERED=|UNRESOLVED_).*|^APP: .*?(?=; bytes_read)') | ForEach-Object {$_.Value}) -join '|'
}
try {
    foreach($dir in @($root,$lad,$app)){
        [void](New-Item -ItemType Directory -Path $dir)
        $created.Add($dir)
    }
    Assert-Probe ((& $exe --version) -eq '0.4.1-probe') 'version'
    # Read the original fixture literals as data only.
    $reference=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'TestProbeV3.reference.ps1'))
    $blocks=[regex]::Matches($reference,'(?ms)^\$(ladder|source)=@''\r?\n(.*?)\r?\n''@')
    Assert-Probe ($blocks.Count -eq 2) 'reference literals'
    $legacyPlc=$blocks[0].Groups[2].Value
    $legacyVb=$blocks[1].Groups[2].Value
    Invoke-Fixture $legacyVb $legacyPlc
    Assert-Counts 5 4
    Assert-Report '^MATCH=3; LADDER_ONLY=8; APP_ONLY=1$'
    Assert-Report '^TYPE_CHECK=1; BASE_CHECK=1$'
    Assert-Report '^MATCH DM19411 '
    Assert-Report '^MATCH DM19421 '
    Assert-Report '^MATCH EM19471 '
    Assert-Report '^TYPE_CHECK DM19451 '
    Assert-Report '^BASE_CHECK DM19431 .+担当.*確認.*？$'
    Assert-Ref DM19411 write 4
    Assert-Ref DM19421 read 5
    Assert-Ref DM19431 write 6
    Assert-Ref DM19451 read 8
    Assert-Ref EM19471 read 10
    foreach($n in 7,9,11,12){Assert-Report "^APP UNRESOLVED_[A-Z_]+ sample.vb:$n$"}
    $legacy=Get-Signature
    $renamed=$legacyVb.Replace('194','285').Replace('FreezerReader','KilnInspector').Replace('TagBank','IndirectTable').Replace('Inspect','ReadEvidence')
    $other=$legacyPlc.Replace('194','285').Replace('MR741','MR861').Replace('freezer','kiln')
    Invoke-Fixture $renamed $other
    Assert-Probe ((Get-Signature) -eq $legacy) 'V3 rename'
    Invoke-Fixture $renamed ($other+"`nFUTURE_VENDOR_OPCODE DM28511")
    Assert-Report '^PLC: .*unparsed=1;'
    Assert-Probe ((Get-Signature) -eq $legacy) 'V3 unsupported opcode'

    $table=@'
Public Structure Parcel
    Public digits As String
    Public family As String
    Public ready As Boolean
    Public Sub New(flag As Boolean, area As String, number As String)
        Me.family = area
        Me.ready = flag
        Me.digits = number
    End Sub
End Structure
Public Class Matrix
    Public Slots As Parcel()
    Public Sub New()
        Slots = New Parcel() { _
            New Parcel(True, "DM", "31001"), _
            New Parcel(False, "DM", "31002"),
            New Parcel(False, "EM", "31003"),
            New Parcel(True, "ZZ", "31004"),
            New Parcel(True, "DM", "31005")
        }
    End Sub
    Public Sub Walk(m As Matrix)
        For idx As Integer = 0 To m.Slots.Length - 1
            If m.Slots(idx).family = "DM" Then
                If m.Slots(idx).ready = True Then
                    bus.ReadDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, _
                        m.Slots(idx).digits)
                End If
            ElseIf m.Slots(idx).family = "EM" Then
                bus.WriteDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_EM, m.Slots(idx).digits, 7)
            Else
                bus.WriteWord(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, m.Slots(idx).digits, 4)
            End If
        Next
    End Sub
End Class
'@
    Invoke-Fixture $table
    Assert-Counts 4 0
    Assert-Ref DM31001 read 26 'table-enumerated table=sample.vb:15'
    Assert-Ref DM31005 read 26 'table-enumerated table=sample.vb:19'
    Assert-Ref EM31003 write 30 'table-enumerated table=sample.vb:17'
    Assert-Ref DM31004 write 32 'table-enumerated table=sample.vb:18'
    $sig=Get-Signature
    Invoke-Fixture ($table.Replace('Parcel','Ticket').Replace('Slots','Catalog').Replace('idx','position').Replace('digits','token').Replace('family','sector').Replace('ready','enabled').Replace('number','labelCode').Replace('area','spaceCode'))
    Assert-Probe ((Get-Signature) -eq $sig) 'table rename'
    Assert-Negative ($table.Replace('Public Sub Walk(m As Matrix)',"Public Sub Walk(m As Matrix)`n m.Slots = LoadItems()")) TABLE_REASSIGNED 3
    Assert-Negative ($table.Replace('m.Slots(idx).family = "DM"','CanSend(idx)')) GUARD_UNKNOWN 3
    Assert-Negative ($table.Replace('m.Slots(idx).digits','m.Slots(j).digits')) RANGE_UNKNOWN 3
    Assert-Negative ($table.Replace('m.Slots.Length - 1','3')) RANGE_UNKNOWN 3
    Assert-Negative ($table.Replace('"31005"','Lookup()')) TABLE_DYNAMIC 3
    Assert-Negative ($table.Replace('Me.digits = number','Me.digits = Lookup()')) TABLE_CONSTRUCTOR 3
    Assert-Negative ($table.Replace('m As Matrix','m As OtherMatrix')) TABLE_UNKNOWN 3
    Assert-Negative ($table.Replace('        Next',"            If flag Then Exit For`n        Next")) GUARD_UNKNOWN 3
    Assert-Negative ($table.Replace('        Next',"            m.Slots(idx).digits = GetInput()`n        Next")) TABLE_REASSIGNED 3
    Assert-Negative ($table.Replace('m.Slots(idx).family = "DM"','m.Slots(j).family = "DM"')) GUARD_UNKNOWN 3
    Invoke-Fixture ($table.Replace('ready = True','ready = False').Replace('flag As Boolean, area As String, number As String','flag, area, number'))
    Assert-Counts 3 0
    Assert-Ref DM31002 read 26 'table-enumerated table=sample.vb:16'
    Assert-Ref EM31003 write 30
    Assert-Ref DM31004 write 32
    Invoke-Fixture ($table -replace 'Public digits As String\s+Public family As String','Public digits, family As String')
    Assert-Counts 4 0
    Assert-Ref DM31001 read 25 'table-enumerated table=sample.vb:14'
    Assert-Negative ("Option Compare Text`n"+$table) GUARD_UNKNOWN 3
    $pair=@'
Class Atlas
    Public Function ReadPair(no As String) As Integer
        bus.ReadDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, no)
        bus.WriteDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, (Convert.ToInt32(no) + 1).ToString(), 9)
    End Function
    Private Sub Send()
        ReadPair("32000")
        Me.ReadPair("32010")
    End Sub
End Class
'@
    Invoke-Fixture $pair
    Assert-Counts 4 0
    Assert-Ref DM32000 read 3 'via-parameter caller=sample.vb:7 open-callers'
    Assert-Ref DM32001 write 4 'via-parameter caller=sample.vb:7 open-callers'
    Assert-Ref DM32010 read 3 'via-parameter caller=sample.vb:8 open-callers'
    Assert-Ref DM32011 write 4 'via-parameter caller=sample.vb:8 open-callers'
    $sig=Get-Signature
    Invoke-Fixture ($pair.Replace('ReadPair','Transfer').Replace('no','routeId'))
    Assert-Probe ((Get-Signature) -eq $sig) 'parameter rename'
    Invoke-Fixture ($pair.Replace('"32010"','Pick()'))
    Assert-Counts 2 2
    Assert-Ref DM32000 read 3
    Assert-Ref DM32001 write 4
    Assert-Report '^UNRESOLVED_PARAMETER_OPEN=2$'
    Assert-Negative ($pair.Replace('End Function',"no = GetInput()`n    End Function")) MULTI_ASSIGN 2
    Assert-Negative ($pair.Replace('"32000"','GetInput()').Replace('"32010"','GetInput()')) PARAMETER_OPEN 2 4
    Assert-Negative ($pair.Replace('ReadPair("',"'ReadPair(`"").Replace("Me.'","'Me.")) PARAMETER_OPEN 2
    Assert-Negative ($pair.Replace('DATABUILDERAXLibLB','Unrelated')) DEVICE_UNKNOWN 2
    $change="Private Sub Change(ByRef token As String)`n token = Pick()`n End Sub`nEnd Class"
    Assert-Negative ($pair.Replace('End Class',$change).Replace('End Function',"Change(no)`n End Function")) MULTI_ASSIGN 2

    $loop=@'
Class Atlas
    Private Const Origin As Integer = 33000
    Private Sub Load()
        For p = 0 To 24
            bus.ReadDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, ((Origin + 0) + (400 * p)).ToString())
            bus.WriteDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_EM, (Origin + p * 2).ToString(), 5)
        Next
    End Sub
End Class
'@
    Invoke-Fixture $loop
    Assert-Counts 50 0
    foreach($i in 0..24){
        Assert-Ref ('DM'+(33000+400*$i)) read 5 "loop-enumerated p=$i\b"
        Assert-Ref ('EM'+(33000+2*$i)) write 6 "loop-enumerated p=$i\b"
    }
    $sig=Get-Signature
    Invoke-Fixture (($loop.Replace('Origin','OffsetZero')) -creplace '\bp\b','counter')
    Assert-Probe ((Get-Signature) -eq $sig) 'loop rename'
    Assert-Negative ($loop.Replace('33000','GetInput()')) NON_CONSTANT_BASE 2
    Assert-Negative ($loop.Replace('To 24','To 256')) EXPANSION_LIMIT 2
    Assert-Negative ($loop.Replace('To 24','To Limit()')) NON_CONSTANT_BASE 2
    Assert-Negative ($loop.Replace('33000','2147483647')) OVERFLOW 2
    Assert-Negative ($loop.Replace('Origin As Integer = 33000','Origin As String = "33000"')) NON_CONSTANT_BASE 2
    Assert-Negative ($loop.Replace('        Next',"            p += 1`n        Next")) RANGE_UNKNOWN 2
    Invoke-Fixture ($loop.Replace('33000','(30000 + 3000)').Replace('To 24','To 1'))
    Assert-Counts 4 0
    Assert-Ref DM33400 read 5 'loop-enumerated'
    Assert-Ref EM33002 write 6 'loop-enumerated'
    Invoke-Fixture ($loop.Replace('To 24','To 255'))
    Assert-Counts 512 0
    Assert-Ref DM135000 read 5 'loop-enumerated p=255'
    $via=$loop.Replace('Private Const Origin As Integer = 33000',"Sub Invoke()`n Load(33000)`n End Sub").Replace('Private Sub Load()','Private Sub Load(Origin As Integer)').Replace('To 24','To 1')
    Invoke-Fixture $via
    Assert-Counts 4 0
    Assert-Ref DM33400 read 7 'loop-enumerated.*via-parameter'
    Assert-Ref EM33002 write 8 'via-parameter'
    Assert-Negative ($via.Replace('To 1','To 128').Replace('Load(33000)',"Load(33000)`n Load(34000)")) EXPANSION_LIMIT 2
    Assert-Negative ($via.Replace('        Next',"        Next`n        For Origin = 0 To 1`n        Next")) MULTI_ASSIGN 2

    $local=@'
Class Atlas
    Sub Run()
        Dim label As String
        label = "37000"
        Dim aliasNo As String = label
        bus.ReadDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, aliasNo)
        bus.WriteDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_EM, label, 7)
    End Sub
End Class
'@
    Invoke-Fixture $local
    Assert-Counts 2 0
    Assert-Ref DM37000 read 6 'local=sample.vb:5.*local=sample.vb:4'
    Assert-Ref EM37000 write 7 'local=sample.vb:4'
    $sig=Get-Signature
    Invoke-Fixture ($local.Replace('label','cellNo').Replace('aliasNo','copyNo'))
    Assert-Probe ((Get-Signature) -eq $sig) 'local rename'
    Assert-Negative ($local.Replace('label = "37000"', "If flag Then`n label = `"37000`"`nElse`n label = `"37001`"`nEnd If")) MULTI_ASSIGN 2
    Assert-Negative ($local.Replace('End Sub',"label = GetInput()`n End Sub")) MULTI_ASSIGN 2
    Assert-Negative ($local.Replace('"37000"','Pick()')) NON_CONSTANT_BASE 2
    Assert-Negative ($local.Replace('End Class',$change).Replace('label = "37000"', "label = `"37000`"`n Change(label)")) MULTI_ASSIGN 2
    Assert-Negative ($local.Replace('label = "37000"', "If flag Then`nlabel = `"37000`"`nEnd If")) NON_CONSTANT_BASE 2

    $registration=@'
Public Class Atlas
    Public Shared preset As String = "38888"
    Public Shared remote As String
    Public Sub Collect()
        remote = "38889"
        Dim startNo As Integer = 38000
        For p = 0 To 1
            x = mgr.Devices.Add(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, (startNo + (p * 2)).ToString())
        Next
        log.Stash(Global.DATABUILDERAXLib.DBPlcDevice.DKV7K_EM, "38003")
        log.Stash(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, Unknown())
        log.Stash(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, preset)
        bus.ReadDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, remote)
        Wrap(log.Stash(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, "38004"))
        log.Stash(1, 2, DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM)
    End Sub
End Class
'@
    Invoke-Fixture $registration "MOV K1 DM38000`nMOV K2 DM38002`nMOV K3 EM38003"
    Assert-Counts 4 4 4
    Assert-Ref DM38000 registered 8 'loop-enumerated'
    Assert-Ref DM38002 registered 8 'loop-enumerated'
    Assert-Ref EM38003 registered 10
    Assert-Ref DM38004 registered 14
    Assert-Report '^MATCH=0; LADDER_ONLY=3; APP_ONLY=0$'
    Assert-Report '^TYPE_CHECK=0; BASE_CHECK=0$'
    Assert-Report '^UNRESOLVED_MUTABLE_FIELD=2$'
    Assert-Report '^APP CALL_DETAIL sample.vb:12 registered initial=sample.vb:2$'
    Assert-Report '^APP CALL_DETAIL sample.vb:13 read initial=sample.vb:5$'
    Assert-Report '^APP UNRESOLVED_NON_CONSTANT_BASE sample.vb:11$'
    Assert-Report '^APP UNRESOLVED_UNSUPPORTED_ARGUMENTS sample.vb:15$'
    Assert-Probe ($script:report -notmatch '3888[89]') 'field value concealed'
    $extra=@'
Class ImportsTest
    Private Const Slot As String = "DM38010"
    Private Const N As Integer = 38011
    Public Sub Inspect()
        bus.ReadDevice(Slot)
        bus.WriteWord(N, Area.DM, 3)
        mgr.Push(kind:=DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, number:="38012")
        mgr.Queue(Of Integer)(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_EM, "38013")
        mgr.Select(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_EM, "38014")
    End Sub
End Class
'@
    Invoke-Fixture $extra
    Assert-Counts 4 1 2
    Assert-Ref DM38010 read 5
    Assert-Ref DM38011 write 6
    Assert-Ref EM38013 registered 8
    Assert-Ref EM38014 registered 9
    Assert-Report '^APP UNRESOLVED_UNSUPPORTED_ARGUMENTS sample.vb:7$'

    $noise=@'
Class Noise
    Private Const dev As Object = DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM
    Public Sub Stash(Optional area As Integer = DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM)
        ' bus.ReadDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, "39000")
        REM mgr.Add(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, "39001")
        Dim s = "mgr.Add(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, ""39002"")"
        If (area = DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM) Then
            mgr.Add(Other.DBPlcDevice.DKV7K_DM, "39003")
        End If
        Select Case area
            Case DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM
        End Select
        Keep(area = DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM)
    End Sub
End Class
'@
    Invoke-Fixture $noise
    Assert-Counts 0 0
    $csharp=@'
public class Fixture {
    public void Use() {
        // mgr.Add(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, "39004");
        string label = @"mgr.Add(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, ""39005"")";
        mgr.Add(
            DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, "39006");
        bus.WriteWord("DM39007", 8);
        mgr.Track(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, input);
    }
}
'@
    Invoke-Fixture '' 'MOV K1 DM39006' $csharp
    Assert-Counts 2 1 1
    Assert-Ref DM39006 registered 5 '' sample.cs
    Assert-Ref DM39007 write 7 '' sample.cs
    "BASE fixtures=$script:runs assertions=$script:checks negative_fixtures=$script:negative V3=5/5"
    $catalog=@'
Public Class Holder
    Public Structure Entry
        Public area As String
        Public digits As String
        Public enabled As Boolean
        Public width As Integer
        Public payload As String
        Public Sub New(code As String, bank As String, active As Boolean, span As Integer)
            Me.digits = code
            Me.area = bank
            Me.enabled = active
            Me.width = span
        End Sub
    End Structure
    Public Grid As Entry()
    Public Sub Setup()
        Grid = New Entry() { _
            New Entry("41001", "DM", True, 3), _
            ' New Entry("41002", "EM", False, 7), _
            New Entry("41003", "DM", False, 6),
            New Entry("41004", "DM", True, 2),
            New Entry("41005", "DM", False, 1)
        }
        ' Grid = New Entry() { New Entry("41006", "EM", True, 1) }
    End Sub
End Class
'@
    $scan=@'
Public Class Viewer
    Private store As Holder
    Public Sub Visit()
        store = New Holder()
        store.Setup()
        While (True)
            If Paused() Then
                Continue While
            End If
            Try
                For j As Integer = 0 To store.Grid.Length - 1 Step 1
                    If store.Grid(j).area = "DM" Then
                        If store.Grid(j).enabled = True Then
                            store.Grid(j).payload = bus.ReadDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, store.Grid(j).digits)
                        ElseIf store.Grid(j).enabled = False Then
                            bus.ReadText(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_DM, store.Grid(j).digits, store.Grid(j).width, store.Grid(j).payload)
                        End If
                    ElseIf store.Grid(j).area = "EM" Then
                        bus.WriteDevice(DATABUILDERAXLibLB.DBPlcDevice.DKV7K_EM, store.Grid(j).digits, 1)
                    End If
                Next j
            Catch ex As Exception
                Continue While
            End Try
        End While
    End Sub
End Class
'@
    function Assert-Scan([string]$body,[bool]$outer,[string]$data=$catalog) {
        Invoke-Fixture $body -catalogText $data
        Assert-Counts 4 0
        $read=Get-Line $body 'bus.ReadDevice'
        $textLine=Get-Line $body 'bus.ReadText'
        $write=Get-Line $body 'bus.WriteDevice'
        $expected=@("41001 read $read 18","41003 read $textLine 20","41004 read $read 21","41005 read $textLine 22")
        $actual=foreach($row in ($script:report -split "`n" | Where-Object {$_ -match '^APP_REF '})){
            Assert-Probe ($row.Contains('outer-guard') -eq $outer) "guard $row"
            if($row -notmatch '^APP_REF DM(\d+) sample\.vb:(\d+) \[(read|write) .*table-enumerated table=catalog\.vb:(\d+)\b'){throw "unexpected $row"}
            "$($Matches[1]) $($Matches[3]) $($Matches[2]) $($Matches[4])"
        }
        Assert-Probe ((($actual | Sort-Object) -join '|') -eq ($expected -join '|')) 'full table address, mode and line list'
        Assert-Report "^NO_MATCHING_ROW sample.vb:$write .*write WriteDevice"
        Assert-Probe ([regex]::Matches($script:report,'(?m)^NO_MATCHING_ROW ').Count -eq 1) 'exactly one empty branch'
    }
    Assert-Scan $scan $true
    # R2-1. Signed, sparse and bounded progressions. Compare every emitted index.
    function Assert-Progression([string]$range,[int[]]$indices) {
        $body=$loop.Replace('For p = 0 To 24', "For p As Integer = $range")
        Invoke-Fixture $body
        Assert-Counts ($indices.Count*2) 0
        foreach($index in $indices){
            Assert-Ref ('DM'+(33000+400*$index)) read 5 "loop-enumerated p=$index\b"
            Assert-Ref ('EM'+(33000+2*$index)) write 6 "loop-enumerated p=$index\b"
        }
    }
    Assert-Progression '0 To 4 Step 1' @(0,1,2,3,4)
    Assert-Progression '1 To 6 Step +2' @(1,3,5)
    Assert-Progression '6 To 1 Step -2' @(6,4,2)
    Assert-Progression '0 To 900 Step (100 + 200)' @(0,300,600,900)
    Assert-Progression '3 To 3 Step -10' @(3)
    Assert-Negative ($loop.Replace('To 24','To 24 Step 0')) RANGE_UNKNOWN 2
    Assert-Negative ($loop.Replace('To 24','To 24 Step -1')) RANGE_UNKNOWN 2
    Assert-Negative ($loop.Replace('To 24','To 24 Step Unknown()')) NON_CONSTANT_BASE 2
    Assert-Negative ($loop.Replace('To 24','To 24 Step 1.5')) NON_CONSTANT_BASE 2
    Assert-Negative ($loop.Replace('0 To 24','512 To 0 Step -2')) EXPANSION_LIMIT 2
    Invoke-Fixture ($loop.Replace('0 To 24','510 To 0 Step -2'))
    Assert-Counts 512 0
    Assert-Ref DM237000 read 5 'loop-enumerated p=510'
    Assert-Ref EM33000 write 6 'loop-enumerated p=0'
    function Assert-RejectedScan([string]$body,[string]$reason,[string]$data=$catalog) {
        Invoke-Fixture $body -catalogText $data
        Assert-Counts 0 3
        Assert-Report "^UNRESOLVED_${reason}=3$"
        Assert-Probe ($script:report -notmatch '(?m)^NO_MATCHING_ROW ') 'invalid proof must not become an empty branch'
        $script:negative++
    }
    foreach($step in '0','2','-1','stride'){
        Assert-RejectedScan ($scan.Replace('Step 1',"Step $step")) RANGE_UNKNOWN
    }

    # R2-2. Vary the two declaration sites, Try, Step and the enclosing block.
    $variants=0
    $wrappers=@(
        @{start='';stop=''},
        @{start="While (True)`nIf Paused() Then Continue While";stop='End While'},
        @{start='Do';stop='Loop Until Done()'},
        @{start="Select Case mode`nCase 1";stop='End Select'},
        @{start='If Ready() Then';stop='End If'}
    )
    foreach($wrapper in $wrappers){
        foreach($localStore in $true,$false){
            foreach($withTry in $true,$false){
                foreach($withStep in $true,$false){
                    $variant=$scan -replace '(?s)While \(True\).*?End If',$wrapper.start
                    $variant=$variant.Replace('End While',$wrapper.stop)
                    if($localStore){
                        $variant=$variant.Replace('Private store As Holder','').Replace('store = New Holder()', "Dim store As Holder`nstore = New Holder()")
                    }
                    if(!$withTry){$variant=$variant -replace '(?s)Catch ex As Exception.*?End Try','' -replace '(?m)^\s*Try\s*$',''}
                    else{$variant=$variant -replace 'Continue While(?=\s+End Try)','Throw'}
                    if(!$withStep){$variant=$variant.Replace(' Step 1','')}
                    Assert-Scan $variant ($wrapper.start.Length -gt 0)
                    $separate=$variant.Replace('For j As Integer =', "Dim j As Integer`n                For j =")
                    Assert-Scan $separate ($wrapper.start.Length -gt 0)
                    $variants+=2
                }
            }
        }
    }
    Assert-Probe ($variants -eq 80) 'all variants executed'
    $closed="While ready`nContinue While`nEnd While`nDo`nLoop Until done`nSelect Case which`nCase 1`nEnd Select`nIf paused Then`nReturn`nEnd If"
    $after=$scan -replace '(?s)While \(True\).*?End If',$closed
    $after=$after -replace 'End While(?=\s+End Sub)','' -replace '(?s)Catch ex As Exception.*?End Try',"Finally`nEnd Try"
    Assert-Scan $after $false
    $outerLoop=$loop.Replace('For p = 0 To 24',"While live`nIf skip Then Continue While`nDim delta As Integer = 2`nFor p = 0 To 3 Step delta").Replace('        Next',"Next`nEnd While")
    Invoke-Fixture $outerLoop
    Assert-Counts 4 0
    Assert-Ref DM33800 read 8 'outer-guard'
    Assert-Ref EM33004 write 9 'outer-guard'
    foreach($action in 'Exit For','Continue For','Continue While','Exit While','Return'){
        Assert-RejectedScan ($scan.Replace('Next j',"If Choose() Then $action`nNext j")) GUARD_UNKNOWN
    }
    Assert-RejectedScan ($scan.Replace('If store.Grid(j).area = "DM" Then','If Uncertain() Then')) GUARD_UNKNOWN

    # R2-3. A result buffer can change. Row identity, address, and filter inputs cannot.
    foreach($mutation in 'store.Grid(j).digits = "49999"','store.Grid(j).area = "EM"','store.Grid(j) = CreateRow()','store.Grid = Other()','ReDim store.Grid(4)','store.Grid(j).digits &= "0"'){
        Assert-RejectedScan ($scan.Replace('Next j',"$mutation`nNext j")) TABLE_REASSIGNED
    }
    $byref="Sub Touch(ByRef arg As String)`narg = Pick()`nEnd Sub`nEnd Class"
    foreach($member in 'area','digits'){
        Assert-RejectedScan ($scan.Replace('Next j',"Touch(store.Grid(j).$member)`nNext j").Replace('End Class',$byref)) TABLE_REASSIGNED
    }
    Assert-RejectedScan ($scan.Replace('Next j',"UnknownHelper(store.Grid(j).digits)`nNext j")) TABLE_REASSIGNED
    Assert-Scan ($scan.Replace('Next j',"Touch(store.Grid(j).payload)`nNext j").Replace('End Class',$byref)) $true
    $mixed="Sub Collect(ByVal key As String, ByRef result As String)`nresult = Pick()`nEnd Sub`nEnd Class"
    Assert-Scan ($scan.Replace('Next j',"Collect(store.Grid(j).digits,store.Grid(j).payload)`nNext j").Replace('End Class',$mixed)) $true
    Assert-RejectedScan ($scan.Replace('Next j',"Collect(store.Grid(j).payload,store.Grid(j).digits)`nNext j").Replace('End Class',$mixed)) TABLE_REASSIGNED
    Assert-RejectedScan ($scan.Replace('store.Grid(j).width, store.Grid(j).payload','store.Grid(j).width, store.Grid(j).area')) TABLE_REASSIGNED
    $method="Sub ReadDevice(dev As Integer, ByRef address As String)`naddress = Pick()`nEnd Sub`nEnd Class"
    Assert-RejectedScan ($scan.Replace('End Class',$method)) TABLE_REASSIGNED

    # R2-4. No cross-type guessing, no use of commented or competing initializers.
    Assert-Scan $scan $true ($catalog.Replace('        }', "            ' New Entry(`"41999`", `"EM`", True, 1)`n        }"))
    Assert-RejectedScan ($scan.Replace('store As Holder','store As Elsewhere')) TABLE_UNKNOWN
    Assert-RejectedScan $scan TABLE_UNKNOWN ($catalog.Replace('Public Class Holder','Public Class Unrelated'))
    Assert-RejectedScan $scan TABLE_REASSIGNED ($catalog.Replace("' Grid = New Entry()", 'Grid = New Entry()'))
    Assert-RejectedScan $scan TABLE_UNKNOWN (($catalog -split "\r?\n" | ForEach-Object {"' "+$_}) -join "`n")

    # R2-5. An empty selection still requires proof for every row and predicate.
    Assert-RejectedScan $scan TABLE_DYNAMIC ($catalog.Replace('"41005"','FromSettings()'))
    Assert-RejectedScan $scan TABLE_CONSTRUCTOR ($catalog.Replace('Me.area = bank','Me.area = Uncertain()'))
    Assert-RejectedScan ($scan.Replace('store.Grid(j).area = "DM"','store.Grid(k).area = "DM"')) GUARD_UNKNOWN
    $emptyOnly=$scan.Replace('= "DM" Then','= "XX" Then')
    Invoke-Fixture $emptyOnly -catalogText $catalog
    Assert-Counts 0 0
    Assert-Probe ([regex]::Matches($script:report,'(?m)^NO_MATCHING_ROW .*該当行なし$').Count -eq 3) 'all three calls are proven empty'
    Assert-Report '^UNRESOLVED_PATHS=0$'
    Assert-Report '^PARTIAL=0$'

    # R2-6. Calls on one line are distinct. Caller paths never multiply sites.
    $many=$pair.Replace('ReadPair("32000")','ReadPair(First())').Replace('Me.ReadPair("32010")',"ReadPair(Second())`n        ReadPair(Third())")
    Invoke-Fixture $many
    Assert-Counts 0 2
    Assert-Report '^UNRESOLVED_PATHS=6$'
    Assert-Report '^PARTIAL=0$'
    Assert-Probe ([regex]::Matches($script:report,'(?m)^APP UNRESOLVED_PARAMETER_OPEN ').Count -eq 2) 'diagnostic per site'
    $script:negative++
    $oneLine=$many -replace '\r?\n        bus.WriteDevice', ' : bus.WriteDevice'
    Invoke-Fixture $oneLine
    Assert-Counts 0 2
    Assert-Report '^UNRESOLVED_PATHS=6$'
    Assert-Report '^PARTIAL=0$'
    $script:negative++
    $oneSite=$many -replace '(?m)^\s*bus.WriteDevice.*$',''
    Invoke-Fixture $oneSite
    Assert-Counts 0 1
    Assert-Report '^UNRESOLVED_PATHS=3$'
    Assert-Report '^PARTIAL=0$'
    $script:negative++
    Invoke-Fixture ($oneLine.Replace('First()', '"42001"'))
    Assert-Counts 2 2
    Assert-Report '^UNRESOLVED_PATHS=4$'
    Assert-Report '^PARTIAL=2$'
    Assert-Ref DM42001 read 3 'via-parameter'
    Assert-Ref DM42002 write 3 'via-parameter'
    Invoke-Fixture $pair
    Assert-Counts 4 0
    Assert-Report '^UNRESOLVED_PATHS=0$'
    Assert-Report '^PARTIAL=0$'
    "R2 generated_variants=$variants"
    "PASS fixtures=$script:runs assertions=$script:checks negative_fixtures=$script:negative V3=5/5"
} finally {
    for($i=$created.Count-1;$i -ge 0;$i--){
        $path=$created[$i]
        if($path -notin @($root,$lad,$app) -and (Split-Path -Parent $path) -notin @($lad,$app)){throw 'UNSAFE_FIXTURE_PATH'}
        if(Test-Path -LiteralPath $path){
            if((Get-Item -LiteralPath $path).PSIsContainer){[IO.Directory]::Delete($path,$false)}
            else{Remove-Item -LiteralPath $path}
        }
    }
    if(Test-Path -LiteralPath $root){throw 'OWN_FIXTURE_REMAINS'}
    'OWN_FIXTURE_REMAINS=0'
}
