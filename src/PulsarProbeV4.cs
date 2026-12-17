using System;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Linq;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Windows.Forms;

internal static class PulsarProbe {
    const string Version = "0.3.0-probe";
    const int MaxFiles = 1200, MaxDirs = 3500, MaxFindings = 12000;
    const long MaxBytes = 4194304L, MaxTotal = 67108864L;
    static readonly HashSet<string> Ignored = new HashSet<string>(new [] {
        ".git", ".vs", ".idea", ".venv", "bin", "obj", "node_modules", "packages", ".cache", "vendor", "dist", "__pycache__"
    }, StringComparer.OrdinalIgnoreCase);
    const string DevicePattern = @"(?:DM|EM|FM|ZF|W|B|R|MR|LR|CR|T|C|Z|D|M|X|Y)[0-9]+(?:\.[0-9]+)?";
    static Regex Rx(string x) { return new Regex(x, RegexOptions.CultureInvariant | RegexOptions.IgnoreCase, TimeSpan.FromSeconds(1)); }
    static readonly Regex Device = Rx("^" + DevicePattern + "$");
    static readonly Regex DeviceArgument = Rx("^\\s*\"(" + DevicePattern + ")\"\\s*(?=[,)])");
    static readonly Regex Constant = Rx(@"^(?:(?:K|#)?[+-]?\d+|H[0-9A-F]+)$");
    static readonly Regex Instructions = Rx(@"^(?:(?:\d+[: ]|N\d+\s+)\s*)?([A-Z][A-Z0-9.]*)(?:\s+|$)(.*)$");
    static readonly Regex Call = Rx(@"\b((?:Read|Write)(?:Device(?:Block|Random)?|Word(?:s)?|Bit(?:s)?|Int16|Int32|UInt16|UInt32|Bool(?:ean)?|String|Data|Register(?:s)?|Plc)(?:Async)?)\s*\(");
    static readonly Regex VbAny = Rx(@"\b((?:Read|Write)(?:Device(?:Block|Random)?|Word(?:s)?|Bit(?:s)?|Int16|Int32|UInt16|UInt32|Bool(?:ean)?|String|Text|Data|Register(?:s)?|Plc)?(?:Async)?)\s*\(");
    static readonly Regex VbXml = Rx(@"(?:=|\bReturn\b)\s*<\w");
    static readonly Regex VbDeclare = Rx(@"\b(?:Function|Sub|Declare)\s+$");
    static readonly Regex CsDeclare = Rx(@"\b(?:public|private|protected|internal|static|abstract|virtual|override|extern|sealed|partial)\b");

    sealed class Use {
        public string Address, Mode, RelativePath, Token;
        public int Line;
        public string Anchor() { return RelativePath + ":" + Line + " [" + Mode + " " + Token + "]"; }
    }
    sealed class Side {
        public readonly List<Use> Uses = new List<Use>();
        public readonly List<string> Notices = new List<string>();
        public int Candidates, Parsed, Unsupported, Unresolved, Unknown, Skipped, IgnoredDirs, Dirs;
        public long Bytes;
        public bool Limited;
        public void Notice(string status, string name, int line) {
            if (Notices.Count < 80) Notices.Add(status + " " + name + (line > 0 ? ":" + line : ""));
        }
        public void Add(string address, string mode, string name, int line, string token) {
            if(Uses.Count >= MaxFindings) { Limited = true; return; }
            Uses.Add(new Use { Address=Canon(address), Mode=mode, RelativePath=name, Line=line, Token=token });
        }
    }
    sealed class Result {
        public int Matches, LadderOnly, AppOnly, TypeChecks, BaseChecks;
        public Side Ladder, App;
        public long Milliseconds;
        public string Report;
    }
    static void Validate(string path) {
        if (String.IsNullOrWhiteSpace(path)) throw new ArgumentException("EMPTY_FOLDER");
        var p=Path.GetFullPath(path);
        if(p.Length < 3 || p[1] != ':' || p[2] != '\\' || p.StartsWith(@"\\", StringComparison.Ordinal))
            throw new ArgumentException("LOCAL_FOLDER_ONLY");
        var root=Path.GetPathRoot(p);
        var drive=new DriveInfo(root);
        if(drive.DriveType==DriveType.Network) throw new ArgumentException("LOCAL_FOLDER_ONLY");
        if(String.Equals(root.TrimEnd('\\'), p.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase))
            throw new ArgumentException("DRIVE_ROOT_NOT_ALLOWED");
        for (var d = new DirectoryInfo(p); d != null; d=d.Parent) {
            if(!d.Exists) throw new ArgumentException("MISSING_FOLDER");
            if((d.Attributes & FileAttributes.ReparsePoint)!=0) throw new ArgumentException("LINK_FOLDER_NOT_ALLOWED");
        }
    }
    static string Relative(string root, string absolute) {
        return absolute.Substring(root.Length+1);
    }
    static string ReadText(string path, Side side) {
        using(var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read)) {
            long n=stream.Length;
            if(n>MaxBytes || side.Bytes+n>MaxTotal) throw new ArgumentException("SIZE_LIMIT");
            byte[] bytes=new byte[(int)n];
            int len=0, count;
            while(len<bytes.Length && (count=stream.Read(bytes,len,bytes.Length-len))>0) len+=count;
            if(len!=n || stream.ReadByte()!=-1) throw new ArgumentException("INPUT_CHANGED");
            side.Bytes+=n;
            string value;
            if(len>=3 && bytes[0]==239 && bytes[1]==187 && bytes[2]==191)
                value=new UTF8Encoding(false,true).GetString(bytes,3,len-3);
            else if(len>=2 && bytes[0]==255 && bytes[1]==254 &&
                !(len>=4 && bytes[2]==0 && bytes[3]==0))
                value=new UnicodeEncoding(false,true,true).GetString(bytes,2,len-2);
            else if(len>=2 && ((bytes[0]==254 && bytes[1]==255) || (bytes[0]==255 && bytes[1]==254)))
                throw new DecoderFallbackException();
            else
                value=new UTF8Encoding(false,true).GetString(bytes,0,len);
            if(value.Any(c=>Char.IsControl(c) && c!='\r' && c!='\n' && c!='\t'))
                throw new ArgumentException("BINARY_OR_INVALID_TEXT");
            return value;
        }
    }
    static Side Inspect(string selected, bool plc) {
        var s=new Side();
        if(String.IsNullOrWhiteSpace(selected)) return s;
        Validate(selected);
        string root=Path.GetFullPath(selected).TrimEnd('\\');
        var q=new Stack<string>(); q.Push(root);
        var vbSources=new List<VbInput>();
        while(q.Count>0) {
            if(s.Dirs>=MaxDirs || s.Candidates>=MaxFiles || s.Uses.Count>=MaxFindings) { s.Limited=true; break; }
            string d=q.Pop(); s.Dirs++;
            try {
                foreach(string sub in Directory.EnumerateDirectories(d)) {
                    if (q.Count >= MaxDirs) { s.Limited=true; break; }
                    if(Ignored.Contains(Path.GetFileName(sub))) { s.IgnoredDirs++; continue; }
                    if((File.GetAttributes(sub)&FileAttributes.ReparsePoint)!=0) { s.Skipped++; s.Notice("SKIPPED_LINK",Relative(root,sub),0); continue; }
                    q.Push(sub);
                }
                foreach(string file in Directory.EnumerateFiles(d)) {
                    string ext=Path.GetExtension(file).ToLowerInvariant();
                    bool target=plc ? ext==".txt" || ext==".mnemonic" : ext==".vb" || ext==".cs";
                    if(!target) {
                        if(plc && (ext==".kv" || ext==".kpr" || ext==".lad" || ext==".kvproj"))
                            { s.Unsupported++; s.Notice("UNSUPPORTED_EXTENSION",Relative(root,file),0); }
                        continue;
                    }
                    if(s.Candidates>=MaxFiles || s.Uses.Count>=MaxFindings) { s.Limited=true; break; }
                    s.Candidates++;
                    string rel=Relative(root,file);
                    try {
                        if((File.GetAttributes(file)&FileAttributes.ReparsePoint)!=0) { s.Skipped++; s.Notice("SKIPPED_LINK",rel,0); continue; }
                        var content=ReadText(file,s);
                        if(!plc && ext==".vb") { vbSources.Add(new VbInput(content,rel)); continue; }
                        bool ok=plc ? ParseLadder(content,rel,s) : ParseApp(content,rel,s,false,null,null);
                        if(ok) s.Parsed++;
                        else { s.Unsupported++; s.Notice(plc?"UNRECOGNIZED_MNEMONIC_TEXT":"NO_KNOWN_APP_CALLS",rel,0); }
                    } catch(DecoderFallbackException) { s.Unsupported++; s.Notice("UNSUPPORTED_ENCODING",rel,0); }
                      catch(ArgumentException ex) {
                          string code=ex.Message;
                          s.Skipped++; s.Notice(code=="SIZE_LIMIT" || code=="INPUT_CHANGED" || code=="BINARY_OR_INVALID_TEXT" ? code : "UNREADABLE_FILE",rel,0);
                      }
                      catch(IOException) { s.Skipped++; s.Notice("UNREADABLE_FILE",rel,0); }
                      catch(UnauthorizedAccessException) { s.Skipped++; s.Notice("UNREADABLE_FILE",rel,0); }
                      catch(RegexMatchTimeoutException) { s.Skipped++; s.Notice("PATTERN_LIMIT",rel,0); }
                }
            } catch(IOException) { s.Skipped++; s.Notice("UNREADABLE_DIRECTORY",d==root?".":Relative(root,d),0); }
              catch(UnauthorizedAccessException) { s.Skipped++; s.Notice("UNREADABLE_DIRECTORY",d==root?".":Relative(root,d),0); }
        }
        if(vbSources.Count!=0) {
            var vbWorld=new VbWorld(vbSources);
            foreach(var item in vbSources) {
                try {
                    bool ok=ParseApp(item.Content,item.Relative,s,true,vbWorld,item);
                    if(ok) s.Parsed++; else { s.Unsupported++; s.Notice("NO_KNOWN_APP_CALLS",item.Relative,0); }
                } catch(RegexMatchTimeoutException) { s.Skipped++; s.Notice("PATTERN_LIMIT",item.Relative,0); }
            }
        }
        return s;
    }
    static string[] Lines(string src) { return src.Replace("\r\n","\n").Replace('\r','\n').Split('\n'); }
    static bool ParseLadder(string src,string rel,Side s) {
        bool recognized=false; int n=0; int bad=0;
        foreach(string raw in Lines(src)) {
            n++;
            string line=Regex.Replace(raw,@"(?:;|//|').*$","").Trim();
            if(line.Length==0) continue;
            var m=Instructions.Match(line);
            if(!m.Success) { bad++; s.Notice("UNPARSED_LADDER",rel,n); continue; }
            string op=m.Groups[1].Value.ToUpperInvariant();
            string[] args=m.Groups[2].Value.Split(new [] {' ', '\t', ','},StringSplitOptions.RemoveEmptyEntries);
            if(op=="END" || op=="ENDH" || op=="NOP") {
                if(args.Length==0) { continue; }
            }
            if((op=="LD" || op=="LDB" || op=="AND" || op=="ANB" || op=="OR" || op=="ORB" ||
                op=="OUT" || op=="SET" || op=="RES" || op=="RST") && args.Length==1 && Device.IsMatch(args[0])) {
                recognized=true;
                s.Add(args[0], op=="LD" || op=="LDB" || op=="AND" || op=="ANB" || op=="OR" || op=="ORB"?"read":"write",rel,n,op+(Canon(args[0])!=args[0].ToUpperInvariant()?" raw="+args[0]:""));
            } else if((op=="MOV" || op=="DMOV") && args.Length==2 &&
                (Device.IsMatch(args[0]) || Constant.IsMatch(args[0])) && Device.IsMatch(args[1])) {
                recognized=true;
                if(Device.IsMatch(args[0])) s.Add(args[0],"read",rel,n,op+(Canon(args[0])!=args[0].ToUpperInvariant()?" raw="+args[0]:""));
                s.Add(args[1],"write",rel,n,op+(Canon(args[1])!=args[1].ToUpperInvariant()?" raw="+args[1]:""));
            } else {
                bad++; s.Notice("UNPARSED_LADDER",rel,n);
            }
        }
        s.Unknown+=bad;
        return recognized;
    }
    static bool ParseApp(string src,string rel,Side s,bool vb,VbWorld world,VbInput vf) {
        bool recognized=false; bool block=false, verbatim=false, vbXml=false; int n=0, rawQuoteCount=0;
        foreach(string line in Lines(src)) {
            n++;
            if(vb && (vbXml || VbXml.IsMatch(line))) {
                vbXml=line.IndexOf("</",StringComparison.Ordinal)<0 && line.IndexOf("/>",StringComparison.Ordinal)<0;
                s.Unknown++; s.Notice("UNSUPPORTED_VB_XML_LITERAL",rel,n); continue;
            }
            char[] mask=line.ToCharArray();
            bool quote=false, character=false;
            for(int i=0;i<line.Length;i++) {
                char c=line[i], next=i+1<line.Length?line[i+1]:'\0';
                if(rawQuoteCount>0) {
                    mask[i]=' ';
                    if(c=='"') {
                        int run=1; while(i+run<line.Length && line[i+run]=='"') run++;
                        for(int j=1;j<run;j++) mask[i+j]=' ';
                        if(run>=rawQuoteCount) rawQuoteCount=0;
                        i+=run-1;
                    }
                } else if(block) {
                    mask[i]=' ';
                    if(c=='*' && next=='/') { mask[++i]=' '; block=false; }
                } else if(verbatim || quote || character) {
                    mask[i]=' ';
                    if((verbatim || vb) && c=='"' && next=='"') mask[++i]=' ';
                    else if(!vb && !verbatim && c=='\\' && i+1<line.Length) mask[++i]=' ';
                    else if(c=='"' && !character) { quote=false; verbatim=false; }
                    else if(c=='\'' && character) character=false;
                } else if((vb && (c=='\'' || (c=='R' || c=='r') && i+3<=line.Length && String.Compare(line,i,"Rem",0,3,StringComparison.OrdinalIgnoreCase)==0 &&
                           (i+3==line.Length || Char.IsWhiteSpace(line[i+3])) && (i==0 || Char.IsWhiteSpace(line[i-1]) || line[i-1]==':'))) ||
                          (!vb && c=='/' && next=='/')) {
                    for(int j=i;j<line.Length;j++) mask[j]=' ';
                    break;
                } else if(!vb && c=='/' && next=='*') {
                    mask[i]=' '; mask[++i]=' '; block=true;
                } else if(!vb && c=='@' && next=='"') {
                    mask[i]=' '; mask[++i]=' '; verbatim=true;
                } else if(c=='"') {
                    int run=1;
                    if(!vb) while(i+run<line.Length && line[i+run]=='"') run++;
                    if(!vb && run>=3) {
                        rawQuoteCount=run;
                        for(int j=0;j<run;j++) mask[i+j]=' ';
                        i+=run-1;
                    } else { mask[i]=' '; quote=true; }
                } else if(!vb && c=='\'') { mask[i]=' '; character=true; }
            }
            string code=new string(mask);
            foreach(Match m in (vb?VbAny:Call).Matches(code)) {
                string prefix=code.Substring(0,m.Index);
                string tr=prefix.TrimEnd();
                if(vb && VbDeclare.IsMatch(prefix)) continue;
                if(!vb && !tr.EndsWith(".",StringComparison.Ordinal) && CsDeclare.IsMatch(prefix) && !tr.Contains("=")) continue;
                string name=m.Groups[1].Value;
                string tail=line.Substring(m.Index+m.Length);
                bool generic=name.Equals("Read",StringComparison.OrdinalIgnoreCase) ||
                    name.Equals("Write",StringComparison.OrdinalIgnoreCase) ||
                    name.Equals("ReadAsync",StringComparison.OrdinalIgnoreCase) ||
                    name.Equals("WriteAsync",StringComparison.OrdinalIgnoreCase);
                bool providerText=name.Equals("ReadText",StringComparison.OrdinalIgnoreCase) ||
                        name.Equals("WriteText",StringComparison.OrdinalIgnoreCase);
                    var arg=DeviceArgument.Match(tail);
                    if(vb && (!arg.Success || generic || providerText)) {
                        string trace;
                        string found=world.ResolveCall(tail,vf,n,out trace);
                        if(found!=null && (!providerText || trace.IndexOf("keyence-qualified-device",StringComparison.Ordinal)>=0)) {
                        recognized=true;
                        s.Add(found,name.StartsWith("Read",StringComparison.OrdinalIgnoreCase)?"read":"write",rel,n,name+trace);
                        continue;
                    }
                    if(generic && !Regex.IsMatch(tail,@"\b\w*(?:Device|Memory|DevType|Area)\w*\.|\b(?:DM|MR)[0-9]+\b",RegexOptions.IgnoreCase)) continue;
                }
                recognized=true;
                if(!arg.Success || generic || providerText) {
                    s.Unresolved++; s.Notice("UNRESOLVED_DYNAMIC_OR_MULTILINE_APP_ARGUMENT",rel,n);
                    continue;
                }
                string text=arg.Groups[1].Value;
                s.Add(text,name.StartsWith("Read",StringComparison.OrdinalIgnoreCase)?"read":"write",rel,n,name+(Canon(text)!=text.ToUpperInvariant()?" raw="+text:""));
            }
        }
        return recognized;
    }

    static readonly Regex VbContainer=Rx(@"^\s*(?:(?:Public|Private|Friend|Protected|Partial|NotInheritable|MustInherit)\s+)*(Namespace|Module|Class|Structure|Enum)\s+([A-Z_]\w*(?:\.[A-Z_]\w*)*)\b");
    static readonly Regex VbContainerEnd=Rx(@"^\s*End\s+(Namespace|Module|Class|Structure|Enum)\b");
    static readonly Regex VbMethod=Rx(@"^\s*(?:(?:Public|Private|Protected|Friend|Shared|Overloads|Overrides|Async|Iterator|Partial|Default)\s+)*(Sub|Function|Property)\s+([A-Z_]\w*)\b");
    static readonly Regex VbMethodEnd=Rx(@"^\s*End\s+(Sub|Function|Property)\b");
    static readonly Regex VbConst=Rx(@"^\s*((?:(?:Public|Private|Protected|Friend|Shadows)\s+)*)Const\s+([A-Z_]\w*)(?:\s+As\s+[A-Z_]\w*(?:\.[A-Z_]\w*)*)?\s*=\s*(.+)$");
    static readonly Regex VbVar=Rx(@"^\s*(?:(?:Public|Private|Protected|Friend|Shared|ReadOnly|Shadows)\s+)*(?:Dim|Static)\s+([A-Z_]\w*)\b");
    static readonly Regex ParamName=Rx(@"\b([A-Z_]\w*)\s+As\s+[A-Z_]\w*");
// Offline syntax adapter for a published communication-library family. The qualified
        // source spelling is evidence, not proof that the referenced library or PLC is present.
        static readonly Regex KeyenceDeviceMember=Rx(@"^(?:Global\.)?DATABUILDERAXLib(?:LB)?\.DBPlcDevice\.DKV7K_(DM|EM)$");
    static readonly Regex KnownKind=Rx(@"^(?:DM|EM|FM|ZF|W|B|R|MR|LR|CR|T|C|Z|D|M|X|Y)$");
    static readonly Regex Enumish=Rx(@"(?:Device|DevType|Memory|Area|PLC|KV|Register)");
    static readonly Regex VbMember=Rx(@"^\s*([A-Z_]\w*)\s*(?:=\s*([A-Z_]\w*|\d+))?\s*$");
    static readonly Regex VbRef=Rx(@"^[A-Z_]\w*(?:\.[A-Z_]\w*)*$");
    static readonly Regex DecimalDigits=Rx(@"^[0-9]+$");
    static readonly Regex LiteralAtom=Rx("^\"([A-Z0-9.]+)\"$");
    static readonly Regex CanonDm=Rx(@"^DM([0-9]+)$");
    static string Canon(string value) {
        string upper=value.ToUpperInvariant();
        var dm=CanonDm.Match(upper);
        if(!dm.Success) return upper;
        string tail=dm.Groups[1].Value.TrimStart('0');
        return "DM"+(tail.Length==0?"0":tail);
    }
    sealed class VbInput {
        public readonly string Content,Relative;
        public string[] Owner,Method;
        public VbInput(string v,string name) { Content=v; Relative=name; }
    }
    sealed class VbAtom {
        public string Name,Owner,Value,File,Method,Kind;
        public int Line;
        public bool Private;
        public string Anchor() { return File+":"+Line; }
    }
    sealed class VbWorld {
        readonly List<VbAtom> definitions=new List<VbAtom>();
        readonly Dictionary<string,HashSet<string>> shadows=new Dictionary<string,HashSet<string>>(StringComparer.OrdinalIgnoreCase);
        readonly HashSet<string> enumTypes=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        public VbWorld(IEnumerable<VbInput> sources) {
            foreach(var v in sources) {
                var lines=Lines(v.Content);
                v.Owner=new string[lines.Length]; v.Method=new string[lines.Length];
                var owners=new List<string>(); var kinds=new List<string>(); string method="";
                for(int k=0;k<lines.Length;k++) {
                    string raw=lines[k], part=raw;
                    int comment=part.IndexOf('\'');
                    if(comment>=0) part=part.Substring(0,comment);
                    if(VbMethodEnd.IsMatch(part)) method="";
                    var end=VbContainerEnd.Match(part);
                    if(end.Success && owners.Count>0 && Eq(end.Groups[1].Value,kinds[kinds.Count-1])) {
                        owners.RemoveAt(owners.Count-1); kinds.RemoveAt(kinds.Count-1); method="";
                    }
                    var cls=VbContainer.Match(part);
                    if(cls.Success) {
                        owners.Add(cls.Groups[2].Value); kinds.Add(cls.Groups[1].Value);
                        if(Eq(cls.Groups[1].Value,"Enum")) enumTypes.Add(String.Join(".",owners));
                    }
                    string owner=String.Join(".",owners);
                    var meth=VbMethod.Match(part);
                    if(meth.Success && !Regex.IsMatch(part,@"^\s*(?:(?:Public|Private|Friend|Protected)\s+)*(?:MustOverride|Declare)\b",RegexOptions.IgnoreCase)) {
                        method=meth.Groups[2].Value+"@"+(k+1);
                        foreach(Match pr in ParamName.Matches(part)) Shadow(v.Relative,owner,method,pr.Groups[1].Value);
                    }
                    v.Owner[k]=owner; v.Method[k]=method;
                    var cons=VbConst.Match(part);
                    var var=VbVar.Match(part);
                    if(owner.Length==0) continue;
                    if(var.Success) {
                        Shadow(v.Relative,owner,method,var.Groups[1].Value);
                        continue;
                    }
                    if(cons.Success) {
                        // Only container-level constants are resolved. Local constants can shadow them.
                        if(method.Length!=0) { Shadow(v.Relative,owner,method,cons.Groups[2].Value); continue; }
                        string value=cons.Groups[3].Value.Trim();
                        definitions.Add(new VbAtom { Name=cons.Groups[2].Value, Owner=owner, Line=k+1,
                            File=v.Relative, Value=value, Kind="Const", Method=method,
                            Private=Regex.IsMatch(cons.Groups[1].Value,@"\b(?:Private|Protected)\b",RegexOptions.IgnoreCase) });
                    } else if(kinds.Count>0 && Eq(kinds[kinds.Count-1],"Enum") && !cls.Success && !end.Success) {
                        var member=VbMember.Match(part);
                        if(member.Success) definitions.Add(new VbAtom { Name=member.Groups[1].Value, Owner=owner,
                            Line=k+1, File=v.Relative, Value=member.Groups[2].Value, Kind="Enum", Method="" });
                    }
                }
            }
        }
        static bool Eq(string a,string b) {return String.Equals(a,b,StringComparison.OrdinalIgnoreCase);}
        static bool OwnerMatch(string full,string suffix) {
            return Eq(full,suffix) || full.EndsWith("."+suffix,StringComparison.OrdinalIgnoreCase);
        }
        void Shadow(string file,string owner,string method,string id) {
            string key=file+"|"+owner+"|"+method;
            HashSet<string> set;
            if(!shadows.TryGetValue(key,out set)) shadows[key]=set=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            set.Add(id);
        }
        bool Shadowed(string file,string owner,string method,string id) {
            HashSet<string> set;
            return shadows.TryGetValue(file+"|"+owner+"|"+method,out set) && set.Contains(id);
        }
        VbAtom[] Find(string text,string owner,string method,string file,string kind) {
            int dot=text.LastIndexOf('.');
            string prefix=dot<0?"":text.Substring(0,dot);
            string member=text.Substring(dot+1);
            if(Shadowed(file,owner,method,dot<0?member:prefix.Split('.')[0])) return new VbAtom[0];
            return definitions.Where(d=>Eq(d.Name,member) && d.Kind==kind &&
                (dot<0? Eq(d.Owner,owner) : OwnerMatch(d.Owner,prefix)) &&
                (!d.Private || Eq(d.Owner,owner) && Eq(d.File,file))).Take(2).ToArray();
        }
        string Atom(string expr,string owner,string method,string file,List<string> trace,int depth) {
            if(depth>=5) return null;
            var literal=LiteralAtom.Match(expr);
            if(literal.Success) return literal.Groups[1].Value;
            if(DecimalDigits.IsMatch(expr)) return expr;
            if(!VbRef.IsMatch(expr)) return null;
            var rows=Find(expr,owner,method,file,"Const");
            if(rows.Length!=1) return null;
            var row=rows[0];
            var val=Atom(row.Value,row.Owner,row.Method,row.File,trace,depth+1);
            if(val!=null) trace.Insert(0,row.Anchor());
            return val;
        }
        string Kind(string expr,string owner,string method,string file,List<string> trace,int depth) {
            if(depth>=5 || !VbRef.IsMatch(expr)) return null;
            var rows=Find(expr,owner,method,file,"Const");
            if(rows.Length>1) return null;
            if(rows.Length==1) {
                var row=rows[0];
                var val=Kind(row.Value,row.Owner,row.Method,row.File,trace,depth+1);
                if(val!=null) trace.Insert(0,row.Anchor());
                return val;
            }
            var g=expr.LastIndexOf('.');
            if(g<1) return null;
            var name=expr.Substring(0,g);
            var member=expr.Substring(g+1);
            var typeCount=enumTypes.Count(t=>OwnerMatch(t,name));
            var enums=Find(expr,owner,method,file,"Enum");
            if(enums.Length>1 || typeCount>1) return null;
            if(enums.Length==1) {
                var row=enums[0];
                if(KnownKind.IsMatch(member)) { trace.Add(row.Anchor()); return member.ToUpperInvariant(); }
                if(!String.IsNullOrEmpty(row.Value) && VbRef.IsMatch(row.Value) && !Eq(row.Value,member)) {
                    var val=Kind(name+"."+row.Value,owner,method,file,trace,depth+1);
                    if(val!=null) trace.Insert(0,row.Anchor());
                    return val;
                }
                return null;
            }
if(typeCount==0 && !Shadowed(file,owner,method,expr.Split('.')[0]) &&
               !Shadowed(file,owner,method,"DATABUILDERAXLibLB") &&
               !Shadowed(file,owner,method,"DATABUILDERAXLib")) {
                var provider=KeyenceDeviceMember.Match(expr);
                if(provider.Success) {
                    trace.Add("keyence-qualified-device");
                    return provider.Groups[1].Value.ToUpperInvariant();
                }
            }
            // Dependency enums without source: only a syntactically device-like qualifier and exact mnemonic member.
            if(typeCount==0 && !Shadowed(file,owner,method,name.Split('.')[0]) &&
               Enumish.IsMatch(name) && KnownKind.IsMatch(member)) {
                trace.Add("enum-qualifier-only");
                return member.ToUpperInvariant();
            }
            return null;
        }
        static List<string> Args(string text) {
            var output=new List<string>();
            bool quoted=false;
            int nest=0,start=0;
            for(int i=0;i<text.Length;i++) {
                char c=text[i];
                if(c=='"') {
                    if(quoted && i+1<text.Length && text[i+1]=='"') i++;
                    else quoted=!quoted;
                    continue;
                }
                if(quoted) continue;
                if(c=='\'') return null;
                if(c=='(') nest++;
                if(c==')') {
                    if(nest==0) { output.Add(text.Substring(start,i-start).Trim()); return output; }
                    nest--;
                }
                if(c==',' && nest==0) { output.Add(text.Substring(start,i-start).Trim()); start=i+1; }
                if(output.Count>32) return null;
            }
            return null;
        }
        public string ResolveCall(string tail,VbInput input,int line,out string traceText) {
            traceText="";
            var args=Args(tail);
            if(args==null || args.Count==0 || args[0].Length==0) return null;
            string owner=input.Owner[line-1], method=input.Method[line-1], file=input.Relative;
            List<string> chain=new List<string>();
            string direct=Atom(args[0],owner,method,file,chain,0);
            if(direct!=null && Device.IsMatch(direct)) {
                traceText=" via-const raw="+direct+(chain.Count>0?" @"+String.Join(">",chain):"");
                return direct;
            }
            if(args.Count<2) return null;
            var v1=new List<string>(); var v2=new List<string>();
            string k1=Kind(args[0],owner,method,file,v1,0), k2=Kind(args[1],owner,method,file,v2,0);
            if(k1!=null && k2!=null) return null;
            string kind=k1??k2;
            if(kind==null) return null;
            chain=k1!=null?v1:v2;
            string value=Atom(args[k1!=null?1:0],owner,method,file,chain,0);
            if(value==null || !DecimalDigits.IsMatch(value)) return null;
            string addr=kind+value;
            if(!Device.IsMatch(addr)) return null;
            traceText=" split-args raw="+addr+(chain.Count>0?" @"+String.Join(">",chain):"");
            return addr;
        }
    }

    static void Counts(StringBuilder b,string side,Side v) {
        b.AppendLine(String.Format("{0}: candidates={1}; parsed={2}; refs={3}; unsupported={4}; unresolved={5}; unparsed={6}; skipped={7}; cap={8}; excluded_dirs={9}; bytes_read={10}",
            side,v.Candidates,v.Parsed,v.Uses.Count,v.Unsupported,v.Unresolved,v.Unknown,v.Skipped,v.Limited?"YES":"NO",v.IgnoredDirs,v.Bytes));
    }
    static Dictionary<string,List<Use>> Group(Side side) {
        return side.Uses.GroupBy(u=>u.Address,StringComparer.Ordinal).ToDictionary(g=>g.Key,g=>g.ToList(),StringComparer.Ordinal);
    }
    static string Sample(List<Use> uses) {
        return string.Join(" | ",uses.Take(5).Select(u=>u.Anchor()).ToArray()) + (uses.Count>5?" | +"+(uses.Count-5)+" refs":"");
    }
static string BaseAddress(string key) {
        int dot=key.IndexOf('.');
        return dot<0?key:key.Substring(0,dot);
    }
    static bool BitEvidence(Use u) {
        return u.Address.IndexOf('.')>=0 || Regex.IsMatch(u.Token,@"^(?:Read|Write)(?:Bit(?:s)?|Bool(?:ean)?)(?:Async)?(?:\s|$)",RegexOptions.IgnoreCase);
    }
    static bool WholeEvidence(Use u) {
        if(u.Address.IndexOf('.')>=0)return false;
        return Regex.IsMatch(u.Token,@"^(?:MOV|DMOV|(?:Read|Write)(?:Word(?:s)?|Int(?:16|32)|UInt(?:16|32)|Text|String)(?:Async)?)(?:\s|$)",RegexOptions.IgnoreCase);
    }
    static bool TypeConflict(List<Use> plc,List<Use> app) {
        return (plc.Any(BitEvidence)&&app.Any(WholeEvidence)) ||
               (plc.Any(WholeEvidence)&&app.Any(BitEvidence));
    }
    static string VerifyQuestion(List<Use> plc,List<Use> app) {
        if(plc.Any(x=>x.Mode=="write") && app.Any(x=>x.Mode=="write"))
            return " | PLC担当とアプリ担当に確認：同じ番地の書込み担当はどちらですか？";
        if(plc.All(x=>x.Mode=="read") && app.All(x=>x.Mode=="read"))
            return " | PLC担当に確認：この値を設定するラダー行はどこですか？";
        if(plc.Any(x=>x.Mode=="write"))
            return " | PLC担当に確認：値を書き込む条件と値の型を、このPLC行で示せますか？";
        return " | アプリ担当に確認：書込み契機とデータの型を、この呼出し行で示せますか？";
    }
    static Result Analyze(string ladder, string source) {
        var watch=Stopwatch.StartNew();
        if(String.IsNullOrWhiteSpace(ladder) && String.IsNullOrWhiteSpace(source)) throw new ArgumentException("SELECT_AT_LEAST_ONE_FOLDER");
        var r=new Result { Ladder=Inspect(ladder,true), App=Inspect(source,false) };
        var a=Group(r.Ladder); var b=Group(r.App);
        var cross=new StringBuilder(); var one=new StringBuilder(); var conflicts=new StringBuilder(); var relations=new StringBuilder();
        foreach (string key in a.Keys.Concat(b.Keys).Distinct(StringComparer.Ordinal).OrderBy(k=>k,StringComparer.Ordinal)) {
            List<Use> left,right;
            bool la=a.TryGetValue(key,out left), ap=b.TryGetValue(key,out right);
            if(la && ap) {
                if(TypeConflict(left,right)) {
                    r.TypeChecks++;
                    if(r.TypeChecks<=100) conflicts.AppendLine("TYPE_CHECK "+key+" | PLC担当とアプリ担当に確認：語全体とビット指定のどちらが契約ですか？\r\n  PLC "+Sample(left)+"\r\n  APP "+Sample(right));
                } else {
                    r.Matches++;
                    if(r.Matches<=200) cross.AppendLine("MATCH "+key+VerifyQuestion(left,right)+"\r\n  PLC "+Sample(left)+"\r\n  APP "+Sample(right));
                }
            } else if(la) {
                r.LadderOnly++;
                if(r.LadderOnly<=100) one.AppendLine("LADDER_ONLY "+key+" | アプリ担当に、この番地を読む／書く箇所を確認\r\n  PLC "+Sample(left));
            } else {
                r.AppOnly++;
                if(r.AppOnly<=100) one.AppendLine("APP_ONLY "+key+" | PLC担当に、この番地の割当と該当ラダーを確認\r\n  APP "+Sample(right));
            }
        }
var plcBases=a.Values.SelectMany(x=>x).GroupBy(x=>BaseAddress(x.Address),StringComparer.Ordinal).ToDictionary(x=>x.Key,x=>x.ToList(),StringComparer.Ordinal);
        var appBases=b.Values.SelectMany(x=>x).GroupBy(x=>BaseAddress(x.Address),StringComparer.Ordinal).ToDictionary(x=>x.Key,x=>x.ToList(),StringComparer.Ordinal);
        foreach(string baseKey in plcBases.Keys.Intersect(appBases.Keys,StringComparer.Ordinal).OrderBy(k=>k,StringComparer.Ordinal)) {
            List<Use> plc=plcBases[baseKey], app=appBases[baseKey];
            var plcBare=plc.Where(x=>x.Address==baseKey).ToList();
            var appBare=app.Where(x=>x.Address==baseKey).ToList();
            var plcBits=plc.Where(x=>x.Address!=baseKey).ToList();
            var appBits=app.Where(x=>x.Address!=baseKey).ToList();
            var plcEdges=new List<Use>(); var appEdges=new List<Use>();
            if(plcBare.Count>0 && appBits.Count>0) { plcEdges.AddRange(plcBare); appEdges.AddRange(appBits); }
            if(plcBits.Count>0 && appBare.Count>0) { plcEdges.AddRange(plcBits); appEdges.AddRange(appBare); }
            if(plcEdges.Count==0) continue;
            r.BaseChecks++;
            if(r.BaseChecks<=100) relations.AppendLine("BASE_CHECK "+baseKey+" | PLC担当とアプリ担当に確認：ベースが同じでも語とビットは別。PLCはどのビットを読み書きし、アプリはどの範囲を更新してよいですか？\r\n  PLC "+Sample(plcEdges)+"\r\n  APP "+Sample(appEdges));
        }
        var outp=new StringBuilder();
        outp.AppendLine("PULSAR 静的照合プローブ "+Version+" (検証用・製品版ではない)");
        outp.AppendLine("番地の表記が一致した候補のみ。接続先・型・幅・別名・実機挙動は未確認です。");
        outp.AppendLine("DMの先頭ゼロだけを比較時に揃えます。その他の機器種の基数・別表記は推定しません。");
        outp.AppendLine("TYPE_CHECK は型の相違候補。BASE_CHECK は数字の基底が同じだけでビットと語は結びつけない。どちらも一致件数に含めません。");
        outp.AppendLine("上の候補を1件選び、相手に聞く質問と両側の根拠を確認してください。");
        outp.AppendLine(String.Format("MATCH={0}; LADDER_ONLY={1}; APP_ONLY={2}",r.Matches,r.LadderOnly,r.AppOnly));
        outp.AppendLine(String.Format("TYPE_CHECK={0}; BASE_CHECK={1}",r.TypeChecks,r.BaseChecks));
        Counts(outp,"PLC",r.Ladder); Counts(outp,"APP",r.App);
        if(a.Count==0 || b.Count==0) {
            outp.AppendLine("両側で比較できる証拠が不足しています。一致0は非接続の証明ではありません。");
            if(a.Count==0) outp.AppendLine("PLC担当への質問：テキスト形式のニーモニック出力と番地の根拠行はどれですか？");
            if(b.Count==0) outp.AppendLine("アプリ担当への質問：PLC通信の呼び出しを含むC#/VB.NETフォルダと、番地を指定する行はどれですか？");
        }
        if(r.Ladder.Limited || r.App.Limited) outp.AppendLine("走査上限に到達。件数は一部です。対象フォルダを絞ってください。");
        if(r.Matches>200 || r.LadderOnly>100 || r.AppOnly>100) outp.AppendLine("明細は一致200件、片側各100件まで。番地ごとの根拠は先頭5参照まで。範囲を絞ると残りを表示できます。");
        outp.AppendLine(); outp.Append(cross).Append(conflicts).Append(relations).Append(one);
        if(r.Ladder.Notices.Count+r.App.Notices.Count!=0) {
            outp.AppendLine().AppendLine("未解釈・未対応・読取できなかった箇所（各側、先頭80件）");
            foreach(string u in r.Ladder.Notices) outp.AppendLine("PLC "+u);
            foreach(string u in r.App.Notices) outp.AppendLine("APP "+u);
        }
        outp.AppendLine("この検証器は入力の実行・ビルド・ネットワーク接続・入力ファイルの変更を行いません。");
        watch.Stop();
        r.Milliseconds=watch.ElapsedMilliseconds;
        outp.AppendLine("parse_and_report_ms="+r.Milliseconds);
        r.Report=outp.ToString();
        return r;
    }
    [STAThread]
    static int Main(string[] args) {
        if(args.Length==0) {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new ProbeWindow());
            return 0;
        }
        Console.OutputEncoding=new UTF8Encoding(false);
        if(args.Length==1 && args[0]=="--help") {
            Console.WriteLine("PulsarProbeV3.exe --ladder <local folder path> --app <local folder path>  (one side may be omitted; no arguments opens GUI)");
            return 0;
        }
        if(args.Length==1 && args[0]=="--version") { Console.WriteLine(Version); return 0; }
        string ladder=null, app=null;
        for(int i=0;i<args.Length;i+=2) {
            if(i+1>=args.Length) { Console.Error.WriteLine("INVALID_ARGUMENTS; use --help"); return 2; }
            if(args[i]=="--ladder" && ladder==null) ladder=args[i+1];
            else if(args[i]=="--app" && app==null) app=args[i+1];
            else { Console.Error.WriteLine("INVALID_ARGUMENTS; use --help"); return 2; }
        }
        try { Console.Write(Analyze(ladder,app).Report); return 0; }
        catch(ArgumentException ex) { Console.Error.WriteLine("INPUT_ERROR: "+PublicError(ex)); return 2; }
        catch(IOException) { Console.Error.WriteLine("INPUT_ERROR: IO_ERROR"); return 2; }
        catch(NotSupportedException) { Console.Error.WriteLine("INPUT_ERROR: INVALID_FOLDER_PATH"); return 2; }
        catch(UnauthorizedAccessException) { Console.Error.WriteLine("INPUT_ERROR: ACCESS_DENIED"); return 2; }
    }
    static string PublicError(ArgumentException e) {
        switch(e.Message) {
            case "SELECT_AT_LEAST_ONE_FOLDER": case "EMPTY_FOLDER": case "LOCAL_FOLDER_ONLY":
            case "DRIVE_ROOT_NOT_ALLOWED": case "MISSING_FOLDER": case "LINK_FOLDER_NOT_ALLOWED": return e.Message;
            default: return "INVALID_FOLDER_PATH";
        }
    }
    sealed class ProbeWindow : Form {
        TextBox ladder, app, report;
        Button run;
        public ProbeWindow() {
            Text="PULSAR | オフライン静的照合プローブ";
            Font=new Font("Segoe UI",10F); Size=new Size(1020,700); MinimumSize=new Size(650,400);
            StartPosition=FormStartPosition.CenterScreen;
            var grid=new TableLayoutPanel { Dock=DockStyle.Fill, ColumnCount=3, RowCount=6, Padding=new Padding(12) };
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute,150));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute,120));
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute,50));
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute,42));
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute,42));
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute,44));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent,100));
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute,29));
            var title=new Label { Dock=DockStyle.Fill, TextAlign=ContentAlignment.MiddleLeft,
                Text="① ラダーとソースのフォルダを選ぶ   ② 照合する   ③ 根拠行を見る" };
            grid.Controls.Add(title,0,0); grid.SetColumnSpan(title,3);
            AddPath(grid,1,"ラダーのフォルダ",out ladder);
            AddPath(grid,2,"プログラムのフォルダ",out app);
            run=new Button { Text="照合する", Anchor=AnchorStyles.Left, AutoSize=true, Name="Analyze" };
            grid.Controls.Add(run,1,3); AcceptButton=run;
            report=new TextBox { Dock=DockStyle.Fill, Multiline=true, ReadOnly=true, ScrollBars=ScrollBars.Both, WordWrap=false,
                Font=new Font("Consolas",10), Name="Report", Text="TXTニーモニックとC#/VB.NETを読み取ります。片側だけでも調査できます。" };
            grid.Controls.Add(report,0,4); grid.SetColumnSpan(report,3);
            var footer=new Label { Dock=DockStyle.Fill, TextAlign=ContentAlignment.MiddleLeft,
                Text="静的照合のみ ／ 実機・ネットワーク接続なし ／ ファイル変更なし" };
            grid.Controls.Add(footer,0,5); grid.SetColumnSpan(footer,3);
            Controls.Add(grid);
            run.Click+=delegate {
                var left=ladder.Text; var right=app.Text;
                run.Enabled=false; report.Text="読み取っています…";
                var worker=new System.ComponentModel.BackgroundWorker();
                worker.DoWork+=(o,e)=> { e.Result=Analyze(left,right); };
                worker.RunWorkerCompleted+=(o,e)=> {
                    if(IsDisposed) return;
                    run.Enabled=true;
                    var bad=e.Error as ArgumentException;
                    report.Text=e.Error==null?((Result)e.Result).Report:"読み取れませんでした: "+(bad==null?"IO_OR_ACCESS_ERROR":PublicError(bad));
                    report.SelectionStart=0; report.ScrollToCaret();
                    worker.Dispose();
                };
                worker.RunWorkerAsync();
            };
        }
        static void AddPath(TableLayoutPanel grid,int row,string label,out TextBox field) {
            grid.Controls.Add(new Label { Text=label, Dock=DockStyle.Fill, TextAlign=ContentAlignment.MiddleLeft },0,row);
            var input=new TextBox { Dock=DockStyle.Fill, Name=row==1?"LadderFolder":"AppFolder" };
            grid.Controls.Add(input,1,row); field=input;
            var select=new Button { Text="フォルダ選択", Dock=DockStyle.Fill, Name=row==1?"BrowseLadder":"BrowseApp" };
            select.Click+=delegate { using(var f=new FolderBrowserDialog { ShowNewFolderButton=false }) {
                if(f.ShowDialog()==DialogResult.OK) input.Text=f.SelectedPath;
            }};
            grid.Controls.Add(select,2,row);
        }
    }
}
