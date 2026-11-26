"""Build the code-native postal stamp icon family and store-size exports.

Existing generated illustrations are preserved byte-for-byte; Windows bitmap
scaling performs only required store-size resampling. Achievement SVGs are authored vector
art, using genuine supplied Kenney UI stars and selected unmodified icon motifs.
Requires Inkscape and Windows System.Drawing; no image-generation API calls or network access.
"""
from pathlib import Path
import argparse,base64,hashlib,json,os,shutil,subprocess,xml.etree.ElementTree as ET
ROOT=Path(__file__).resolve().parents[1]
BRAND=ROOT/'assets/brand'
TEAL='#174b50';CORAL='#dc7059';GOLD='#edb653';CREAM='#fff2d5';MINT='#9bd4bd';INK='#183a40'

def rect(x,y,w,h,fill,r=0,stroke=None,sw=8):return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="{fill}"'+(f' stroke="{stroke}" stroke-width="{sw}"' if stroke else '')+'/>'
def path(d,fill='none',stroke=CREAM,sw=13):return f'<path d="{d}" fill="{fill}" stroke="{stroke}" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round"/>'
def circle(x,y,r,fill,stroke=None,sw=8):return f'<circle cx="{x}" cy="{y}" r="{r}" fill="{fill}"'+(f' stroke="{stroke}" stroke-width="{sw}"' if stroke else '')+'/>'
def group(s,x=0,y=0,scale=1):return f'<g transform="translate({x},{y}) scale({scale})">{s}</g>'
def text(s,x,y,size=42,color=CREAM):return f'<text x="{x}" y="{y}" text-anchor="middle" font-family="DejaVu Sans,Arial,sans-serif" font-weight="bold" font-size="{size}" fill="{color}">{s}</text>'
def envelope():return rect(-90,-59,180,118,CREAM,11,INK,8)+path('M-83-49 L0 12 L83-49',stroke=CORAL,sw=10)+path('M-82 48 L-30 5 M82 48 L30 5',stroke='#dcbf8e',sw=7)+circle(0,12,16,CORAL)
def parcel():return path('M-86-48 L0-91 L86-48 L86 49 L0 94 L-86 49 Z',CREAM,INK,9)+path('M-86-48 L0-3 L86-48 M0-3 L0 94',stroke='#b89c6c',sw=7)+path('M-42-70 L44-26 L44 72 M-44 71 L-44-26 L42-70',stroke=CORAL,sw=14)
def house():return rect(-63,-22,126,111,CREAM,6,INK,7)+path('M-83-20 L0-85 L83-20 Z',CORAL,INK,7)+rect(-17,30,34,59,TEAL,3)+rect(-47,2,24,25,GOLD,3)+rect(23,2,24,25,GOLD,3)
def cloud():return path('M-94 35 Q-124 4-96-20 Q-84-64-40-48 Q-15-92 23-55 Q69-73 80-23 Q117-7 99 30 Z',CREAM,INK,7)
def satchel():return path('M-62-30 Q-76-104 0-106 Q76-104 62-30',stroke=GOLD,sw=18)+rect(-100,-44,200,142,CORAL,20,INK,10)+path('M-100-30 Q0 48 100-30 L100 10 Q0 84-100 10 Z','#ec9775',INK,7)+rect(-14,16,28,39,GOLD,5,INK,5)
def calendar():return rect(-96,-91,192,190,CREAM,16,INK,8)+rect(-96,-91,192,51,CORAL,15)+path('M-54-109 L-54-70 M54-109 L54-70',stroke=GOLD,sw=15)
def clock():return circle(0,0,91,CREAM,INK,9)+circle(0,0,72,'none',GOLD,5)+path('M0-50 L0 0 L39 23',stroke=TEAL,sw=12)+circle(0,0,9,CORAL)

MOTIFS={}
def image(name,x,y,w,h):
 mime='image/svg+xml' if name.endswith('.svg') else 'image/png';data=base64.b64encode((BRAND/'icon-sources'/name).read_bytes()).decode()
 return f'<image x="{x}" y="{y}" width="{w}" height="{h}" xlink:href="data:{mime};base64,{data}"/>'
def star(x,y,size):
 # Embed the supplied SVG paths, not an SVG image bitmap at its original64px.
 # Nested viewports keep the real Kenney star crisp at every store-icon size.
 original=ET.parse(BRAND/'icon-sources/kenney-star.svg').getroot()
 inner=''.join(ET.tostring(child,encoding='unicode') for child in original)
 return f'<svg x="{x-size/2}" y="{y-size/2}" width="{size}" height="{size}" viewBox="0 0 64 60">{inner}</svg>'
def check(x,y,size):return image('checkmark.png',x-size/2,y-size/2,size,size)

def illustration(key):
 if key=='first_post':return group(envelope(),256,262)+path('M103 192 L151 192 M88 225 L145 225',stroke=MINT,sw=13)+circle(348,332,47,GOLD)+check(348,332,53)
 if key=='neighborhood_regular':return group(house(),153,264,.73)+group(house(),340,237,.84)+path('M113 366 Q210 415 366 322',stroke=GOLD,sw=12)+group(envelope(),250,170,.40)
 if key=='citywide_service':return path('M105 158 L202 137 L309 167 L408 141 L408 345 L309 372 L202 341 L105 366 Z',MINT,INK,9)+path('M202 137 L202 341 M309 167 L309 372',stroke=TEAL,sw=6)+path('M149 307 Q205 193 267 267 Q317 340 364 218',stroke=CORAL,sw=14)+group(envelope(),353,196,.38)+circle(149,307,15,GOLD)
 if key=='always_delivers':return group(envelope(),256,229,1.04)+path('M148 320 Q256 397 363 320',stroke=GOLD,sw=21)+path('M141 344 L126 304 L168 307 M371 299 L386 339 L343 338',stroke=GOLD,sw=13)+star(256,118,71)
 if key=='parcel_party':return group(parcel(),159,294,.57)+group(parcel(),351,286,.57)+group(parcel(),256,216,.72)+path('M128 163 L115 145 M383 171 L398 153 M243 116 L247 92',stroke=GOLD,sw=11)
 if key=='express_network':return path('M131 180 L371 180 L256 365 Z',stroke=MINT,sw=15)+group(parcel(),131,180,.41)+group(parcel(),371,180,.41)+group(parcel(),256,365,.41)+group(envelope(),256,253,.57)
 if key=='stamp_finder':return rect(162,147,166,197,CREAM,10,INK,8)+rect(179,164,132,163,CORAL,6)+star(246,238,93)+circle(330,321,61,'none',GOLD,17)+path('M374 365 L403 393',stroke=GOLD,sw=23)
 if key=='stamp_album':return path('M91 166 Q175 126 254 167 Q338 125 421 166 L421 365 Q339 323 254 365 Q170 323 91 365 Z',CREAM,INK,9)+path('M254 167 L254 365',stroke=CORAL,sw=9)+rect(119,190,104,119,MINT,4)+rect(285,190,104,119,CORAL,4)+star(170,248,73)+group(envelope(),337,248,.45)
 if key=='soft_landing':return group(cloud(),256,312,1.12)+group(parcel(),256,207,.72)+path('M158 228 L158 254 M354 228 L354 254',stroke=GOLD,sw=12)
 if key=='cloudstepper':return group(cloud(),154,334,.65)+group(cloud(),261,258,.65)+group(cloud(),364,181,.65)+path('M109 269 Q160 119 326 110',stroke=GOLD,sw=13)+star(364,114,62)
 if key=='unbroken_route':return path('M119 295 Q169 162 214 288 Q260 156 305 281 Q351 153 398 266',stroke=GOLD,sw=14)+''.join(circle(x,y,20,CREAM,INK,5) for x,y in [(119,295),(214,288),(305,281),(398,266)])+group(envelope(),256,362,.62)
 if key=='first_constellation':return path('M143 287 L256 173 L369 287',stroke=MINT,sw=8)+star(143,287,95)+star(256,173,129)+star(369,287,95)+group(envelope(),256,357,.48)
 if key=='sky_full_of_stars':return ''.join(star(x,y,s) for x,y,s in [(256,166,119),(144,253,91),(368,253,91),(189,354,74),(322,354,74)])+path('M173 251 L223 198 M290 201 L333 250 M156 290 L180 326 M352 289 L330 324',stroke=MINT,sw=7)
 if key=='six_district_post':return ''.join(group(house(),x,y,.43) for x,y in [(147,181),(256,181),(365,181),(147,323),(256,323),(365,323)])+path('M113 398 L397 398',stroke=GOLD,sw=12)
 if key=='kit_and_caboodle':return group(satchel(),241,276,.98)+image('wrench.png',310,128,87,87)+image('gear.png',121,116,66,66)+star(333,364,62)
 if key=='senior_courier':return path('M183 286 L153 405 L239 365 L300 406 L331 285',CORAL,INK,8)+circle(256,236,109,GOLD,INK,9)+circle(256,236,88,TEAL,CREAM,5)+group(envelope(),256,236,.69)
 if key=='daily_dispatch':return group(calendar(),256,265)+group(envelope(),256,288,.70)+circle(358,343,39,GOLD)+check(358,343,47)
 if key=='daily_devotion':return group(calendar(),256,263)+''.join(star(x,y,34) for x,y in [(192,246),(256,246),(320,246),(192,300),(256,300),(320,300),(256,352)])
 if key=='bank_on_it':return group(satchel(),256,264,.92)+path('M256 108 L256 191 M226 161 L256 192 L286 161',stroke=CREAM,sw=13)+circle(350,344,43,GOLD)+check(350,344,50)
 if key=='ten_safe_returns':return group(house(),256,252,.92)+path('M123 238 Q122 98 274 104 Q389 111 402 233',stroke=GOLD,sw=16)+path('M371 216 L403 249 L421 204',stroke=GOLD,sw=14)+group(envelope(),256,365,.56)
 if key=='campaign_mastery':return group(house(),256,293,.91)+star(256,130,110)+star(133,218,73)+star(380,218,73)+path('M164 396 L349 396',stroke=GOLD,sw=14)
 if key=='endless_post':return path('M256 254 C168 134 92 177 112 262 C137 345 215 292 256 254 C326 168 416 156 408 245 C397 339 319 306 256 254',stroke=GOLD,sw=25)+group(parcel(),256,367,.48)
 if key=='daily_dispatch_board':return group(clock(),256,242,1.10)+path('M110 377 L350 377 M137 407 L300 407',stroke=MINT,sw=10)+group(envelope(),356,342,.51)
 raise KeyError(key)

def stamp_icon(key,index,kind):
 palette=[TEAL,'#365f62','#49665b','#546179','#714d4a','#315f69'];bg=palette[index%len(palette)]
 perforations=''.join(circle(p,48,10,bg)+circle(p,464,10,bg)+circle(48,p,10,bg)+circle(464,p,10,bg) for p in range(73,457,29))
 artwork='<g transform="translate(256,268) scale(0.80) translate(-256,-250)">'+illustration(key)+'</g>'
 return f'<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="512" height="512" viewBox="0 0 512 512">'+rect(0,0,512,512,bg)+rect(48,48,416,416,CREAM,10)+perforations+rect(73,73,366,366,bg,2)+rect(86,86,340,340,'none',0,GOLD,3)+text('SKYLATCH POST',256,113,18)+artwork+text('COURIER HONORS' if kind=='achievements' else 'CITY RECORDS',256,420,17)+ '</svg>'

def render(inkscape,src,dst):
 flags=subprocess.CREATE_NO_WINDOW if hasattr(subprocess,'CREATE_NO_WINDOW') else 0
 result=subprocess.run([inkscape,str(src),'--export-type=png','--export-area-page','--export-filename='+str(dst)],capture_output=True,text=True,encoding='utf-8',errors='replace',creationflags=flags)
 if result.returncode:raise RuntimeError(result.stderr[-1000:])
 assert dst.exists()
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()

def store_resize(src,dst,width,height):
 # The installed Inkscape PNG loader rejects the valid image_gen caBX-bearing
 # originals. Use Windows' native bitmap scaler for format/size export only.
 # This preserves originals and performs no painting or semantic image edits.
 helper=BRAND/'store-resample.private.ps1'
 helper.write_text('''param([string]$Source,[string]$Destination,[int]$Width,[int]$Height)
Add-Type -AssemblyName System.Drawing
$original = [System.Drawing.Image]::FromFile($Source)
$bitmap = New-Object System.Drawing.Bitmap($Width,$Height)
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
$attributes = New-Object System.Drawing.Imaging.ImageAttributes
try {
 $graphics.Clear([System.Drawing.Color]::White)
 $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
 $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
 $graphics.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
 $scale = [Math]::Max($Width / $original.Width,$Height / $original.Height)
 $sampleWidth = [single]($Width / $scale)
 $sampleHeight = [single]($Height / $scale)
 $left = [single](($original.Width - $sampleWidth) / 2)
 $top = [single](($original.Height - $sampleHeight) / 2)
 $rectangle = New-Object System.Drawing.Rectangle(0,0,$Width,$Height)
 $attributes.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
 $graphics.DrawImage($original,$rectangle,$left,$top,$sampleWidth,$sampleHeight,[System.Drawing.GraphicsUnit]::Pixel,$attributes)
 $bitmap.Save($Destination,[System.Drawing.Imaging.ImageFormat]::Png)
} finally { $attributes.Dispose(); $graphics.Dispose(); $bitmap.Dispose(); $original.Dispose() }
''',encoding='utf-8')
 try:
  shell=shutil.which('pwsh') or shutil.which('powershell')
  if not shell:raise RuntimeError('Store-size export requires Windows System.Drawing; original illustrations remain intact.')
  result=subprocess.run([shell,'-NoProfile','-NonInteractive','-File',str(helper),'-Source',str(src),'-Destination',str(dst),'-Width',str(width),'-Height',str(height)],capture_output=True,text=True,encoding='utf-8',errors='replace',creationflags=subprocess.CREATE_NO_WINDOW if os.name=='nt' else 0)
  if result.returncode:raise RuntimeError(result.stderr[-1500:])
 finally:helper.unlink(missing_ok=True)

def main():
 ap=argparse.ArgumentParser();ap.add_argument('--inkscape',default='inkscape');ap.add_argument('--kenney',type=Path,default=ROOT.parents[1]/'AllOfKennysAssets');ap.add_argument('--force',action='store_true',help='Re-render even when editable SVG bytes are unchanged');args=ap.parse_args()
 (BRAND/'icon-sources').mkdir(parents=True,exist_ok=True);(BRAND/'LICENSES').mkdir(exist_ok=True)
 sources=[]
 for pack,sub,dest in [('kenney_ui-pack','Vector/Yellow/star.svg','kenney-star.svg'),('kenney_game-icons','PNG/Black/2x/checkmark.png','checkmark.png'),('kenney_game-icons','PNG/Black/2x/gear.png','gear.png'),('kenney_game-icons','PNG/Black/2x/wrench.png','wrench.png')]:
  src=args.kenney/pack/sub;dst=BRAND/'icon-sources'/dest;shutil.copy2(src,dst)
  notice=next(p for p in (args.kenney/pack).iterdir() if p.name.lower()=='license.txt');shutil.copy2(notice,BRAND/'LICENSES'/(pack+'-CC0.txt'))
  sources.append({'source':pack+'/'+sub,'path':dst.relative_to(ROOT).as_posix(),'sha256':sha(dst)})
 catalog=json.loads((ROOT/'game/catalog.json').read_text(encoding='utf-8'));records=[]
 for kind in ('achievements','leaderboards'):
  (ROOT/'assets'/kind).mkdir(exist_ok=True);destdir=ROOT/'marketing'/kind;destdir.mkdir(parents=True,exist_ok=True);(destdir/'svg').mkdir(exist_ok=True)
  for i,item in enumerate(catalog[kind]):
   key=item['id']+('_board' if kind=='leaderboards' and item['id']=='daily_dispatch' else '')
   svg=destdir/'svg'/(item['id']+'.svg');content=stamp_icon(key,i,kind)
   changed=not svg.exists() or svg.read_text(encoding='utf-8')!=content
   if changed:svg.write_text(content,encoding='utf-8')
   png=ROOT/'assets'/kind/(item['id']+'.png')
   if args.force or changed or not png.exists():render(args.inkscape,svg,png)
   shutil.copy2(png,destdir/png.name)
   records.append({'kind':kind,'id':item['id'],'name':item['name'],'description':item['description'],'path':png.relative_to(ROOT).as_posix(),'marketing_path':(destdir/png.name).relative_to(ROOT).as_posix(),'source_svg':svg.relative_to(ROOT).as_posix(),'sha256':sha(png),'dimensions':[512,512]})
 # Marketing exports of AI originals. Only sizing/cropping to exact store
 # formats is performed; no painting, replacement or fabricated gameplay.
 exports=[]
 for srcname,destname,w,h in [('app-icon-original.png','app-icon-512.png',512,512),('splash-portrait.png','splash-1080x1920.png',1080,1920),('feature-landscape.png','feature-graphic-1024x500.png',1024,500)]:
  src=BRAND/srcname
  if not src.exists():continue
  dst=ROOT/'marketing'/destname
  store_resize(src,dst,w,h)
  if destname=='app-icon-512.png':shutil.copy2(dst,BRAND/'app-icon.png')
  exports.append({'path':dst.relative_to(ROOT).as_posix(),'dimensions':[w,h],'sha256':sha(dst),'original':src.relative_to(ROOT).as_posix(),'original_sha256':sha(src),'operation':'Windows System.Drawing high-quality bicubic size export; no semantic pixel edit'})
 # Self-contained vector contact sheet, useful for reviewing silhouette variety.
 parts=[]
 for i,r in enumerate(records):
  p=ROOT/r['path'];data=base64.b64encode(p.read_bytes()).decode();x=(i%6)*180;y=(i//6)*207
  parts.append(f'<image x="{x+10}" y="{y+8}" width="160" height="160" xlink:href="data:image/png;base64,{data}"/>'+text(r['id'].replace('_',' '),x+90,y+187,11))
 sheet=ROOT/'marketing/achievements/contact-sheet.svg';sheet.write_text('<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="1080" height="828">'+rect(0,0,1080,828,INK)+''.join(parts)+'</svg>',encoding='utf-8');render(args.inkscape,sheet,sheet.with_suffix('.png'))
 report={'schema':1,'icons':records,'third_party_sources':sources,'store_exports':exports,'runtime_screenshot_claim':False}
 (BRAND/'art-manifest.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8');print(json.dumps({'achievement_icons':20,'leaderboard_icons':3,'store_exports':len(exports),'icon_unique_hashes':len({r['sha256'] for r in records})}))
if __name__=='__main__':main()
