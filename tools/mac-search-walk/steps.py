import sys,time,threading; sys.path.insert(0,sys.path[0]); from drv import *
SEQ={"none":[],"back":["back"],"place":["place"],"back,place":["back","place"],"back,home":["back","home"],"back,blur":["back","blur"],"back,blur,home":["back","blur","home"],"home":["home"],"back,title":["back","title"]}
out=[]
def go(av,n,seq):
    app,_,v=av.partition(":"); a=App(app,f"st-{app}{v}-{n.replace(',','_')}",env=("PROBE_VARIANT="+v,)); r=[]
    try:
        a.wait("STATE tab",20); time.sleep(2.5); w=a.main()
        for k in range(4):
            a.cmd(f"click {w} 130 699"); time.sleep(.9); r.append("ok" if a.state("editing")=="true" and a.state("popups")!="[]" else "DEAD")
            if r[-1]=="DEAD": a.cmd("blur"); time.sleep(.3); continue
            a.cmd("type lost"); time.sleep(.7); r[-1]+="" if a.state("text")=="lost" else "(text "+a.state("text")+")"
            a.cmd(f"key 36 CR {w}"); time.sleep(.8)
            for s in seq: a.cmd(s); time.sleep(.6)
            if a.state("editing")=="true": r[-1]+="+REOPEN"
        out.append((av,n," ".join(r)))
    except Exception as e: out.append((av,n,repr(e)))
    finally: a.quit()
names=sys.argv[2].split(";") if len(sys.argv)>2 else list(SEQ)
jobs=[(av,n) for av in sys.argv[1].split(",") for n in names]
for i in range(0,len(jobs),7):
    T=[threading.Thread(target=go,args=(av,n,SEQ[n])) for av,n in jobs[i:i+7]]
    for t in T: t.start(); time.sleep(.4)
    [t.join() for t in T]
for o in sorted(out): print("%-8s %-16s %s"%o)
