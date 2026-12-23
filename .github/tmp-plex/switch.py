import sys; sys.path.insert(0,'.github/tmp-plex'); import plexq; from plexq import *
import time
C='t'+uuid.uuid4().hex[:6]
def get(p,raw=False):
  if p.startswith('/'): p=P+p
  r=urllib.request.urlopen(urllib.request.Request(p,headers={'X-Plex-Client-Identifier':C}),timeout=40).read(); return r if raw else r.decode()
def start(mi,ex):
  s=str(uuid.uuid4()); q=dict(path='/library/metadata/1',protocol='hls',mediaIndex=mi,partIndex=0,fastSeek=1,directPlay=0,directStream=1,directStreamAudio=1,subtitles='none',session=s)
  q.update({'X-Plex-Session-Identifier':s,'X-Plex-Client-Identifier':C,'X-Plex-Product':'Piratic','X-Plex-Platform':'Generic','X-Plex-Client-Profile-Extra':prof}); q.update(ex)
  get('/video/:/transcode/universal/decision?'+urllib.parse.urlencode(q)); m=get('/video/:/transcode/universal/start.m3u8?'+urllib.parse.urlencode(q)); sub=[l for l in m.split('\n') if l and l[0]!='#'][0]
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
C='t'+uuid.uuid4().hex[:6]
def log(n=4): pass
A=go('A 1080 copy',lambda:start(1,{})); go(' seg',lambda:dims(A,1)); B=go('B 720/4',lambda:start(1,low)); go(' B seg at 1/3',lambda:dims(B,len(B[2])//3)); go(' A still plays',lambda:seg(A,3)); stop(A); go(' B after A stopped',lambda:seg(B,len(B[2])//3+1)); go(' B',lambda:seg(B,len(B[2])//3+4))
D=go('D original again',lambda:start(1,{})); go(' seg',lambda:dims(D,len(D[2])//2)); stop(B); go(' D after B stopped',lambda:seg(D,len(D[2])//2+1))
E=go('E another file 480',lambda:start(2,dict(videoResolution='854x480',maxVideoBitrate=1500,videoQuality=100))); go(' seg',lambda:dims(E,2)); stop(D); go(' E after D stopped',lambda:seg(E,3)); stop(E)
F=go('F HDR 1080/20',lambda:start(0,dict(videoResolution='1920x1080',maxVideoBitrate=20000,videoQuality=100))); go(' seg',lambda:dims(F,1)); G=go('G HDR original',lambda:start(0,{})); go(' seg',lambda:dims(G,1)); stop(F); go(' G after',lambda:seg(G,2)); stop(G)
print(subprocess.run('ffprobe -v error -show_entries stream=color_transfer /tmp/ms/s.mp4',shell=True,capture_output=True,text=True).stdout)
