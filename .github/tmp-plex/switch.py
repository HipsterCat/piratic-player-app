import sys; sys.path.insert(0,'.github/tmp-plex'); import plexq; from plexq import *
import time
C='t'+uuid.uuid4().hex[:6]
def get(p,raw=False):
  if p.startswith('/'): p=P+p
  r=urllib.request.urlopen(urllib.request.Request(p,headers={'X-Plex-Client-Identifier':C}),timeout=40).read(); return r if raw else r.decode()
def start(mi,ex):
  s=str(uuid.uuid4()); q=dict(path='/library/metadata/1',protocol='hls',mediaIndex=mi,partIndex=0,fastSeek=1,directPlay=0,directStream=1,directStreamAudio=1,subtitles='none',session=s)
  q.update({'X-Plex-Session-Identifier':s,'X-Plex-Client-Identifier':C,'X-Plex-Product':'Piratic','X-Plex-Platform':'Generic','X-Plex-Client-Profile-Extra':prof}); q.update(ex)
  m=get('/video/:/transcode/universal/start.m3u8?'+urllib.parse.urlencode(q)); sub=[l for l in m.split('\n') if l and l[0]!='#'][0]
  base='/video/:/transcode/universal/'+sub.rsplit('/',1)[0]; pl=get('/video/:/transcode/universal/'+sub)
  segs=[l for l in pl.split('\n') if l and l[0]!='#']; ini=re.search(r'URI="([^"]+)"',pl)
  return s,base,segs,ini and ini.group(1)
def seg(t,n):
  s,base,segs,ini=t; b=time.time(); d=get(base+'/'+segs[n],True); return len(d),round(time.time()-b,1)
def dims(t,n):
  s,base,segs,ini=t; d=(get(base+'/'+ini,True) if ini else b'')+get(base+'/'+segs[n],True); open('/tmp/ms/s.mp4','wb').write(d)
  import subprocess; return subprocess.run('ffprobe -v error -show_entries stream=codec_name,width,height,start_time -of csv=p=0 /tmp/ms/s.mp4',shell=True,capture_output=True,text=True).stdout.split()
low=dict(videoResolution='1280x720',maxVideoBitrate=4000,videoQuality=100)
import glob,subprocess
def log(n=14):
  f=subprocess.run("sudo find /tmp/ms/plex -name 'Plex Media Server.log'",shell=True,capture_output=True,text=True).stdout.split('\n')[0]
  t=subprocess.run(['sudo','tail','-n','60',f],capture_output=True,text=True).stdout.split('\n')
  for l in [x for x in t if re.search(r'WARN|ERROR|erminat|eny|Completed.*start|kill|Stopping',x)][-n:]: print('      log',l[30:300])
def go(l,f):
  t=time.time()
  try: r=f(); print(l,r if not isinstance(r,tuple) or len(r)!=4 else 'ok',round(time.time()-t,1)); return r
  except Exception as e: print(l,'ERR',e); log(); return None
def stop(x):
  if x: get('/video/:/transcode/universal/stop?session='+x[0])
def fresh():
  global C; C='t'+uuid.uuid4().hex[:6]
print('--- 1 stop first, then start at once'); fresh()
A=go('A',lambda:start(1,{})); go(' seg',lambda:seg(A,1)); go('stop',lambda:stop(A)); B=go('B',lambda:start(1,low))
if not B:
  for w in (1,2,4,8,15):
    time.sleep(w); B=go(f'B retry +{w}',lambda:start(1,low))
    if B: break
if B: go(' B seg',lambda:dims(B,3))
stop(B)
print('--- 2 parallel, another client id'); fresh()
A=go('A',lambda:start(1,{})); go(' seg',lambda:seg(A,1)); fresh(); B=go('B',lambda:start(1,low))
if B: go(' B seg',lambda:dims(B,3)); go(' A seg',lambda:seg(A,3)); stop(A); go(' B seg after stop A',lambda:seg(B,5))
stop(A); stop(B)
print('--- 3 decision before start, parallel'); fresh()
def start3(mi,ex):
  global uuid
  s=str(uuid.uuid4()); q=dict(path='/library/metadata/1',protocol='hls',mediaIndex=mi,partIndex=0,fastSeek=1,directPlay=0,directStream=1,directStreamAudio=1,subtitles='none',session=s)
  q.update({'X-Plex-Session-Identifier':s,'X-Plex-Client-Identifier':C,'X-Plex-Product':'Piratic','X-Plex-Platform':'Generic','X-Plex-Client-Profile-Extra':prof}); q.update(ex)
  get('/video/:/transcode/universal/decision?'+urllib.parse.urlencode(q)); m=get('/video/:/transcode/universal/start.m3u8?'+urllib.parse.urlencode(q)); return (s,)
A=go('A',lambda:start(1,{})); go(' seg',lambda:seg(A,1)); B=go('B',lambda:start3(1,low)); stop(A); stop(B)
print('--- 4 parallel, same everything (the player today)'); fresh()
A=go('A',lambda:start(1,{})); go(' seg',lambda:seg(A,1)); B=go('B',lambda:start(1,low)); print(' then stop A and retry'); stop(A); 
for w in (0,1,2,4,8):
  if B: break
  time.sleep(w); B=go(f'B retry +{w}',lambda:start(1,low))
stop(B)
print('--- 5 another file, same client'); fresh()
A=go('A',lambda:start(1,{})); go(' seg',lambda:seg(A,1)); B=go('B file 0',lambda:start(0,low)); 
if B: go(' B seg',lambda:dims(B,2))
stop(A); stop(B)
print('--- 6 hdr'); fresh(); time.sleep(3)
A=go('A 1080/20',lambda:start(0,dict(videoResolution='1920x1080',maxVideoBitrate=20000,videoQuality=100)))
if A: go(' seg',lambda:dims(A,1)); stop(A)
