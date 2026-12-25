import os, subprocess, time, re, shutil, sys
class App:
    def __init__(s, app, name, args=(), env=()):
        s.dir=f"/tmp/kp-searchtest/run-{name}"; shutil.rmtree(s.dir, ignore_errors=True)
        s.home=s.dir+"/home"; os.makedirs(s.home+"/Library/Preferences")
        s.path=f"/private/tmp/kp-searchtest/{app}.app"
        subprocess.run(["open","-g","-n",s.path,"--env",f"HOME={s.home}","--env",f"CFFIXED_USER_HOME={s.home}","--env",f"PROBE_DIR={s.dir}",*[x for e in env for x in ("--env",e)],"--args","-AppleLanguages","(ru)","-ApplePersistenceIgnoreState","YES",*args],check=True)
        s.pid=int(s.wait(r"started pid (\d+)",20).group(1))
    def text(s,frm=0):
        try: return open(s.dir+"/log",errors="replace").read()[frm:]
        except FileNotFoundError: return ""
    def pos(s): return len(s.text())
    def wait(s,rx,t=5,frm=0):
        end=time.time()+t
        while time.time()<end:
            m=re.search(rx,s.text(frm))
            if m: return m
            time.sleep(.03)
        return None
    def cmd(s,c,wait=True):
        p=s.pos()
        with open(s.dir+"/cmd","a") as f: f.write(c+"\n")
        if wait: s.wait(r"DONE "+c.split()[0],8,p)
        return s.text(p)
    def state(s,k):
        m=re.findall(r"STATE "+k+r"=(.*)",s.text()); return m[-1] if m else None
    def windows(s): return s.cmd("windows")
    def main(s):
        m=[l for l in s.windows().splitlines() if "WIN " in l and "vis=true" in l and "level=0 " in l and "AppKitWindow" in l]
        return int(m[0].split()[2]) if m else None
    def quit(s):
        c=subprocess.run(["ps","-o","command=","-p",str(s.pid)],capture_output=True,text=True).stdout
        if c.startswith(s.path): os.kill(s.pid,15)
        time.sleep(.5)
        c=subprocess.run(["ps","-o","command=","-p",str(s.pid)],capture_output=True,text=True).stdout
        if c.startswith(s.path): os.kill(s.pid,9)

# GUARD: the copies must never be frontmost; if one is, every copy of this run is stopped.
import threading
_all=[]
_init=App.__init__
def _i(s,*a,**k): _init(s,*a,**k); _all.append(s)
App.__init__=_i
def _guard():
    while True:
        o=subprocess.run("lsappinfo info -only bundleid $(lsappinfo front)",shell=True,capture_output=True,text=True).stdout
        if "searchtest" in o:
            print("!!! COPY IN FRONT, stopping all",time.strftime("%T"),flush=True)
            for a in _all:
                c=subprocess.run(["ps","-o","command=","-p",str(a.pid)],capture_output=True,text=True).stdout
                if c.startswith(a.path): os.kill(a.pid,9)
            os._exit(9)
        time.sleep(.1)
threading.Thread(target=_guard,daemon=True).start()
