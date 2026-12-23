import urllib.request,urllib.parse,json,sys,uuid,re
urllib.request.install_opener(urllib.request.build_opener(urllib.request.ProxyHandler({})))
P='http://127.0.0.1:32400'
prof="+".join(["add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mp4&videoCodec=h264,hevc&audioCodec=aac,ac3,eac3)","add-limitation(scope=videoCodec&scopeName=h264&type=upperBound&name=video.bitDepth&value=8&isRequired=false)"])
def run(mi,extra,label):
  s=str(uuid.uuid4())
  q=dict(path='/library/metadata/1',protocol='hls',mediaIndex=mi,partIndex=0,fastSeek=1,directPlay=0,directStream=1,directStreamAudio=1,subtitles='none',session=s)
  q.update({'X-Plex-Session-Identifier':s,'X-Plex-Client-Identifier':'t1','X-Plex-Product':'Piratic','X-Plex-Platform':'Generic','X-Plex-Client-Profile-Extra':prof}); q.update(extra)
  qs=urllib.parse.urlencode(q)
  def g(p,acc='application/json'):
    return urllib.request.urlopen(urllib.request.Request(P+p,headers={'Accept':acc})).read().decode()
  try:
    d=json.loads(g('/video/:/transcode/universal/decision?'+qs))['MediaContainer']
    m=d['Metadata'][0]['Media'][0]; v=m['Part'][0]['Stream']
    print(label,'|',d.get('transcodeDecisionText'),'|',m.get('width'),m.get('height'),m.get('bitrate'),[(x['streamType'],x.get('decision'),x.get('codec'),x.get('width'),x.get('bitrate'),x.get('colorTrc')) for x in v])
    x=g('/video/:/transcode/universal/start.m3u8?'+qs); print('    ',[l for l in x.split('\n') if 'STREAM-INF' in l])
  except Exception as e: print(label,'ERR',e, getattr(e,'read',lambda:b'')()[:200])
  try: g('/video/:/transcode/universal/stop?session='+s)
  except Exception: pass
if __name__=='__main__':
  run(0,{},'4K orig')
  for r,b in(('1920x1080',20000),('1920x1080',8000),('1280x720',4000),('854x480',1500)):
    run(0,{'videoResolution':r,'maxVideoBitrate':b},f'4K {r} {b}')
    run(1,{'videoResolution':r,'maxVideoBitrate':b},f'1080 {r} {b}')
  run(0,{'videoResolution':'1920x1080','maxVideoBitrate':20000,'videoQuality':100},'4K q100')
  run(1,{'maxVideoBitrate':4000},'1080 bitrate only 4000')
  run(1,{'videoResolution':'1280x720'},'1080 res only 720')
