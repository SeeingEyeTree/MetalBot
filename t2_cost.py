"""t2_cost.py -- unit_value.lua prices (user 2026-11-23 build-capacity model) for every Cortex T2 unit from ecosim/unitdefs.lua, + eco slowdown at an income. Notes: knowledge/bots/t2_cost_2026-11-25.md"""
import json,math
import re,json,sys
txt=open('ecosim/unitdefs.lua',encoding='utf8').read()
units={}
for line in txt.splitlines():
    if not line.startswith('{cloakCostMoving'): continue
    def g(k):
        m=re.search(r'[,{]'+k+r'=("?)([^,}"]*)\1[,}]',line); return m.group(2) if m else None
    n=g('name')
    tl=re.search(r'techlevel="(\d)"',line)
    units[n]=dict(m=float(g('metalCost')),e=float(g('energyCost')),bt=float(g('buildTime')),bp=float(g('buildSpeed') or 0),
      hp=float(g('health') or 0),tech=int(tl.group(1)) if tl else 0,fac=g('isFactory')=='true',bld=g('isBuilding')=='true',
      mob=g('canMove')=='true' and g('isImmobile')!='true',hn=g('translatedHumanName'),wp=line.count('weapons={}')==0)
# solve prices as unit_value.lua
MEX,WIND,NANO=2.37,25,200
base=[units['cormex'],units['corwin'],units['cornanotc']]
A=[[b['m']/MEX,b['e']/WIND,b['bt']/NANO] for b in base]
p=[1,1,1]
for _ in range(300):
    q=[sum(A[i][j]*p[j] for j in range(3)) for i in range(3)]
    lam=q[0]/p[0]; p=[x/q[0] for x in q]
pm,pe,pb=p[0]/MEX,p[1]/WIND,p[2]/NANO
EPM,BPM=pm/pe,pm/pb
print('lambda',lam,'E/M',EPM,'BT/M',BPM, 'prices mex/wind/nano',[round(x*base[i]['m'] ,1) for i,x in enumerate(p)])
def val(u): return u['m']+u['e']/EPM+u['bt']/BPM
json.dump(dict(units=units,EPM=EPM,BPM=BPM),open("ecosim/runs/_t2_units.json",'w'))
for n in ['cormex','corwin','cornanotc','corlab','corvp','corap','coralab','coravp','coraap','corgant','corck','corack','coracv','coraca','cormoho','corfus','corhalab']:
    if n in units:
        u=units[n]; print(n,u['m'],u['e'],u['bt'],'bp',u['bp'],'value',round(val(u)),'t2tech',u['tech'])

D=json.load(open("ecosim/runs/_t2_units.json")); U=D["units"]; EPM,BPM=D["EPM"],D["BPM"]
val=lambda u:u['m']+u['e']/EPM+u['bt']/BPM
MEX,WIND,NANO=2.37,25,200
b=[U['cormex'],U['corwin'],U['cornanotc']]
A=[[x['m']/MEX,x['e']/WIND,x['bt']/NANO] for x in b]
# left eigenvector: composition c with c A = lam c
c=[1,1,1]
for _ in range(500):
    q=[sum(c[i]*A[i][j] for i in range(3)) for j in range(3)]
    c=[x/q[0] for x in q]
bv=sum(c[i]*val(b[i]) for i in range(3))   # base value per mex
print('per mex: winds %.2f nanos %.2f, base value per mex %.0f, per metal/s income %.0f'%(c[1],c[2],bv,bv/MEX))
VB=lambda I: I/MEX*bv
LAM=74.65
def delay(v,I): return LAM*math.log(1+v/VB(I))   # s of growth lost if diverted at full reinvestment
def lin(v,I): return v/(VB(I)/LAM)               # s of base production
out=[]
for n,u in sorted(U.items()):
    if not n.startswith('cor') or u['tech']!=2 and n not in('coralab','coravp'): continue
    if u['bld'] and not u['fac']: 
        pass
    out.append((n,u))
rows=[]
for n,u in out:
    rows.append((n,u['hn'],u['m'],u['e'],u['bt'],val(u),u['m']+u['e']/70,val(u)/(u['m']+u['e']/70),u['bp'],u['mob'],u['fac'],u['bld'],u['wp']))
json.dump(rows,open("ecosim/runs/_t2_rows.json",'w'))
for r in sorted(rows,key=lambda r:r[5]):
    print('%-14s %-26s m%6.0f e%7.0f bt%7.0f  V%6.0f old%6.0f x%.1f bp%5.0f %s%s%s%s'%(r[0],(r[1] or '')[:26],r[2],r[3],r[4],r[5],r[6],r[7],r[8],'M' if r[9] else '-','F' if r[10] else '-','B' if r[11] else '-','W' if r[12] else '-'))
print()
for I in (100,200,300,500,1000):
    print('income',I,'base value',round(VB(I)),'; per 1000 value: lin %.1fs  growth-lag %.1fs'%(lin(1000,I),delay(1000,I)))
