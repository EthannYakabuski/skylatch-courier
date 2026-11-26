"""Original Skylatch Courier score; deterministic synthesis and OGG export.

Requires numpy and libsndfile with Vorbis support. Pass --sndfile /path/to/library
when it is not discoverable. No network, installed software changes or samples
are involved. Supplied Kenney Foley is copied unchanged with original notices.
"""
from pathlib import Path
import argparse, ctypes as C, ctypes.util, hashlib, json, math, os, shutil
import numpy as np

ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'assets/audio'
SR=32000
# Sixteen-bar A/A'/B/answer forms. Voicings, rhythm and melodies are authored
# individually; this is not one transposed loop with renamed district labels.
SCORES={
 'menu':dict(title='Letters on the Windowsill',bpm=88,key=60,voice='felt',groove='brush',
   chords=[[0,4,7,11],[9,12,16,19],[5,9,12,16],[7,11,14,17],[4,7,11,14],[9,12,16,19],[2,5,9,12],[7,11,14,19]],
   melody=[[7,11,12,None,16,14,12,None],[9,None,12,16,19,None,16,12],[17,16,12,None,14,12,9,None],[11,14,12,None,7,None,2,7]],
   offset=[0,.5,1.5,2,2.5,3,3.5,3.75]),
 'district_01':dict(title='Sunporch Paper Planes',bpm=112,key=60,voice='marimba',groove='skip',
   chords=[[0,4,7,12],[5,9,12,16],[0,4,7,11],[7,11,14,17],[9,12,16,19],[5,9,12,16],[2,5,9,12],[7,11,14,19]],
   melody=[[12,16,19,16,None,14,12,7],[17,16,12,9,None,12,16,17],[16,19,24,19,16,None,14,12],[14,11,7,11,14,None,19,11]],
   offset=[0,.75,1,1.5,2,2.5,3,3.5]),
 'district_02':dict(title='Canal Postcards',bpm=96,key=62,voice='pluck',groove='water',
   chords=[[0,4,7,14],[7,11,14,19],[9,12,16,19],[5,9,12,16],[2,5,9,12],[9,12,16,19],[5,9,12,16],[7,11,14,17]],
   melody=[[12,None,14,16,19,16,None,14],[14,19,23,None,19,14,11,None],[16,None,12,9,12,16,19,None],[17,16,12,None,9,12,16,14]],
   offset=[0,.5,1,1.75,2.25,2.75,3.25,3.75]),
 'district_03':dict(title='An Envelope in the Garden',bpm=104,key=65,voice='felt',groove='brush',
   chords=[[0,4,7,11],[2,5,9,12],[5,9,12,16],[0,4,7,14],[9,12,16,19],[4,7,11,14],[5,9,12,16],[7,11,14,19]],
   melody=[[16,12,None,7,11,12,14,None],[17,14,9,None,12,14,17,16],[12,9,5,None,9,12,16,None],[19,16,14,12,None,7,12,14]],
   offset=[0,.5,1,1.5,2,2.75,3.25,3.5]),
 'district_04':dict(title='Brass and Brown Paper',bpm=118,key=57,voice='vibe',groove='rail',
   chords=[[0,3,7,10],[5,8,12,15],[8,12,15,19],[7,11,14,17],[0,3,7,14],[3,7,10,14],[5,8,12,15],[7,11,14,19]],
   melody=[[12,15,None,19,22,19,15,12],[17,20,24,None,20,17,15,None],[20,19,15,12,None,15,19,20],[19,None,14,11,14,19,23,19]],
   offset=[0,.66,1,1.66,2,2.66,3,3.66]),
 'district_05':dict(title='A Thousand Lantern Letters',bpm=108,key=62,voice='celesta',groove='skip',
   chords=[[0,4,7,11],[4,7,11,14],[9,12,16,19],[5,9,12,16],[0,4,7,14],[2,5,9,12],[5,9,12,16],[7,11,14,17]],
   melody=[[19,16,12,None,14,16,19,23],[23,19,16,14,None,16,19,14],[21,19,16,None,12,16,19,21],[17,16,12,9,None,12,16,17]],
   offset=[0,.5,1.25,1.75,2,2.5,3.25,3.75]),
 'district_06':dict(title='Above the Cloudpost',bpm=100,key=67,voice='pluck',groove='water',
   chords=[[0,4,7,14],[9,12,16,19],[5,9,12,16],[7,11,14,19],[4,7,11,14],[9,12,16,19],[2,5,9,12],[7,11,14,17]],
   melody=[[12,19,None,16,14,None,12,7],[16,21,19,None,16,12,9,None],[17,21,24,21,None,17,16,12],[19,23,26,None,23,19,14,11]],
   offset=[0,.5,1,1.5,2.25,2.75,3.25,3.75])}

class SFInfo(C.Structure):
 _fields_=[('frames',C.c_longlong),('samplerate',C.c_int),('channels',C.c_int),('format',C.c_int),('sections',C.c_int),('seekable',C.c_int)]

def load_sndfile(path):
 if path and os.name=='nt': os.add_dll_directory(str(Path(path).resolve().parent))
 lib=C.CDLL(path or ctypes.util.find_library('sndfile'))
 lib.sf_open.argtypes=[C.c_char_p,C.c_int,C.POINTER(SFInfo)];lib.sf_open.restype=C.c_void_p
 lib.sf_close.argtypes=[C.c_void_p]
 for f in ('sf_writef_float','sf_readf_float'):
  getattr(lib,f).argtypes=[C.c_void_p,C.POINTER(C.c_float),C.c_longlong];getattr(lib,f).restype=C.c_longlong
 return lib

def encode(lib,path,x):
 info=SFInfo(0,SR,2,0x200060,0,0);handle=lib.sf_open(str(path).encode(),0x20,C.byref(info))
 if not handle: raise RuntimeError('libsndfile could not create OGG/Vorbis')
 data=np.ascontiguousarray(x,dtype=np.float32)
 try:
  # Bounded codec batches also support the bundled Windows libsndfile build.
  for start in range(0,len(data),4096):
   batch=data[start:start+4096]
   assert lib.sf_writef_float(handle,batch.ctypes.data_as(C.POINTER(C.c_float)),len(batch))==len(batch)
 finally: lib.sf_close(handle)
 # libsndfile generates a random OGG serial. Normalize that container-only field
 # and its CRC to make identical composed audio yield identical asset bytes.
 blob=bytearray(path.read_bytes());pos=0
 serial=int.from_bytes(hashlib.sha256(path.stem.encode()).digest()[:4],'little')
 while pos<len(blob):
  assert blob[pos:pos+4]==b'OggS';n=blob[pos+26];size=27+n+sum(blob[pos+27:pos+27+n])
  blob[pos+14:pos+18]=serial.to_bytes(4,'little');blob[pos+22:pos+26]=b'\0'*4
  crc=0
  for value in blob[pos:pos+size]:
   crc^=value<<24
   for _ in range(8):crc=((crc<<1)^0x04c11db7 if crc&0x80000000 else crc<<1)&0xffffffff
  blob[pos+22:pos+26]=crc.to_bytes(4,'little');pos+=size
 path.write_bytes(blob)

def decode(lib,path):
 info=SFInfo();handle=lib.sf_open(str(path).encode(),0x10,C.byref(info))
 if not handle:raise RuntimeError('OGG read-back failed: '+path.name)
 x=np.zeros((info.frames,info.channels),np.float32)
 try:assert lib.sf_readf_float(handle,x.ctypes.data_as(C.POINTER(C.c_float)),info.frames)==info.frames
 finally:lib.sf_close(handle)
 return x,info.samplerate

def hz(note):return 440*2**((note-69)/12)
def compose(spec,seed):
 rng=np.random.default_rng(seed);beat=60/spec['bpm'];count=round(64*beat*SR);mix=np.zeros((count,2),np.float64)
 def put(v,start,amp,pan):
  idx=(round(start*SR)+np.arange(len(v)))%count
  np.add.at(mix[:,0],idx,v*amp*math.sqrt((1-pan)/2));np.add.at(mix[:,1],idx,v*amp*math.sqrt((1+pan)/2))
 def note(pitch,start,duration,amp,pan=0,kind='felt'):
  t=np.arange(round(duration*SR))/SR;phase=2*np.pi*hz(pitch)*t
  tail=np.clip((duration-t)/.045,0,1)
  if kind=='pad':
   env=np.clip(t/.28,0,1)*np.clip((duration-t)/.4,0,1);v=(np.sin(phase)+.16*np.sin(phase*2+.4))*env
  elif kind=='bass':v=(np.sin(phase)+.16*np.sin(phase*2))*(1-np.exp(-t*90))*np.exp(-t*2.8)*tail
  else:
   harmonics={'felt':[(1,1),(2,.24),(3,.07)],'marimba':[(1,1),(3.98,.23),(6,.035)],'pluck':[(1,1),(2,.25),(3,.11)],'vibe':[(1,1),(2,.18),(4.01,.09)],'celesta':[(1,1),(2.01,.24),(3.99,.06)]}[kind]
   v=sum(a*np.sin(phase*h)*np.exp(-t*(2.5+h*1.9)) for h,a in harmonics)
   v*=(1-np.exp(-t*380))*tail
  put(v,start,amp,pan)
 def drum(start,kind,amp):
  duration=.24 if kind=='kick' else .12;t=np.arange(round(duration*SR))/SR
  if kind=='kick':v=np.sin(2*np.pi*(50*t+1.9*(1-np.exp(-t*32))))*np.exp(-t*25)
  else:
   noise=rng.uniform(-1,1,len(t));low=np.convolve(noise,np.ones(9)/9,'same');v=(noise-low)*np.exp(-t*(60 if kind=='hat' else 32))
   if kind=='wood':v+=.55*np.sin(2*np.pi*610*t)*np.exp(-t*75)
  v*=np.clip(t/.003,0,1)*np.clip((duration-t)/.025,0,1);put(v,start,amp,.12 if kind=='hat' else 0)
 for bar in range(16):
  chord=spec['chords'][bar%8];s=bar*4*beat;phrase=bar//4
  for j,pitch in enumerate(chord):note(spec['key']+pitch-12,s-.16,4*beat+.5,.025,(j-1.5)*.32,'pad')
  for b in (0,2):note(spec['key']+chord[0]-24,s+b*beat,beat*1.35,.15,0,'bass')
  note(spec['key']+chord[0]-17,s+3*beat,beat*.8,.075,0,'bass')
  # Offbeat guitar/wood chords breathe under the melodic phrases.
  for b in (1.5,3.5):
   for j,pitch in enumerate(chord[:3]):note(spec['key']+pitch,s+b*beat,.65,.028,(j-1)*.35,'pluck')
  row=spec['melody'][bar%4]
  for j,pitch in enumerate(row):
   if pitch is None or (phrase==0 and j>=6 and bar%2==0):continue
   # Answer section alters the cadence, not the entire melody's pitch.
   if phrase==3 and j==7:pitch=chord[0]+12
   note(spec['key']+pitch,s+spec['offset'][j]*beat,.85 if j%2 else 1.1,.11,.16*math.sin(bar),spec['voice'])
  if phrase>=2:
   for b,j in ((.25,1),(2.75,2)):note(spec['key']+chord[j]+12,s+b*beat,1.0,.025,-.45,'celesta')
  weight={'brush':.60,'skip':.86,'water':.65,'rail':.95}[spec['groove']]
  for b in (0,2):drum(s+b*beat,'kick',.075*weight)
  for b in (1,3):drum(s+b*beat,'wood',.039*weight)
  for j in range(8):drum(s+(j*.5+(.12 if j%2 and spec['groove']=='rail' else 0))*beat,'hat',.014*weight)
 dry=mix.copy();mix+=np.roll(dry,round(.75*beat*SR),axis=0)[:,::-1]*.11;mix+=np.roll(dry,round(1.5*beat*SR),axis=0)*.045
 mix-=mix.mean(axis=0);mix=np.tanh(mix*1.25);mix*=.52/np.abs(mix).max()
 # Tiny symmetric zero-crossing window prevents transport clicks without a
 # perceptible phrase fade; the musical delay itself is circular and continuous.
 edge=round(.0015*SR);ramp=np.linspace(0,1,edge);mix[:edge]*=ramp[:,None];mix[-edge:]*=ramp[::-1,None]
 return mix

def metrics(x,sr):
 return dict(seconds=round(len(x)/sr,4),sample_rate=sr,channels=x.shape[1],peak_dbfs=round(20*math.log10(max(1e-12,float(abs(x).max()))),2),rms_dbfs=round(20*math.log10(max(1e-12,float(np.sqrt(np.mean(x*x))))),2),clipped_samples=int(np.count_nonzero(abs(x)>=.999)),dc_offset=round(float(x.mean()),8),boundary_delta=round(float(abs(x[0]-x[-1]).max()),6))

def main():
 ap=argparse.ArgumentParser();ap.add_argument('--sndfile');ap.add_argument('--kenney',type=Path,default=ROOT.parents[1]/'AllOfKennysAssets');args=ap.parse_args();lib=load_sndfile(args.sndfile)
 for d in ('music','sfx','LICENSES'):(OUT/d).mkdir(parents=True,exist_ok=True)
 manifest={'schema':1,'music':{},'sfx':{},'defaults':{'music_db':-10,'sfx_db':-7},'tracks':[]};qa=[]
 for i,(key,spec) in enumerate(SCORES.items()):
  path=OUT/'music'/(key+'.ogg');x=compose(spec,20261125+i);encode(lib,path,x);decoded,sr=decode(lib,path);assert len(decoded)==len(x) and sr==SR
  record={'id':key,'title':spec['title'],'path':'res://'+path.relative_to(ROOT).as_posix(),'bpm':spec['bpm'],'bars':16,'loop':True,'license':'Apache-2.0; original Skylatch Courier composition','sha256':hashlib.sha256(path.read_bytes()).hexdigest()}
  manifest['music'][key]=record['path'];manifest['tracks'].append(record);qa.append({'id':key,'source_pcm':metrics(x,SR),'decoded_ogg':metrics(decoded,sr),'source_pcm_sha256':hashlib.sha256(x.astype('<f4').tobytes()).hexdigest()})
  print(key,qa[-1]['decoded_ogg'],flush=True)
 mappings=[('tap','kenney_interface-sounds','click_002.ogg'),('latch','kenney_rpg-audio','metalLatch.ogg'),('release','kenney_rpg-audio','cloth1.ogg'),('deliver','kenney_impact-sounds','impactWood_light_001.ogg'),('stamp','kenney_interface-sounds','pluck_001.ogg'),('win','kenney_interface-sounds','confirmation_002.ogg'),('fail','kenney_interface-sounds','error_002.ogg'),('purchase','kenney_rpg-audio','handleCoins2.ogg')]
 for key,pack,filename in mappings:
  src=args.kenney/pack/'Audio'/filename;path=OUT/'sfx'/(key+'.ogg');shutil.copy2(src,path)
  notice=next(p for p in (args.kenney/pack).iterdir() if p.name.lower()=='license.txt');shutil.copy2(notice,OUT/'LICENSES'/(pack+'-CC0.txt'))
  manifest['sfx'][key]='res://'+path.relative_to(ROOT).as_posix();decoded,sr=decode(lib,path)
  manifest['tracks'].append({'id':key,'path':manifest['sfx'][key],'loop':False,'license':'Kenney CC0','source':src.relative_to(args.kenney).as_posix(),'sha256':hashlib.sha256(path.read_bytes()).hexdigest()});qa.append({'id':key,'decoded_ogg':metrics(decoded,sr)})
 report={'music_count':7,'sfx_count':8,'all_ogg_decoded':True,'music_has_no_clipping':all(q['decoded_ogg']['clipped_samples']==0 for q in qa[:7]),'music_loop_boundary_max_delta':max(q['decoded_ogg']['boundary_delta'] for q in qa[:7]),'checks':qa,'listening_status':'Signal/codec QA only. No human listening, physical speaker, headphone or native playback review is implied.'}
 assert report['music_has_no_clipping'] and report['music_loop_boundary_max_delta']<.05
 (OUT/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n',encoding='utf-8');(OUT/'validation.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
 print(json.dumps({k:v for k,v in report.items() if k!='checks'}))
if __name__=='__main__':main()
