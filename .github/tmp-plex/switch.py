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
def go(l,f):
  try: print(l,f())
  except Exception as e: print(l,'ERR',e)
A=start(1,{}); go('A copy',lambda:dims(A,0)); print(len(A[2]),'segments')
B=start(1,low); go('B 720 from 30s',lambda:dims(B,len(B[2])//3)); go('A still',lambda:seg(A,2))
get('/video/:/transcode/universal/stop?session='+A[0]); go('B after A stopped',lambda:seg(B,len(B[2])//3+1)); go('B later',lambda:seg(B,len(B[2])//3+4))
def orig():
  global D; D=start(1,{}); return dims(D,len(D[2])//2)
go('back to original',orig); get('/video/:/transcode/universal/stop?session='+B[0]); go('D after B stopped',lambda:seg(D,len(D[2])//2+1))
def f3():
  global E; E=start(2,{'videoResolution':'854x480','maxVideoBitrate':1500,'videoQuality':100}); return dims(E,1)
go('another file 480',f3); get('/video/:/transcode/universal/stop?session='+D[0]); go('E after',lambda:seg(E,3)); get('/video/:/transcode/universal/stop?session='+E[0])
def hd():
  G=start(0,low); r=dims(G,3); get('/video/:/transcode/universal/stop?session='+G[0]); return r
go('4K HDR hevc to 720',hd)
def fhd():
  G=start(0,dict(videoResolution='1920x1080',maxVideoBitrate=20000,videoQuality=100)); r=dims(G,1); x=seg(G,2); get('/video/:/transcode/universal/stop?session='+G[0]); return r,x
go('4K HDR hevc to 1080/20',fhd)
