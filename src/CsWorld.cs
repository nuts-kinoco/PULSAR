using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Globalization;

internal static partial class PulsarProbe {
    // Both languages use the same value and call-site model. Keep the original VB
    // statement for the V4 indexed-table proof (including its mutation checks).
    sealed class CsWorld {
        readonly bool vb;
        readonly VbWorld legacy;
        readonly Side side;
        readonly StringComparer cmp;
        public CsWorld(bool isVb,VbWorld old,Side output) {
            vb=isVb; legacy=old; side=output;
            cmp=vb?StringComparer.OrdinalIgnoreCase:StringComparer.Ordinal;
        }
        sealed class Unproven : Exception {
            public Unproven(string reason="NON_CONSTANT_BASE"):base(reason) {}
        }
        static void Check(bool ok,string why="NON_CONSTANT_BASE") { if(!ok) throw new Unproven(why); }
        sealed class Token {
            public string S,Raw;
            public int Line;
            public Seq Body;
        }
        sealed class Seq : List<Token> {
            public Seq() {}
            public Seq(IEnumerable<Token> items):base(items) {}
            public string At(int i) { return i<0 || i>=Count?"":this[i].S; }
            public Seq Part(int from,int end=-1) { return new Seq(GetRange(from,(end<0?Count:end)-from)); }
            public int Pos(string s) { return FindIndex(t=>t.S==s); }
            public string Text { get { return String.Join("",this.Select(t=>t.Raw)); } }
            public List<Seq> Split(string sep=",") {
                var r=new List<Seq>(); int start=0;
                for(int i=0;i<Count;i++) if(At(i)==sep) { r.Add(Part(start,i)); start=i+1; }
                if(start<Count) r.Add(Part(start));
                return r;
            }
        }
        string Key(string name) { return vb?name.ToLowerInvariant():name; }
        static bool Id(string s) { return s.Length>0 && (s[0]=='_' || Char.IsLetter(s[0])); }
        static readonly Regex Symbols= new Regex(@"\G(?:\w+|==|!=|<=|>=|<>|=>|\+\+|--|[-+*/%&|^]=|&&|\|\||:=|\?\.|\?\?|.)");
        Seq Lex(string src,int line) {
            int at=0;
            return ReadTokens(src,ref at,ref line,'\0',0);
        }
        Seq ReadTokens(string src,ref int p,ref int line,char close,int depth) {
            Check(depth<100,"EXPRESSION_LIMIT");
            var result=new Seq();
            while(p<src.Length) {
                int start=p; char c=src[p++];
                if(c==close) break;
                if(Char.IsWhiteSpace(c)) { if(c=='\n') line++; continue; }
                if(!vb && c=='/' && p<src.Length && (src[p]=='/' || src[p]=='*')) {
                    bool block=src[p++]=='*';
                    int end=src.IndexOf(block?"*/":"\n",p,StringComparison.Ordinal);
                    while(p<(end<0?src.Length:end)) if(src[p++]=='\n') line++;
                    if(block && end>=0) p+=2;
                    continue;
                }
                var t=new Token {Line=line};
                int q=start;
                while(q<src.Length && (src[q]=='$' || src[q]=='@')) q++;
                if(q<src.Length && (src[q]=='"' || !vb && src[q]=='\'')) {
                    char quote=src[q];
                    bool verb=vb || src.Substring(start,q-start).Contains("@");
                    int run=1;
                    if(!verb && quote=='"') while(q+run<src.Length && src[q+run]=='"') run++;
                    bool raw=run>=3;
                    if(!raw) run=1;
                    p=q+run;
                    while(p<src.Length) {
                        char ch=src[p++];
                        if(ch=='\n') line++;
                        if(!verb && !raw && ch=='\\' && p<src.Length) { p++; continue; }
                        if(ch!=quote) continue;
                        if(verb && p<src.Length && src[p]==quote) { p++; continue; }
                        if(raw) {
                            int k=p-1;
                            while(p<src.Length && src[p]==quote) p++;
                            if(p-k<run) continue;
                        }
                        break;
                    }
                    t.S="#literal";
                } else if(c=='(' || c=='[' || c=='{') {
                    t.S=c.ToString();
                    t.Body=ReadTokens(src,ref p,ref line,c=='('?')':c=='['?']':'}',depth+1);
                } else {
                    var m=Symbols.Match(src,start);
                    Check(m.Success);
                    p=start+m.Length;
                    t.S=Key(m.Value);
                }
                t.Raw=src.Substring(start,p-start);
                result.Add(t);
            }
            return result;
        }
        sealed class Method {
            public string Owner,Name;
            public bool ReturnsString;
            public List<string> Args=new List<string>();
            public Dictionary<string,string> ParameterTypes=new Dictionary<string,string>();
            public int Required;
            public HashSet<int> Ref=new HashSet<int>();
            public List<Site> Body=new List<Site>();
            public Dictionary<string,int> Labels=new Dictionary<string,int>();
            public List<CallSite> Callers=new List<CallSite>();
            public bool EventHandler;
        }
        sealed class Guard {
            public Seq Test;
            public List<Seq> Choices;
            public bool Default,Repeat,Sequential,Try,Catch;
            public Guard Jump;
            public string LoopKind;
            public List<Seq> Exclude=new List<Seq>();
            public bool Loop,Unsafe,Switch,Opaque,NullTest;
            public static Guard Conditional() { return new Guard {Opaque=true}; }
            public Site Header;
        }
        sealed class Site {
            public string Owner,File;
            public string Declared;
            public int Order;
            public Method Fn;
            public Statement Original;
            public Seq Code;
            public Guard[] Scope;
            public string Anchor { get { return File+":"+Code[0].Line; } }
        }
        sealed class Def {
            public Site Site;
            public string Name,Type;
            public Seq Expr;
            public bool Frozen,Dirty,SerilogLogger;
            public Def Alias;
        }
        sealed class CallSite {
            public Site Site;
            public string Receiver,Name,Raw,SerilogContextReceiver;
            public int Line;
            public List<Seq> Args;
            public Method Target;
            public bool Shadow;
            public bool CommandInput;
            public bool OutputChain;
            public Guard[] Extra;
        }
        readonly List<Method> methods=new List<Method>();
        readonly List<Def> defs=new List<Def>();
        readonly List<CallSite> calls=new List<CallSite>();
        readonly HashSet<string> enums=new HashSet<string>();
        readonly HashSet<string> modules=new HashSet<string>();
        readonly Dictionary<string,string> bases=new Dictionary<string,string>();
        readonly List<Site> sites=new List<Site>();
        string file;
        Method Start(string owner,string name,Seq args) {
            var f=new Method {Name=name,Owner=owner};
            foreach(var a in args.Split()) {
                int end=a.Pos("=");
                var names=a.Part(0,end).Where(t=>Id(t.S) && t.S!="byval" && t.S!="byref" && (!vb || t.S!="optional")).ToList();
                if(end<0 || vb && a.Pos("optional")<0) f.Required=f.Args.Count+1;
                if(a.Pos("byref")>=0 || a.Pos("ref")>=0 || a.Pos("out")>=0) f.Ref.Add(f.Args.Count);
                string parameter=names.Count==0?"":(vb?names.First():names.Last()).S;
                f.Args.Add(parameter);
                if(names.Count>1) f.ParameterTypes[parameter]=(vb?names.Last():names[names.Count-2]).S;
            }
            methods.Add(f); return f;
        }
        static string Join(string owner,string name) { return owner==""?name:owner+"."+name; }
        void CSharp(Seq x,string owner,Method fn,List<Guard> scope,int depth) {
            Check(depth<100,"EXPRESSION_LIMIT");
            for(int i=0;i<x.Count;) {
                if(x.At(i)==";") { i++; continue; }
                if(fn!=null && Id(x.At(i)) && x.At(i+1)==":") {
                    fn.Labels[x.At(i)]=fn.Body.Count;
                    i+=2; continue;
                }
                if(x.At(i)=="{") { CSharp(x[i++].Body,owner,fn,new List<Guard>(scope){new Guard {Sequential=true}},depth+1); continue; }
                if(x.At(i)=="do") {
                    i=One(x,i+1,owner,fn,new List<Guard>(scope){new Guard {Opaque=true,Repeat=true}},depth+1);
                    if(x.At(i)=="while" && x.At(i+1)=="(") i+=2;
                    continue;
                }
                if(Regex.IsMatch(x.At(i),"^(for|foreach|if|switch|while|lock|using)$") && x.At(i+1)=="(") {
                    i=Controlled(x,i,owner,fn,scope,depth+1); continue;
                }
                int a=i;
                while(i<x.Count && x.At(i)!=";" && x.At(i)!="{" && x.At(i)!="=>") i++;
                var head=x.Part(a,i);
                int type=head.FindIndex(t=>t.S=="class" || t.S=="struct" || t.S=="namespace" || t.S=="enum" || t.S=="record");
                if(fn==null && type>=0 && type+1<head.Count && head.Pos("=")<0) {
                    string name=Join(owner,head.At(type+1));
                    int colon=head.Pos(":");
                    if(colon>0 && colon+1<head.Count && head.At(type)=="class")
                        bases[name]=head.Part(colon+1).Split().First().Text;
                    if(x.At(i)=="{") {
                        var b=x[i++].Body;
                        if(head.At(type)=="enum") {
                            foreach(var item in b.Split()) enums.Add(Join(name,item.At(0)));
                        } else CSharp(b,name,null,scope,depth+1);
                    } else if(head.At(type)=="namespace") owner=name;
                    continue;
                }
                int par=head.Pos("(");
                if(fn==null && par<0 && head.Pos("=")<0 && head.Count>=2 &&
                    (x.At(i)=="=>" || x.At(i)=="{" && x[i].Body.Pos("get")>=0 && x.At(i+1)=="=")) {
                    // A property initializer or expression body supplies the receiver's origin.
                    i+=x.At(i)=="{"?2:1;
                    int first=i;
                    while(i<x.Count && x.At(i)!=";") i++;
                    head.Add(new Token {S="=",Raw="="});
                    head.AddRange(x.Part(first,i));
                    Add(head,owner,null,scope,null);
                    continue;
                }
                if(fn==null && par>0 && head.Pos("=")<0 && head.At(par-2)!="." && (x.At(i)=="{" || x.At(i)=="=>")) {
                    var f=Start(owner,head.At(par-1),head[par].Body);
                    f.ReturnsString=String.Equals(head.At(par-2),"string",StringComparison.OrdinalIgnoreCase);
                    if(x.At(i)=="{") CSharp(x[i++].Body,owner,f,new List<Guard>(),depth+1);
                    else {
                        a=++i; while(i<x.Count && x.At(i)!=";") i++;
                        Add(x.Part(a,i),owner,f,scope,null);
                    }
                    continue;
                }
                if(x.At(i)=="{" && head.Pos("=")<0 && head.Pos("new")<0) {
                    if(Regex.IsMatch(head.At(0),"^(try|catch|finally)$")) {
                        var block=new Guard {Opaque=true,Sequential=head.At(0)!="catch",Try=head.At(0)=="try",Catch=head.At(0)=="catch"};
                        CSharp(x[i++].Body,owner,fn,new List<Guard>(scope){block},depth+1);
                        continue;
                    }
                    var member=Add(head,owner,fn,scope,null);
                    var accessors=x[i].Body;
                    int getter=accessors.Pos("get");
                    if(fn==null && member!=null && member.Declared!=null && getter>=0 && accessors.At(getter+1)=="{") {
                        var body=accessors[getter+1].Body;
                        if(body.At(0)=="return" && body.Pos(";")==body.Count-1)
                            defs.Last().Expr=body.Part(1,body.Count-1);
                    }
                    CSharp(x[i++].Body,owner,fn,scope,depth+1); continue;
                }
                while(i<x.Count && x.At(i)!=";") i++;
                Add(x.Part(a,i),owner,fn,scope,null);
            }
        }
        int Controlled(Seq x,int i,string owner,Method fn,List<Guard> scope,int depth) {
            Check(depth<100,"EXPRESSION_LIMIT");
            string op=x.At(i);
            var test=x[i+1].Body;
            var h=op=="using"?null:Add(x.Part(i,i+2),owner,fn,scope,null);
            i+=2;
            if(op=="switch" && x.At(i)=="{") {
                var b=x[i++].Body; var options=new List<Seq>();
                var sections=new Dictionary<Guard,Seq>();
                var labels=new Dictionary<string,Guard>();
                Guard section=null;
                for(int j=0;j<b.Count;) {
                    int begin=j++;
                    while(j<b.Count && b.At(j)!=":") j++;
                    if(j==b.Count) break;
                    if(section==null) section=new Guard {Switch=true,Test=test,Choices=new List<Seq>(),Exclude=options};
                    var label=b.Part(begin+1,j);
                    if(b.At(begin)=="default") section.Default=true;
                    else { section.Choices.Add(label); options.Add(label); }
                    labels[label.Text]=section;
                    begin=++j;
                    while(j<b.Count && (b.At(j-1)=="goto" || b.At(j)!="case" &&
                           !(b.At(j)=="default" && b.At(j+1)==":"))) j++;
                    if(begin==j) continue; // stacked labels share one body
                    sections.Add(section,b.Part(begin,j));
                    section=null;
                }
                // Follow unconditional transfers even after a statement. Attach
                // the incoming labels without duplicating the target's calls.
                foreach(var pair in sections) {
                    var body=pair.Value;
                    int jump=body.Pos("goto");
                    if(jump<0 || jump>0 && body.At(jump-1)!=";" ||
                        body.At(jump+1)!="case" && body.At(jump+1)!="default") continue;
                    Guard destination;
                    var tail=body.Part(jump+2);
                    if(labels.TryGetValue(tail.Part(0,tail.Pos(";")).Text,out destination))
                        pair.Key.Jump=destination;
                }
                foreach(var g in sections.Keys.Where(g=>g.Jump!=null)) {
                    var seen=new HashSet<Guard>{g};
                    var choices=g.Choices.Where(q=>labels[q.Text]==g).ToArray();
                    for(var target=g.Jump;target!=null && seen.Add(target);target=target.Jump) {
                        Check(seen.Count<=256,"EXPANSION_LIMIT");
                        target.Choices.AddRange(choices);
                        target.Default|=g.Default;
                    }
                }
                foreach(var pair in sections)
                    if(pair.Value.At(0)!="goto") CSharp(pair.Value,owner,fn,new List<Guard>(scope){pair.Key},depth+1);
                return i;
            }
            bool loop=op=="for" || op=="foreach", block=op=="using" || op=="lock";
            var guard=new Guard {Test=test,Header=h,Loop=loop,Repeat=loop || op=="while",Opaque=block,Sequential=block};
            if(op=="using") Add(test,owner,fn,new List<Guard>(scope){guard},null);
            i=One(x,i,owner,fn,new List<Guard>(scope){guard},depth+1);
            if(op=="if" && x.At(i)=="else")
                i=One(x,i+1,owner,fn,new List<Guard>(scope){new Guard {Exclude=new List<Seq>{test}}},depth+1);
            return i;
        }
        int One(Seq x,int i,string owner,Method fn,List<Guard> scope,int depth) {
            if(x.At(i)=="{") CSharp(x[i++].Body,owner,fn,scope,depth);
            else if(x.At(i+1)=="(" && Regex.IsMatch(x.At(i),"^(if|foreach|for|switch|while|lock|using)$")) return Controlled(x,i,owner,fn,scope,depth);
            else {
                int a=i;
                while(i<x.Count && x.At(i)!=";") i++;
                Add(x.Part(a,i),owner,fn,scope,null);
                if(i<x.Count) i++;
            }
            return i;
        }

        void VisualBasic(VbInput input) {
            var scope=new List<Guard>(); Method fn=null;
            bool inEnum=false; int lambdas=0;
            foreach(var st in input.Body) {
                var seq=Lex(st.Text,st.Line);
                string owner=Key(st.Owner);
                if(VbMethodEnd.IsMatch(st.Code)) {
                    if(seq.At(1)=="property" && fn!=null && fn.Body.Count==3 &&
                        fn.Body[0].Code.At(0)=="get" && fn.Body[1].Code.At(0)=="return" &&
                        fn.Body[2].Code.At(1)=="get") {
                        defs.Add(new Def {Name=fn.Name,Type="",Expr=fn.Body[1].Code.Part(1),
                            Site=new Site {File=file,Owner=owner,Code=seq,Scope=new Guard[0]}});
                    }
                    if(lambdas>0 && scope.Count>0) { lambdas--; scope.RemoveAt(scope.Count-1); }
                    else { fn=null; scope.Clear(); }
                    continue;
                }
                if(VbContainerEnd.IsMatch(st.Code)) { inEnum=false; continue; }
                var cls=VbContainer.Match(st.Code);
                if(cls.Success) {
                    inEnum=Key(cls.Groups[1].Value)=="enum";
                    if(Key(cls.Groups[1].Value)=="module") modules.Add(owner);
                    continue;
                }
                if(seq.At(0)=="inherits") { bases[owner]=Key(seq.Part(1).Text); continue; }
                if(inEnum) { enums.Add(Join(owner,seq.At(0))); continue; }
                var header=VbMethod.Match(st.Code);
                if(header.Success) {
                    if(Key(header.Groups[1].Value)=="property" && seq.Pos("=")>=0) {
                        Add(seq,owner,null,scope,st);
                        continue;
                    }
                    int split=seq.Pos(":");
                    var signature=seq.Part(0,split);
                    int p=signature.Pos("(");
                    fn=Start(owner,Key(header.Groups[2].Value),p<0?new Seq():signature[p].Body);
                    fn.ReturnsString=signature.Pos("as")>=0 && signature.At(signature.Pos("as")+1)=="string";
                    scope.Clear();
                    if(signature.Pos("handles")>=0) scope.Add(Guard.Conditional());
                    if(split<0) continue;
                    seq=seq.Part(split+1);
                }
                foreach(var x in seq.Split(":")) {
                    string op=x.At(0);
                    if(fn!=null && x.Count==1 && Id(op) && seq.At(seq.IndexOf(x[0])+1)==":")
                        fn.Labels[op]=fn.Body.Count;
                    if(op=="end" && (x.At(1)=="sub" || x.At(1)=="function")) { fn=null; scope.Clear(); continue; }
                    if(op=="next" || op=="loop" || op=="end" && Regex.IsMatch(x.At(1),"^(if|select|try|while|using|synclock)$")) {
                        if(scope.Count>0) scope.RemoveAt(scope.Count-1);
                        continue;
                    }
                    if(op=="try" || op=="using" || op=="synclock" || op=="while" || op=="do") {
                        if(op=="while" || op=="do" && x.At(1)=="while")
                            scope.Add(new Guard {Repeat=true,Test=x.Part(op=="do"?2:1)});
                        else if(op=="do" && x.At(1)=="until")
                            scope.Add(new Guard {Repeat=true,Exclude=new List<Seq>{x.Part(2)}});
                        else scope.Add(new Guard {Opaque=true,Repeat=op=="do",Sequential=op!="do",Try=op=="try"});
                        if(op=="using") Add(x,owner,fn,scope,st);
                        if(op=="do" || op=="while") scope.Last().LoopKind=op;
                        continue;
                    }
                    if(op=="catch" || op=="finally") {
                        if(scope.Count>0) scope[scope.Count-1]=new Guard {Opaque=true,Sequential=op=="finally",Catch=op=="catch"};
                        continue;
                    }
                    if((x.Pos("sub")>0 || x.Pos("function")>0) && x.At(x.Count-1)=="(" &&
                        (x.At(x.Count-2)=="sub" || x.At(x.Count-2)=="function")) {
                        scope.Add(Guard.Conditional()); lambdas++; continue;
                    }
                    if(op=="for") {
                        var h=Add(x,owner,fn,scope,st);
                        scope.Add(new Guard {Loop=true,Repeat=true,LoopKind="for",Test=x.Part(1),Header=h}); continue;
                    }
                    if(op=="select" && x.At(1)=="case") { scope.Add(new Guard {Test=x.Part(2)}); continue; }
                    if(op=="case" && scope.Count>0) {
                        var prev=scope.Last(); var list=new List<Seq>(prev.Exclude);
                        if(prev.Choices!=null) list.AddRange(prev.Choices);
                        bool fallback=x.At(1)=="else";
                        scope[scope.Count-1]=new Guard {Switch=true,Test=prev.Test,Default=fallback,
                            Choices=fallback?new List<Seq>():x.Part(1).Split(),Exclude=list};
                        continue;
                    }
                    if(op=="if" && x.Pos("then")>=0 || op=="elseif" || op=="else") {
                        int end=x.Pos("then"); var g=new Guard();
                        if(op!="if" && scope.Count>0) {
                            var prev=scope.Last(); scope.RemoveAt(scope.Count-1);
                            g.Exclude.AddRange(prev.Exclude);
                            if(prev.Test!=null) g.Exclude.Add(prev.Test);
                        }
                        if(op!="else") {
                            g.Test=x.Part(1,end);
                            if(g.Test.Pos("(")>=0) Add(x.Part(0,end),owner,fn,scope,st);
                        }
                        if(end>0 && end<x.Count-1) {
                            int alt=x.Pos("else");
                            Add(x.Part(end+1,alt),owner,fn,new List<Guard>(scope){g},st);
                            if(alt>end) {
                                var other=new Guard {Exclude=new List<Seq>(g.Exclude){g.Test}};
                                Add(x.Part(alt+1),owner,fn,new List<Guard>(scope){other},st);
                            }
                        }
                        else scope.Add(g);
                        continue;
                    }
                    Add(x,owner,fn,scope,st);
                }
            }
        }
        Site Add(Seq x,string owner,Method fn,List<Guard> scope,Statement st) {
            if(x.Count==0) return null;
            var site=new Site {File=file,Owner=owner,Fn=fn,Code=x,Scope=scope.ToArray(),Original=st};
            site.Order=sites.Count;
            sites.Add(site);
            if(fn!=null) fn.Body.Add(site);
            if(Regex.IsMatch(x.At(0),@"^(break|return|throw|continue|exit|goto|yield)$"))
                foreach(var g in scope.Where(g=>g.Loop))
                    if(LeavesIteration(site,g) || x.At(0)=="yield") g.Unsafe=true;
            int eq=x.Pos("="), name=-1, typeStart=-1, typeEnd=-1;
            string type="";
            if(vb) {
                int k=0;
                while(Regex.IsMatch(x.At(k),"^(public|private|friend|shared|protected|readonly|static|dim|const|shadows|using|property)$")) k++;
                if(k>0 && Id(x.At(k)) && x.At(k)!="sub" && x.At(k)!="function") {
                    name=k;
                    int a=x.Pos("as");
                    if(a>=0) {
                        int p=a+1;
                        if(x.At(p)=="new") {eq=a; p++;}
                        while(x.At(p+1)==".") p+=2;
                        type=x.At(p);
                        if(a==name+1 && x.At(a+1)!="new" && (p+1==x.Count || x.At(p+1)=="=")) {
                            typeStart=a+1; typeEnd=p+1;
                        }
                    }
                }
            } else {
                int last=(eq<0?x.Count:eq)-1;
                if(last>0 && Id(x.At(last)) && (Id(x.At(last-1)) || x.At(last-1)=="[" || x.At(last-1)==">") &&
                    x.At(0)!="return" && x.At(0)!="throw") {
                    name=last; type=x.At(last-1);
                    typeStart=last-1; typeEnd=last;
                    while(typeStart>=2 && x.At(typeStart-1)==".") typeStart-=2;
                    if(x.At(typeStart-1)==":") typeStart=-1;
                }
            }
            if(name>=0) {
                var expr=eq<0?new Seq():x.Part(eq+1);
                defs.Add(new Def {Name=site.Declared=x.At(name),Site=site,Type=type,
                    SerilogLogger=typeStart>=0 && cmp.Equals(x.Part(typeStart,typeEnd).Text,"Serilog.ILogger"),
                    Frozen=fn!=null || x.Pos("const")>=0 || x.Pos("readonly")>=0,Expr=expr});
            }
            FindCalls(site,x,new Guard[0]);
            return site;
        }
        static Guard[] With(Guard[] guards,Guard extra) {
            return guards.Concat(new[]{extra}).ToArray();
        }
        // Apply expression guards to the call in the chosen arm, never to
        // both possible values of a conditional address argument.
        void FindCalls(Site site,Seq x,Guard[] guards,int depth=0) {
            Check(depth<100,"EXPRESSION_LIMIT");
            int lambda=x.Pos(vb?"sub":"=>");
            if(vb && lambda<0) lambda=x.Pos("function");
            if(lambda>=0) {
                guards=With(guards,Guard.Conditional());
                if(!vb && x.At(lambda+1)=="{") {
                    CSharp(x[lambda+1].Body,site.Owner,site.Fn,site.Scope.Concat(guards).ToList(),depth+1);
                    return;
                }
            }
            int branch=x.Pos("?");
            if(branch<0) branch=x.Pos("??");
            if(!vb && branch>0) {
                int start=Math.Max(x.Pos("="),Math.Max(x.Pos("return"),lambda))+1;
                if(start>branch) start=0;
                var test=x.Part(start,branch);
                int end=branch+1, nested=0;
                if(x.At(branch)=="?") {
                    for(;end<x.Count;end++) {
                        if(x.At(end)=="?") nested++;
                        if(x.At(end)==":" && nested--==0) break;
                    }
                } else end=x.Count;
                FindCalls(site,test,guards,depth+1);
                FindCalls(site,x.Part(branch+1,end),With(guards,new Guard {Test=test,NullTest=x.At(branch)=="??"}),depth+1);
                if(end<x.Count) FindCalls(site,x.Part(end+1),With(guards,new Guard {Exclude=new List<Seq>{test}}),depth+1);
                return;
            }
            int logic=x.Pos(vb?"orelse":"||");
            bool and=logic<0;
            if(and) logic=x.Pos(vb?"andalso":"&&");
            if(logic>0) {
                int start=x.At(0)=="if" || x.At(0)=="elseif" || x.At(0)=="return"?1:0;
                if(!vb && x.Pos("=")>=0 && x.Pos("=")<logic) start=x.Pos("=")+1;
                var lhs=x.Part(start,logic);
                FindCalls(site,lhs,guards,depth+1);
                var condition=and?new Guard {Test=lhs}:new Guard {Exclude=new List<Seq>{lhs}};
                FindCalls(site,x.Part(logic+1),With(guards,condition),depth+1);
                return;
            }
            for(int i=0;i<x.Count;i++) {
                var t=x[i];
                if(t.Body==null) continue;
                int n=i-1;
                if(vb && x.At(n)=="(" && x[n].Body.At(0)=="of") n--;
                if(!vb && x.At(n)==">") { while(n>=0 && x.At(n)!="<") n--; n--; }
                if(t.S=="(" && Id(x.At(n)) && x.At(n)!="#literal" && x.At(n-1)!="new" &&
                    (x.At(n-1)=="." || !Control.IsMatch(x.At(n))) && x.At(n)!="foreach" &&
                    (!vb || t.Body.At(0)!="of")) {
                    int r=n;
                    while(r>=2 && (x.At(r-1)=="." || x.At(r-1)=="?.") && Id(x.At(r-2))) r-=2;
                    var extra=guards;
                    if(x.At(n-1)=="?." || x.Part(r,n).Pos("?.")>=0) extra=With(extra,Guard.Conditional());
                    if(x.At(r-1)!="new") calls.Add(new CallSite {Site=site,Name=x.At(n),Raw=x[n].Raw,Extra=extra,
                        Receiver=r==n?"":Key(x.Part(r,n-1).Text),OutputChain=IsOutputChain(x,n),
                        SerilogContextReceiver=FindSerilogContextReceiver(x,n),Line=x[n].Line,Args=t.Body.Split()});
                }
                if(vb && x.At(n)=="if" && t.S=="(") {
                    var arms=t.Body.Split();
                    if(arms.Count==2 || arms.Count==3) {
                        FindCalls(site,arms[0],guards,depth+1);
                        FindCalls(site,arms[1],With(guards,new Guard {Test=arms[0],NullTest=arms.Count==2}),depth+1);
                        if(arms.Count==3) FindCalls(site,arms[2],With(guards,new Guard {Exclude=new List<Seq>{arms[0]}}),depth+1);
                        continue;
                    }
                }
                if(t.S=="(" && t.Body.Pos(",")>=0) {
                    foreach(var arg in t.Body.Split()) FindCalls(site,arg,guards,depth+1);
                } else FindCalls(site,t.Body,guards,depth+1);
            }
        }
        bool SameOwner(string owner,string qualifier) {
            return owner==qualifier || owner.EndsWith("."+qualifier,StringComparison.Ordinal);
        }
        bool Local(string name) { return name=="" || name==(vb?"me":"this"); }
        Def Lookup(Site site,string name) {
            int dot=name.LastIndexOf('.');
            string prefix=dot<0?"":name.Substring(0,dot);
            string key=name.Substring(dot+1);
            if(dot<0 && site.Fn!=null) {
                var locals=defs.Where(d=>d.Site.Fn==site.Fn && d.Name==key).Take(2).ToArray();
                if(locals.Length>1) throw new Unproven("MULTI_ASSIGN");
                if(locals.Length==1) return locals[0];
            }
            var fields=defs.Where(d=>d.Site.Fn==null && d.Name==key &&
                (Local(prefix)?d.Site.Owner==site.Owner:SameOwner(d.Site.Owner,prefix))).Take(2).ToArray();
            return fields.Length==1?fields[0]:null;
        }
        static IEnumerable<Token> Flat(Seq x) {
            foreach(var t in x) {
                yield return t;
                if(t.Body!=null) foreach(var child in Flat(t.Body)) yield return child;
            }
        }
        bool Changed(Site st,string name) {
            var x=st.Code;
            for(int i=0;i<x.Count;i++) {
                if(x.At(i)!=name) continue;
                if(i>0 && x.At(i-1)=="." && i>=2 && x.At(i-2)!="this" && x.At(i-2)!="me" &&
                   !defs.Any(d=>d.Name==name && d.Site.Fn==null && SameOwner(d.Site.Owner,x.At(i-2)))) continue;
                if(x.At(i-1)=="out" || x.At(i-1)=="ref" || x.At(i-1)=="++" || x.At(i-1)=="--") return true;
                int j=i+1;
                if(x.At(j)=="[" || vb && x.At(j)=="(") j++;
                if(x.At(j)==".") {
                    if(Regex.IsMatch(x.At(j+1),@"^(add|insert|clear|remove\w*|sort|reverse|addrange)$",RegexOptions.IgnoreCase)) return true;
                    j+=2;
                }
                if(Regex.IsMatch(x.At(j),@"^([+\-*/%&|^]?=|\+\+|--)$") && (!vb || i==0 || x.At(i-1)==".")) return true;
            }
            return false;
        }
        void Bind() {
            foreach(var s in sites) {
                var code=s.Code;
                int pos=code.Pos(vb?"addressof":"+=");
                if(pos<0 || vb && code.At(0)!="addhandler") continue;
                if(code.At(pos+1)==(vb?"me":"this") && code.At(pos+2)==".") pos+=2;
                if(pos+2!=code.Count) continue;
                foreach(var method in methods.Where(m=>m.Owner==s.Owner && m.Name==code.At(pos+1)))
                    method.EventHandler=true;
            }
            foreach(var c in calls) {
                string owner=c.Site.Owner;
                if(!Local(c.Receiver)) {
                    var receiver=Receiver(c.Site,c.Receiver);
                    owner=receiver==null?c.Receiver:receiver.Type;
                    if(receiver!=null && (owner=="var" || owner=="") && receiver.Expr.At(0)=="new")
                        owner=receiver.Expr.At(1);
                }
                var candidates=methods.Where(f=>f.Name==c.Name && SameOwner(f.Owner,owner)).ToList();
                c.Shadow=candidates.Count!=0;
                var exact=candidates.Where(f=>f.Args.Count==c.Args.Count).ToArray();
                if(exact.Length==0)
                    exact=candidates.Where(f=>f.Required<=c.Args.Count && c.Args.Count<f.Args.Count).ToArray();
                if(exact.Length==1) {
                    c.Target=exact[0]; c.Target.Callers.Add(c);
                }
            }
            foreach(var d in defs) {
                var body=d.Site.Fn==null?sites.Where(s=>s.Owner==d.Site.Owner || s.Code.Pos(d.Name)>0 && s.Code.At(s.Code.Pos(d.Name)-1)=="."):d.Site.Fn.Body;
                foreach(var s in body) {
                    if(s==d.Site || !Changed(s,d.Name)) continue;
                    if(d.Site.Fn!=null && !d.Site.Scope.SequenceEqual(s.Scope.Take(d.Site.Scope.Length))) continue;
                    if(d.Site.Fn!=null && d.Expr.Count==0 && s.Code.At(0)==d.Name && s.Code.At(1)=="=" && s.Scope.Length==0) {
                        d.Expr=s.Code.Part(2); d.Site=s;
                    } else d.Dirty=true;
                }
            }
            // A readonly reference does not freeze the contents of an array
            // or List. Invalidate its source when a direct alias mutates it.
            foreach(var d in defs.Where(d=>d.Expr.Count==1 && Id(d.Expr.At(0)) && d.Expr.At(0)!="#literal")) {
                try { d.Alias=Lookup(d.Site,d.Expr.At(0)); }
                catch(Unproven) { d.Dirty=true; }
            }
            foreach(var d in defs.Where(d=>d.Dirty && d.Alias!=null)) {
                var a=d.Alias;
                for(int n=0;n<32 && a!=null;n++,a=a.Alias)
                    if(a.Expr.Pos("{")>=0) a.Dirty=true;
            }
        }
        bool ByRef(Site site,string name) {
            foreach(var c in calls.Where(c=>site.Fn==null?c.Site.Owner==site.Owner:c.Site.Fn==site.Fn))
                for(int i=0;i<c.Args.Count;i++) {
                    var a=c.Args[i];
                    if((a.At(0)=="ref" || a.At(0)=="out" || vb && c.Target!=null && c.Target.Ref.Contains(i))
                        && Flat(a).Any(t=>t.S==name)) return true;
                }
            return false;
        }
        // Values are typed so arithmetic cannot accidentally concatenate digits or
        // turn a bare integer into an address. Environments belong to one path.
        sealed class Row : Dictionary<string,object> {}
        sealed class Table : List<object> {
            public readonly List<string> Origins=new List<string>();
        }
        sealed class Env : Dictionary<string,object> {
            public string Trace="";
            public int Steps;
            public readonly HashSet<string> Varying=new HashSet<string>();
            public readonly HashSet<Guard> SingleIteration=new HashSet<Guard>();
            public void Conditional() {
                if(!Trace.Contains(" conditional")) Trace+=" conditional";
            }
            public Env() {}
            public Env(Env other):base(other) {
                Trace=other.Trace; Varying.UnionWith(other.Varying); SingleIteration.UnionWith(other.SingleIteration);
            }
        }
        sealed class Kind {
            public string Name;
            public override string ToString() { return Name; }
        }
        // Keep the proof on the value itself through tables, aliases and wrappers.
        sealed class SplitAddress {
            public string Text;
            public override string ToString() { return Text; }
        }
        static string TextValue(object value) {
            return value is SplitAddress?value.ToString():value as string;
        }
        static object JoinParts(object left,object right) {
            string prefix=Str(left),text=prefix+Str(right);
            if((prefix.Length==1 || left is SplitAddress) && WordLike.IsMatch(text))
                return new SplitAddress {Text=text};
            return text;
        }
        static int Num(object o) { Check(o is int); return (int)o; }
        static bool Bool(object o) { Check(o is bool,"GUARD_UNKNOWN"); return (bool)o; }
        static string Str(object o) {
            Check(TextValue(o)!=null || o is int || o is bool || o is Kind);
            return Convert.ToString(o,CultureInfo.InvariantCulture);
        }
        static int ParseNumber(string s) {
            int n; Check(Int32.TryParse(s,NumberStyles.Integer,CultureInfo.InvariantCulture,out n),"OVERFLOW"); return n;
        }
        static bool Interpolated(string raw) {
            return raw.StartsWith("$",StringComparison.Ordinal) || raw.StartsWith("@$",StringComparison.Ordinal);
        }
        object Literal(string raw,Site st,Env env,int depth,bool command=false) {
            int p=raw.IndexOf('"');
            Check(p>=0 && raw[0]!='\'');
            bool verb=vb || raw.Substring(0,p).Contains("@");
            int n=1;
            if(!verb) while(p+n<raw.Length && raw[p+n]=='"') n++;
            if(n<3) n=1;
            Check(raw.Length>=p+2*n && raw.EndsWith(new string('"',n)));
            string s=raw.Substring(p+n,raw.Length-p-2*n);
            if(verb) s=s.Replace("\"\"","\"");
            else if(n==1) {
                Check(!Regex.IsMatch(s,@"\\[^\\rnt""0]"));
                s=Regex.Unescape(s);
            } else if(s.StartsWith("\n")) {
                int last=s.LastIndexOf('\n'); Check(last>0);
                string indent=s.Substring(last+1);
                Check(indent.Trim()=="");
                var lines=s.Substring(1,last-1).Split('\n');
                Check(lines.All(l=>l.StartsWith(indent)));
                s=String.Join("\n",lines.Select(l=>l.Substring(indent.Length)));
            }
            if(!Interpolated(raw)) return s;
            Check(!raw.StartsWith("$$"));
            var b=new StringBuilder();
            bool split=false;
            for(int i=0;i<s.Length;i++) {
                if((s[i]=='{' || s[i]=='}') && i+1<s.Length && s[i+1]==s[i]) { b.Append(s[i++]); continue; }
                if(s[i]!='{') { b.Append(s[i]); continue; }
                int end=s.IndexOf('}',i+1); Check(end>i+1);
                var part=s.Substring(i+1,end-i-1).Split(':');
                object val;
                try { val=Eval(Lex(part[0],0),st,env,depth+1); }
                catch(Unproven ex) {
                    if(!command || ex.Message=="EXPRESSION_LIMIT") throw;
                    b.Append(Hole); i=end; continue;
                }
                if(part.Length==1) {
                    if(b.Length==1 || b.Length==0 && (Str(val).Length==1 || val is SplitAddress)) split=true;
                    b.Append(Str(val));
                }
                else {
                    Check(part.Length==2 && Regex.IsMatch(part[1],"^(0{1,12}|[Dd][0-9])$"));
                    b.Append(Num(val).ToString(part[1],CultureInfo.InvariantCulture));
                }
                i=end;
            }
            string result=b.ToString();
            if(split && WordLike.IsMatch(result)) return new SplitAddress {Text=result};
            return result;
        }

        static readonly string[][] Operators={
            new[]{"||","orelse"},new[]{"&&","andalso"},new[]{"==","!=","=","<>",">","<",">=","<="},
            new[]{"&"},new[]{"+","-"},new[]{"*","/","%","mod","\\"}
        };
        object Binary(object l,string op,object r) {
            checked {
                switch(op) {
                    case "||": case "orelse": return Bool(l)||Bool(r);
                    case "&&": case "andalso": return Bool(l)&&Bool(r);
                    case "==": case "=": return Equal(l,r);
                    case "!=": case "<>": return !Equal(l,r);
                    case ">": return Num(l)>Num(r);
                    case "<": return Num(l)<Num(r);
                    case ">=": return Num(l)>=Num(r);
                    case "<=": return Num(l)<=Num(r);
                    case "&": Check(vb); return JoinParts(l,r);
                    case "+": if(TextValue(l)!=null || TextValue(r)!=null) {
                        Check(!vb || TextValue(l)!=null && TextValue(r)!=null); return JoinParts(l,r);
                    }
                    return Num(l)+Num(r);
                    case "-": return Num(l)-Num(r);
                    case "*": return Num(l)*Num(r);
                    case "/": case "\\": Check(Num(r)!=0 && (!vb || op=="\\" || Num(l)%Num(r)==0)); return Num(l)/Num(r);
                    default: Check(Num(r)!=0); return Num(l)%Num(r);
                }
            }
        }
        static bool Equal(object l,object r) {
            if(TextValue(l)!=null && TextValue(r)!=null) return TextValue(l)==TextValue(r);
            Check(l.GetType()==r.GetType(),"GUARD_UNKNOWN");
            return l is Kind?Str(l)==Str(r):l.Equals(r);
        }
        static string TrimFrame(string method,object value) {
            string frame=TextValue(value);
            Check(frame!=null);
            if(method=="ltrim" || method=="trimstart") frame=frame.TrimStart();
            else if(method=="rtrim" || method=="trimend") frame=frame.TrimEnd();
            else frame=frame.Trim();
            Check(CommandHead.IsMatch(frame));
            return frame;
        }
        object Eval(Seq x,Site st,Env env,int depth=0) {
            Check(depth<36 && ++env.Steps<4096,"EXPRESSION_LIMIT");
            Check(x.Count>0);
            var first=x[0]; int last=x.Count-1;
            if(first.S=="new" || first.S=="{") return Construct(x,st,env,depth);
            if(x.Count==1) {
                if(first.S=="#literal" && first.Raw.Contains("\"")) return Literal(first.Raw,st,env,depth);
                if(first.S=="(") return Eval(first.Body,st,env,depth+1);
                if(first.S=="true" || first.S=="false") return first.S=="true";
                if(DecimalDigits.IsMatch(first.S)) return ParseNumber(first.S);
                if(vb && (first.S=="vbcr" || first.S=="vbcrlf" || first.S=="vblf")) return first.S=="vbcr"?"\r":first.S=="vblf"?"\n":"\r\n";
            }
            Check(x.Pos("?")<0,"GUARD_UNKNOWN");
            foreach(var ops in Operators) for(int i=last-1;i>0;i--) {
                string op=x.At(i);
                if(!ops.Contains(op) || op=="=" && !vb) continue;
                if((op=="+" || op=="-") && Operators.Any(set=>set.Contains(x.At(i-1)))) continue;
                var left=Eval(x.Part(0,i),st,env,depth+1);
                if((op=="&&" || op=="andalso") && !Bool(left)) return false;
                if((op=="||" || op=="orelse") && Bool(left)) return true;
                var right=Eval(x.Part(i+1),st,env,depth+1);
                var result=Binary(left,op,right);
                Check(!(result is string) || ((string)result).Length<=131072,"EXPRESSION_LIMIT");
                return result;
            }
            if(first.S=="-" || first.S=="+") return checked((first.S=="-"?-1:1)*Num(Eval(x.Part(1),st,env,depth+1)));
            if(first.S=="!" || first.S=="not") return !Bool(Eval(x.Part(1),st,env,depth+1));
            if(!vb && first.S=="(" && first.Body.Count==1 && first.Body.At(0)=="int")
                return Num(Eval(x.Part(1),st,env,depth+1));
            // VB allows both Trim(text) and a parameterless text.Trim call.
            int trim=x.At(last)=="(" && x[last].Body.Count==0?last-1:vb?last:-1;
            if(trim>=2 && x.At(trim-1)=="." && Regex.IsMatch(x.At(trim),"^Trim(Start|End)?$",RegexOptions.IgnoreCase))
                return TrimFrame(x.At(trim).ToLowerInvariant(),Eval(x.Part(0,trim-1),st,env,depth+1));
            if(x.At(last)=="(" || x.At(last)=="[") {
                var b=x[last].Body;
                string callee=x.Part(0,last).Text.ToLowerInvariant();
                if(callee.EndsWith(".tostring") && last>2 && b.Count==0)
                    return Str(Eval(x.Part(0,last-2),st,env,depth+1));
                if(vb && last==1 && (callee=="trim" || callee=="ltrim" || callee=="rtrim") &&
                    !methods.Any(m=>m.Owner==st.Owner && m.Name==callee))
                    return TrimFrame(callee,Eval(b,st,env,depth+1));
                if(callee=="cint" || callee=="convert.toint32" || callee=="int.parse" || callee=="cstr") {
                    string val=Str(Eval(b,st,env,depth+1));
                    if(callee=="cstr") return val;
                    return ParseNumber(val);
                }
                if(callee.EndsWith("ascii.getbytes")) return Eval(b,st,env,depth+1);
                Check(last>0 && (x.At(last)=="[" || vb) && b.Count>0);
                var items=Eval(x.Part(0,last),st,env,depth+1) as Table;
                object size;
                Check(items!=null && b.Count==1 && env.TryGetValue("#full:"+b.At(0),out size) && Num(size)==items.Count,"RANGE_UNKNOWN");
                int index=Num(Eval(b,st,env,depth+1));
                Check(index>=0 && index<items.Count,"RANGE_UNKNOWN");
                string source=" table-enumerated table="+items.Origins[index];
                if(!env.Trace.Contains(source)) env.Trace+=source;
                return items[index];
            }
            string path=Key(x.Text);
            object value;
            Check(VbRef.IsMatch(path) || x.At(last-1)==".");
            if(env.TryGetValue(path,out value)) {
                Check(value!=null,"PARAMETER_OPEN"); return value;
            }
            if(st.Fn!=null && st.Fn.Args.Contains(path)) {
                Check(!st.Fn.Body.Any(s=>Changed(s,path)) && !ByRef(st,path) && !st.Fn.Ref.Contains(st.Fn.Args.IndexOf(path)),"MULTI_ASSIGN");
                throw new Unproven("PARAMETER_REQUIRED");
            }
            if(path=="Environment.NewLine" || vb && path=="environment.newline") return "\r\n";
            var d=Lookup(st,path);
            if(d!=null && !env.ContainsKey(x.At(0))) {
                Check(d.Frozen,"MUTABLE_FIELD");
                Check(!d.Dirty && !ByRef(d.Site,d.Name),"MULTI_ASSIGN");
                if(d.Site.Fn!=null) Check(d.Site.Fn.Body.IndexOf(d.Site)<d.Site.Fn.Body.IndexOf(st) &&
                    d.Site.Scope.SequenceEqual(st.Scope.Take(d.Site.Scope.Length)));
                if(d.Site.Fn!=null) return Eval(d.Expr,d.Site,env,depth+1);
                var fields=new Env {Steps=env.Steps};
                object fieldValue=Eval(d.Expr,d.Site,fields,depth+1);
                env.Steps=fields.Steps;
                return fieldValue;
            }
            if(x.At(last-1)==".") {
                var member=x.At(last);
                var provider=KeyenceDeviceMember.Match(path);
                string prefix=Key(x.Part(0,last-1).Text);
                if(!env.ContainsKey(first.S) && Lookup(st,first.S)==null && (st.Fn==null || !st.Fn.Args.Contains(first.S))) {
                    if(provider.Success) return new Kind {Name=provider.Groups[1].Value.ToUpperInvariant()};
                    if(KnownKind.IsMatch(member) && (enums.Any(e=>SameOwner(e,path)) ||
                        Enumish.IsMatch(prefix) && !enums.Any(e=>e.Contains(prefix+"."))))
                        return new Kind {Name=member.ToUpperInvariant()};
                }
                var obj=Eval(x.Part(0,last-1),st,env,depth+1);
                var row=obj as Row;
                if(row!=null && row.TryGetValue(member,out value)) return value;
                if(obj is Table && (member==Key("Length") || member==Key("Count"))) return ((Table)obj).Count;
            }
            throw new Unproven(External.IsMatch(path)?"EXTERNAL_INPUT":"NON_CONSTANT_BASE");
        }
        object Construct(Seq x,Site st,Env env,int depth) {
            int brace=x.Pos("{"), par=x.Pos("(");
            bool collection=x.At(0)=="{" || x.Pos("[")>=0 || x.Pos("from")>=0 || x.Pos("<")>=0 ||
                vb && brace>=0 && x.Pos("with")<0;
            if(collection) {
                Check(brace>=0 && brace==x.Count-1,"TABLE_DYNAMIC");
                var entries=x[brace].Body.Split();
                Check(entries.Count<=256,"EXPANSION_LIMIT");
                var table=new Table();
                foreach(var entry in entries) {
                    table.Add(Eval(entry,st,env,depth+1));
                    table.Origins.Add(st.File+":"+entry[0].Line);
                }
                return table;
            }
            var row=new Row();
            if(par>=0 && x[par].Body.Count!=0) {
                var values=x[par].Body.Split();
                string type=x.At(par-1);
                var candidates=methods.Where(f=>SameOwner(f.Owner,type) && f.Name==(vb?"new":type) && f.Args.Count==values.Count).ToArray();
                Check(candidates.Length==1,"TABLE_CONSTRUCTOR");
                var ctor=candidates[0];
                foreach(var line in ctor.Body) {
                    var a=line.Code; int eq=a.Pos("=");
                    int slot=ctor.Args.IndexOf(a.At(eq+1));
                    Check((eq==1 || eq==3 && Local(a.At(0))) && eq+2==a.Count && slot>=0 && !row.ContainsKey(a.At(eq-1)),"TABLE_CONSTRUCTOR");
                    row.Add(a.At(eq-1),Eval(values[slot],st,env,depth+1));
                }
            }
            if(brace>=0) foreach(var a in x[brace].Body.Split()) {
                int eq=a.Pos("=");
                Check(eq==1 || vb && eq==2 && a.At(0)==".","TABLE_DYNAMIC");
                row[a.At(eq-1)]=Eval(a.Part(eq+1),st,env,depth+1);
            }
            Check(row.Count>0,"TABLE_CONSTRUCTOR");
            return row;
        }
        // Unknown reachability is harmless only if the predicate cannot
        // select different iterations. Follow locals and forwarded arguments.
        bool Varies(Seq expr,Site st,Env env,int depth=0) {
            if(env.Varying.Count==0 || expr==null) return false;
            if(depth>16) return true;
            foreach(var t in Flat(expr)) {
                if(t.S=="#literal" && Interpolated(t.Raw)) {
                    foreach(Match part in Regex.Matches(t.Raw,@"\{([^{}]+)\}"))
                        if(Varies(Lex(part.Groups[1].Value,t.Line),st,env,depth+1)) return true;
                }
                if(!Id(t.S)) continue;
                if(env.Varying.Contains(t.S)) return true;
                foreach(var d in defs.Where(d=>d.Site.Fn==st.Fn && st.Fn!=null && d.Name==t.S)) {
                    if(Varies(d.Expr,d.Site,env,depth+1)) return true;
                    if(!d.Dirty) continue;
                    foreach(var write in st.Fn.Body.Where(s=>Changed(s,d.Name))) {
                        int assign=write.Code.Pos("=");
                        if(assign<0 || Varies(write.Code.Part(assign+1),write,env,depth+1)) return true;
                        if(write.Scope.Any(g=>!g.Loop && (Varies(g.Test,write,env,depth+1) ||
                            g.Exclude.Any(q=>Varies(q,write,env,depth+1))))) return true;
                    }
                }
            }
            return false;
        }
        bool Allows(Seq test,Site st,Env env,bool expected,Seq choice=null,bool nullTest=false) {
            try {
                var value=Eval(test,st,env);
                if(nullTest) return false; // Eval only returns proven non-null values.
                return expected==(choice==null?Bool(value):Equal(value,Eval(choice,st,env)));
            } catch(Unproven ex) {
                if(ex.Message=="PARAMETER_REQUIRED" && st.Fn!=null && st.Fn.Callers.Count>0) throw;
                Check(!Varies(test,st,env) && !Varies(choice,st,env),"GUARD_UNKNOWN");
                env.Conditional();
                return true;
            }
        }
        bool MatchGuard(Guard g,Site st,Env env) {
            if(g.Opaque) { env.Conditional(); return true; }
            if(g.NullTest) return Allows(g.Test,st,env,true,null,true);
            if(g.Switch) {
                return g.Choices.Any(q=>Allows(g.Test,st,env,true,q)) ||
                    g.Default && g.Exclude.All(q=>Allows(g.Test,st,env,false,q));
            }
            return g.Exclude.All(q=>Allows(q,st,env,false)) && (g.Test==null || Allows(g.Test,st,env,true));
        }
        IEnumerable<Env> Loop(Guard g,Site st,Env env) {
            var x=g.Test;
            Check(!g.Unsafe,"GUARD_UNKNOWN");
            bool each=vb?x.At(0)=="each":g.Header.Code.At(0)=="foreach";
            int sep=x.Pos(each?"in":"=");
            Check(sep>0,"RANGE_UNKNOWN");
            string name=x.At(vb?(each?1:0):sep-1);
            Check(!ByRef(st,name) && !sites.Any(s=>s.Scope.Contains(g) && Changed(s,name)),"RANGE_UNKNOWN");
            if(each) {
                var items=Eval(x.Part(sep+1),g.Header,env) as Table;
                Check(items!=null,"TABLE_UNKNOWN");
                for(int i=0;i<items.Count;i++) {
                    var row=new Env(env);
                    row[name]=items[i]; row.Varying.Add(name);
                    row.Trace+=" table-enumerated table="+items.Origins[i]+" index="+i;
                    yield return row;
                }
                yield break;
            }
            int low,high,step; bool full=false;
            if(vb) {
                int to=x.Pos("to"), k=x.Pos("step"); Check(to>sep && (k<0 || k>to),"RANGE_UNKNOWN");
                low=Num(Eval(x.Part(sep+1,to),g.Header,env));
                high=Num(Eval(x.Part(to+1,k),g.Header,env));
                step=k<0?1:Num(Eval(x.Part(k+1),g.Header,env));
                full=x.Part(to+1,k).Any(t=>t.S=="length" || t.S=="count");
            } else {
                var parts=x.Split(";"); Check(parts.Count==3 && sep<parts[0].Count,"RANGE_UNKNOWN");
                var test=parts[1]; var inc=parts[2];
                Check(test.At(0)==name && Regex.IsMatch(test.At(1),@"^[<>]=?$"),"RANGE_UNKNOWN");
                low=Num(Eval(parts[0].Part(sep+1),g.Header,env));
                high=Num(Eval(test.Part(2),g.Header,env));
                full=test.Any(t=>t.S=="Length" || t.S=="Count");
                if(inc.Count==2 && inc.Pos(name)>=0 && (inc.Pos("++")>=0 || inc.Pos("--")>=0))
                    step=inc.Pos("++")>=0?1:-1;
                else {
                    Check(inc.At(0)==name && (inc.At(1)=="+=" || inc.At(1)=="-="),"RANGE_UNKNOWN");
                    step=checked((inc.At(1)=="+="?1:-1)*Num(Eval(inc.Part(2),g.Header,env)));
                }
                Check((step>0)==test.At(1).StartsWith("<"),"RANGE_UNKNOWN");
                high=checked(high+(test.At(1)=="<"?-1:test.At(1)==">"?1:0));
            }
            Check(step!=0 && (!full || low==0 && step==1),"RANGE_UNKNOWN");
            Check(((long)high-low)/step<256,"EXPANSION_LIMIT");
            for(long i=low;step>0?i<=high:i>=high;i+=step) {
                var next=new Env(env) {Trace=env.Trace+" loop-enumerated "+name+"="+i};
                next[name]=(int)i; next.Varying.Add(name);
                if(full) next["#full:"+name]=checked(high+1);
                yield return next;
            }
        }

        static readonly Regex External=Rx(@"config|setting|environment|input|textbox|\.text\b|readline|argv|args\b|\.json|load\w*\(");
        static readonly Regex Noise=Rx(@"^(?:messagebox|debug|trace|dialog|textbox|label|database|sql|screen|display|window|toast|statusbar|file|db|ui|view|path|directory|eventlog|audit|assert|regex)$");
        static readonly Regex DisplayApi=Rx(@"^(?:msgbox|settooltip|show|showmessage|print|println|warn|info|reporterror|raiseerror|execute\w*query|writealltext|append\w*text)$");
        static string Words(string raw) {
            // Use the source spelling, before VB's case folding.
            return Regex.Replace(raw,@"(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])","_");
        }
        static readonly Regex LogReceiver=Rx(@"(?:^|_)(?:log|logger|logging|trace|tracer|console|log_?(?:helper|manager)|(?:log|trace|file|debug)_?writer)\d*$");
        static readonly Regex LabelName=Rx(@"^(?:lbl\w*|label\d*|\w+label\d*)$");
        static readonly Regex PossibleOutput=Rx(@"(?:^|_)log$|^(?:log_?(?:info|error|warning|debug|message)|(?:show|print|display|set|update)_?(?:status|message|log)|(?:read|write|send)_?log|warn_?user)$");
        static readonly Regex OutputProjection=Rx(@"^(?:instance|default|current|error|out)$");
        static readonly Regex ContextLogger=Rx(@"^(?:log|logger)$");
        static bool IsOutputChain(Seq x,int n) {
            // Classify the actual receiver, not ordinary members earlier in
            // the chain. Only well-known projections inherit their receiver.
            // ForContext() returns a logger only with a recognized logging
            // receiver. Neither its arguments nor a property name prove that.
            int i=n;
            bool contextFactory=false;
            while(x.At(i-1)=="." || x.At(i-1)=="?.") {
                i-=2;
                bool invoked=x.At(i)=="(";
                while(x.At(i)=="(" || x.At(i)=="[") i--;
                if(!Id(x.At(i))) break;
                string raw=x[i].Raw;
                if(contextFactory?ContextLogger.IsMatch(raw):LogReceiver.IsMatch(Words(raw))) return true;
                if(i==n-2 && (Noise.IsMatch(raw) ||
                    String.Equals(x.At(n),"SetText",StringComparison.OrdinalIgnoreCase) && LabelName.IsMatch(raw))) return true;
                if(invoked && String.Equals(raw,"ForContext",StringComparison.OrdinalIgnoreCase)) contextFactory=true;
                else if(!OutputProjection.IsMatch(raw)) break;
            }
            return false;
        }
        static readonly Regex SerilogWrite=Rx(@"^(?:verbose|debug|information|warning|error|fatal|write)$");
        string FindSerilogContextReceiver(Seq x,int n) {
            // A normal ForContext(propertyName,value) call on a lexically
            // bound Serilog.ILogger is stronger evidence than its name.
            if(n<5 || !SerilogWrite.IsMatch(x.At(n)) ||
                (x.At(n-1)!="." && x.At(n-1)!="?.") || x.At(n-2)!="(" ||
                !cmp.Equals(x[n-3].Raw,"ForContext") ||
                (x.At(n-4)!="." && x.At(n-4)!="?.")) return null;
            var args=x[n-2].Body.Split();
            if(args.Count!=2 || args[0].Count!=1 || args[0].At(0)!="#literal" ||
                !args[0][0].Raw.StartsWith("\"",StringComparison.Ordinal) || args[1].Count==0 ||
                x[n-2].Body.Last().S==",") return null;
            int root=n-5;
            if(!Id(x.At(root))) return null;
            if(x.At(root-1)=="." || x.At(root-1)=="?.")
                return x.At(root-1)=="." && root>=2 && Local(x.At(root-2)) && x.At(root-3)!="."
                    ?Key(x.Part(root-2,root+1).Text):null;
            return x.At(root);
        }
        static readonly Regex Transport=Rx(@"^(?:Send(?:Async|Command|Text|Line|Data)?|Transact|Transmit|Exchange|Query|Request|ExecuteCommand|Command|SendReceive)$");
        static readonly Regex TextOperation=Rx(@"^(?:Add(?:Range|First|Last)?|Try(?:Add|GetValue|Parse)|StartsWith|EndsWith|Contains(?:Key|Value)?|Equals|Format|Append(?:Line|Format)?|Insert|(?:Last)?IndexOf(?:Any)?|Replace|Split|Join|Concat|Compare(?:To|Ordinal)?|Remove(?:All|At|Range)?|Remember|Preview)$");
        static readonly Regex OutputClass=Rx(@"^(?:StreamReader|StringWriter|FileStream|MemoryStream|ILogger)$");
        // Binding a receiver is lexical. A sibling block's local cannot hide
        // either a field or a declaration in the current block.
        Def Receiver(Site use,string path) {
            int dot=path.LastIndexOf('.');
            string name=path.Substring(dot+1);
            if(dot<0 && use.Fn!=null) {
                var local=defs.LastOrDefault(d=>d.Name==name && d.Site.Fn==use.Fn && d.Site.Order<use.Order &&
                    d.Site.Scope.SequenceEqual(use.Scope.Take(d.Site.Scope.Length)));
                if(local!=null) return local;
                if(use.Fn.Args.Contains(name)) return null;
            }
            bool own=dot<0 || Local(path.Substring(0,dot));
            string owner=own?use.Owner:path.Substring(0,dot);
            var visited=new HashSet<string>();
            while(visited.Add(owner)) {
                var fields=defs.Where(d=>d.Site.Fn==null && d.Name==name && SameOwner(d.Site.Owner,owner)).Take(2).ToList();
                if(fields.Count!=0) return fields.Count==1?fields[0]:null;
                if(!bases.TryGetValue(owner,out owner)) break;
            }
            if(!vb || dot>=0) return null;
            var shared=defs.Where(d=>d.Site.Fn==null && d.Name==name && modules.Contains(d.Site.Owner)).Take(2).ToList();
            return shared.Count==1?shared[0]:null;
        }
        // A StreamWriter inherits its destination from the underlying stream.
        // Missing or ambiguous origins stay visible.
        bool OutputReceiver(Site use,string name,HashSet<Def> seen,bool path,CallSite[] chain,int step) {
            string type;
            if(use.Fn!=null && use.Fn.ParameterTypes.TryGetValue(name,out type)) {
                if(OutputClass.IsMatch(type) || Noise.IsMatch(type) ||
                    path && String.Equals(type,"string",StringComparison.OrdinalIgnoreCase)) return true;
                int slot=use.Fn.Args.IndexOf(name);
                if(chain==null || step>=chain.Length || chain[step].Target!=use.Fn ||
                    slot>=chain[step].Args.Count || use.Fn.Body.Any(s=>Changed(s,name))) return false;
                var caller=chain[step];
                return OutputExpression(caller.Site,caller.Args[slot],seen,path,chain,step+1);
            }
            var d=Receiver(use,name);
            if(d==null || !seen.Add(d)) return false;
            try {
                if(OutputClass.IsMatch(d.Type) || Noise.IsMatch(d.Type) ||
                    path && String.Equals(d.Type,"string",StringComparison.OrdinalIgnoreCase)) return true;
                if(d.Site.Fn!=null) return !d.Dirty && OutputExpression(d.Site,d.Expr,seen,path,chain,step);
                // A field may have been replaced in another method. Exclude it
                // only when every known origin is a file or local output.
                bool found=d.Expr.Count!=0;
                if(found && !OutputExpression(d.Site,d.Expr,seen,path,null,0)) return false;
                foreach(var s in sites) {
                    int eq=s.Code.Pos("=");
                    if(s==d.Site || s.Fn==null || eq<1 || s.Code.At(eq-1)!=d.Name ||
                        (eq!=1 && s.Code.At(eq-2)!=".") || Receiver(s,Key(s.Code.Part(0,eq).Text))!=d) continue;
                    if(!OutputExpression(s,s.Code.Part(eq+1),seen,path,null,0)) return false;
                    found=true;
                }
                return found;
            } finally { seen.Remove(d); }
        }
        bool OutputExpression(Site use,Seq expr,HashSet<Def> seen,bool path,CallSite[] chain,int step) {
            if(expr.Count==0 || seen.Count>64 || expr.Pos("?")>=0) return false;
            if(expr.Count==1 && expr.At(0)=="(") return OutputExpression(use,expr[0].Body,seen,path,chain,step);
            if(path && (expr.At(0)=="#literal" || expr.Pos("+")>=0 || vb && expr.Pos("&")>=0 ||
                Regex.IsMatch(expr.Text,@"(?:^|\.)(?:Path\.\w+|String\.Format)\(|\.(?:FileName|Path)$",RegexOptions.IgnoreCase))) return true;
            int p=expr.Pos("(");
            if(p<0 && expr.At(0)!="new") return OutputReceiver(use,Key(expr.Text),seen,path,chain,step);
            int end=p<0?expr.Count:p;
            string type=expr.At(end-1);
            var method=expr.Part(0,end).Text;
            if(Regex.IsMatch(method,@"(?:^|\.)File\.(CreateText|AppendText|Open(?:Read|Text|Write)?|Create)$",RegexOptions.IgnoreCase)) return true;
            if(path && p>0 && calls.Any(c=>c.Site==use && c.Name==type && c.Target!=null && c.Target.ReturnsString)) return true;
            bool writer=expr.At(0)=="new" && cmp.Equals(type,Key("StreamWriter"));
            if(expr.At(0)=="new" && OutputClass.IsMatch(type)) return true;
            if(p>=0 && (writer || Regex.IsMatch(method,@"(?:^|\.)TextWriter\.Synchronized$",RegexOptions.IgnoreCase))) {
                var arg=expr[p].Body.Split().FirstOrDefault();
                return arg!=null && OutputExpression(use,arg,seen,writer,chain,step);
            }
            return false;
        }
        bool OutputCall(CallSite c,CallSite[] chain=null) {
            if(c.Target!=null) return false; // Let the bound body decide.
            if(c.OutputChain || DisplayApi.IsMatch(c.Name)) return true;
            if(c.SerilogContextReceiver!=null) {
                var logger=Receiver(c.Site,c.SerilogContextReceiver);
                if(logger!=null && logger.SerilogLogger) return true;
            }
            if(c.Args.Any(a=>(a.Pos("=>")>=0 || vb && a.Pos("function")>=0) &&
                (a.Pos(vb?"=":"==")>=0 || a.Any(t=>cmp.Equals(t.S,Key("Equals")))))) return true;
            return c.Receiver!="" && OutputReceiver(c.Site,c.Receiver,new HashSet<Def>(),false,chain,0);
        }
        bool OutputBody(Method method) {
            var inner=calls.Where(c=>c.Site.Fn==method).ToList();
            if(inner.Count!=0) return inner.All(c=>OutputCall(c));
            return method.Body.Count!=0 && method.Body.All(s=>{
                int eq=s.Code.Pos("=");
                return eq>=3 && cmp.Equals(s.Code.At(eq-1),Key("Text")) &&
                    s.Code.At(eq-2)=="." && LabelName.IsMatch(s.Code.At(eq-3));
            });
        }
        static readonly Regex CommandHead=Rx(@"^(?:RD[SE]?|WR[SE]?|STS?|RSS?)\b");
        static readonly Regex CommandAddress=new Regex(@"^((?:DM|EM|FM|ZF|R|MR|LR|CR|T|C|Z)[0-9]+|[WB][0-9A-F]+)(?:\.([USDLH]))?$");
        // Invalid in source text. Only a complete write-data field may be unknown.
        const string Hole="\u0001";
        sealed class Hit {
            public string Address,Mode,Trace;
            public bool Positioned,IsCommand;
        }
        static Hit Command(string text) {
            var a=text.TrimEnd('\r','\n').Split(new[]{' '},StringSplitOptions.RemoveEmptyEntries);
            if(a.Length==0 || !CommandHead.IsMatch(a[0])) return null;
            Check(a.Length>=2 && Regex.IsMatch(a[0],"^(RD[SE]?|WR[SE]?|STS?|RSS?)$"),"COMMAND_FORMAT");
            var m=CommandAddress.Match(a[1]);
            Check(m.Success,"COMMAND_ADDRESS");
            string address=m.Groups[1].Value;
            bool force=a[0].StartsWith("ST") || a[0].StartsWith("RS"), write=a[0].StartsWith("WR");
            if(force) Check(!m.Groups[2].Success && (address.StartsWith("B") ||
                Regex.IsMatch(address,a[0].Length==2?@"^(R|MR|LR|CR|T|C)\d":@"^(R|MR|LR|CR)\d")),"COMMAND_ADDRESS");
            int count=1,start=2;
            if(a[0].Length==3) {
                Check(a.Length>=3 && DecimalDigits.IsMatch(a[2]),"COMMAND_COUNT");
                count=ParseNumber(a[2]); Check(count>0,"COMMAND_COUNT"); start++;
            }
            Check(a.Length-start==(write?count:0),"COMMAND_FORMAT");
            if(write) Check(a.Skip(start).All(v=>v==Hole || Regex.IsMatch(v,m.Groups[2].Value=="H"?"^[0-9A-F]{1,4}$":@"^[+-]?[0-9]+$")),"COMMAND_FORMAT");
            return new Hit {Address=address,Mode=write || force?"write":"read",Positioned=true,IsCommand=true,
                Trace=" command="+a[0]+" count="+count+(a.Contains(Hole)?" dynamic-data":"")};
        }
        bool Known(CallSite c) { return !c.Shadow && VbAny.IsMatch(c.Raw+"("); }
        bool Relevant(CallSite c) {
            // An unknown verb can be an external transport. Keep a diagnostic
            // when the command is recognizable but the address is not.
            return Known(c) || Sending(c) || !TextOperation.IsMatch(c.Name) && c.Args.Any(a=>DeviceArg(a.Text) ||
                a.Any(t=>t.S=="#literal" && CommandHead.IsMatch(t.Raw.TrimStart('@','$','"',' '))) ||
                Regex.IsMatch(a.Text,@"\b(?:config\w*|settings|input)\.(?:address|device|tag|command)\b",RegexOptions.IgnoreCase) ||
                Regex.IsMatch(a.Text,@"(?:^|[^\w])(?:DM|EM|MR|LR|CR|FM|ZF)\b",RegexOptions.IgnoreCase));
        }
        // Preserve field boundaries until Command validates the entire frame.
        // In particular, an unknown suffix on the *number* is never data.
        string FramePart(Seq x,Site st,Env env,int depth=0) {
            Check(depth<36 && x.Count!=0,"EXPRESSION_LIMIT");
            try { return Str(Eval(x,st,env,depth)); }
            catch(Unproven ex) { if(ex.Message=="EXPRESSION_LIMIT") throw; }
            if(x.Count==1 && x.At(0)=="#literal" && Interpolated(x[0].Raw))
                return Str(Literal(x[0].Raw,st,env,depth,true));
            if(x.Count==1 && x.At(0)=="(") return FramePart(x[0].Body,st,env,depth+1);
            if(x.Pos("?")>=0 || x.Pos("=")>=0) return Hole;
            for(int i=x.Count-2;i>0;i--) {
                if(x.At(i)!="+" && !(vb && x.At(i)=="&")) continue;
                string data=FramePart(x.Part(0,i),st,env,depth+1)+FramePart(x.Part(i+1),st,env,depth+1);
                Check(data.Length<=131072,"EXPRESSION_LIMIT");
                return data;
            }
            return Hole;
        }
        // Only command construction uses this split. A conditional expression
        // in an unrelated API retains its existing evaluation rules.
        List<Seq> FrameChoice(Seq expr) {
            if(vb) {
                if(expr.Count!=2 || expr.At(0)!="if" || expr.At(1)!="(") return null;
                var args=expr[1].Body.Split();
                return args.Count==3?args:null;
            }
            int q=expr.Pos("?"),nested=0;
            if(q<=0) return null;
            for(int i=q+1;i<expr.Count;i++) {
                if(expr.At(i)=="?") nested++;
                if(expr.At(i)==":" && nested--==0)
                    return new List<Seq>{expr.Part(0,q),expr.Part(q+1,i),expr.Part(i+1)};
            }
            return null;
        }
        List<string> AssignmentFrames(Seq expr,Site s,Env env,int depth) {
            Check(depth<36,"EXPRESSION_LIMIT");
            if(expr.Count==1 && expr.At(0)=="(") return AssignmentFrames(expr[0].Body,s,env,depth+1);
            var choice=FrameChoice(expr);
            if(choice==null) return Frames(expr,s,env,depth+1);
            bool? selected=null;
            try { selected=Bool(Eval(choice[0],s,env)); }
            catch(Unproven) { env.Conditional(); }
            var values=new List<string>();
            if(selected!=false) values.AddRange(AssignmentFrames(choice[1],s,env,depth+1));
            if(selected!=true) values.AddRange(AssignmentFrames(choice[2],s,env,depth+1));
            Check(values.Count<=256,"EXPANSION_LIMIT");
            return values.Distinct().ToList();
        }
        // If/ElseIf/Else guards share the actual first test token sequence.
        // A separate If with identical text must not join the same group.
        static object Branch(Guard g) {
            if(g.Switch) return g.Test;
            return (object)(g.Exclude.FirstOrDefault()??g.Test)??g;
        }
        List<string> Flow(List<Site> writes,int level,List<string> values,string name,Guard[] scope,Env env) {
            Check(level<100,"EXPRESSION_LIMIT");
            for(int i=0;i<writes.Count;) {
                var s=writes[i];
                if(s.Scope.Length>level) {
                    object group=Branch(s.Scope[level]);
                    int end=i+1;
                    while(end<writes.Count && writes[end].Scope.Length>level &&
                        Branch(writes[end].Scope[level])==group) end++;
                    var active=scope.FirstOrDefault(g=>Branch(g)==group);
                    bool exhaustive=false;
                    var joined=new List<string>();
                    var arms=writes.GetRange(i,end-i).ToLookup(w=>w.Scope[level]);
                    var assigned=new HashSet<Seq>(arms.SelectMany(a=>a.Key.Choices??new List<Seq>{a.Key.Test}));
                    foreach(var arm in arms) {
                        var g=arm.Key;
                        if(active!=null && g!=active) continue;
                        if(active==g) exhaustive=true;
                        else if(g.Sequential) {
                            exhaustive=true;
                            if(g.Try) {
                                // Each potentially throwing call transfers the value
                                // reached immediately before it to the handler.
                                var changes=arm.ToList();
                                int previous=-1;
                                foreach(var p in s.Fn.Body) {
                                    if(p.Order>changes.Last().Order) break;
                                    if(!p.Scope.Contains(g) || p.Code.At(0)!="throw" &&
                                        !calls.Any(c=>c.Site==p)) continue;
                                    int prefix=changes.TakeWhile(w=>w.Order<p.Order).Count();
                                    if(prefix==previous) continue;
                                    previous=prefix;
                                    if(prefix==0) exhaustive=false;
                                    else joined.AddRange(Flow(changes.GetRange(0,prefix),level+1,values,name,scope,env));
                                    Check(joined.Count<=256,"EXPANSION_LIMIT");
                                }
                            }
                        }
                        else if(g.Repeat) {
                            // A send after a loop can see its exit value only
                            // if the body can run at least once.
                            var path=new Env(env);
                            if(g.Loop) {
                                try {
                                    if(!Loop(g,s,path).Any()) continue;
                                    exhaustive=true;
                                } catch(Unproven) { /* keep both entry and exit */ }
                            } else if(!MatchGuard(g,s,path)) continue;
                            // With no unconditional reset, an append can change
                            // the address on every trip. One pass is not a bound.
                            bool reset=arm.Any(w=>w.Scope.Length==level+1 && Resets(w,name));
                            if(reset?SkipsReset(s.Fn,g,name):arm.Any(w=>Appends(w,name)))
                                throw new Unproven("LOOP_VALUE_UNKNOWN");
                        }
                        else if(!g.Catch) {
                            if(g.Opaque) { joined.Add(Hole); continue; }
                            if(g.Jump!=null && arms[g.Jump].Any(w=>w.Scope.Length==level+1 &&
                                w.Code.At(1)=="=" && w.Code.At(2)=="#literal")) continue;
                            var path=new Env(env) {Trace=""};
                            // Else covers the remaining paths only if every preceding
                            // arm wrote this variable. Otherwise the old value survives.
                            if((g.Switch?g.Default:g.Test==null) && g.Exclude.All(assigned.Contains)) exhaustive=true;
                            if(!MatchGuard(g,s,path)) continue;
                            if(path.Trace.IndexOf(" conditional",StringComparison.Ordinal)<0) exhaustive=true;
                        }
                        joined.AddRange(Flow(arm.ToList(),level+1,values,name,scope,env));
                        Check(joined.Count<=256,"EXPANSION_LIMIT");
                    }
                    if(!exhaustive) joined.AddRange(values);
                    values=joined.Distinct().ToList();
                    Check(values.Count<=256,"EXPANSION_LIMIT");
                    i=end; continue;
                }
                i++;
                var x=s.Code;
                int op=s.Declared==name?x.Pos("="):1;
                bool append=x.At(op)=="+=" || vb && x.At(op)=="&=";
                if(op<0 || !append && x.At(op)!="=" || op+1>=x.Count) {
                    values=new List<string>{Hole}; continue;
                }
                var rhs=x.Part(op+1);
                if(!append && rhs.At(0)==name && (rhs.At(1)=="+" || vb && rhs.At(1)=="&")) {
                    append=true; rhs=rhs.Part(2);
                }
                if(!append && FrameChoice(rhs)!=null) { values=AssignmentFrames(rhs,s,env,0); continue; }
                var part=FramePart(rhs,s,env);
                if(!append) values=new List<string>{part};
                else {
                    Check(values.All(v=>v.Length+part.Length<=131072),"EXPRESSION_LIMIT");
                    values=values.Select(v=>v+part).ToList();
                }
            }
            return values;
        }
        bool LocalWrite(Site s,string name) {
            return s.Declared==name || s.Code.At(0)==name && Changed(s,name);
        }
        static bool Resets(Site s,string name) {
            int eq=s.Code.Pos("=");
            return eq>=0 && !Flat(s.Code.Part(eq+1)).Any(t=>t.S==name);
        }
        static bool Appends(Site s,string name) {
            string op=s.Code.At(1);
            return op=="+=" || op=="&=" || op=="=" && !Resets(s,name);
        }
        bool LeavesIteration(Site s,Guard loop) {
            string op=s.Code.At(0);
            if(op=="return" || op=="throw" || op=="goto") return true;
            if(op=="break") return s.Scope.LastOrDefault(g=>g.Repeat || g.Switch)==loop;
            if(!vb) return op=="continue" && s.Scope.LastOrDefault(g=>g.Repeat)==loop;
            if(op!="exit" && op!="continue") return false;
            string target=s.Code.At(1);
            if(target=="function" || target=="sub") return true;
            var destination=s.Scope.LastOrDefault(g=>g.Repeat && g.LoopKind==target);
            return destination!=null && Array.IndexOf(s.Scope,destination)<=Array.IndexOf(s.Scope,loop);
        }
        bool SkipsReset(Method fn,Guard loop,string name) {
            bool appended=false;
            foreach(var s in fn.Body) {
                if(!s.Scope.Contains(loop)) continue;
                if(LocalWrite(s,name)) {
                    if(Appends(s,name)) appended=true;
                    else if(s.Scope.Last()==loop && Resets(s,name)) appended=false;
                }
                if(!appended) continue;
                if(LeavesIteration(s,loop)) return true;
                if(vb && s.Code.At(0)=="exit" && s.Code.At(1)=="try") {
                    var block=s.Scope.LastOrDefault(g=>g.Try);
                    if(block!=null && fn.Body.Any(w=>w.Order>s.Order && w.Scope.Contains(block) &&
                        LocalWrite(w,name) && Resets(w,name))) return true;
                }
            }
            return false;
        }
        bool Carried(Site use,string name,Guard loop) {
            if(use.Fn==null || !loop.Repeat) return false;
            bool written=false,prior=true;
            foreach(var s in use.Fn.Body) {
                if(s==use) prior=false;
                if(!s.Scope.Contains(loop) || !LocalWrite(s,name)) continue;
                written=true;
                // A fresh assignment dominating the use kills the back edge.
                if(prior && s.Scope.SequenceEqual(use.Scope.Take(s.Scope.Length)) && Resets(s,name)) return false;
            }
            if(written && SkipsReset(use.Fn,loop,name)) throw new Unproven("LOOP_VALUE_UNKNOWN");
            return written;
        }
        List<string> Frames(Seq x,Site st,Env env,int depth=0) {
            Check(depth<36,"EXPRESSION_LIMIT");
            if(x.At(x.Count-1)=="(" && x.Part(0,x.Count-1).Text.EndsWith("ASCII.GetBytes",StringComparison.OrdinalIgnoreCase))
                return Frames(x.Last().Body,st,env,depth+1);
            if(st.Fn!=null && x.Count==1 && Id(x.At(0))) {
                string name=x.At(0);
                var d=Lookup(st,name);
                if(d!=null && d.Site.Fn==st.Fn) {
                    Check(!ByRef(st,name),"MULTI_ASSIGN");
                    if(st.Fn.Labels.Count!=0) {
                        var body=st.Fn.Body;
                        int use=body.IndexOf(st);
                        for(int j=use+1;j<body.Count;j++) {
                            int first;
                            var code=body[j].Code;
                            if(code.At(0)=="goto" && st.Fn.Labels.TryGetValue(code.At(1),out first) && first<=use &&
                                body.Skip(first).Take(j-first).Any(w=>LocalWrite(w,name) && Appends(w,name)))
                                throw new Unproven("LOOP_VALUE_UNKNOWN");
                        }
                    }
                    var writes=st.Fn.Body.TakeWhile(s=>s!=st).Where(s=>LocalWrite(s,name)).ToList();
                    if(writes.Count==1 && !d.Dirty && d.Expr.Count>0 && writes[0]==d.Site &&
                        d.Site.Scope.SequenceEqual(st.Scope.Take(d.Site.Scope.Length)))
                        return AssignmentFrames(d.Expr,d.Site,env,depth);
                    int reset=writes.FindLastIndex(s=>s.Scope.SequenceEqual(st.Scope.Take(s.Scope.Length)) &&
                        s.Code.At(1)=="=" && s.Code.At(2)=="#literal");
                    if(reset>0) writes.RemoveRange(0,reset);
                    var loop=st.Scope.FirstOrDefault(g=>!env.SingleIteration.Contains(g) && Carried(st,name,g));
                    if(loop!=null) {
                        int level=Array.IndexOf(st.Scope,loop)+1;
                        var body=st.Fn.Body.Where(s=>s.Scope.Contains(loop) && LocalWrite(s,name)).ToList();
                        var entry=Flow(writes.Where(s=>!s.Scope.Contains(loop)).ToList(),0,new List<string>{Hole},name,st.Scope,env);
                        // A previous iteration may have taken a different branch.
                        var exit=Flow(body,level,entry,name,new Guard[0],env);
                        var inputs=entry.Union(exit).ToList();
                        Check(inputs.Count<=256,"EXPANSION_LIMIT");
                        Check(!Flow(body,level,exit,name,new Guard[0],env).Except(inputs).Any(),"LOOP_VALUE_UNKNOWN");
                        env.Conditional();
                        return Flow(writes.Where(s=>s.Scope.Contains(loop)).ToList(),level,inputs,name,st.Scope,env);
                    }
                    if(writes.Count>0) return Flow(writes,0,new List<string>{Hole},name,st.Scope,env);
                }
            }
            return new List<string>{FramePart(x,st,env)};
        }
        Hit Resolve(CallSite c,Env env) {
            bool known=Known(c);
            string mode=!known?"registered":c.Name.StartsWith("read",StringComparison.OrdinalIgnoreCase)?"read":"write";
            var values=new object[c.Args.Count]; string reason=null;
            for(int i=0;i<c.Args.Count;i++) {
                var a=c.Args[i];
                try {
                    values[i]=Eval(a,c.Site,env);
                    var literal=TextValue(values[i]);
                    if(literal!=null && (Device.IsMatch(literal) || CommandHead.IsMatch(literal))) break;
                    if(i>0 && values[i-1] is Kind && (values[i] is int || literal!=null)) break;
                } catch(Unproven ex) {
                    if(ex.Message=="PARAMETER_REQUIRED") throw;
                    if(reason==null) reason=External.IsMatch(a.Text)?"EXTERNAL_INPUT":ex.Message;
                }
            }
            for(int i=0;i<values.Length;i++) {
                var text=TextValue(values[i]);
                if(text!=null && CommandHead.IsMatch(text)) return TextOperation.IsMatch(c.Name)?null:Command(text);
                if(text!=null && Device.IsMatch(text)) {
                    Check(!TextApi.IsMatch(c.Name) || !known || WordLike.IsMatch(text),"DEVICE_UNKNOWN");
                    return new Hit {Address=text,Mode=i==0?mode:"registered",Trace="",Positioned=values[i] is SplitAddress};
                }
                if(text!=null && Transport.IsMatch(c.Name)) {
                    var unsupported=Regex.Match(text,@"^[A-Za-z]+ +("+DevicePattern+@")(?: |$)");
                    if(unsupported.Success) return new Hit {Address=unsupported.Groups[1].Value,Mode="registered",Trace=" unknown-command"};
                }
                var kind=values[i] as Kind;
                if(kind==null && text!=null && KnownKind.IsMatch(text)) kind=new Kind {Name=text.ToUpperInvariant()};
                if(kind==null) continue;
                Check(values.OfType<Kind>().Count()<=1,"AMBIGUOUS_DEVICE");
                int ix=i+1;
                if(i==1 && values[0]!=null && DeviceNumber(kind.Name,Str(values[0]))) ix=0;
                Check(ix<values.Length && values[ix]!=null && DeviceNumber(kind.Name,Str(values[ix])),reason??"NON_CONSTANT_BASE");
                return new Hit {Address=kind.Name+Str(values[ix]),Mode=i<=1?mode:"registered",Trace=" split-args",Positioned=true};
            }
            if(known || Relevant(c) && reason!=null || values.Any(v=>v is Kind))
                throw new Unproven(reason??"NON_CONSTANT_BASE");
            return null;
        }
        // If the trip count is open, a fresh frame assigned on each iteration
        // can still prove a single address. Never guess the iterator's value.
        bool FreshFrame(CallSite call,Guard loop) {
            var st=call.Site;
            if(st.Fn==null || call.Args.Count==0 || call.Args[0].Count!=1 ||
                !(Sending(call) || call.Target!=null && calls.Any(c=>c.Site.Fn==call.Target && Sending(c)))) return false;
            string name=call.Args[0].At(0);
            return st.Fn.Body.TakeWhile(s=>s!=st).Any(s=>s.Scope.Contains(loop) &&
                s.Scope.SequenceEqual(st.Scope.Take(s.Scope.Length)) &&
                (s.Declared==name || s.Code.At(0)==name && s.Code.At(1)=="=") &&
                s.Code.Pos("=")>=0 && s.Code.At(s.Code.Pos("=")+1)=="#literal");
        }
        IEnumerable<Env> Paths(CallSite call,Env input) {
            var st=call.Site;
            if(st.Fn!=null && st.Fn.EventHandler) input.Conditional();
            var paths=new List<Env> {input};
            foreach(var g in st.Scope.Concat(call.Extra)) {
                var next=new List<Env>();
                foreach(var env in paths) {
                    if(g.Loop) {
                        if(st.Scope.TakeWhile(p=>p!=g).Any(p=>!p.Loop)) env.Trace+=" outer-guard";
                        bool carried=(Sending(call) || call.Target!=null) &&
                            call.Args.Any(a=>Flat(a).Any(t=>Id(t.S) && Carried(st,t.S,g)));
                        try {
                            if(!carried) next.AddRange(Loop(g,st,env));
                            else {
                                int iterations=Loop(g,st,env).Take(2).Count();
                                if(iterations==1) env.SingleIteration.Add(g);
                                if(iterations>1) env.Conditional();
                                if(iterations>0) next.Add(env);
                            }
                        }
                        catch(Unproven ex) {
                            if(ex.Message=="PARAMETER_REQUIRED" && st.Fn!=null && st.Fn.Callers.Count>0 ||
                                !Regex.IsMatch(ex.Message,"^(PARAMETER_REQUIRED|PARAMETER_OPEN|EXTERNAL_INPUT|NON_CONSTANT_BASE|TABLE_UNKNOWN)$") ||
                                !carried && !FreshFrame(call,g)) throw;
                            var x=g.Test;
                            bool each=vb?x.At(0)=="each":g.Header.Code.At(0)=="foreach";
                            string name=x.At(vb?(each?1:0):x.Pos(each?"in":"=")-1);
                            env[name]=null;
                            env.Varying.Add(name);
                            env.Conditional();
                            next.Add(env);
                        }
                    }
                    else if(MatchGuard(g,st,env)) next.Add(env);
                    Check(next.Count<=256,"EXPANSION_LIMIT");
                }
                paths=next;
            }
            return paths;
        }
        IEnumerable<Env> BindCall(CallSite c,CallSite caller,Env parent,bool command) {
            var f=c.Site.Fn;
            var bound=new Env {Trace=parent.Trace+" via-parameter caller="+caller.Site.File+":"+caller.Line};
            List<string> frames=null; string parameter=null;
            for(int j=0;j<f.Args.Count;j++) {
                object val=null; string name=f.Args[j];
                // Omitted optional parameters have no caller expression.
                if(j>=caller.Args.Count) { bound[name]=null; continue; }
                if(!f.Ref.Contains(j) && !ByRef(c.Site,name) && !f.Body.Any(s=>Changed(s,name))) {
                    try { val=Eval(caller.Args[j],caller.Site,parent); }
                    catch(Unproven ex) {
                        if(ex.Message=="PARAMETER_REQUIRED" && caller.Site.Fn!=null && caller.Site.Fn.Callers.Count>0) throw;
                        if(command && (Sending(c)?UsesParameter(c.Site,c.Args[0],0,name):
                            c.Args.Any(a=>UsesParameter(c.Site,a,0,name)))) {
                            frames=Frames(caller.Args[j],caller.Site,parent);
                            parameter=name;
                        }
                    }
                }
                bound[name]=val;
                if(Varies(caller.Args[j],caller.Site,parent)) bound.Varying.Add(name);
            }
            if(frames==null) {
                foreach(var env in Paths(c,bound)) yield return env;
            } else {
                if(frames.Count>1) bound.Conditional();
                foreach(var frame in frames) {
                    var variant=new Env(bound);
                    variant[parameter]=frame==Hole?null:frame;
                    foreach(var env in Paths(c,variant)) yield return env;
                }
            }
        }
        List<Env> Advance(CallSite target,CallSite caller,List<Env> paths,bool command,Action<string> fail) {
            var next=new List<Env>();
            foreach(var parent in paths) {
                try {
                    foreach(var env in BindCall(target,caller,parent,command)) {
                        next.Add(env);
                        Check(next.Count<=256,"EXPANSION_LIMIT");
                    }
                } catch(Unproven ex) {
                    if(ex.Message=="EXPANSION_LIMIT") throw;
                    fail(ex.Message);
                }
            }
            return next;
        }
        // Evaluate the outer caller once. Each trip through a changing cycle
        // may reach the sink, but none of those values proves completeness.
        void Follow(CallSite sink,CallSite[] chain,Cycle cycle,Env initial,Action<Env> use,Action<string> fail) {
            int start=cycle==null?0:cycle.Start, end=cycle==null?0:cycle.End;
            var paths=new List<Env>{initial};
            bool command=Sending(sink);
            for(int i=chain.Length-1;i>end;i--)
                paths=Advance(chain[i-1],chain[i],paths,command,fail);
            var caller=chain[end];
            int budget=256;
            while(paths.Count>0) {
                var exits=paths;
                for(int i=start;i>=0;i--)
                    exits=Advance(i==0?sink:chain[i-1],i==start?caller:chain[i],exits,command,fail);
                foreach(var env in exits) {
                    try { use(env); }
                    catch(Unproven ex) { fail(ex.Message); }
                }
                if(cycle==null || (budget-=paths.Count)<=0) break;
                for(int i=end;i>start;i--)
                    paths=Advance(chain[i-1],i==end?caller:chain[i],paths,command,fail);
                caller=chain[start];
                // An unknown continuation guard cannot justify further guesses.
                if(paths.Any(e=>e.Trace.Contains(" conditional"))) break;
            }
        }
        void Visit(CallSite c,Action<Env> use,Action<string> fail,int depth,CallSite source=null,CallSite[] chain=null,Cycle cycle=null) {
            if(chain!=null) {
                Visit(chain.Last(),initial=>Follow(c,chain,cycle,initial,use,fail),fail,0);
                return;
            }
            Check(depth<8,"PARAMETER_OPEN");
            var f=c.Site.Fn;
            // Even a parameterless wrapper can inherit an execution guard.
            bool guarded=f!=null && f.Callers.Count==1 && f.Callers[0].Site.Fn!=f &&
                (f.Callers[0].Site.Scope.Any(g=>!g.Loop) || f.Callers[0].Extra.Length!=0);
            if(source==null && !guarded) {
                try {
                    foreach(var env in Paths(c,new Env())) use(env);
                    return;
                } catch(Unproven ex) { if(ex.Message!="PARAMETER_REQUIRED") throw; }
            }
            Check(f!=null && f.Callers.Count!=0,"PARAMETER_OPEN");
            foreach(var caller in source==null?f.Callers:new List<CallSite>{source}) {
                try {
                    Visit(caller,delegate(Env parent) {
                        foreach(var env in BindCall(c,caller,parent,false)) use(env);
                    },fail,depth+1);
                } catch(Unproven ex) { fail(ex.Message); }
            }
        }
        bool Legacy(CallSite c,bool qualified) {
            if(!vb || c.Shadow || !Known(c) && !qualified) return false;
            if(VbMethod.IsMatch(c.Site.Original.Code)) return false;
            // Keep the V4 constructor/holder/ByRef proof for indexed VB tables.
            var st=c.Site; var fn=st.Fn;
            bool indexed=c.Args.Any(a=>Regex.IsMatch(a.Text,@"\(\w+\)\.\w+$"));
            if(indexed && defs.Any(d=>c.Args.Any(a=>a.Pos(d.Name)>=0) &&
                (d.Expr.Pos("from")>=0 || Flat(d.Expr).Any(t=>t.S=="with")))) return false;
            if(!indexed && (fn!=null && fn.EventHandler || c.Extra.Length!=0 || st.Scope.Any(g=>!g.Loop || g.Test.At(0)=="each") ||
                c.Args.Any(a=>a.Text.Contains("$\"") || CommandHead.IsMatch(a.Text.Trim('"')) || a.Pos("&")>=0) ||
                fn!=null && fn.Body.Any(b=>b.Code.Any(t=>t.Raw.StartsWith("$\"") || t.S=="from" || t.S=="&")) ||
                defs.Any(d=>d.Site.Owner==st.Owner && d.Site.Code.Pos("readonly")>=0 && d.Expr.Pos("{")<0) ||
                fn!=null && fn.Callers.Any(k=>k.Site.Scope.Length>0 || k.Extra.Length>0 || k.Args.Any(a=>a.Text.Contains("$\""))) ||
                !qualified && c.Args.Count==1 && fn!=null && fn.Args.Any(p=>c.Args.Any(a=>a.Pos(p)>=0)))) return false;
            if(!qualified && (TextApi.IsMatch(c.Name) || c.Args.Any(a=>a.Count==1 && KnownKind.IsMatch(a.Text.Trim('"'))))) return false;
            if(c.Args.Any(a=>a.Count==1 && defs.Any(d=>d.Name==a.At(0) && d.Expr.Any(t=>t.S=="&" ||
                t.Raw.StartsWith("$\"") || !qualified && c.Args.Count>=2 && t.S=="#literal" &&
                HexArea(t.Raw.Trim('"').ToUpperInvariant()))))) return false;
            string mode=!Known(c)?"registered":c.Name.StartsWith("read")?"read":"write";
            int first=side.Uses.Count;
            bool recognized=legacy.Resolve(st.Original,c.Line,c.Args.Select(a=>a.Text).ToList(),mode,c.Raw,side,qualified);
            // V4 already proved the indexed table and its row filters. Preserve
            // that proof and annotate only execution guards outside the scan.
            if(indexed && recognized) {
                var env=new Env();
                foreach(var guard in st.Scope.TakeWhile(g=>!g.Loop)) {
                    try { if(!MatchGuard(guard,st,env)) break; }
                    catch(Unproven) { env.Conditional(); }
                    catch(OverflowException) { env.Conditional(); }
                }
                if(env.Trace.Contains(" conditional") || fn!=null && fn.EventHandler)
                    for(int i=first;i<side.Uses.Count;i++) side.Uses[i].Token+=" conditional";
            }
            return recognized;
        }
        bool UsesParameter(Site use,Seq expr,int depth=0,string only=null,HashSet<Site> visited=null) {
            var fn=use.Fn;
            if(depth>12 || fn.Args.Count==0) return false;
            if(visited==null) visited=new HashSet<Site>();
            foreach(var t in Flat(expr)) {
                if(t.S=="#literal" && Interpolated(t.Raw)) {
                    foreach(Match hole in Regex.Matches(t.Raw,@"(?<!\{)\{([^{}]+)\}")) {
                        Seq part;
                        try { part=Lex(hole.Groups[1].Value.Split(':')[0],t.Line); }
                        catch(Unproven) { continue; }
                        if(UsesParameter(use,part,depth+1,only,visited)) return true;
                    }
                }
                if(!Id(t.S)) continue;
                if(fn.Args.Contains(t.S) && (only==null || only==t.S)) return true;
                if(!defs.Any(d=>d.Site.Fn==fn && d.Name==t.S)) continue;
                // Follow the copy that reaches this use, not an initializer
                // overwritten before it, nor a write in the caller's scope.
                for(int i=fn.Body.IndexOf(use)-1;i>=0;i--) {
                    var s=fn.Body[i]; var x=s.Code;
                    int op=s.Declared==t.S?x.Pos("="):x.At(0)==t.S?1:-1;
                    if(op<0 || (x.At(op)!="=" && x.At(op)!="+=" && x.At(op)!="&=")) continue;
                    if(visited.Add(s) && UsesParameter(s,x.Part(op+1),depth+1,only,visited)) return true;
                    if(x.At(op)=="=" && s.Scope.SequenceEqual(use.Scope.Take(s.Scope.Length))) break;
                }
            }
            return false;
        }
        bool CommandValue(Site use,Seq expr,HashSet<Def> visited) {
            if(expr.Count==0) return false;
            var choice=FrameChoice(expr);
            if(choice!=null) return CommandValue(use,choice[1],visited) || CommandValue(use,choice[2],visited);
            if(expr.At(0)=="#literal") return CommandHead.IsMatch(expr[0].Raw.TrimStart('@','$','"',' '));
            if(expr.At(0)=="(") return CommandValue(use,expr[0].Body,visited);
            if(!Id(expr.At(0)) || expr.Count!=1 || visited.Count>=36) return false;
            var d=Receiver(use,expr.At(0));
            if(d==null || !visited.Add(d)) return false;
            if(d.Site.Fn==null) return CommandValue(d.Site,d.Expr,visited);
            foreach(var s in use.Fn.Body.TakeWhile(s=>s!=use).Reverse()) {
                if(!LocalWrite(s,d.Name)) continue;
                int eq=s.Code.Pos("=");
                if(eq<0) continue;
                if(CommandValue(s,s.Code.Part(eq+1),visited)) return true;
                if(s.Scope.SequenceEqual(use.Scope.Take(s.Scope.Length))) break;
            }
            return false;
        }
        // Propagate command evidence through parameters, without assuming that
        // every method taking an arbitrary string is a transport.
        void MarkCommands() {
            var pending=new Queue<CallSite>();
            var slots=new HashSet<Tuple<Method,int>>();
            foreach(var c in calls) {
                if(c.Args.Count==0 || TextOperation.IsMatch(c.Name) && c.Target==null) continue;
                for(int i=0;i<(c.Target==null?1:c.Args.Count);i++) {
                    if(!CommandValue(c.Site,c.Args[i],new HashSet<Def>())) continue;
                    if(c.Target==null) c.CommandInput=true;
                    else if(slots.Add(Tuple.Create(c.Target,i))) pending.Enqueue(c);
                }
            }
            while(pending.Count>0) {
                var fn=pending.Dequeue().Target;
                foreach(var c in calls.Where(k=>k.Site.Fn==fn && k.Args.Count!=0)) {
                    if(c.Target==null && (TextOperation.IsMatch(c.Name) || Known(c))) continue;
                    for(int i=0;i<(c.Target==null?1:c.Args.Count);i++) {
                        if(!Enumerable.Range(0,fn.Args.Count).Any(j=>slots.Contains(Tuple.Create(fn,j)) &&
                            UsesParameter(c.Site,c.Args[i],0,fn.Args[j]))) continue;
                        if(c.Target==null) c.CommandInput=true;
                        else if(slots.Add(Tuple.Create(c.Target,i))) pending.Enqueue(c);
                    }
                }
            }
        }
        bool Sending(CallSite c) {
            return !c.Shadow && c.Args.Count>0 && (c.CommandInput || Transport.IsMatch(c.Name) ||
                Regex.IsMatch(c.Name,"^Write(Data|Line)?(Async)?$",RegexOptions.IgnoreCase));
        }
        bool WriterArgument(CallSite c) {
            string type;
            return c.Site.Fn!=null && c.Site.Fn.ParameterTypes.TryGetValue(c.Receiver,out type) &&
                Regex.IsMatch(type,"^(TextWriter|StreamWriter|Stream)$",RegexOptions.IgnoreCase);
        }
        bool Forwarding(CallSite c) {
            var f=c.Site.Fn;
            if(f==null || f.Callers.Count==0 || c.Shadow) return false;
            if(Sending(c)) return UsesParameter(c.Site,c.Args[0]) || WriterArgument(c);
            if(!Known(c) || c.Args.Count<2 || !UsesParameter(c.Site,c.Args[1])) return false;
            var kind=c.Args[0];
            return UsesParameter(c.Site,kind) || kind.At(kind.Count-2)=="." && KnownKind.IsMatch(kind.At(kind.Count-1));
        }
        // Follow only the slots that contribute to the command or address.
        // The active path, not a global visited set, detects recursive calls.
        IEnumerable<CallSite[]> CallerChains(CallSite sink) {
            var pending=new Stack<Tuple<CallSite[],int[]>>();
            pending.Push(Tuple.Create(new CallSite[0],Sending(sink)?new[]{0}:new[]{0,1}));
            while(pending.Count>0) {
                var item=pending.Pop();
                var path=item.Item1;
                var call=path.Length==0?sink:path.Last();
                var fn=call.Site.Fn;
                bool extended=false;
                if(fn!=null && fn.Callers.Count!=0) {
                    bool receiver=call==sink && WriterArgument(call);
                    var used=Enumerable.Range(0,fn.Args.Count).Where(i=>receiver && fn.Args[i]==call.Receiver ||
                        item.Item2.Any(j=>j<call.Args.Count &&
                        UsesParameter(call.Site,call.Args[j],0,fn.Args[i]))).ToArray();
                    if(used.Length!=0 || call.Target==fn) {
                        for(int i=fn.Callers.Count-1;i>=0;i--) {
                            var parent=fn.Callers[i];
                            if(path.Contains(parent)) continue;
                            // A retry with a new argument is itself evidence.
                            // An unchanged pass through the same slots adds no value.
                            if(parent.Site.Fn==fn && parent.Args.Count==fn.Args.Count &&
                                parent.Args.Select((a,j)=>a.Count==1 && a.At(0)==fn.Args[j]).All(x=>x)) continue;
                            pending.Push(Tuple.Create(path.Concat(new[]{parent}).ToArray(),used));
                            extended=true;
                        }
                    }
                }
                if(!extended) yield return path;
            }
        }
        sealed class Cycle {
            public int Start,End;
            public CallSite[] Direct;
        }
        Cycle ChangingCycle(CallSite sink,CallSite[] chain) {
            var seen=new Dictionary<Method,int>();
            int start=-1,end=0;
            for(;end<chain.Length;end++) {
                if(seen.TryGetValue(chain[end].Target,out start)) break;
                seen.Add(chain[end].Target,end);
            }
            if(end==chain.Length) return null;
            // Propagate only address-bearing argument positions. Constants
            // such as a fixed retry address stop the dependency.
            var slots=Sending(sink)?new[]{0}:new[]{0,1};
            for(int i=0;i<end;i++) {
                var inner=i==0?sink:chain[i-1];
                var fn=chain[i].Target;
                slots=Enumerable.Range(0,fn.Args.Count).Where(j=>slots.Any(s=>s<inner.Args.Count &&
                    UsesParameter(inner.Site,inner.Args[s],0,fn.Args[j]))).ToArray();
                var edge=chain[i];
                if(i>=start && slots.Any(j=>j<edge.Args.Count && UsesParameter(edge.Site,edge.Args[j]) &&
                    (edge.Args[j].Count!=1 || !edge.Site.Fn.Args.Contains(edge.Args[j].At(0)) ||
                     edge.Site.Fn==fn && edge.Args[j].At(0)!=fn.Args[j]))) {
                    return new Cycle {Start=start,End=end,Direct=chain.Take(start).Concat(chain.Skip(end)).ToArray()};
                }
            }
            return null;
        }
        // A field value is evidence only along one call edge on the same
        // instance. Never put a caller's value into the shared definition.
        sealed class FieldPath {
            public CallSite Transfer;
            public Site[] Stores;
            public bool Conditional;
        }
        Def InstanceField(Site st,Seq x) {
            bool qualified=x.Count==3 && Local(x.At(0)) && x.At(1)==".";
            if(!qualified && x.Count!=1) return null;
            string name=x.Last().S;
            if(!Id(name)) return null;
            if(!qualified && (st.Fn.Args.Contains(name) || st.Fn.Body.Any(s=>s.Declared==name))) return null;
            var d=Lookup(st,Key(x.Text));
            return d!=null && d.Site.Fn==null && !d.Frozen?d:null;
        }
        bool WritesField(Site st,Def field) {
            if(st.Fn==null || st.Owner!=field.Site.Owner || st.Code.Pos(field.Name)<0) return false;
            int op=st.Code.At(1)=="."?3:1;
            return Regex.IsMatch(st.Code.At(op),@"^([+\-*/%&|^]?=|\+\+|--)$") &&
                InstanceField(st,st.Code.Part(0,op))==field;
        }
        IEnumerable<FieldPath> FieldPaths(CallSite sink) {
            var fn=sink.Site.Fn;
            if(fn==null || fn.Callers.Count==0 || sink.Args.Count<2 || !Known(sink) ||
                !Regex.IsMatch(sink.Name,"^(Read|Write)Device$",RegexOptions.IgnoreCase)) yield break;
            var fields=sink.Args.Take(2).Select(a=>InstanceField(sink.Site,a)).ToArray();
            if(fields.Contains(null) || fields[0]==fields[1]) yield break;
            foreach(var transfer in fn.Callers) {
                var outer=transfer.Site.Fn;
                if(outer==null || outer.Owner!=fn.Owner || !Local(transfer.Receiver)) continue;
                var before=outer.Body.TakeWhile(s=>s!=transfer.Site).ToList();
                var stores=fields.Select(d=>before.LastOrDefault(s=>WritesField(s,d))).ToArray();
                if(!stores.Any(s=>s!=null && UsesParameter(s,s.Code.Part(s.Code.At(1)=="."?4:2)))) continue;
                // Preserve the caller even if the two stores are incomplete,
                // conditional, or interrupted by a call that could change them.
                var route=new FieldPath {Transfer=transfer};
                if(before.Count>=2 && stores.All(s=>s!=null && s.Scope.Length==0 &&
                    before.IndexOf(s)>=before.Count-2 && s.Code.At(s.Code.Count-2)=="=" &&
                    outer.Args.Contains(s.Code.Last().S)) &&
                    transfer.Site.Scope.Length==0 && transfer.Extra.Length==0 &&
                    sink.Site.Scope.Length==0 && sink.Extra.Length==0 &&
                    !calls.Any(k=>k!=transfer && k.Site==transfer.Site) &&
                    !fn.Body.TakeWhile(s=>s!=sink.Site).Any(s=>fields.Any(d=>WritesField(s,d)) || calls.Any(k=>k.Site==s))) {
                    route.Stores=stores;
                    route.Conditional=sites.Any(s=>s.Fn!=outer && fields.Any(d=>WritesField(s,d)));
                }
                yield return route;
            }
        }
        Env FieldValues(CallSite sink,FieldPath route,Env outer) {
            Check(route.Stores!=null,"FIELD_FLOW_UNKNOWN");
            var inner=new Env {Trace=outer.Trace+" via-field"};
            if(route.Conditional) inner.Conditional();
            for(int i=0;i<2;i++) {
                var s=route.Stores[i];
                var value=Eval(s.Code.Part(s.Code.Pos("=")+1),s,outer);
                Check(i==0?value is Kind:TextValue(value)!=null || value is int,"FIELD_VALUE_UNKNOWN");
                inner[Key(sink.Args[i].Text)]=value;
            }
            return inner;
        }
        bool Process(CallSite c,CallSite source=null,FieldPath route=null,CallSite[] chain=null,Cycle cycle=null) {
            bool qualified=c.Args.Any(a=>DeviceArg(a.Text));
            if(!qualified && (OutputCall(c,chain) ||
                Regex.IsMatch(c.Name,@"^(ToString|CInt|CStr|ToInt32|GetBytes|nameof|GetType|Parse|Format|Concat|Trim(Start|End)?|LTrim|RTrim)$",RegexOptions.IgnoreCase))) return false;
            if(c.Target!=null && OutputBody(c.Target)) return false;
            if(c.Target!=null && calls.Any(inner=>inner.Site.Fn==c.Target &&
                (Known(inner) || inner.Target!=null || Sending(inner)) &&
                inner.Args.Any(a=>UsesParameter(inner.Site,a)))) return false;
            if(qualified && c.Args.Any(a=>NamedArgument.IsMatch(a.Text))) {
                side.UnknownCall("UNSUPPORTED_ARGUMENTS",c.Site.File,c.Line,"registered",""); return true;
            }
            if(source==null && !Sending(c) && Legacy(c,qualified)) return true;
            if(!Known(c) && c.Args.Count==0) return false;
            var hits=new List<Hit>(); var failures=new List<string>();
            bool relevant=source!=null || Relevant(c);
            var anchor=chain==null?source??c:cycle!=null?chain.Last():chain.FirstOrDefault(k=>k.Target==k.Site.Fn)??chain.Last();
            Action<Hit,Env> record=(hit,env)=>{
                if(cycle!=null) {
                    if(hits.Any(h=>h.Address==hit.Address && h.Mode==hit.Mode)) return;
                    hit.Trace+=" recursive";
                    env.Conditional();
                }
                hit.Trace+=env.Trace; hits.Add(hit);
                Check(hits.Count<=256,"EXPANSION_LIMIT");
            };
            try {
                Visit(route==null?c:route.Transfer,delegate(Env env) {
                    if(route!=null) env=FieldValues(c,route,env);
                    Hit hit;
                    try { hit=Resolve(c,env); }
                    catch(Unproven ex) {
                        if(!Sending(c) || ex.Message=="EXPRESSION_LIMIT" ||
                            ex.Message=="PARAMETER_REQUIRED" && c.Site.Fn.Callers.Count>0) throw;
                        var frames=Frames(c.Args[0],c.Site,env);
                        if(frames.Count>1) env.Conditional();
                        foreach(var frame in frames) {
                            try { hit=Command(frame); }
                            catch(Unproven invalid) { failures.Add(invalid.Message); continue; }
                            if(hit!=null) record(hit,env);
                            else failures.Add(ex.Message);
                        }
                        return;
                    }
                    if(hit!=null) record(hit,env);
                    else if(source!=null) failures.Add("COMMAND_FORMAT");
                },reason=>failures.Add(reason),0,source,chain,cycle);
            } catch(Unproven ex) { hits.Clear(); failures.Clear(); failures.Add(ex.Message); }
              catch(OverflowException) { hits.Clear(); failures.Clear(); failures.Add("OVERFLOW"); }
            if(cycle!=null) {
                failures.Clear();
                failures.Add("PARAMETER_OPEN");
            }
            if(!relevant && hits.Count==0 && !c.Args.Any(a=>a.Any(t=>t.S=="#literal" && Device.IsMatch(t.Raw.Trim('"'))))) return false;
            // Known output and parameter forwarding have already been handled.
            // A name alone cannot establish what happens to a valid frame.
            if(hits.Any(h=>h.IsCommand) && PossibleOutput.IsMatch(Words(c.Raw))) {
                side.UnknownOutput(hits.Where(h=>h.IsCommand).Select(h=>h.Address),anchor.Site.File,anchor.Line);
                hits.RemoveAll(h=>h.IsCommand);
                if(hits.Count==0) return true;
            }
            foreach(var h in hits) side.Add(h.Address,h.Mode,anchor.Site.File,anchor.Line,c.Raw+h.Trace,h.Positioned);
            if(hits.Count>0 && failures.Count>0) side.Partial++;
            for(int j=0;j<failures.Count;j++) side.UnknownCall(failures[j],anchor.Site.File,anchor.Line,"","",j==0);
            return hits.Count+failures.Count>0;
        }
        public void Scan(List<VbInput> files) {
            var skipped=new HashSet<string>(); var parsed=new HashSet<string>();
            foreach(var input in files) {
                file=input.Relative;
                try {
                    if(vb) VisualBasic(input);
                    else CSharp(Lex(input.Content.Replace("\r\n","\n").Replace('\r','\n'),1),"",null,new List<Guard>(),0);
                } catch(Unproven ex) { skipped.Add(file); side.Notice(ex.Message,file,0); }
                  catch(RegexMatchTimeoutException) { skipped.Add(file); side.Notice("PATTERN_LIMIT",file,0); }
            }
            Bind();
            MarkCommands();
            var handled=new HashSet<CallSite>();
            foreach(var sink in calls) {
                try {
                    var routes=FieldPaths(sink).ToList();
                    if(routes.Count==0) continue;
                    handled.Add(sink);
                    bool reportedOpen=false;
                    foreach(var transfer in sink.Site.Fn.Callers) {
                        handled.Add(transfer);
                        var route=routes.FirstOrDefault(r=>r.Transfer==transfer);
                        if(route==null) {
                            if(Process(sink,transfer)) { parsed.Add(transfer.Site.File); parsed.Add(sink.Site.File); }
                            continue;
                        }
                        var sources=transfer.Site.Fn.Callers;
                        // All uncalled setters share this single open sink.
                        if(sources.Count==0 && !reportedOpen) {
                            reportedOpen=true;
                            if(Process(sink)) parsed.Add(sink.Site.File);
                        }
                        foreach(var source in sources) {
                            handled.Add(source);
                            if(Process(sink,source,route)) {
                                parsed.Add(source.Site.File); parsed.Add(transfer.Site.File); parsed.Add(sink.Site.File);
                            }
                        }
                    }
                } catch(RegexMatchTimeoutException) { handled.Add(sink); side.UnknownCall("PATTERN_LIMIT",sink.Site.File,sink.Line,"",""); }
            }
            foreach(var call in calls) {
                if(handled.Contains(call)) continue;
                try {
                    if(Forwarding(call)) {
                        var paths=CallerChains(call).Take(MaxFindings+1).Select(p=>new {Steps=p,Loop=ChangingCycle(call,p)}).ToList();
                        if(paths.Count>MaxFindings) side.Limited=true;
                        var cycles=paths.Where(p=>p.Loop!=null).ToLookup(p=>p.Steps.Last(),p=>p.Loop);
                        foreach(var path in paths.Take(MaxFindings)) {
                            var chain=path.Steps;
                            // The cycle already reports its zero-trip path.
                            if(chain.Length!=0 && path.Loop==null && cycles[chain.Last()].Any(g=>g.Direct.SequenceEqual(chain))) continue;
                            if(side.Uses.Count>=MaxFindings || side.UnresolvedSites.Count>=MaxFindings) {
                                side.Limited=true; break;
                            }
                            if(chain.Length==0) {
                                side.UnknownCall("PARAMETER_OPEN",call.Site.File,call.Line,"","");
                                parsed.Add(call.Site.File);
                            } else if(Process(call,chain[0],null,chain,path.Loop)) {
                                parsed.Add(call.Site.File);
                                foreach(var step in chain) parsed.Add(step.Site.File);
                            }
                        }
                    } else if(Process(call)) parsed.Add(call.Site.File);
                }
                catch(RegexMatchTimeoutException) { side.UnknownCall("PATTERN_LIMIT",call.Site.File,call.Line,"",""); }
            }
            foreach(var input in files) {
                if(skipped.Contains(input.Relative)) side.Skipped++;
                else if(parsed.Contains(input.Relative)) side.Parsed++;
                else { side.Unsupported++; side.Notice("NO_KNOWN_APP_CALLS",input.Relative,0); }
            }
        }
    }
}
