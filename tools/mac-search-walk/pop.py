import sys,time; sys.path.insert(0,sys.path[0]); from drv import *
a=App("fix","pop",env=("",))
try:
    a.wait("STATE tab",15); time.sleep(2.5); w=a.main(); a.cmd(f"shot {w} {a.dir}/0home.png"); a.cmd("title"); time.sleep(1.5); a.cmd(f"shot {w} {a.dir}/1title.png")
    a.cmd(f"click {w} 130 699"); time.sleep(.5); a.cmd("type lost"); time.sleep(1); p=a.pos()
    R=[l.split() for l in a.cmd("rows").splitlines() if "ROWAT" in l]
    for i in (2,3): r=R[i]; a.cmd(f"hover {r[2]} {r[4]} {r[5]}"); time.sleep(1)
    a.cmd(f"shot {w} {a.dir}/2hover.png")
    r=R[3]; a.cmd(f"down {r[2]} {r[4]} {r[5]}",False); a.cmd(f"up {r[2]} {r[4]} {r[5]}"); time.sleep(2); a.cmd(f"shot {w} {a.dir}/3picked.png")
    a.cmd("back"); time.sleep(1.2); a.cmd(f"shot {w} {a.dir}/4back.png"); a.cmd("back"); time.sleep(1.2); a.cmd(f"shot {w} {a.dir}/5back.png")
    print("\n".join(l[:150] for l in a.text(p).splitlines() if re.search("REFUSED|PATH|SELECTION|STATE|CMD (hover|back|down)|ROW ",l)))
finally: a.quit()
