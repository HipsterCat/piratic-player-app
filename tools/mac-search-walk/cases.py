import sys,time,threading; sys.path.insert(0,sys.path[0]); from drv import *
app=sys.argv[1]; only=set(sys.argv[2].split(",")) if len(sys.argv)>2 else None
CASES="hover click_title click_person hover_ret arrows_ret click_all hover_all_ret arrow_all_ret ret_plain ret_closed rest_ret empty_person empty_title recent keypad hover_leave_ret arrows_back_ret hover_type_ret".split()
if only: CASES=[c for c in CASES if c in only]
def short(r):
    m=re.findall(r'(details|person)\(.*?(?:title|name): \\?"([^"\\]*)',r or "")
    return " + ".join(x[1].split(" / ")[0] for x in m) or (r or "")[:20]
def run(ctx,cases,out):
    a=App(app,f"{app}-{ctx}-{cases[0]}")
    try:
        a.wait("STATE tab",15); time.sleep(2.5); w=a.main()
        for case in cases:
            a.cmd("blur"); a.cmd("home"); time.sleep(.3)
            if ctx=="title": a.cmd("title"); time.sleep(.6)
            if ctx=="search": a.cmd(f"click {w} 130 699"); time.sleep(.4); a.cmd("type abc"); time.sleep(.4); a.cmd(f"key 53 ESC {w}") if False else None; a.cmd(f"key 36 CR {w}"); time.sleep(.8)
            if case=="recent": a.cmd("recent lost")
            a.cmd(f"click {w} 130 699"); time.sleep(.45)
            empty=case.startswith("empty") or case=="recent"
            if empty and ctx=="search":
                for _ in range(3): a.cmd("key 51 BS %d"%w)
                time.sleep(.3)
            def rows():
                d=a.cmd("rows"); r=[l.split() for l in d.splitlines() if "ROWAT" in l]
                return r
            def mv(r): a.cmd(f"hover {r[2]} {r[4]} {r[5]}"); time.sleep(.25)
            def clk(r): a.cmd(f"hover {r[2]} {r[4]} {r[5]}"); time.sleep(.1); a.cmd(f"down {r[2]} {r[4]} {r[5]}",False); a.cmd(f"up {r[2]} {r[4]} {r[5]}")
            ret=lambda code=36: a.cmd(f"key {code} CR {w}")
            down=lambda: (a.cmd(f"key 125 DOWN {w}"),time.sleep(.15))
            up=lambda: (a.cmd(f"key 126 UP {w}"),time.sleep(.15))
            if case=="rest_ret":
                r=rows()
                if len(r)>2: mv(r[2])
            q0=a.state("query"); start=(a.state("tab"),short(a.state("routes"))); p=a.pos()
            if not empty: a.cmd("type lost"); time.sleep(.9)
            r=rows()
            for _ in range(12):
                if empty or len(r)>=8: break
                time.sleep(.3); r=rows()
            n=len(r); page0=(a.state('tab'),short(a.state('routes')))
            if not empty and n<8: out.append((ctx,case,f"NO ROWS {n}")); continue
            before=a.state("popupRow")
            if case=="hover": mv(r[2]); mv(r[3]); time.sleep(1.5)
            elif case=="click_title": clk(r[3])
            elif case=="click_person": clk(r[6])
            elif case=="hover_ret": mv(r[3]); ret()
            elif case=="arrows_ret": down(); down(); ret()
            elif case=="click_all": clk(r[0])
            elif case=="hover_all_ret": mv(r[0]); ret()
            elif case=="arrow_all_ret": down(); ret()
            elif case=="ret_plain": ret()
            elif case=="keypad": ret(76)
            elif case=="ret_closed": a.cmd(f"key 53 ESC {w}"); time.sleep(.3); ret()
            elif case=="rest_ret": ret()
            elif case=="hover_leave_ret": mv(r[3]); a.cmd(f"hover {r[3][2]} -60 -60"); time.sleep(.25); ret()
            elif case=="arrows_back_ret": down(); up(); ret()
            elif case=="hover_type_ret": mv(r[3]); a.cmd("type s"); time.sleep(.6); ret()
            elif case=="empty_person": clk(r[n-6])
            elif case=="empty_title": clk(r[n-3])
            elif case=="recent": clk(r[1])
            sel=a.state("popupRow"); time.sleep(2.6)
            t=a.text(p); popped="PATH EMPTIED" in t; ev=re.findall(r"(?:^|\n)[\d.]+ (ROW [a-z ]+|onSubmit|CALL (?:submitToolbarSearch|enterSearch|openFromSearchField)|MONITOR key (?:36|76)|STATE (?:tab|popupRow)=\S+)",t)
            fin=(a.state("tab"),short(a.state("routes")),a.state("query"),a.state("popups")!="[]")
            a.cmd("back"); time.sleep(.5)
            out.append((ctx,case,("POPPED " if popped else "")+f"from {start[0]} {start[1]} rows={n} q0={q0!r} | {' > '.join(e.strip().replace('CALL ','').replace('STATE ','').replace('MONITOR ','') for e in ev)} || tab={fin[0]} route={fin[1]} query={fin[2]!r} open={fin[3]} || before pick {page0[0]} {page0[1]}; back: {a.state('tab')} {short(a.state('routes'))} q={a.state('query')!r}"))
        if "ACTIVATED" in a.text(): out.append((ctx,"-","!!! ACTIVATED"))
    except Exception as e: out.append((ctx,"-",repr(e)))
    finally: a.quit()
out=[]; T=[]
for ctx in ["home","search","title"]:
    for half in (CASES[::2],CASES[1::2]):
        if half: T.append(threading.Thread(target=run,args=(ctx,half,out))); T[-1].start(); time.sleep(.6)
[t.join() for t in T]
for c in ["home","search","title"]:
    print("==",c)
    for k in CASES+["-"]:
        for o in out:
            if o[0]==c and o[1]==k: print(f"{k:16}",o[2])
