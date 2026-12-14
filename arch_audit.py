#!/usr/bin/env python3
"""arch_audit.py <server_dir> — механическая проверка деклараций (B2 + программная).
Таблицы: T1 импорты (0.2), T2 слои (1.1/1.2/2.1/4.2), T3 корень: |S(f)|<=1 (5.2/5.5),
T4 плотность ветвлений D (5.3.4), T5 дубли тел процедур (причина: нет Core).
Ветка = каталог верхнего уровня; пакеты внутри ветки образуют DAG (разрешены).
Эвристика: regex, без разбора типов; аллокации ищутся по токенам, S(f) — по алиасам импортов."""
import re,os,sys,hashlib,collections
LAYERS=['Data','Memory','Operations','Orchestration']
def mask(src):
    out=list(src);i=0;n=len(src)
    def blank(a,b):
        for k in range(a,b):
            if out[k]!='\n': out[k]=' '
    while i<n:
        if src.startswith('//',i):
            j=src.find('\n',i);j=n if j<0 else j;blank(i,j);i=j;continue
        if src.startswith('/*',i):
            j=src.find('*/',i);j=n if j<0 else j+2;blank(i,j);i=j;continue
        c=src[i]
        if c in '"\'':
            j=i+1
            while j<n and src[j]!=c:
                if src[j]=='\\': j+=1
                j+=1
            blank(i+1,j);i=j+1;continue
        if c=='`':
            j=src.find('`',i+1);j=n if j<0 else j;blank(i+1,j);i=j+1;continue
        i+=1
    return ''.join(out)
def procs(text):
    m=mask(text);res=[]
    for mt in re.finditer(r'^([A-Za-z_]\w*)\s*::\s*(?:#force_inline\s+)?proc\s*(?:"(\w+)")?',m,re.M):
        k=mt.end();d=0
        while k<len(m):
            ch=m[k]
            if ch=='(':d+=1
            elif ch==')':d-=1
            elif ch=='{' and d==0:break
            k+=1
        e=k;d=0
        while e<len(m):
            if m[e]=='{':d+=1
            elif m[e]=='}':
                d-=1
                if d==0:break
            e+=1
        body=m[k:e+1]
        res.append(dict(name=mt.group(1),ctxless=mt.group(2)=='contextless',body=body,sig=m[mt.start():k],
                        nlines=len([l for l in body.split('\n') if l.strip()])))
    return res
def imports(text):
    return {(a or p.rstrip('/').split('/')[-1].split(':')[-1]):p for a,p in re.findall(r'^import\s+(?:(\w+)\s+)?"([^"]+)"',text,re.M)}
BR=re.compile(r'\b(if|for|switch|case|when|else)\b|&&|\|\|')
ALLOC=re.compile(r'(?<![\w.])(make|new|delete|free|append|inject_at|resize|reserve|shrink|free_all|delete_key)\s*\(|\bvirtual\.\w+|context\.(temp_)?allocator|\bfmt\.(aprintf|tprintf)\b|\bstrings\.(clone|concatenate)\b|\bslice\.clone\b|\bos\.read_entire_file\b|\bmem\.(alloc|free|make)\w*')
def load(root):
    P=collections.defaultdict(lambda:dict(procs={},dir=None,files=[]))
    for dp,_,fs in os.walk(root):
        for f in fs:
            if f[:-5] in LAYERS and f.endswith('.odin'):
                t=open(os.path.join(dp,f),encoding='utf-8').read()
                pkg=re.search(r'^package\s+(\w+)',t,re.M).group(1)
                rel=os.path.relpath(dp,root).replace('\\','/')
                imps=imports(t)
                P[rel]['dir']=rel;P[rel]['pkg']=pkg
                for p in procs(t):
                    p.update(layer=f[:-5],dir=rel,imps=imps,file=os.path.join(rel,f))
                    P[rel]['procs'].setdefault(p['name'],[]).append(p)
    return P
def resolve(dirrel,path):
    if path.startswith(('core:','base:','vendor:')): return None
    r=os.path.normpath(os.path.join(dirrel,path)).replace('\\','/')
    return r
def branch_of(d):
    if d=='.':return 'SPINE'
    if d in('contracts','core'):return d
    return d.split('/')[0]
def main(root):
    P=load(root);allp=[p for v in P.values() for l in v['procs'].values() for p in l]
    dirs=set(P)
    def target(d,path):
        r=resolve(d,path)
        if r is None:return None
        if r in dirs:return r
        # bundler-style relative paths: match by trailing path
        for k in dirs:
            if k!='.' and (r==k or r.endswith('/'+k) or path.rstrip('/').endswith(k)): return k
        return None
    # T1
    print('T1  Импорты, нарушающие 0.2 (откуда -> куда : слои-импортёры)')
    t1=collections.defaultdict(set)
    for d,v in P.items():
        for pr in [p for l in v['procs'].values() for p in l]:
            for a,pth in pr['imps'].items():
                t=target(d,pth)
                if not t or t==d:continue
                bf,bt=branch_of(d),branch_of(t)
                ok=(bf=='SPINE') or bt=='contracts' or (bf!='contracts' and bt=='core') or (bf==bt and bf not in('contracts','core')) 
                if bf=='contracts' or (bf=='core' and bt!='contracts'): ok=False
                if not ok:t1[(d,t)].add(pr['layer'])
    for (a,b),l in sorted(t1.items()):print(f'    {a:28} -> {b:28} [{",".join(sorted(x[0] for x in l))}]')
    print(f'    итого рёбер: {len(t1)}\n')
    # effects
    key=lambda p:(p['dir'],p['name'])
    eff={key(p):bool(ALLOC.search(p['body'])) for p in allp}
    def calls(p):
        out=set();pk=P[p['dir']]['procs']
        for n in set(re.findall(r'(?<![\w.])([A-Za-z_]\w*)\s*\(',p['body'])):
            if n in pk and n!=p['name']:out.add((p['dir'],n))
        for a,pth in p['imps'].items():
            t=target(p['dir'],pth)
            if t and t in P:
                for n in set(re.findall(r'\b'+re.escape(a)+r'\.([A-Za-z_]\w*)\s*\(',p['body'])):
                    if n in P[t]['procs']:out.add((t,n))
        return out
    for p in allp:p['calls']=calls(p)
    ch=True
    while ch:
        ch=False
        for p in allp:
            if not eff[key(p)] and any(eff.get(c) for c in p['calls']):eff[key(p)]=True;ch=True
    get=lambda k:(P[k[0]]['procs'].get(k[1]) or [None])[0]
    FORB={('Operations','Memory'),('Operations','Orchestration'),('Memory','Operations'),('Memory','Orchestration')}
    print('T2  Слои (пакет, процедура, строки, причина)')
    n2=0
    for p in sorted(allp,key=lambda p:(p['dir'],p['name'])):
        k=key(p);L=p['layer'];why=[]
        if L=='Data':why.append('Data содержит код (2.1)')
        if L=='Operations' and eff[k]:why.append('Operations аллоцирует транзитивно (1.1)')
        if L=='Operations' and not p['ctxless']:why.append('Operations без contextless (4.2)')
        if L=='Memory' and not eff[k]:why.append('Memory без аллокаций (1.1)')
        for c in p['calls']:
            t=get(c)
            if t and (L,t['layer']) in FORB:why.append(f"{L}->{t['layer']}: {c[0]}.{c[1]} (1.2)")
        for w in why:print(f"    {p['dir']:26} {p['name']:34} {p['nlines']:4}  {w}");n2+=1
    print(f'    итого: {n2}\n')
    # T3 / T4 root
    print('T3  Корень: процедуры с |S(f)|<=1 ветки (Подъём > 0, 5.2/5.5); Contracts и Core не считаются')
    amap={}
    for p in P['.']['procs'].values():
        for q in p:
            for a,pth in q['imps'].items():
                t=target('.',pth)
                if t and branch_of(t) not in('contracts','core','SPINE'):amap.setdefault(a,branch_of(t))
    n3=0
    for q in sorted([x for l in P['.']['procs'].values() for x in l],key=lambda x:-x['nlines']):
        S={amap[a] for a in amap if re.search(r'\b'+re.escape(a)+r'\.',q['sig']+q['body'])}
        if len(S)<=1 and q['layer']!='Data' and q['nlines']>=3:
            print(f"    {q['layer']:13} {q['name']:36} {q['nlines']:4}L -> {sorted(S)[0] if S else 'Core'}");n3+=1
    print(f'    итого: {n3}\n')
    print('T4  Плотность ветвлений D по пакету/слою (5.3.4)')
    for d in sorted(P):
        row=[]
        for L in ('Memory','Operations','Orchestration'):
            ps=[p for l in P[d]['procs'].values() for p in l if p['layer']==L]
            ln=sum(p['nlines'] for p in ps)
            if ln:row.append(f"{L[:4]} {sum(len(BR.findall(p['body'])) for p in ps)/ln:.3f}/{ln}L")
        print(f'    {d:28} '+'  '.join(row))
    print('\nT5  Дубли: идентичные тела (>=3 строк) в разных пакетах (причина — нет Core)')
    g=collections.defaultdict(list)
    for p in allp:
        if p['nlines']>=3:g[hashlib.md5(re.sub(r'\s+','',p['body']).encode()).hexdigest()].append(p)
    for l in g.values():
        if len({p['dir'] for p in l})>1:print(f"    {l[0]['name']:30} {l[0]['nlines']:3}L: "+', '.join(sorted({p['dir'] for p in l})))
if __name__=='__main__':main(sys.argv[1] if len(sys.argv)>1 else '.')
