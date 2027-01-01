from pathlib import Path
import os,sys,json,uuid,subprocess,time,ctypes
from PIL import Image,ImageDraw
import win32gui,win32process,win32con,win32ui,win32api
root=Path.cwd()
test=root/'sandbox'
samples=root/'samples'
samples.mkdir(exist_ok=True)
def setup():
 entries=[]
 for i,color in enumerate(['#136d68','#b34734','#505fb5','#2879aa','#d9a33d','#bc6081','#178369','#5883b3','#8c5166','#8c9950','#748d98','#7851b3']):
  name='sample-%02d.png'%(i+1)
  f=samples/name
  im=Image.new('RGB',(450,300),color)
  d=ImageDraw.Draw(im)
  d.ellipse((220,25,290,95),fill='#ffeec8')
  d.polygon([(0,250),(150,75),(360,300),(0,300)],fill='#20354d')
  d.polygon([(70,300),(325,125),(450,247),(450,300)],fill='#86b8a0')
  im.save(f)
  msg=i==4
  entries.append(json.dumps(dict(id=str(uuid.uuid4()),fileName='周六上午九点，湖边集合。' if msg else name,
   fileSize=f.stat().st_size,fileType='text' if msg else 'image',isMessage=msg,path=None if msg else str(f),savedToGallery=False,
   senderAlias='Demo',timestamp='2026-08-03T04:50:00.000Z')))
 data=dict(version=2,alias='Sample PC',theme='dark',locale='zh-CN',port=54983,
  enable_animations=False,window_offset_x=40.0,window_offset_y=40.0,window_width=900.0,window_height=600.0,save_window_placement=True,whats_new='1.19.1',
  quick_save=False,receive_history=entries,destination=str(samples),minimize_to_tray=False)
 (test/'settings.json').write_text(json.dumps({'flutter.ls_'+k:v for k,v in data.items()}),encoding='utf8')
 p=subprocess.Popen([str(test/'localsend_app.exe')],cwd=test)
 (root/'testpid').write_text(str(p.pid))
def hwnd():
 pid=int((root/'testpid').read_text())
 handles=[]
 win32gui.EnumWindows(lambda h,_:handles.append(h) if win32process.GetWindowThreadProcessId(h)[1]==pid and win32gui.IsWindowVisible(h) else None,None)
 return max(handles,key=lambda h:win32gui.GetClientRect(h)[2])
def snap(h,name):
 l,t,w,b=win32gui.GetClientRect(h)
 dc=win32gui.GetWindowDC(h)
 mem=win32ui.CreateDCFromHandle(dc)
 buf=mem.CreateCompatibleDC()
 bmp=win32ui.CreateBitmap()
 bmp.CreateCompatibleBitmap(mem,w,b)
 buf.SelectObject(bmp)
 ctypes.windll.user32.PrintWindow(h,buf.GetSafeHdc(),3)
 im=Image.frombuffer('RGB',(w,b),bmp.GetBitmapBits(True),'raw','BGRX',0,1)
 im.thumbnail((1024,820))
 im.save(root/(name+'.png'))
 win32gui.DeleteObject(bmp.GetHandle());buf.DeleteDC();mem.DeleteDC();win32gui.ReleaseDC(h,dc)
 print(w,b,im.size)

if os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted':
 raise SystemExit('Requires a disposable hosted runner')
u=ctypes.windll.user32
u.SetProcessDPIAware()
setup()
time.sleep(6)
h=hwnd()
child=win32gui.GetWindow(h,win32con.GW_CHILD)
win32gui.SetWindowPos(h,win32con.HWND_NOTOPMOST,0,0,900,600,win32con.SWP_SHOWWINDOW)
time.sleep(1)
snap(h,'history')
im=Image.open('history.png')
def locate(color):
 points=[(x,y) for y in range(0,im.height,2) for x in range(0,im.width,2) if im.getpixel((x,y))==color]
 assert points, color
 return points[len(points)//2]
x,y=locate((19,109,104))
x2,y2=locate((179,71,52))
def click(x,y):
 win32api.SetCursorPos(win32gui.ClientToScreen(child,(x,y)))
 time.sleep(.15)
 win32api.mouse_event(2,0,0,0,0)
 time.sleep(.12)
 win32api.mouse_event(4,0,0,0,0)
 time.sleep(.2)
click(x,y)
win32api.keybd_event(0x11,0,0,0)
click(x2,y2)
win32api.keybd_event(0x11,0,2,0)
time.sleep(.3)
snap(h,'selected')
def sweep(sx,sy,ex,ey,name):
 win32api.SetCursorPos(win32gui.ClientToScreen(child,(sx,sy)))
 time.sleep(.12)
 win32api.mouse_event(2,0,0,0,0)
 try:
  for j in range(1,9):
   win32api.SetCursorPos(win32gui.ClientToScreen(child,(sx+(ex-sx)*j//8,sy+(ey-sy)*j//8)))
   time.sleep(.06)
  snap(h,name)
 finally:
  win32api.mouse_event(4,0,0,0,0)
 time.sleep(.25)
def first_edge(frame):
 return min(px for px in range(frame.width) if frame.getpixel((px,y))==(19,109,104))
def border(frame, left):
 return [frame.getpixel((left+i,y+12)) for i in range(-5,0)]
def saved_width():
 return json.loads((test/'settings.json').read_text(encoding='utf8')).get('flutter.history_panel_width')

# Leave room to move the divider without hitting the receive panel's minimum.
# Keep both images selected throughout the resize, reset and window restoration.
win32gui.SetWindowPos(h,win32con.HWND_NOTOPMOST,0,0,1000,600,win32con.SWP_SHOWWINDOW)
time.sleep(.6)
snap(h,'split-start')
before=Image.open('split-start.png')
left=first_edge(before)
assert saved_width() is None
# The first colored pixel is 19 px inside history. A 9 px resize handle
# immediately precedes history, so its center is another 4 px to the left.
grip=left-19-4
sweep(grip,y,grip-88,y,'split-drag')
during=Image.open('split-drag.png')
new_left=first_edge(during)
saved=saved_width()
print('History divider:',left,'->',new_left,'saved width:',saved)
assert left-new_left>=40, (left,new_left)
assert saved is not None and abs(saved-(during.width-new_left+19))<=3, saved
# Double-click the relocated divider, keeping both presses within 300 ms.
win32api.SetCursorPos(win32gui.ClientToScreen(child,(new_left-19-4,y)))
time.sleep(.15)
for _ in range(2):
 win32api.mouse_event(2,0,0,0,0)
 time.sleep(.04)
 win32api.mouse_event(4,0,0,0,0)
 time.sleep(.07)
time.sleep(.45)
snap(h,'split-reset')
assert saved_width() is None
assert abs(first_edge(Image.open('split-reset.png'))-left)<=1
win32gui.SetWindowPos(h,win32con.HWND_NOTOPMOST,0,0,900,600,win32con.SWP_SHOWWINDOW)
time.sleep(.6)
snap(h,'split-restored')
restored=Image.open('split-restored.png')
selected=Image.open('selected.png')
edge=first_edge(im)
second=min(px for px in range(im.width) if im.getpixel((px,y2))==(179,71,52))
for px in (edge,second):
 assert border(restored,px)==border(selected,px)!=border(im,px)
print('History live resize, saved width, double-click reset and selection retention passed')
sweep(edge-15, y, edge+70, y+35,'gutter')
snap(h,'one')
sweep(edge+99, 25, x2, y+30,'header')
snap(h,'two')
one=Image.open('one.png')
two=Image.open('two.png')
assert border(one,edge)!=border(im,edge) and border(one,second)==border(im,second)
assert border(two,edge)!=border(im,edge) and border(two,second)!=border(im,second)
x3,y3=locate((80,95,181))
old=win32gui.GetCursorPos()
def drop(x,y,mode):
 x,y=win32gui.ClientToScreen(child,(x,y))
 p=subprocess.Popen([str(root/'receiver.exe'),mode])
 # A WPF window can have a title before its editor is on screen. Wait
 # until the intended drop point actually belongs to this receiver.
 for _ in range(100):
  time.sleep(.06)
  target=win32gui.FindWindow(None,'Local drop test')
  if not target or not win32gui.IsWindowVisible(target): continue
  if win32process.GetWindowThreadProcessId(target)[1]!=p.pid: continue
  l,t,r,b=win32gui.GetWindowRect(target)
  tx,ty=(l+r)//2,(t+b)//2
  hit=win32gui.WindowFromPoint((tx,ty))
  if hit and win32process.GetWindowThreadProcessId(hit)[1]==p.pid: break
 else:
  raise AssertionError(f'{mode} receiver did not become a visible drop target')
 assert win32gui.WindowFromPoint((x,y)) in [child,h]
 def move(a,b):
  win32api.SetCursorPos((a,b));time.sleep(.075)
 move(x,y)
 win32api.mouse_event(2,0,0,0,0)
 try:
  time.sleep(.15);move(x+10,y)
  time.sleep(.35)
  for j in range(1,13):
   move(x+int((tx-x)*j/12),y+int((ty-y)*j/12))
  time.sleep(.3)
  print('over target',win32gui.WindowFromPoint((tx,ty))==target,win32gui.GetCursorPos())
 finally:
  win32api.mouse_event(4,0,0,0,0);time.sleep(.25)
  win32api.SetCursorPos(old)
 snap(h,mode)
 p.wait()
drop(x,y,'files')
print((root/'drop-result.txt').read_text() if (root/'drop-result.txt').exists() else 'no drop')

assert sorted((root/'drop-result.txt').read_text().splitlines())==['sample-01.png','sample-02.png']
time.sleep(.8)
drop(x, y + 2*(y3-y), 'text')
assert (root/'text-result.txt').read_text(encoding='utf-8-sig')=='周六上午九点，湖边集合。'
print('Unicode drop into WPF TextBox passed')
