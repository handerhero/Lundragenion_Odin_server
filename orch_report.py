# Использование: ROOT=путь/к/репозиторию python3 orch_report.py [src src/world ...]
# Разбирает процедуры в Orchestration.odin каждого пакета: ветвления, вызовы по пакетам, куда по зависимостям они должны уйти.
import os,re,sys,collections
root=os.path.abspath(os.environ.get('ROOT','.'))
BR=re.compile(r'\b(if|for|while|switch|case|when|else|orelse)\b|&&|\|\|')
IMP=re.compile(r'^\s*(?:foreign\s+)?import\s+(?:([A-Za-z_0-9]+)\s+)?"([^"]+)"',re.M)
PROC=re.compile(r'^([A-Za-z_0-9]+)\s*::\s*(?:#force_inline\s+|#force_no_inline\s+)?proc\b[^\n{]*(?:\{|$)',re.M)
def strip(t):
    t=re.sub(r'/\*.*?\*/','',t,flags=re.S)
    return re.sub(r'//[^\n]*','',t)
def pkgs():
    d={}
    for dp,_,fs in os.walk(root):
        if '.git' in dp: continue
        if any(f.endswith('.odin') for f in fs): d[os.path.normpath(dp)]=[f for f in fs if f.endswith('.odin')]
    return d
PK=pkgs()
def resolve(imp,fdir):
    if ':' in imp: return None
    for b in (fdir,root,root+'/src'):
        t=os.path.normpath(os.path.join(b,imp))
        if t in PK and t!=fdir: return t
def rel(p): 
    r=os.path.relpath(p,root); return '' if r=='.' else r
def lca(rs):
    ls=[r.split('/') if r else [] for r in rs]; a=ls[0]; n=len(a)
    for b in ls[1:]:
        m=0
        for x,y in zip(a[:n],b):
            if x!=y:break
            m+=1
        n=m
    return '/'.join(a[:n])
def procs(text):
    t=strip(text); out=[]
    for m in PROC.finditer(t):
        i=t.find('{',m.start())
        if i<0: continue
        # find body start: skip braces in signature? assume first '{' after proc header ends signature
        depth=0;j=i
        while j<len(t):
            if t[j]=='{':depth+=1
            elif t[j]=='}':
                depth-=1
                if depth==0:break
            j+=1
        out.append((m.group(1),t[i:j+1]))
    return out
def analyze(pdir):
    me=rel(pdir); res=[]
    # sibling-class proc names
    own={}
    for f in PK[pdir]:
        for n,_ in procs(open(os.path.join(pdir,f),errors='ignore').read()): own[n]=f
    f='Orchestration.odin'
    p=os.path.join(pdir,f)
    if not os.path.exists(p): return me,res
    raw=open(p,errors='ignore').read()
    alias={}
    for a,imp in IMP.findall(raw):
        d=resolve(imp,pdir)
        if d: alias[a or os.path.basename(imp)]=d
    for n,body in procs(raw):
        lines=[l for l in body.splitlines() if l.strip()]
        br=len(BR.findall(body)); cases=len(re.findall(r'\bcase\b',body)); sw=len(re.findall(r'\bswitch\b',body))
        calls=collections.Counter()
        for a,d in alias.items():
            c=len(re.findall(r'\b'+re.escape(a)+r'\.',body))
            if c: calls[rel(d)]+=c
        ownc=collections.Counter()
        for nm,fl in own.items():
            if fl!=f and re.search(r'\b'+re.escape(nm)+r'\s*\(',body): ownc[fl.replace('.odin','')]+=1
        res.append(dict(name=n,lines=len(lines),br=br,cases=cases,sw=sw,calls=calls,ownc=ownc))
    return me,res
def verdict(me,r):
    dens=r['br']/max(r['lines'],1)
    disp=r['sw']>0 and r['cases']>=max(3,0.6*r['br'])
    deps=list(r['calls'])
    L=None
    if deps:
        base=lca(deps)
        L=(len(base.split('/')) if base else 0)-(len(me.split('/')) if me else 0)
    tags=[]
    if disp: tags.append('диспетчер')
    if L is not None and L>0: tags.append(f'→ вниз в {lca(deps)}')
    if r['ownc'].get('Operations',0)==0 and r['br']>=6 and not disp and not deps: tags.append('логика без вызовов')
    return dens,L,tags
targets=sys.argv[1:] or ['src','src/world','src/registers','src/interacts']
for t in targets:
    pdir=os.path.normpath(os.path.join(root,t))
    me,res=analyze(pdir)
    tot=sum(r['lines'] for r in res); brs=sum(r['br'] for r in res)
    print(f"\n=== {me or '.'}  Orchestration: {len(res)} процедур, {tot} строк, ветвлений {brs}")
    print(f"{'процедура':34}{'стр':>5}{'ветв':>5}{'плотн':>6}  вызовы по пакетам | свои классы | пометки")
    for r in sorted(res,key=lambda r:-r['br'])[:14]:
        dens,L,tags=verdict(me,r)
        c=', '.join(f"{k.split('/')[-1]}:{v}" for k,v in r['calls'].most_common(4))
        o=', '.join(f"{k}:{v}" for k,v in r['ownc'].most_common(3))
        print(f"{r['name'][:34]:34}{r['lines']:>5}{r['br']:>5}{dens:>6.2f}  {c or '-'} | {o or '-'} | {'; '.join(tags)}")
    nd=[r for r in res if verdict(me,r)[2] and verdict(me,r)[2]!=['диспетчер']]
    print(f" кандидатов на вынос/разбор: {len(nd)}; диспетчеров: {sum(1 for r in res if 'диспетчер' in verdict(me,r)[2])}")
