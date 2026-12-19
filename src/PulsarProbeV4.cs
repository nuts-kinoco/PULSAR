using System;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Linq;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Windows.Forms;

internal static partial class PulsarProbe {
    const string Version = "0.5.3-probe";
    const int MaxFiles = 1200, MaxDirs = 3500, MaxFindings = 12000;
    const long MaxBytes = 4194304L, MaxTotal = 67108864L;
    static readonly HashSet<string> Ignored = new HashSet<string>(new [] {
        ".git", ".vs", ".idea", ".venv", "bin", "obj", "node_modules", "packages", ".cache", "vendor", "dist", "__pycache__"
    }, StringComparer.OrdinalIgnoreCase);
    const string DevicePattern = @"(?:(?:DM|EM|FM|ZF|TM|CM|R|DR|MR|LR|CR|T|C|CTH|CTC|Z|D|M|X|Y)[0-9]+|[BW][0-9A-F]+)(?:\.[0-9]+)?";
    static Regex Rx(string x) { return new Regex(x, RegexOptions.CultureInvariant | RegexOptions.IgnoreCase, TimeSpan.FromSeconds(1)); }
    static readonly Regex Device = Rx("^" + DevicePattern + "$");
    static readonly Regex WordLike = Rx(@"^[BW][A-F]+$");
    static bool DeviceNumber(string kind,string value) {
        return HexArea(kind)?HexDigits.IsMatch(value):DecimalDigits.IsMatch(value);
    }
    static readonly Regex HexDigits=Rx(@"^[0-9A-F]+$");
    static readonly Regex DeviceArgument = Rx("^\\s*\"(" + DevicePattern + ")\"\\s*(?=[,)])");
    static readonly Regex Constant = Rx(@"^(?:(?:K|#)?[+-]?\d+(?:\.\d+)?(?:E[+-]?\d+)?|[H$][0-9A-F]+)$");
    static readonly Regex Call = Rx(@"\b((?:Read|Write)(?:Device(?:Block|Random)?|Word(?:s)?|Bit(?:s)?|Int16|Int32|UInt16|UInt32|Bool(?:ean)?|String|Data|Register(?:s)?|Plc)(?:Async)?)\s*\(");
    static readonly Regex VbAny = Rx(@"\b((?:Read|Write)(?:Device(?:Block|Random)?|Word(?:s)?|Bit(?:s)?|Int16|Int32|UInt16|UInt32|Bool(?:ean)?|String|Text|Data|Register(?:s)?|Plc)?(?:Async)?)\s*\(");
    static readonly Regex VbXml = Rx(@"(?:=|\bReturn\b)\s*<\w");
    static readonly Regex VbDeclare = Rx(@"\b(?:Function|Sub|Declare)\s+$");
    static readonly Regex CsDeclare = Rx(@"\b(?:public|private|protected|internal|static|abstract|virtual|override|extern|sealed|partial)\b");

    sealed class Use {
        public string Address, Mode, RelativePath, Token;
        public string Kind, Width, Area;
        public long Start, Last;
        public bool Definite, Indexed;
        public int Line;
        public string Anchor() { return RelativePath + ":" + Line + " [" + Mode + " " + Token + "]"; }
    }
    sealed class Side {
        public int Headers, Structures;
        public readonly List<Use> Uses = new List<Use>();
        public readonly List<string> Notices = new List<string>();
        public readonly List<string> UnresolvedSites = new List<string>();
        public readonly List<string> UnsupportedFiles = new List<string>();
        public int Candidates, Parsed, Unsupported, Unresolved, Unknown, Skipped, IgnoredDirs, Dirs;
        public long Bytes;
        public bool Limited;
        public int UnresolvedPaths,Partial;
        public readonly List<string> EmptyBranches=new List<string>();
        public readonly Dictionary<string,int> Reasons=new Dictionary<string,int>();
        // A possible log/display call is not an app reference. Keep one
        // witness per address solely to flag an otherwise unpaired PLC key.
        public readonly Dictionary<string,string> OutputHints=new Dictionary<string,string>();
        public void UnknownOutput(IEnumerable<string> addresses,string file,int line) {
            const string reason="LOG_OR_DISPLAY_UNKNOWN";
            UnknownCall(reason,file,line,"","");
            foreach(string key in addresses.Select(Canon)) {
                if(OutputHints.ContainsKey(key)) continue;
                if(OutputHints.Count>=MaxFindings) { Limited=true; break; }
                OutputHints.Add(key,"UNRESOLVED_"+reason+" "+file+":"+line);
            }
        }
        public void UnknownCall(string reason,string file,int line,string mode,string hint,bool firstPath=true) {
            // ParseApp visits each invocation position once, even on a shared line.
            if(firstPath) Unresolved++;
            UnresolvedPaths++;
            if(!Reasons.ContainsKey(reason)) Reasons[reason]=0;
            Reasons[reason]++;
            if(firstPath) {
                if(UnresolvedSites.Count<MaxFindings) UnresolvedSites.Add("UNRESOLVED_"+reason+" "+file+":"+line);
                else Limited=true;
            }
            if(hint.Length!=0 || mode=="registered") Notice("CALL_DETAIL",file+":"+line+" "+mode+hint,0);
        }
        public void Notice(string status, string name, int line) {
            if (Notices.Count < 80) Notices.Add(status + " " + name + (line > 0 ? ":" + line : ""));
        }
        public void Add(string address, string mode, string name, int line, string token, bool positioned) {
            if(Uses.Count >= MaxFindings) { Limited = true; return; }
            // Test the original spelling before Canon strips the zero from e.g. B0F.
            Uses.Add(new Use { Address=Canon(address), Mode=mode, RelativePath=name, Line=line, Token=token,
                Kind=!positioned && WordLike.IsMatch(address)?"AMBIGUOUS_TEXT":null });
        }
    }
    sealed class Result {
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
        var vbSources=new List<VbInput>(); var csSources=new List<VbInput>();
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
                    bool target=plc ? ext==".txt" || ext==".mnemonic" || ext==".mnm" : ext==".vb" || ext==".cs";
                    if(!target) {
                        if(plc) {
                            s.Unsupported++;
                            if(s.UnsupportedFiles.Count<MaxFindings) s.UnsupportedFiles.Add(Relative(root,file));
                            else s.Limited=true;
                        }
                        continue;
                    }
                    if(s.Candidates>=MaxFiles || s.Uses.Count>=MaxFindings) { s.Limited=true; break; }
                    s.Candidates++;
                    string rel=Relative(root,file);
                    try {
                        if((File.GetAttributes(file)&FileAttributes.ReparsePoint)!=0) { s.Skipped++; s.Notice("SKIPPED_LINK",rel,0); continue; }
                        var content=ReadText(file,s);
                        if(!plc) { (ext==".vb"?vbSources:csSources).Add(new VbInput(content,rel)); continue; }
                        bool ok=ParseLadder(content,rel,s);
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
        if(csSources.Count!=0) ParseApp(csSources,s,false);
        if(vbSources.Count!=0) ParseApp(vbSources,s,true);
        return s;
    }
    static string[] Lines(string src) { return src.Replace("\r\n","\n").Replace('\r','\n').Split('\n'); }
    static readonly Regex StepNumber=Rx(@"^(?:N?\d+:\s*|N?\d+\s+)");
    static readonly Regex Heading=Rx(@"^[A-Z_][\w.-]*\s*:");
    static readonly Regex SplitOperands=Rx(@"[\s,]+");
    const string IndexedPattern=@"("+DevicePattern+@")(?::(Z\d+|#[+-]?\d+))?";
    static readonly Regex Operand=Rx("^"+IndexedPattern+"$");
    static readonly Regex Mention=Rx(@"(?<![\w$])"+IndexedPattern+@"(?!\w)");
    static readonly Regex Compare=Rx(@"^(LD|AND|OR)(=|<>|<=|>=|<|>)$");
    static readonly Regex BitRead=Rx(@"^(LD|LDB|AND|ANB|OR|ORB|(?:LD|AN|OR)[PF]B?)$");
    static readonly Regex BitWrite=Rx(@"^(OUT|OUB|SET|RES|RST|DIFU|DIFD)$");
    static readonly Regex Structural=Rx(@"^(END|ENDH|NOP|MPS|MRD|MPP|ANL|ORL|CON|INV|MEP|MEF|MC|MCR|RET|NEXT|BREAK|RETURN)$");
    static readonly Regex LabelControl=Rx(@"^(CALL|SBN|CJ|NCJ|GOTO|LABEL|SCJ)$");
    static readonly Regex Linear=Rx(@"^(DM|EM|FM|ZF|TM|CM|W)$");

    // Keep a single opaque token per literal. Comment delimiters inside quotes are data.
    static string LadderCode(string raw,ref string endComment) {
        var b=new StringBuilder();
        for(int i=0;i<raw.Length;i++) {
            if(endComment!=null) {
                int stop=raw.IndexOf(endComment,i,StringComparison.Ordinal);
                if(stop<0) break;
                i=stop+1; endComment=null; continue;
            }
            char c=raw[i], next=i+1<raw.Length?raw[i+1]:'\0';
            if(c==';'||c=='\''||(c=='/'&&next=='/')) break;
            if((c=='/'||c=='(')&&next=='*') {
                endComment=c=='/'?"*/":"*)"; b.Append(' '); i++; continue;
            }
            if(c!='"') { b.Append(c); continue; }
            int bytes=0; bool ascii=true;
            while(++i<raw.Length) {
                if(raw[i]=='"') {
                    if(i+1>=raw.Length || raw[i+1]!='"') break;
                    i++;
                } else if(raw[i]=='\\' && i+1<raw.Length && raw[i+1]=='"') {
                    ascii=false; i++;
                } else if(raw[i]>127) ascii=false;
                bytes++;
            }
            b.Append(i==raw.Length?"!unterminated":ascii?"\""+bytes:"\"?");
        }
        return StepNumber.Replace(b.ToString().Trim(),"").ToUpperInvariant();
    }
    static bool HexArea(string area) { return area=="W" || area=="B"; }
    static bool Location(string address,out string area,out long number) {
        var m=Numbered.Match(address);
        area=m.Groups[1].Value;
        var style=HexArea(area)?System.Globalization.NumberStyles.AllowHexSpecifier:System.Globalization.NumberStyles.None;
        return Int64.TryParse(m.Groups[2].Value,style,System.Globalization.CultureInfo.InvariantCulture,out number)
            && number>=0 && number<=Int32.MaxValue;
    }
    static string AtOffset(string area,long number) {
        return area+number.ToString(HexArea(area)?"X":"D",System.Globalization.CultureInfo.InvariantCulture);
    }
    static bool Unsigned(string token,out int n) {
        bool hex=token.StartsWith("$")||token.StartsWith("H");
        return Int32.TryParse(token.TrimStart('$','H','K','#'),hex?System.Globalization.NumberStyles.AllowHexSpecifier:
            System.Globalization.NumberStyles.Integer,System.Globalization.CultureInfo.InvariantCulture,out n) && n>=0 && Constant.IsMatch(token);
    }

    // One character per explicit operand: r/w/b = read/write/both, n = 16-bit count.
    // The special cases below change widths, never the order of the operands.
    static string Signature(string op,string suffix) {
        if(suffix=="") {
            if(BitRead.IsMatch(op)) return "r";
            if(BitWrite.IsMatch(op)) return "w";
            if(op=="SMOV") return "rw";
            if(op=="SADD") return "rrw";
            if(op=="SCMP") return "rr";
            if(op=="TMR"||op=="TMH"||op=="TMS") return "wr";
        }
        if(suffix!="" && suffix!="U" && suffix!="D" && suffix!="S" && suffix!="L" && suffix!="F" && suffix!="DF") return null;
        if(Compare.IsMatch(op)) return "rr";
        switch(op) {
            case "MOV": return "rw";
            case "LDA": case "ADD": case "SUB": case "MUL": case "DIV": case "CMP": return "r";
            case "STA": return "w";
            case "CAL+": case "CAL-": case "CAL*": case "CAL/": return "rrw";
            case "FMOV": return "rwn";
        }
        if(suffix=="F"||suffix=="DF") return null;
        if(op=="INC"||op=="DEC") return "b";
        if(op=="CAL<<"||op=="CAL>>") return "bn";
        if(suffix=="S"||suffix=="L") return null;
        switch(op) {
            case "CAL&": case "CAL|": case "CAL^": return "rrw";
            case "CAL~": return "rw";
            case "BMOV": return "rwn";
            case "FOR": return "r";
            default: return null;
        }
    }
    static void Record(Side s,string rel,int line,string token,string address,string mode,string width,
                       string kind="PLC_REF",int span=1,bool definite=true,string indexed=null) {
        if(s.Uses.Count>=MaxFindings) { s.Limited=true; return; }
        string key=Canon(address),area; long start;
        bool linear=Location(key,out area,out start) && Linear.IsMatch(area) && key.IndexOf('.')<0;
        if(indexed!=null) token+=" indexed="+indexed;
        if(key!=address) token+=" raw="+address;
        if(width!=null) token+=" width="+width;
        long last=linear?start+span-1:-1;
        if(kind=="RANGE" || (kind=="PLC_REF" && width=="string"))
            token+=" "+(definite?"end=":"max=")+(linear?AtOffset(area,last):"?");
        s.Uses.Add(new Use {Address=key, RelativePath=rel, Line=line, Mode=mode, Token=token,
            Width=width,Kind=kind,Area=area,Start=start,Last=last,Definite=definite,Indexed=indexed!=null});
    }
    static void RecordOperand(Side s,string rel,int line,string token,Match operand,string mode,string width,
                              int words,bool range,bool definite) {
        string address=operand.Groups[1].Value, index=operand.Groups[2].Value;
        if(index.Length!=0) {
            Record(s,rel,line,token,address,mode,width,"INDEX",indexed:operand.Value);
            if(index[0]=='Z') Record(s,rel,line,token+" index-register",index,"read","32bit");
            return;
        }
        if(range) {
            Record(s,rel,line,token,address,mode,width,"RANGE",words,definite);
            return;
        }
        Record(s,rel,line,token,address,mode,width,"PLC_REF",words,definite);
        if(words<=1 || width=="string") return;
        string area; long start;
        if(!Location(address,out area,out start) || !Linear.IsMatch(area)) return;
        for(int offset=1;offset<words;offset++)
            Record(s,rel,line,token+" from="+Canon(address)+" offset="+offset,AtOffset(area,start+offset),mode,width);
    }
    static bool ParseOperation(Side s,string rel,int line,string token,string[] args) {
        string name=token.StartsWith("@")?token.Substring(1):token;
        int dot=name.IndexOf('.');
        string op=dot<0?name:name.Substring(0,dot), suffix=dot<0?"":name.Substring(dot+1);
        if(dot>=0 && suffix=="") return false;
        int count;
        if((args.Length==0 && Structural.IsMatch(name)) ||
           (args.Length==1 && LabelControl.IsMatch(name) && Unsigned(args[0],out count))) {
            s.Structures++; return true;
        }
        string sig=Signature(op,suffix);
        if(sig==null || args.Length!=sig.Length) return false;
        bool timer=op=="TMR"||op=="TMH"||op=="TMS";
        bool text=op=="SMOV"||op=="SADD"||op=="SCMP";
        bool bit=BitRead.IsMatch(op)||BitWrite.IsMatch(op);
        bool block=op=="BMOV"||op=="FMOV";
        int size=timer || suffix=="D"||suffix=="L"||suffix=="F"?2:suffix=="DF"?4:1;
        if(timer) {
            string id=args[0].StartsWith("T")?args[0].Substring(1):args[0];
            int no;
            if(!Unsigned(id,out no) || no>3999) return false;
            args[0]="T"+no;
        }
        // Validate the entire instruction before emitting any definite references.
        var operands=args.Select(x=>Operand.Match(x)).ToArray();
        for(int i=0;i<args.Length;i++) {
            if(operands[i].Success) {
                if(!bit && operands[i].Groups[1].Value.Contains(".")) return false;
                continue;
            }
            if(sig[i]=='w'||sig[i]=='b'||(op=="BMOV"&&i==0)) return false;
            if(text ? !args[i].StartsWith("\"") : !Constant.IsMatch(args[i])) return false;
        }
        count=65535;
        bool fixedCount=block && !operands[2].Success;
        if(fixedCount && (!Unsigned(args[2],out count) || count>65535 || count==0)) return false;
        if(op=="FOR" && !operands[0].Success) s.Structures++;
        for(int i=0;i<args.Length;i++) {
            if(!operands[i].Success) continue;
            string mode=sig[i]=='b'?"both":sig[i]=='w'?"write":"read";
            int words=sig[i]=='n'?1:size;
            if(i==2 && (op=="CAL*"||op=="CAL/") && suffix!="F" && suffix!="DF") words*=2;
            bool range=block && (i==1 || (op=="BMOV"&&i==0));
            string width=bit?"bit":text?"string":words+"word";
            bool definite=true;
            if(range) {
                width+="*"+(fixedCount?count.ToString():"?");
                words*=count; definite=fixedCount;
            } else if(text) {
                definite=false; words=1000;
                if(mode=="write") {
                    int bytes=1;
                    definite=true;
                    for(int j=0;j<i;j++) {
                        int len;
                        if(!args[j].StartsWith("\"") || !Int32.TryParse(args[j].Substring(1),out len)) { definite=false; break; }
                        bytes+=len;
                    }
                    if(definite) words=(bytes+1)/2;
                }
            }
            RecordOperand(s,rel,line,token,operands[i],mode,width,words,range,definite);
        }
        return true;
    }
    static bool ParseLadder(string src,string rel,Side s) {
        bool recognized=false; int n=0;
        string endComment=null;
        foreach(string raw in Lines(src)) {
            n++;
            string line=LadderCode(raw,ref endComment);
            if(line.Length==0) continue;
            if(s.Uses.Count>=MaxFindings) { s.Limited=true; break; }
            if(Heading.IsMatch(line) && !Mention.IsMatch(line)) { s.Headers++; recognized=true; continue; }
            string[] parts=SplitOperands.Split(line);
            string token=parts[0];
            if(ParseOperation(s,rel,n,token,parts.Skip(1).ToArray())) { recognized=true; continue; }
            s.Unknown++; s.Notice("UNPARSED_LADDER",rel,n);
            foreach(Match m in Mention.Matches(line)) {
                if(s.Uses.Count>=MaxFindings) { s.Limited=true; break; }
                string index=m.Groups[2].Value;
                string address=m.Groups[1].Value;
                Record(s,rel,n,token,address,"unknown",null,WordLike.IsMatch(address)?"AMBIGUOUS_TEXT":"MENTION",
                       indexed:index==""?null:m.Value);
                if(index.StartsWith("Z")) Record(s,rel,n,token,index,"unknown",null,"MENTION");
                recognized=true;
            }
        }
        return recognized;
    }
    // Keep the code mask aligned with the original text, including physical newlines.
    sealed class Statement {
        public string Text, Code, File, Owner, Method;
        public int Line;
        public int At(int offset) {
            int n=Line;
            for(int i=0;i<offset;i++) if(Text[i]=='\n') n++;
            return n;
        }
        public string Anchor() { return File+":"+Line; }
    }
    static readonly Regex ContinueLine=Rx(@"(?:^|\s)_\s*$");
    static IEnumerable<Statement> Statements(string src,string rel,bool vb,Side side) {
        bool block=false, verbatim=false, vbXml=false;
        int n=0, rawQuoteCount=0, start=1, depth=0;
        var body=new StringBuilder(); var masked=new StringBuilder();
        foreach(string line in Lines(src)) {
            n++;
            char[] mask=line.ToCharArray(), clean=line.ToCharArray();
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
                    mask[i]=clean[i]=' ';
                    if(c=='*' && next=='/') { i++; mask[i]=clean[i]=' '; block=false; }
                } else if(verbatim || quote || character) {
                    mask[i]=' ';
                    if((verbatim || vb) && c=='"' && next=='"') mask[++i]=' ';
                    else if(!vb && !verbatim && c=='\\' && i+1<line.Length) mask[++i]=' ';
                    else if(c=='"' && !character) { quote=false; verbatim=false; }
                    else if(c=='\'' && character) character=false;
                } else if((vb && (c=='\'' || (c=='R' || c=='r') && i+3<=line.Length && String.Compare(line,i,"Rem",0,3,StringComparison.OrdinalIgnoreCase)==0 &&
                           (i+3==line.Length || Char.IsWhiteSpace(line[i+3])) && (i==0 || Char.IsWhiteSpace(line[i-1]) || line[i-1]==':'))) ||
                          (!vb && c=='/' && next=='/')) {
                    for(int j=i;j<line.Length;j++) mask[j]=clean[j]=' ';
                    break;
                } else if(!vb && c=='/' && next=='*') {
                    mask[i]=clean[i]=' '; i++; mask[i]=clean[i]=' '; block=true;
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
            if(vb && (vbXml || VbXml.IsMatch(code))) {
                vbXml=code.IndexOf("</",StringComparison.Ordinal)<0 && code.IndexOf("/>",StringComparison.Ordinal)<0;
                side.Unknown++; side.Notice("UNSUPPORTED_VB_XML_LITERAL",rel,n); continue;
            }
            if(body.Length==0) start=n;
            bool more=vb && ContinueLine.IsMatch(code) && new string(clean).TrimEnd().EndsWith("_");
            if(more) {
                int at=code.LastIndexOf('_'); clean[at]=mask[at]=' ';
            }
            if(vb && !more && Regex.IsMatch(new string(clean),@"[&+=.,]\s*$")) more=true;
            body.Append(clean); masked.Append(mask);
            foreach(char c in mask) {
                if(c=='(' || vb && c=='{') depth++;
                if(c==')' || vb && c=='}') depth=Math.Max(0,depth-1);
            }
            if((more || depth>0) && body.Length<131072) {
                body.Append('\n'); masked.Append('\n'); continue;
            }
            if(masked.Length>0 && !String.IsNullOrWhiteSpace(masked.ToString()))
                yield return new Statement { Text=body.ToString(),Code=masked.ToString(),File=rel,Line=start };
            body.Clear(); masked.Clear(); depth=0;
        }
        if(body.Length>0) yield return new Statement { Text=body.ToString(),Code=masked.ToString(),File=rel,Line=start };
    }
    static readonly Regex Invocation=Rx(@"\b(\w+)\s*(?:(?:\(\s*Of\s+[\w.,\s]+\)|<[\w.,\s]+>)\s*)?\(");
    static readonly Regex NamedArgument=Rx(@"^\w+\s*:\s*=?\s*");
    static readonly Regex Control=Rx(@"^(?:If|ElseIf|While|Until|Case|Select|For|Return|Not|And|Or|AndAlso|OrElse|Switch|When|Using|Catch|SyncLock|Throw|typeof|nameof|sizeof)$");
    static readonly Regex Generic=Rx(@"^(?:Read|Write)(?:Async)?$");
    static readonly Regex TextApi=Rx(@"^(?:Read|Write)Text$");
    static readonly Regex GenericHint=Rx(@"\b\w*(?:Device|Memory|DevType|Area)\w*\.|\b(?:DM|MR)[0-9]+\b");
    static bool Declaration(Statement st,Match m,bool vb) {
        string prefix=st.Code.Substring(0,m.Index);
        if(vb) return VbDeclare.IsMatch(prefix);
        int cut=prefix.LastIndexOfAny(new[]{'{','}',';'});
        prefix=prefix.Substring(cut+1).TrimEnd();
        return !prefix.EndsWith(".") && CsDeclare.IsMatch(prefix) && !prefix.Contains("=") && !prefix.EndsWith("new");
    }
    // Split only at this invocation's argument depth. Nested calls are scanned separately.
    static List<string> Arguments(Statement st,int start,out int end) {
        int depth=0;
        var result=new List<string>();
        for(int i=start;i<st.Code.Length;i++) {
            char c=st.Code[i];
            if(c==')' && depth==0) {
                string last=st.Text.Substring(start,i-start).Trim();
                if(last.Length>0 || result.Count>0) result.Add(last);
                end=i+1; return result;
            }
            if(c=='(' || c=='{' || c=='[') depth++;
            if(c==')' || c=='}' || c==']') depth--;
            if(c==',' && depth==0) {
                result.Add(st.Text.Substring(start,i-start).Trim()); start=i+1;
            }
        }
        end=st.Code.Length; return null;
    }
    static string Unwrap(string arg) {
        arg=arg.Trim();
        for(int i=0;i<24 && arg.Length>=2 && arg[0]=='(' && arg[arg.Length-1]==')';i++)
            arg=arg.Substring(1,arg.Length-2).Trim();
        return arg;
    }
    static string Qualified(string arg) {
        return Regex.Replace(Unwrap(arg),@"\s*\.\s*",".");
    }
    static bool DeviceArg(string arg) {
        return KeyenceDeviceMember.IsMatch(Qualified(NamedArgument.Replace(arg,"")));
    }
    static void ParseApp(List<VbInput> files,Side side,bool vb) {
        var legacy=vb?new VbWorld(files,side):null;
        new CsWorld(vb,legacy,side).Scan(files);
    }

    static readonly Regex VbContainer=Rx(@"^\s*(?:(?:Public|Private|Friend|Protected|Partial|NotInheritable|MustInherit)\s+)*(Namespace|Module|Class|Structure|Enum)\s+([A-Z_]\w*(?:\.[A-Z_]\w*)*)\b");
    static readonly Regex VbContainerEnd=Rx(@"^\s*End\s+(Namespace|Module|Class|Structure|Enum)\b");
    static readonly Regex VbMethod=Rx(@"^\s*(?:(?:Public|Private|Protected|Friend|Shared|Overloads|Overrides|Async|Iterator|Partial|Default|ReadOnly|WriteOnly)\s+)*(Sub|Function|Property)\s+([A-Z_]\w*)\b");
    static readonly Regex VbMethodEnd=Rx(@"^\s*End\s+(Sub|Function|Property)\b");
    static readonly Regex VbConst=Rx(@"^\s*((?:(?:Public|Private|Protected|Friend|Shadows)\s+)*)Const\s+([A-Z_]\w*)(?:\s+As\s+[A-Z_]\w*(?:\.[A-Z_]\w*)*)?\s*=\s*(.+)$");
    static readonly Regex VbVar=Rx(@"^\s*(?:(?:Public|Private|Protected|Friend|Shared|ReadOnly|Shadows)\s+)*(?:Dim|Static)\s+([A-Z_]\w*)\b");
    static readonly Regex ParamName=Rx(@"\b([A-Z_]\w*)\s+As\s+[A-Z_]\w*");
    // The qualified source spelling does not prove that the library or PLC is present.
    static readonly Regex KeyenceDeviceMember=Rx(@"^(?:Global\.)?DATABUILDERAXLib(?:LB)?\.DBPlcDevice\.DKV[A-Z0-9]+_(DM|EM|FM|ZF|MR|LR|CR|CM|R|B|W|T|C|TM)$");
    static readonly Regex KnownKind=Rx(@"^(?:DM|EM|FM|ZF|W|B|R|MR|LR|CR|T|C|Z|D|M|X|Y)$");
    static readonly Regex Enumish=Rx(@"(?:Device|DevType|Memory|Area|PLC|KV|Register)");
    static readonly Regex VbMember=Rx(@"^\s*([A-Z_]\w*)\s*(?:=\s*([A-Z_]\w*|\d+))?\s*$");
    static readonly Regex VbRef=Rx(@"^[A-Z_]\w*(?:\.[A-Z_]\w*)*$");
    static readonly Regex DecimalDigits=Rx(@"^[0-9]+$");
    static readonly Regex LiteralAtom=Rx("^\"([A-Z0-9.]+)\"$");
    static readonly Regex Numbered=Rx(@"^(DM|EM|FM|ZF|TM|CM|R|DR|MR|LR|CR|T|C|CTH|CTC|Z|D|M|X|Y|B|W)([0-9A-F]+)(\.[0-9]+)?$");
    static string Canon(string value) {
        string upper=value.ToUpperInvariant();
        var m=Numbered.Match(upper);
        if(!m.Success) return upper;
        string tail=m.Groups[2].Value.TrimStart('0');
        return m.Groups[1].Value+(tail.Length==0?"0":tail)+m.Groups[3].Value;
    }
    sealed class VbInput {
        public readonly string Content,Relative;
        public List<Statement> Body;
        public VbInput(string v,string name) { Content=v; Relative=name; }
    }
    sealed class VbAtom {
        public string Name,Owner,Value,File,Method,Kind,Type;
        public Statement Site;
        public int Line;
        public bool Private;
        public string Anchor() { return File+":"+Line; }
    }
    sealed class VbWorld {
        readonly List<VbAtom> definitions=new List<VbAtom>();
        readonly Dictionary<string,HashSet<string>> shadows=new Dictionary<string,HashSet<string>>(StringComparer.OrdinalIgnoreCase);
        readonly HashSet<string> enumTypes=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        public VbWorld(List<VbInput> sources,Side side) {
            foreach(var v in sources) {
                var owners=new List<string>(); var kinds=new List<string>(); string method="";
                v.Body=Statements(v.Content,v.Relative,true,side).ToList();
                foreach(var st in v.Body) {
                    int k=st.Line-1;
                    string part=st.Text;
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
                    st.Owner=owner; st.Method=method;
                    var cons=VbConst.Match(part);
                    var var=VbVar.Match(part);
                    if(owner.Length==0) continue;
                    if(var.Success) {
                        Shadow(v.Relative,owner,method,var.Groups[1].Value);
                        continue;
                    }
                    if(cons.Success) {
                        // Local constants are indexed with their routine's single assignments.
                        if(method.Length!=0) { Shadow(v.Relative,owner,method,cons.Groups[2].Value); continue; }
                        string value=cons.Groups[3].Value.Trim();
                        definitions.Add(new VbAtom { Name=cons.Groups[2].Value, Owner=owner, Line=k+1,
                            File=v.Relative, Value=value, Kind="Const", Method=method, Site=st, Type=DeclaredType(part),
                            Private=Regex.IsMatch(cons.Groups[1].Value,@"\b(?:Private|Protected)\b",RegexOptions.IgnoreCase) });
                    } else if(kinds.Count>0 && Eq(kinds[kinds.Count-1],"Enum") && !cls.Success && !end.Success) {
                        var member=VbMember.Match(part);
                        if(member.Success) definitions.Add(new VbAtom { Name=member.Groups[1].Value, Owner=owner,
                            Line=k+1, File=v.Relative, Value=member.Groups[2].Value, Kind="Enum", Method="" });
                    }
                }
                Index(v);
            }
            foreach(var fn in routines) callers[fn.Name]=new List<Caller>();
            foreach(var v in sources) IndexCalls(v);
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
        // Index writes and callers before resolving any use, including writes after it.
        const string Id=@"[A-Z_]\w*";
        const string PathId=Id+@"(?:\."+Id+@")*";
        static readonly Regex Field=Rx(@"^\s*(?:(?:Private|Protected|Public|Friend|Shared|ReadOnly|Dim|Shadows|Static)\s+)+("+Id+@")\s*(?:\(\s*\))?\s*(?:As\b[^=]*)?(?:=\s*([\s\S]+))?$");
        static readonly Regex GroupedFields=Rx(@"^\s*(?:(?:Public|Private|Friend|Dim|ReadOnly)\s+)+("+Id+@"(?:\s+As\s+"+PathId+@")?(?:\s*,\s*"+Id+@"(?:\s+As\s+"+PathId+@")?)+)\s*$");
        static readonly Regex Local=Rx(@"^\s*(?:Dim|Const)\s+("+Id+@")\s*(?:As\b[^=]*)?(?:=\s*([\s\S]+))?$");
        static readonly Regex Assignment=Rx(@"(?:^|:|\bThen\s+|\bElse\s+)\s*(?:Let\s+)?("+PathId+@")\s*([+\-*/\\&^]?=)\s*");
        static readonly Regex ArrayWrite=Rx(@"(?:^|:|\bThen\s+|\bElse\s+)\s*(?:ReDim\s+(?:Preserve\s+)?|Erase\s+)("+PathId+@")|(?:^|:|\bThen\s+|\bElse\s+)\s*("+PathId+@")\s*\([^)]*\)(?:\s*\.\s*("+Id+@"))?\s*(?:[+\-*/\\&^]?=)");
        static readonly Regex ArrayArgument=Rx(@"^("+PathId+@")\s*\([^)]*\)(?:\s*\.\s*("+Id+@"))?$");
        static readonly Regex Formal=Rx(@"^(?:ByVal\s+)?("+Id+@")(?:\s+As\s+("+PathId+@"))?$");
        static readonly Regex TypeName=Rx(@"\bAs\s+(?:New\s+)?("+PathId+@")\b");
        static string DeclaredType(string decl) {
            return TypeName.Match(decl.Split('=')[0]).Groups[1].Value;
        }
        static readonly Regex SimpleCopy=Rx(@"^\s*(?:Me\.)?("+Id+@")\s*=\s*("+Id+@")\s*$");
        static readonly Regex LoopStart=Rx(@"^\s*For\s+("+Id+@")(?:\s+As\s+Integer)?\s*=\s*([\s\S]+?)\s+To\s+([\s\S]+?)(?:\s+Step\s+([\s\S]+?))?\s*$");
        static readonly Regex IfStart=Rx(@"^\s*(If|ElseIf)\s+([\s\S]*?)\s+Then\s*$");
        static readonly Regex TableRef=Rx(@"^("+PathId+@")\s*\(\s*("+Id+@")\s*\)\.("+Id+@")$");
        static readonly Regex Initializer=Rx(@"^New\s+("+PathId+@")\s*\(\s*\)\s*\{([\s\S]*)\}\s*$");
        static readonly Regex Element=Rx(@"\G\s*New\s+("+PathId+@")\s*\(");
        static readonly Regex Predicate=Rx(@"^([\s\S]+?)\s*(<>|=)\s*(""[^""]*""|True|False)$");
        static readonly Regex SimpleValue=Rx(@"^(?:""(?:[^""]|"""")*""|True|False|-?[0-9]+)$");
        static readonly Regex NumberCast=Rx(@"^(?:(?:System\.)?Convert\.ToInt32|CInt)\s*\(([\s\S]*)\)$");
        static readonly Regex AsText=Rx(@"^([\s\S]+)\.ToString\s*\(\s*\)$");
        static readonly StringComparer CI=StringComparer.OrdinalIgnoreCase;
        static string Last(string id) { return id.Substring(id.LastIndexOf('.')+1); }
        sealed class Write {
            public Statement Site;
            public string Value,Target;
            public int Offset;
        }
        sealed class Caller {
            public Statement Site;
            public List<string> Args;
            public int Line;
            public bool Bound;
        }
        sealed class Routine {
            public Statement Start;
            public string Name;
            public bool Open,Unsafe;
            public readonly List<string> Params=new List<string>();
            public readonly Dictionary<string,string> Types=new Dictionary<string,string>(CI);
            public readonly List<Statement> Body=new List<Statement>();
            public readonly HashSet<string> Locals=new HashSet<string>(CI);
            public readonly Dictionary<string,List<Write>> Writes=new Dictionary<string,List<Write>>(CI);
        }
        sealed class Guard {
            public string Test;
            public bool Negative;
        }
        sealed class Block {
            public string Kind;
            public Statement Start,End;
            public readonly List<Guard> Tests=new List<Guard>();
        }
        sealed class Context {
            public Routine Function;
            public Statement[] Loops;
            public Guard[] Guards;
            public Block[] Scope;
            public bool UnsafeGuard,OuterGuard;
        }
        readonly Dictionary<Statement,Context> contexts=new Dictionary<Statement,Context>();
        readonly List<Routine> routines=new List<Routine>();
        readonly Dictionary<string,List<Caller>> callers=new Dictionary<string,List<Caller>>(CI);
        readonly Dictionary<string,List<Write>> writes=new Dictionary<string,List<Write>>(CI);
        readonly List<VbAtom> fields=new List<VbAtom>();
        readonly HashSet<string> structures=new HashSet<string>(CI);
        readonly Dictionary<string,HashSet<int>> byRef=new Dictionary<string,HashSet<int>>(CI);
        readonly Dictionary<string,HashSet<string>> changedFields=new Dictionary<string,HashSet<string>>(CI);
        void ChangeArray(Statement st,string path,string member) {
            string key=Last(path);
            if(member.Length==0) { Record(writes,key,new Write { Site=st }); return; }
            HashSet<string> changed;
            if(!changedFields.TryGetValue(key,out changed)) changedFields[key]=changed=new HashSet<string>(CI);
            changed.Add(member);
        }
        readonly HashSet<string> textComparison=new HashSet<string>(CI);
        static void Record(Dictionary<string,List<Write>> map,string key,Write w) {
            List<Write> list;
            if(!map.TryGetValue(key,out list)) map[key]=list=new List<Write>();
            list.Add(w);
        }
        static Write ValueAt(Statement st,Group value) {
            return new Write { Site=st,Value=value.Value.Trim(),Offset=value.Index };
        }
        static readonly Regex OpenBlock=Rx(@"^(While|Do|Select|Try)\b");
        static readonly Regex CloseBlock=Rx(@"^(?:End\s+(If|While|Select|Try)|Loop\b|Next\b)\b");
        static readonly Regex InlineControl=Rx(@"^(?:If|ElseIf|Else|GoTo|Exit|Continue)\b");
        // An Else branch gets a new identity. Earlier snapshots must keep their
        // own predicates, including when checking whether a local dominates a use.
        static bool TrackBlock(Statement st,string code,List<Block> blocks) {
            var close=CloseBlock.Match(code);
            if(close.Success) {
                string kind=close.Groups[1].Success?close.Groups[1].Value:
                    code.StartsWith("Loop",StringComparison.OrdinalIgnoreCase)?"Do":"For";
                if(blocks.Count==0 || !Eq(blocks.Last().Kind,kind)) return false;
                blocks.Last().End=st;
                blocks.RemoveAt(blocks.Count-1);
                return true;
            }
            if(Regex.IsMatch(code,@"^For\b",RegexOptions.IgnoreCase)) {
                blocks.Add(new Block { Kind="FOR",Start=st });
                return true;
            }
            var open=OpenBlock.Match(code);
            if(open.Success) {
                blocks.Add(new Block { Kind=open.Groups[1].Value.ToUpperInvariant() });
                return true;
            }
            var test=IfStart.Match(st.Text);
            if(test.Success || Eq(code.Trim(),"Else")) {
                var branch=new Block { Kind="IF" };
                if(!Eq(test.Groups[1].Value,"If")) {
                    if(blocks.Count==0 || blocks.Last().Kind!="IF") return false;
                    foreach(var g in blocks.Last().Tests) branch.Tests.Add(new Guard { Test=g.Test,Negative=true });
                    blocks.RemoveAt(blocks.Count-1);
                }
                if(test.Success) branch.Tests.Add(new Guard { Test=test.Groups[2].Value.Trim() });
                blocks.Add(branch);
                return true;
            }
            if(Regex.IsMatch(code,@"^(?:Case|Catch|Finally)\b",RegexOptions.IgnoreCase) && blocks.Count>0)
                blocks[blocks.Count-1]=new Block { Kind=blocks.Last().Kind };
            return !InlineControl.IsMatch(code);
        }
        void Index(VbInput file) {
            Routine fn=null;
            var blocks=new List<Block>();
            foreach(var st in file.Body) {
                string code=st.Code.TrimStart();
                if(Regex.IsMatch(code,@"^Option\s+Compare\s+Text\b",RegexOptions.IgnoreCase)) textComparison.Add(file.Relative);
                var container=VbContainer.Match(code);
                if(container.Success && Eq(container.Groups[1].Value,"Structure")) structures.Add(st.Owner);
                if(VbMethodEnd.IsMatch(code)) { fn=null; blocks.Clear(); continue; }
                var header=VbMethod.Match(code);
                if(header.Success) {
                    fn=new Routine { Start=st,Name=header.Groups[2].Value,Open=!Regex.IsMatch(code,@"\bPrivate\b",RegexOptions.IgnoreCase) };
                    routines.Add(fn); blocks.Clear();
                    int open=st.Code.IndexOf('('),end;
                    var args=open<0?new List<string>():Arguments(st,open+1,out end);
                    if(args==null) fn.Unsafe=true;
                    else for(int i=0;i<args.Count;i++) {
                        var arg=args[i];
                        if(Regex.IsMatch(arg,@"\bByRef\b",RegexOptions.IgnoreCase)) {
                            if(!byRef.ContainsKey(fn.Name)) byRef[fn.Name]=new HashSet<int>();
                            byRef[fn.Name].Add(i);
                        }
                        var p=Formal.Match(arg);
                        if(!p.Success || fn.Params.Contains(p.Groups[1].Value,CI)) fn.Unsafe=true;
                        else {
                            fn.Params.Add(p.Groups[1].Value);
                            fn.Types[p.Groups[1].Value]=p.Groups[2].Value;
                            Shadow(st.File,st.Owner,st.Method,p.Groups[1].Value);
                        }
                    }
                    continue;
                }
                bool unsafeGuard=false;
                if(fn!=null) {
                    fn.Body.Add(st);
                    unsafeGuard=!TrackBlock(st,code,blocks);
                    if(blocks.Count>0 && blocks.Last().Start==st) {
                        var counter=LoopStart.Match(st.Text);
                        if(counter.Success && fn.Params.Contains(counter.Groups[1].Value,CI))
                            Record(fn.Writes,counter.Groups[1].Value,new Write { Site=st });
                    }
                }
                int boundary=blocks.FindLastIndex(x=>x.Kind=="FOR");
                var inner=blocks.Skip(boundary+1);
                contexts[st]=new Context { Function=fn,Loops=blocks.Where(x=>x.Kind=="FOR").Select(x=>x.Start).ToArray(),Scope=blocks.ToArray(),
                    Guards=inner.SelectMany(g=>g.Tests).ToArray(),
                    OuterGuard=boundary>0 && blocks.Take(boundary).Any(x=>x.Kind!="TRY"),
                    UnsafeGuard=unsafeGuard || inner.Any(x=>x.Kind!="IF" && x.Kind!="TRY") };
                if(fn==null && structures.Contains(st.Owner)) {
                    var group=GroupedFields.Match(st.Text);
                    if(group.Success) {
                        foreach(string item in group.Groups[1].Value.Split(','))
                            fields.Add(new VbAtom { Name=Regex.Match(item,@"\w+").Value,Owner=st.Owner,
                                File=st.File,Line=st.Line,Value="",Type=DeclaredType(item) });
                        continue;
                    }
                }
                var decl=(fn==null?Field:Local).Match(st.Text);
                if(decl.Success) {
                    string key=decl.Groups[1].Value;
                    if(fn==null) {
                        if(!VbConst.IsMatch(st.Text)) fields.Add(new VbAtom { Name=key,Owner=st.Owner,File=st.File,
                            Line=st.Line,Value=decl.Groups[2].Value,Type=DeclaredType(st.Text) });
                    } else {
                        fn.Types[key]=DeclaredType(st.Text);
                        if(!fn.Locals.Add(key)) Record(fn.Writes,key,new Write { Site=st });
                    }
                    if(decl.Groups[2].Success) {
                        var w=ValueAt(st,decl.Groups[2]);
                        w.Target=key;
                        Record(writes,key,w);
                        if(fn!=null) Record(fn.Writes,key,w);
                    }
                }
                foreach(Match assign in Assignment.Matches(st.Code)) {
                    string target=assign.Groups[1].Value;
                    // Whitespace in the mask may include a string literal.
                    int offset=assign.Groups[2].Index+assign.Groups[2].Length;
                    var w=new Write { Site=st,Target=target,Offset=offset,Value=assign.Groups[2].Value=="=" && assign.Index==0?
                        st.Text.Substring(offset).TrimEnd():null };
                    if(w.Value!=null) {
                        w.Offset+=w.Value.Length-w.Value.TrimStart().Length; w.Value=w.Value.TrimStart();
                    }
                    Record(writes,Last(target),w);
                    if(fn!=null && !target.Contains(".")) Record(fn.Writes,target,w);
                }
                foreach(Match change in ArrayWrite.Matches(st.Code))
                    ChangeArray(st,change.Groups[1].Value+change.Groups[2].Value,change.Groups[3].Value);
            }
        }
        string ReceiverOwner(Statement st,string receiver) {
            if(receiver.Length==0 || Eq(receiver,"Me")) return st.Owner;
            Context context;
            string type;
            if(contexts.TryGetValue(st,out context) && context.Function!=null &&
                context.Function.Types.TryGetValue(receiver,out type)) return type;
            var member=fields.FirstOrDefault(f=>Eq(f.Owner,st.Owner) && Eq(f.Name,receiver));
            return member==null?receiver:member.Type;
        }
        void IndexCalls(VbInput file) {
            foreach(var st in file.Body) foreach(Match m in Invocation.Matches(st.Code)) {
                string name=m.Groups[1].Value;
                if(Declaration(st,m,true) || Control.IsMatch(name)) continue;
                bool declared=callers.ContainsKey(name);
                int end;
                var args=Arguments(st,m.Index+m.Length,out end);
                Context context;
                if(args!=null && contexts.TryGetValue(st,out context)) {
                    HashSet<int> positions;
                    byRef.TryGetValue(name,out positions);
                    bool device=VbAny.IsMatch(name+"(") || args.Any(DeviceArg);
                    for(int i=0;i<args.Count;i++) {
                        string arg=NamedArgument.Replace(args[i],"");
                        bool writable=positions!=null && (positions.Contains(i) || arg!=args[i]);
                        // A plain array member passed to an unknown helper may escape
                        // ByRef. The proven address input of a device API is a use.
                        if(writable || !declared && (!device || i>=2)) {
                            var member=ArrayArgument.Match(arg);
                            if(member.Success) ChangeArray(st,member.Groups[1].Value,member.Groups[2].Value);
                        }
                        if(!writable || !VbRef.IsMatch(arg)) continue;
                        var change=new Write { Site=st };
                        Record(writes,Last(arg),change);
                        if(context.Function!=null && !arg.Contains(".")) Record(context.Function.Writes,arg,change);
                    }
                }
                if(!declared) continue;
                string prefix=st.Code.Substring(0,m.Index).TrimEnd();
                var receiver=Regex.Match(prefix,@"(\w+)\s*\.$");
                var def=routines.First(r=>Eq(r.Name,name));
                bool bound=prefix.EndsWith(".") ?
                    receiver.Success && OwnerMatch(def.Start.Owner,ReceiverOwner(st,receiver.Groups[1].Value)) :
                    Eq(def.Start.Owner,st.Owner);
                callers[name].Add(new Caller { Site=st,Line=st.At(m.Index),Args=args,Bound=bound });
            }
        }
        sealed class Unknown : Exception {
            public readonly string Hint;
            public Unknown(string reason,string hint="") : base(reason) { Hint=hint; }
        }
        sealed class Evidence {
            public string Value,Trace;
        }
        static void Require(bool ok,string reason) { if(!ok) throw new Unknown(reason); }
        Dictionary<string,int> Constructor(string type,out int arity) {
            var candidates=routines.Where(r=>Eq(r.Name,"New") && OwnerMatch(r.Start.Owner,type) && structures.Contains(r.Start.Owner)).Take(2).ToArray();
            Require(candidates.Length==1 && !candidates[0].Unsafe,"TABLE_CONSTRUCTOR");
            var ctor=candidates[0];
            arity=ctor.Params.Count;
            var map=new Dictionary<string,int>(CI);
            foreach(var line in ctor.Body) {
                var copy=SimpleCopy.Match(line.Text);
                string key=copy.Groups[1].Value;
                int i=ctor.Params.FindIndex(p=>Eq(p,copy.Groups[2].Value));
                Require(copy.Success && i>=0 && !map.ContainsKey(key) &&
                    (line.Text.TrimStart().StartsWith("Me.",StringComparison.OrdinalIgnoreCase) || !ctor.Params.Contains(key,CI)) &&
                    fields.Count(f=>Eq(f.Owner,ctor.Start.Owner) && Eq(f.Name,key))==1,"TABLE_CONSTRUCTOR");
                map.Add(key,i);
            }
            return map;
        }
        static string Cell(Dictionary<string,int> map,List<string> args,string field) {
            int pos;
            Require(map.TryGetValue(field,out pos) && pos<args.Count,"TABLE_FIELD");
            return args[pos];
        }
        static bool MatchesRow(Context ctx,Match reference,Dictionary<string,int> map,List<string> args) {
            bool include=true;
            foreach(var g in ctx.Guards) {
                var pred=Predicate.Match(Unwrap(g.Test));
                var lhs=TableRef.Match(pred.Groups[1].Value.Trim());
                Require(pred.Success && lhs.Success && Eq(reference.Groups[1].Value,lhs.Groups[1].Value) &&
                    Eq(reference.Groups[2].Value,lhs.Groups[2].Value) && !Eq(reference.Groups[3].Value,lhs.Groups[3].Value),"GUARD_UNKNOWN");
                string cell=Cell(map,args,lhs.Groups[3].Value),expected=pred.Groups[3].Value;
                bool literal=expected.StartsWith("\"");
                Require(literal?cell.StartsWith("\""):Eq(cell,"True") || Eq(cell,"False"),"GUARD_UNKNOWN");
                bool equal=literal?cell==expected:Eq(cell,expected);
                include &= equal ^ (pred.Groups[2].Value=="<>") ^ g.Negative;
            }
            return include;
        }
        static readonly Regex EarlyExit=Rx(@"\b(?:Exit\s+(?:For|Sub|Function|While|Do|Select|Try)|Continue\s+(?:For|While|Do)|GoTo|Return|Throw)\b");
        static Match FullLoop(Context ctx) {
            Require(ctx.Loops.Length==1,"RANGE_UNKNOWN");
            var loop=LoopStart.Match(ctx.Loops[0].Text);
            Require(loop.Success && !ctx.Function.Writes.ContainsKey(loop.Groups[1].Value),"RANGE_UNKNOWN");
            int first=ctx.Function.Body.IndexOf(ctx.Loops[0]);
            var end=ctx.Scope.First(x=>x.Kind=="FOR").End;
            Require(end!=null && (Eq(end.Code.Trim(),"Next") || Eq(Regex.Replace(end.Code,@"\s+",""),"Next"+loop.Groups[1].Value)),"RANGE_UNKNOWN");
            Require(!ctx.UnsafeGuard && !ctx.Function.Body.Skip(first+1).TakeWhile(x=>x!=end).Any(x=>EarlyExit.IsMatch(x.Code)),"GUARD_UNKNOWN");
            return loop;
        }
        static string Receiver(string path) {
            int dot=path.LastIndexOf('.');
            return dot<0?"":path.Substring(0,dot);
        }
        List<Evidence> Table(Statement st,Match reference) {
            var ctx=contexts[st];
            var loop=FullLoop(ctx);
            Require(ctx.Guards.Length==0 || !textComparison.Contains(st.File),"GUARD_UNKNOWN");
            string table=reference.Groups[1].Value;
            Require(Eq(loop.Groups[1].Value,reference.Groups[2].Value) && loop.Groups[2].Value=="0" &&
                (!loop.Groups[4].Success || loop.Groups[4].Value=="1") &&
                Eq(Regex.Replace(loop.Groups[3].Value,@"\s+",""),table+".Length-1"),"RANGE_UNKNOWN");
            HashSet<string> changed;
            if(changedFields.TryGetValue(Last(table),out changed)) {
                Require(!changed.Contains(reference.Groups[3].Value),"TABLE_REASSIGNED");
                foreach(var g in ctx.Guards) {
                    var pred=Predicate.Match(Unwrap(g.Test));
                    var lhs=TableRef.Match(pred.Groups[1].Value.Trim());
                    Require(!changed.Contains(lhs.Groups[3].Value),"TABLE_REASSIGNED");
                }
            }
            List<Write> all;
            Require(writes.TryGetValue(Last(table),out all),"TABLE_UNKNOWN");
            Require(all.Count==1,"TABLE_REASSIGNED");
            var w=all[0];
            var init=Initializer.Match(w.Value??"");
            Require(init.Success,"TABLE_DYNAMIC");
            var place=contexts[w.Site];
            Require(place.Guards.Length==0 && !place.UnsafeGuard && place.Loops.Length==0,"TABLE_DYNAMIC");
            string owner=ReceiverOwner(st,Receiver(table)),target=ReceiverOwner(w.Site,Receiver(w.Target));
            Require(Eq(owner,target) || OwnerMatch(target,owner) || OwnerMatch(owner,target),"TABLE_UNKNOWN");
            if(place.Function!=null && place.Function.Locals.Contains(Last(table)))
                Require(place.Function==ctx.Function && Eq(table,w.Target) && w.Site.Line<st.Line,"TABLE_UNKNOWN");
            if(place.Function==ctx.Function) Require(w.Site.Line<ctx.Loops[0].Line,"TABLE_DYNAMIC");
            string type=init.Groups[1].Value;
            int arity;
            var map=Constructor(type,out arity);
            int pos=w.Offset+init.Groups[2].Index,limit=pos+init.Groups[2].Length;
            var result=new List<Evidence>();
            while(pos<limit) {
                var element=Element.Match(w.Site.Code,pos);
                Require(element.Success && Eq(element.Groups[1].Value,type),"TABLE_DYNAMIC");
                int at=w.Site.At(w.Site.Code.IndexOf("New",pos,StringComparison.OrdinalIgnoreCase));
                int end;
                var args=Arguments(w.Site,element.Index+element.Length,out end);
                Require(args!=null && args.Count==arity && args.All(a=>SimpleValue.IsMatch(a)) && end<=limit,"TABLE_DYNAMIC");
                string value=Cell(map,args,reference.Groups[3].Value).Trim('"');
                Require(DecimalDigits.IsMatch(value),"TABLE_DYNAMIC");
                if(MatchesRow(ctx,reference,map,args)) {
                    result.Add(new Evidence { Value=value,Trace=" table-enumerated table="+w.Site.File+":"+at+(ctx.OuterGuard?" outer-guard":"") });
                    Require(result.Count<=256,"EXPANSION_LIMIT");
                }
                pos=end;
                while(pos<limit && Char.IsWhiteSpace(w.Site.Text[pos])) pos++;
                if(pos==limit) break;
                Require(w.Site.Text[pos++]==',',"TABLE_DYNAMIC");
            }
            return result;
        }
        sealed class Binding {
            public Caller Caller;
            public string Index;
            public int Iteration;
            public bool Parameter;
            public int Steps;
            public readonly List<string> Trace=new List<string>();
        }
        static int Integer(string value) {
            int n;
            Require(Int32.TryParse(value,System.Globalization.NumberStyles.AllowLeadingSign,
                System.Globalization.CultureInfo.InvariantCulture,out n),"NON_CONSTANT_BASE");
            return n;
        }
        static string Digits(int n) { return n.ToString(System.Globalization.CultureInfo.InvariantCulture); }
        static int Operator(string expr) {
            int nest=0,product=-1;
            for(int i=expr.Length-1;i>=0;i--) {
                char c=expr[i];
                if(c==')') nest++;
                else if(c=='(') nest--;
                else if(nest==0 && i>0) {
                    if(c=='+' || c=='-') return i;
                    if(c=='*' && product<0) product=i;
                }
                Require(nest>=0,"NON_CONSTANT_BASE");
            }
            Require(nest==0,"NON_CONSTANT_BASE");
            return product;
        }
        static bool NumericType(string type) {
            return type.Length==0 || Eq(type,"Integer") || Eq(type,"Int32") || Eq(type,"System.Int32");
        }
        string Eval(string expr,Statement st,Binding b,int depth,bool numeric=false) {
            Require(depth<24 && expr.Length<=4096 && ++b.Steps<=512,"EXPRESSION_LIMIT");
            expr=expr.Trim();
            Require(expr.Length>0,"NON_CONSTANT_BASE");
            var lit=LiteralAtom.Match(expr);
            if(lit.Success) {
                Require(!numeric,"NON_CONSTANT_BASE");
                return lit.Groups[1].Value;
            }
            if(DecimalDigits.IsMatch(expr)) return expr;
            int op=Operator(expr);
            if(op>=0) {
                int l=Integer(Eval(expr.Substring(0,op),st,b,depth+1,true));
                int r=Integer(Eval(expr.Substring(op+1),st,b,depth+1,true));
                return Digits(checked(expr[op]=='+'?l+r:expr[op]=='-'?l-r:l*r));
            }
            if(expr[0]=='(' && expr.EndsWith(")")) {
                int n=0;
                for(int i=0;i<expr.Length-1;i++) {
                    if(expr[i]=='(') n++;
                    if(expr[i]==')') n--;
                    if(n==0) break;
                }
                if(n==1) return Eval(expr.Substring(1,expr.Length-2),st,b,depth+1,numeric);
            }
            var format=AsText.Match(expr);
            var cast=NumberCast.Match(expr);
            if(format.Success) {
                Require(!numeric,"NON_CONSTANT_BASE");
                return Digits(Integer(Eval(format.Groups[1].Value,st,b,depth+1,true)));
            }
            if(cast.Success) return Digits(Integer(Eval(cast.Groups[1].Value,st,b,depth+1)));
            if(expr.StartsWith("-")) return Digits(checked(-Integer(Eval(expr.Substring(1),st,b,depth+1,true))));
            if(expr.StartsWith("+")) return Digits(Integer(Eval(expr.Substring(1),st,b,depth+1,true)));
            Require(VbRef.IsMatch(expr),"NON_CONSTANT_BASE");
            Context ctx;
            if(contexts.TryGetValue(st,out ctx) && ctx.Function!=null) {
                var fn=ctx.Function;
                if(Eq(expr,b.Index)) return Digits(b.Iteration);
                if(ctx.Loops.Any(x=>Eq(LoopStart.Match(x.Text).Groups[1].Value,expr))) throw new Unknown("LOOP_REQUIRED");
                int index=fn.Params.FindIndex(p=>Eq(p,expr));
                if(index>=0) {
                    Require(!fn.Writes.ContainsKey(expr) && !fn.Locals.Contains(expr),"MULTI_ASSIGN");
                    Require(!numeric || NumericType(fn.Types[expr]),"NON_CONSTANT_BASE");
                    Require(!fn.Unsafe && routines.Count(r=>Eq(r.Name,fn.Name))==1,"PARAMETER_OPEN");
                    b.Parameter=true;
                    if(b.Caller==null) throw new Unknown("PARAMETER_REQUIRED");
                    var call=b.Caller;
                    Require(call.Bound && call.Args!=null && call.Args.Count==fn.Params.Count,"PARAMETER_OPEN");
                    try {
                        return Eval(call.Args[index],call.Site,new Binding(),depth+1,numeric);
                    } catch(Unknown ex) {
                        if(ex.Message=="MULTI_ASSIGN" || ex.Message=="MUTABLE_FIELD") throw;
                        throw new Unknown("PARAMETER_OPEN");
                    }
                }
                if(fn.Locals.Contains(expr)) {
                    Require(!numeric || NumericType(fn.Types[expr]),"NON_CONSTANT_BASE");
                    List<Write> all;
                    Require(fn.Writes.TryGetValue(expr,out all),"NON_CONSTANT_BASE");
                    Require(all.Count==1 && all[0].Value!=null,"MULTI_ASSIGN");
                    var w=all[0]; var place=contexts[w.Site];
                    Require(w.Site.Line<st.Line && place.Scope.SequenceEqual(ctx.Scope.Take(place.Scope.Length)) &&
                        (place.Loops.Length==0 || place.Loops.SequenceEqual(ctx.Loops)),"NON_CONSTANT_BASE");
                    b.Trace.Add("local="+w.Site.Anchor());
                    return Eval(w.Value,w.Site,b,depth+1,numeric);
                }
            }
            var constants=Find(expr,st.Owner,st.Method,st.File,"Const");
            if(constants.Length==1) {
                var constant=constants[0];
                Require(!numeric || NumericType(constant.Type),"NON_CONSTANT_BASE");
                b.Trace.Add(constant.Anchor());
                return Eval(constant.Value,constant.Site,b,depth+1,numeric);
            }
            string prefix=Receiver(expr);
            var field=fields.FirstOrDefault(f=>Eq(f.Name,Last(expr)) && (prefix.Length==0 || Eq(prefix,"Me")?
                Eq(f.Owner,st.Owner):OwnerMatch(f.Owner,ReceiverOwner(st,prefix))));
            if(field!=null) {
                List<Write> sites;
                string hint=field.Value.Length>0?field.Anchor():writes.TryGetValue(field.Name,out sites)?
                    sites.Where(w=>Eq(w.Site.Owner,field.Owner) && w.Value!=null).Select(w=>w.Site.Anchor()).FirstOrDefault():null;
                throw new Unknown("MUTABLE_FIELD",hint==null?"":" initial="+hint);
            }
            throw new Unknown("NON_CONSTANT_BASE");
        }
        List<Evidence> Expand(Statement st,string expr,Caller caller) {
            var b=new Binding { Caller=caller };
            var result=new List<Evidence>();
            try {
                var value=Eval(expr,st,b,0);
                result.Add(new Evidence { Value=value,Trace=String.Join(" ",b.Trace) });
            } catch(Unknown ex) {
                if(ex.Message!="LOOP_REQUIRED") throw;
                var ctx=contexts[st];
                var loop=FullLoop(ctx);
                int lo=Integer(Eval(loop.Groups[2].Value,ctx.Loops[0],b,0,true));
                int hi=Integer(Eval(loop.Groups[3].Value,ctx.Loops[0],b,0,true));
                int step=loop.Groups[4].Success?Integer(Eval(loop.Groups[4].Value,ctx.Loops[0],b,0,true)):1;
                long distance=(long)hi-lo;
                Require(step!=0 && (step>0?distance>=0:distance<=0),"RANGE_UNKNOWN");
                Require(distance/step<256,"EXPANSION_LIMIT");
                Require(ctx.Guards.Length==0,"GUARD_UNKNOWN");
                for(long i=lo;step>0?i<=hi:i>=hi;i+=step) {
                    b.Index=loop.Groups[1].Value; b.Iteration=(int)i; b.Trace.Clear(); b.Steps=0;
                    var value=Eval(expr,st,b,0);
                    result.Add(new Evidence { Value=value,Trace="loop-enumerated "+b.Index+"="+i+(ctx.OuterGuard?" outer-guard":"")+" "+String.Join(" ",b.Trace) });
                }
            }
            if(b.Parameter) {
                foreach(var row in result) row.Trace+=" via-parameter caller="+caller.Site.File+":"+caller.Line+
                    (contexts[st].Function.Open?" open-callers":"");
            }
            return result;
        }
        static void ValidateRows(List<Evidence> rows,string kind) {
            foreach(var row in rows)
                Require(kind==null?Device.IsMatch(row.Value):DeviceNumber(kind,row.Value),"NON_CONSTANT_BASE");
        }
        public bool Resolve(Statement st,int n,List<string> args,string mode,string name,Side s,bool qualified) {
            string reason="DYNAMIC_OR_MULTILINE_APP_ARGUMENT",hint="";
            try {
                Require(args!=null && args.Count>0 && contexts.ContainsKey(st),reason);
                var chain=new List<string>();
                string kind=null,expr=args[0];
                if(args.Count>=2 && !(LiteralAtom.IsMatch(expr) && Device.IsMatch(expr.Trim('"')))) {
                    string a=Kind(Qualified(args[0]),st.Owner,st.Method,st.File,chain,0);
                    string b=Kind(Qualified(args[1]),st.Owner,st.Method,st.File,chain,0);
                    Require(a==null || b==null,"AMBIGUOUS_DEVICE");
                    kind=a??b;
                    if(a!=null) expr=args[1];
                }
                bool provider=chain.Contains("keyence-qualified-device");
                Require(!qualified || provider && args.Count(x=>KeyenceDeviceMember.IsMatch(Qualified(x)))==1,"UNSUPPORTED_ARGUMENTS");
                Require(!TextApi.IsMatch(name) || provider,"DEVICE_UNKNOWN");
                Require(mode!="registered" || provider,"DEVICE_UNKNOWN");
                if(kind==null && args.Count>1 && Regex.IsMatch(args[0],@"\bDKV[A-Za-z0-9]+_",RegexOptions.IgnoreCase)) throw new Unknown("DEVICE_UNKNOWN");
                var reference=TableRef.Match(expr);
                List<Evidence> rows;
                try {
                    rows=reference.Success?Table(st,reference):Expand(st,expr,null);
                    ValidateRows(rows,kind);
                    if(reference.Success && rows.Count==0)
                        s.EmptyBranches.Add("NO_MATCHING_ROW "+st.File+":"+n+" ["+mode+" "+name+" table-enumerated"+
                            (contexts[st].OuterGuard?" outer-guard":"")+"] 該当行なし");
                } catch(Unknown ex) {
                    if(ex.Message!="PARAMETER_REQUIRED") throw;
                    var fn=contexts[st].Function;
                    rows=new List<Evidence>();
                    var failures=new List<Unknown>();
                    Require(callers[fn.Name].Count>0,"PARAMETER_OPEN");
                    foreach(var caller in callers[fn.Name]) {
                        try {
                            var batch=Expand(st,expr,caller);
                            ValidateRows(batch,kind);
                            rows.AddRange(batch);
                        } catch(Unknown failure) {
                            if(failure.Message=="EXPANSION_LIMIT") throw;
                            failures.Add(new Unknown(failure.Message,failure.Hint+" caller="+caller.Site.File+":"+caller.Line));
                        } catch(OverflowException) { failures.Add(new Unknown("OVERFLOW"," caller="+caller.Site.File+":"+caller.Line)); }
                        Require(rows.Count<=256,"EXPANSION_LIMIT");
                    }
                    if(failures.Count!=0 && rows.Count!=0) s.Partial++;
                    for(int i=0;i<failures.Count;i++)
                        s.UnknownCall(failures[i].Message,st.File,n,mode,failures[i].Hint,i==0);
                }
                foreach(var row in rows) {
                    string addr=kind+row.Value;
                    string trace=(kind==null?" via-const":" split-args")+" raw="+addr+
                        (chain.Count==0?"":" @"+String.Join(">",chain))+" "+row.Trace.Trim();
                    s.Add(addr,mode,st.File,n,name+trace.TrimEnd(),kind!=null);
                }
                return true;
            } catch(Unknown ex) { reason=ex.Message; hint=ex.Hint; }
              catch(OverflowException) { reason="OVERFLOW"; }
            if(Generic.IsMatch(name) && !qualified && !GenericHint.IsMatch(String.Join(",",args??new List<string>()))) return false;
            s.UnknownCall(reason,st.File,n,mode,hint);
            return true;
        }
    }

    static void Counts(StringBuilder b,string side,Side v) {
        b.AppendLine(String.Format("{0}: candidates={1}; parsed={2}; refs={3}; unsupported={4}; unresolved={5}; unparsed={6}; skipped={7}; cap={8}; excluded_dirs={9}; bytes_read={10}",
            side,v.Candidates,v.Parsed,v.Uses.Count,v.Unsupported,v.Unresolved,v.Unknown,v.Skipped,v.Limited?"YES":"NO",v.IgnoredDirs,v.Bytes));
    }
    static Dictionary<string,List<Use>> Group(Side side) {
        return side.Uses.Where(u=>u.Mode!="registered" && (u.Kind==null || u.Kind=="PLC_REF"))
            .GroupBy(u=>u.Address,StringComparer.Ordinal).ToDictionary(g=>g.Key,g=>g.ToList(),StringComparer.Ordinal);
    }
    static string Sample(List<Use> uses) {
        return string.Join(" | ",uses.Take(5).Select(u=>u.Anchor()).ToArray()) + (uses.Count>5?" | +"+(uses.Count-5)+" refs":"");
    }
    static string BaseAddress(string key) {
        int dot=key.IndexOf('.');
        return dot<0?key:key.Substring(0,dot);
    }
    static bool BitEvidence(Use u) {
        if(u.Width!=null) return u.Width=="bit";
        return u.Address.IndexOf('.')>=0 || Regex.IsMatch(u.Token,@"^(?:Read|Write)(?:Bit(?:s)?|Bool(?:ean)?)(?:Async)?(?:\s|$)",RegexOptions.IgnoreCase);
    }
    static bool WholeEvidence(Use u) {
        if(u.Width!=null) return u.Width!="bit";
        if(u.Address.IndexOf('.')>=0)return false;
        return Regex.IsMatch(u.Token,@"^(?:MOV|DMOV|(?:Read|Write)(?:Word(?:s)?|Int(?:16|32)|UInt(?:16|32)|Text|String)(?:Async)?)(?:\s|$)",RegexOptions.IgnoreCase);
    }
    static bool TypeConflict(List<Use> plc,List<Use> app) {
        return (plc.Any(BitEvidence)&&app.Any(WholeEvidence)) ||
               (plc.Any(WholeEvidence)&&app.Any(BitEvidence));
    }
    static bool HasCompatiblePair(List<Use> plc,List<Use> app) {
        return (plc.Any(BitEvidence)&&app.Any(BitEvidence)) ||
               (plc.Any(WholeEvidence)&&app.Any(WholeEvidence));
    }
    static bool Writes(Use u) { return u.Mode=="write" || u.Mode=="both"; }
    static string VerifyQuestion(List<Use> plc,List<Use> app) {
        if(plc.Any(Writes) && app.Any(Writes))
            return " | PLC担当とアプリ担当に確認：同じ番地の書込み担当はどちらですか？";
        if(plc.All(x=>x.Mode=="read") && app.All(x=>x.Mode=="read"))
            return " | PLC担当に確認：この値を設定するラダー行はどこですか？";
        if(plc.Any(Writes))
            return " | PLC担当に確認：値を書き込む条件と値の型を、このPLC行で示せますか？";
        return " | アプリ担当に確認：書込み契機とデータの型を、この呼出し行で示せますか？";
    }
    // Count a normalized address once in the union and once on each side that owns it.
    sealed class ClassCounts {
        static readonly string[] Names={"MATCH","TYPE_CHECK","BASE_CHECK","MENTION_CHECK","RANGE_CHECK",
                                        "NO_DIRECT","LADDER_ONLY","APP_ONLY"};
        readonly Dictionary<string,int> counts=Names.ToDictionary(k=>k,k=>0);
        public int this[string key] { get { return counts[key]; } }
        public void Add(string primary) { counts[primary]++; }
        public string Report(string side,int addresses) {
            int sum=counts.Values.Sum();
            return "CLASS_TOTAL_"+side+"="+sum+"; addresses="+addresses+"; ok="+(sum==addresses?"YES":"NO")+
                "; "+String.Join("; ",Names.Select(k=>k+"="+counts[k]));
        }
    }

    // Only five examples are needed, even if a large module has many indexed operands.
    sealed class PossibleLines {
        readonly long number;
        readonly string wanted;
        readonly List<List<Use>> nearest=new List<List<Use>>(5);
        public int Count,WriteCount,ReadCount;
        public PossibleLines(long target,List<Use> app) {
            number=target;
            if(app!=null && app.All(u=>u.Mode=="read")) wanted="write";
            else if(app!=null && app.All(Writes)) wanted="read";
        }
        int Rank(Use u) {
            if(wanted==null || u.Mode=="both" || u.Mode==wanted) return 0;
            return u.Mode=="unknown"?2:1;
        }
        int Compare(Use a,Use b) {
            int rank=Rank(a)-Rank(b);
            if(rank!=0) return rank;
            bool above=a.Start>number;
            if(above!=(b.Start>number)) return above?1:-1;
            int cmp=above?a.Start.CompareTo(b.Start):b.Start.CompareTo(a.Start);
            if(cmp==0) cmp=String.CompareOrdinal(a.RelativePath,b.RelativePath);
            return cmp==0?a.Line.CompareTo(b.Line):cmp;
        }
        public void AddLine(Use[] operands,string key,bool valid) {
            Use best=null;
            bool read=false,write=false;
            foreach(var u in operands) {
                if(!u.Indexed && !Covers(u,key,number,valid)) continue;
                read|=u.Mode=="read" || u.Mode=="both";
                write|=Writes(u);
                if(best==null || Compare(u,best)<0) best=u;
            }
            if(best==null) return;
            Count++;
            if(read) ReadCount++;
            if(write) WriteCount++;
            int at=0;
            while(at<nearest.Count && Compare(best,nearest[at][0])>=0) at++;
            // Input is in file/line order, so ties can only extend the preceding group.
            if(at>0) {
                var group=nearest[at-1];
                var prev=group[0];
                if(prev.Address==best.Address && prev.RelativePath==best.RelativePath && prev.Mode==best.Mode &&
                   prev.Token.Split(' ')[0]==best.Token.Split(' ')[0]) {
                    group.Add(best);
                    return;
                }
            }
            if(at==5) return;
            if(nearest.Count==5) nearest.RemoveAt(4);
            nearest.Insert(at,new List<Use>{best});
        }
        public void AppendTo(StringBuilder output) {
            foreach(var group in nearest) {
                var u=group[0];
                string anchor=group.Count==1?u.Anchor():u.RelativePath+":"+String.Join(",",group.Select(x=>x.Line))+
                    " ["+u.Mode+" "+u.Token.Split(' ')[0]+"]";
                output.AppendLine("  PLC "+anchor+" start="+u.Address+" distance="+Math.Abs(number-u.Start)+
                                  (u.Start>number?" (先頭番地が対象より大きい)":""));
            }
        }
    }
    static bool Covers(Use u,string key,long number,bool valid) {
        // A string's first word already has its own direct PLC_REF.
        if(u.Address==key) return u.Kind=="RANGE";
        return valid && u.Start<=number && number<=u.Last;
    }
    static ILookup<string,Use> ByBase(Dictionary<string,List<Use>> groups) {
        return groups.Values.SelectMany(x=>x).ToLookup(u=>BaseAddress(u.Address));
    }
    static List<Use> OtherShape(ILookup<string,Use> lookup,string key) {
        string word=BaseAddress(key);
        return lookup[word].Where(u=>(u.Address==word)!=(key==word)).ToList();
    }
    sealed class LadderChecks {
        readonly ILookup<string,Use> mentions,registered,ranges,plcBases,appBases;
        readonly Dictionary<string,string> outputHints;
        readonly ILookup<string,Use[]> possible;
        readonly string missing;
        public readonly ClassCounts All=new ClassCounts(), Plc=new ClassCounts(), App=new ClassCounts();
        public int WriteBoth;
        public readonly StringBuilder Details=new StringBuilder();
        public LadderChecks(Result r,Dictionary<string,List<Use>> plc,Dictionary<string,List<Use>> app) {
            missing=" | PLC unparsed="+r.Ladder.Unknown+"; APP unresolved="+r.App.Unresolved;
            plcBases=ByBase(plc); appBases=ByBase(app);
            mentions=r.Ladder.Uses.Where(u=>u.Kind=="MENTION"&&!u.Indexed).ToLookup(u=>u.Address);
            registered=r.App.Uses.Where(u=>u.Mode=="registered").ToLookup(u=>u.Address);
            outputHints=r.App.OutputHints;
            var spans=r.Ladder.Uses.Where(u=>u.Kind=="RANGE" || (u.Width=="string"&&!u.Indexed && u.Last>u.Start));
            ranges=spans.Where(u=>u.Definite).ToLookup(u=>u.Area);
            possible=r.Ladder.Uses.Where(u=>u.Indexed).Concat(spans.Where(u=>!u.Definite))
                .GroupBy(u=>new { u.Area,u.RelativePath,u.Line }).OrderBy(g=>g.Key.RelativePath,StringComparer.Ordinal)
                .ThenBy(g=>g.Key.Line).ToLookup(g=>g.Key.Area,g=>g.ToArray());
        }
        void Evidence(string label,List<Use> uses) {
            if(uses.Count!=0) Details.AppendLine("  "+label+" "+Sample(uses));
        }
        public void InspectKey(string key,List<Use> plc,List<Use> app) {
            bool la=plc!=null, ap=app!=null;
            var plcOther=ap?OtherShape(plcBases,key):new List<Use>();
            var appOther=la?OtherShape(appBases,key):new List<Use>();
            var options=new List<string>();
            if(la && ap) {
                bool conflict=TypeConflict(plc,app);
                if(!conflict || HasCompatiblePair(plc,app)) options.Add("MATCH");
                if(conflict) options.Add("TYPE_CHECK");
            }
            if(plcOther.Count+appOther.Count>0) options.Add("BASE_CHECK");
            if((ap && mentions.Contains(key)) || (la && registered.Contains(key))) options.Add("MENTION_CHECK");

            string area; long number;
            bool valid=Location(key,out area,out number);
            var covering=new List<Use>();
            var weak=new PossibleLines(number,app);
            if(ap) {
                foreach(var u in ranges[area]) if(Covers(u,key,number,valid)) covering.Add(u);
                if(covering.Count>0) options.Add("RANGE_CHECK");
                foreach(var line in possible[area]) {
                    weak.AddLine(line,key,valid);
                    if(options.Count>0 && weak.Count>0) break; // Only the secondary flag is needed.
                }
                if(weak.Count>0) options.Add("NO_DIRECT");
            }
            bool uncertainOutput=options.Count==0 && la && outputHints.ContainsKey(key);
            if(uncertainOutput) options.Add("MENTION_CHECK");
            if(options.Count==0) options.Add(la?"LADDER_ONLY":"APP_ONLY");
            string primary=options[0];
            All.Add(primary);
            if(la) Plc.Add(primary);
            if(ap) App.Add(primary);
            Details.Append(primary+" "+key);
            if(options.Count>1) Details.Append(" also="+String.Join(",",options.Skip(1)));
            switch(primary) {
                case "MATCH": Details.AppendLine(VerifyQuestion(plc,app)); break;
                case "TYPE_CHECK":
                    Details.AppendLine(" | PLC担当とアプリ担当に確認：語全体とビット指定のどちらが契約ですか？"); break;
                case "BASE_CHECK":
                    Details.AppendLine(" | PLC担当とアプリ担当に確認：同じ基底のどのビットを読み書きし、どの範囲を更新してよいですか？"); break;
                case "NO_DIRECT":
                    if(app.All(u=>u.Mode=="read")) Details.Append(" app=read-only-here");
                    else if(app.All(Writes)) Details.Append(" app=write-only-here");
                    Details.AppendLine(" | write="+weak.WriteCount+" read="+weak.ReadCount+
                        " 直接の相手は読めた範囲で見つかりません。届く可能性のある行が "+weak.Count+" 件あります");
                    weak.AppendTo(Details);
                    break;
                case "LADDER_ONLY":
                    Details.AppendLine(missing+" | アプリ担当に、この番地を読む／書く箇所を確認"); break;
                case "APP_ONLY":
                    Details.AppendLine(missing+" | PLC担当に、この番地の割当と該当ラダーを確認"); break;
                default: Details.AppendLine(uncertainOutput?" | ログ・画面表示か通信かを確認":" | 要確認"); break;
            }
            if(uncertainOutput) Details.AppendLine("  APP "+outputHints[key]);
            if(ap) Evidence("APP",app);
            if(la) Evidence("PLC",plc);
            Evidence("PLC base",plcOther);
            Evidence("APP base",appOther);
            if(ap && mentions.Contains(key)) Evidence("PLC",mentions[key].ToList());
            if(la && registered.Contains(key)) Evidence("APP",registered[key].ToList());
            Evidence("PLC",covering);

            if(!ap || !app.Any(Writes)) return;
            var writers=covering.Where(u=>Writes(u) && key.IndexOf('.')<0).ToList();
            if(la) writers.AddRange(plc.Where(Writes));
            if(writers.Count==0) return;
            WriteBoth++;
            Details.AppendLine("WRITE_BOTH "+key+" | 要確認");
            Evidence("PLC",writers);
            Evidence("APP",app.Where(Writes).ToList());
        }
    }
    static Result Analyze(string ladder, string source) {
        var watch=Stopwatch.StartNew();
        if(String.IsNullOrWhiteSpace(ladder) && String.IsNullOrWhiteSpace(source)) throw new ArgumentException("SELECT_AT_LEAST_ONE_FOLDER");
        var r=new Result { Ladder=Inspect(ladder,true), App=Inspect(source,false) };
        // Only actual ladder evidence can corroborate a bare word. Do not let
        // two ambiguous spellings confirm one another or feed indexed candidates.
        var ambiguous=new StringBuilder();
        int ambiguousCount=0;
        var ladderKeys=new HashSet<string>(r.Ladder.Uses.Where(u=>u.Kind!="AMBIGUOUS_TEXT").Select(u=>u.Address));
        foreach(var side in new[]{r.Ladder,r.App}) {
            foreach(var u in side.Uses.Where(u=>u.Kind=="AMBIGUOUS_TEXT")) {
                if(side==r.App && ladderKeys.Contains(u.Address)) { u.Kind=null; continue; }
                ambiguousCount++;
                ambiguous.AppendLine("AMBIGUOUS_TEXT "+u.Address+" "+u.Anchor()+" side="+(side==r.App?"APP":"PLC"));
            }
            side.Uses.RemoveAll(u=>u.Kind=="AMBIGUOUS_TEXT");
        }
        var a=Group(r.Ladder); var b=Group(r.App);
        var checks=new LadderChecks(r,a,b);
        var registered=new HashSet<string>(r.App.Uses.Where(u=>u.Mode=="registered").Select(u=>u.Address));
        var remaining=a.Keys.Except(b.Keys).OrderByDescending(registered.Contains).ThenBy(k=>k,StringComparer.Ordinal);
        foreach(string key in b.Keys.OrderBy(k=>k,StringComparer.Ordinal).Concat(remaining)) {
            List<Use> left,right;
            a.TryGetValue(key,out left); b.TryGetValue(key,out right);
            checks.InspectKey(key,left,right);
        }
        var total=checks.All;
        var outp=new StringBuilder();
        outp.AppendLine("PULSAR 静的照合プローブ "+Version+" (検証用・製品版ではない)");
        outp.AppendLine("番地の表記一致・互換未確認");
        outp.AppendLine("接続先・型・幅・別名・実機挙動は未確認です。");
        outp.AppendLine("機器種ごとに先頭ゼロを揃え、B・W は16進、DM 等は10進で比較します。ビットの繰上げは行いません。");
        outp.AppendLine("型の相違候補は TYPE_CHECK、語とビットの基底だけが同じ場合は BASE_CHECK。also= は主分類の件数に含めません。");
        outp.AppendLine("補足欄 also= の NO_DIRECT は、主分類の根拠に加えて修飾や可変長の候補もあることを示します。");
        outp.AppendLine("上の候補を1件選び、相手に聞く質問と両側の根拠を確認してください。");
        outp.AppendLine(String.Format("MATCH={0}; LADDER_ONLY={1}; APP_ONLY={2}",total["MATCH"],total["LADDER_ONLY"],total["APP_ONLY"]));
        if(total["MATCH"]==0) outp.AppendLine("接続していない証明ではありません");
        outp.AppendLine(String.Format("TYPE_CHECK={0}; BASE_CHECK={1}",total["TYPE_CHECK"],total["BASE_CHECK"]));
        outp.AppendLine("MENTION_CHECK="+total["MENTION_CHECK"]+"; RANGE_CHECK="+total["RANGE_CHECK"]);
        outp.AppendLine("NO_DIRECT="+total["NO_DIRECT"]);
        outp.AppendLine(checks.Plc.Report("PLC",a.Count));
        outp.AppendLine(checks.App.Report("APP",b.Count));
        if(total["NO_DIRECT"]>0) outp.AppendLine("近いことは対応の証明ではありません。");
        outp.AppendLine("WRITE_BOTH="+checks.WriteBoth+" (両側に書込み元あり・誤りとは限りません)");
        outp.AppendLine("HEADER="+r.Ladder.Headers+"; STRUCTURE="+r.Ladder.Structures);
        foreach(string kind in new[]{"PLC_REF","MENTION","RANGE","INDEX"})
            outp.AppendLine(kind+"="+r.Ladder.Uses.Count(u=>u.Kind==kind));
        Counts(outp,"PLC",r.Ladder); Counts(outp,"APP",r.App);
        outp.AppendLine("AMBIGUOUS_TEXT="+ambiguousCount);
        outp.AppendLine("REGISTERED="+r.App.Uses.Count(u=>u.Mode=="registered")+" (方向未確認・照合対象外)");
        outp.AppendLine("UNRESOLVED_PATHS="+r.App.UnresolvedPaths);
        outp.AppendLine("PARTIAL="+r.App.Partial);
        foreach(var pair in r.App.Reasons.OrderBy(p=>p.Key,StringComparer.Ordinal)) outp.AppendLine("UNRESOLVED_"+pair.Key+"="+pair.Value);
        if(a.Count==0 || b.Count==0) {
            outp.AppendLine("両側で比較できる証拠が不足しています。");
            if(a.Count==0) outp.AppendLine("PLC担当への質問：テキスト形式のニーモニック出力と番地の根拠行はどれですか？");
            if(b.Count==0) outp.AppendLine("アプリ担当への質問：PLC通信の呼び出しを含むC#/VB.NETフォルダと、番地を指定する行はどれですか？");
        }
        if(r.Ladder.Limited || r.App.Limited) outp.AppendLine("走査上限に到達。件数は一部です。対象フォルダを絞ってください。");
        outp.AppendLine().Append(checks.Details);
        foreach(var u in r.App.Uses) outp.AppendLine((u.Mode=="registered"?"REGISTERED ":"APP_REF ")+u.Address+" "+u.Anchor());
        foreach(var u in r.Ladder.Uses) outp.AppendLine(u.Kind+" "+u.Address+" "+u.Anchor());
        outp.Append(ambiguous);
        foreach(string empty in r.App.EmptyBranches) outp.AppendLine(empty);
        foreach(var group in r.Ladder.UnsupportedFiles.GroupBy(f=>Path.GetExtension(f).ToLowerInvariant()).OrderBy(g=>g.Key,StringComparer.Ordinal)) {
            outp.AppendLine("PLC UNSUPPORTED_EXTENSION_COUNT "+(group.Key==""?"(none)":group.Key)+"="+group.Count());
            foreach(string f in group.OrderBy(n=>n,StringComparer.Ordinal)) outp.AppendLine("PLC UNSUPPORTED_EXTENSION "+f);
        }
        foreach(string u in r.App.UnresolvedSites) outp.AppendLine("APP "+u);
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
            Console.WriteLine("PulsarProbeV5.exe --ladder <local folder path> --app <local folder path>  (one side may be omitted; no arguments opens GUI)");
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
                Font=new Font("Consolas",10), Name="Report", Text="ニーモニック（.txt / .mnemonic / .mnm）とC#/VB.NETを読み取ります。片側だけでも調査できます。" };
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
