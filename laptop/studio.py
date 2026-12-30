import sys
import threading
import tkinter as tk
from datetime import datetime
from tkinter import filedialog
import serial
from serial.tools.list_ports import comports
import duo
from camera_view import Decoder, BAUD
from portrait import Artist, packet, preview, seconds, ROOT, np, cv

UI=ROOT/'ui' if (ROOT/'ui'/'logo.png').exists() else ROOT   # also works if the files were copied next to studio.py
WIDE,HIGH=1160,620                 # window size before scaling
PW,PH=404,303                      # picture size before scaling (4:3)
INK,TOMATO,GREEN,ORANGE,TEAL='#4A2608','#C8412A','#3F7A3A','#B85608','#2B7480'
CHEESE,CREAM,PAPER,SOFT,GREY='#FFD84D','#FFF3C4','#FFFFFF','#7A4416','#B9AE9F'

# Messages from portrait.py and duo.py, in English for the window.
ENGLISH=[('Jalur kosong. Ulangi foto.','No lines found. Take the photo again.'),
 ('Gunakan foto asli, bukan preview garis.','Use a real photo, not a line drawing.'),
 ('Duo perlu dua wajah jelas. Posisikan satu di kiri dan satu di kanan.','Duo needs two clear faces, one on the left and one on the right.'),
 ('Beri jarak antara kedua wajah agar tidak tumpang tindih.','Leave some space between the two faces.'),
 ('Frame garis. Aktifkan SW3 di board kamera atau kembali ke live.','This is an edge picture. Turn SW3 on at the camera board, then try again.'),
 ('Pastikan satu wajah terlihat jelas, cukup dekat dan terang.','No clear face found. Come closer and add more light.'),
 ('Ada dua wajah yang sama besar. Pakai Duo, atau minta yang lain mundur.','Two faces have the same size. Use Duo, or ask one person to step back.'),
 ('Dekatkan wajah ke kamera.','Come closer to the camera.'),
 ('Jumlah titik di luar kapasitas','The drawing has too many points'),
 ('Koordinat invalid','A point is outside the paper'),
 ('Wajah kiri terlalu kecil. Dekatkan ke kamera.','The left face is too small. Come closer.'),
 ('Wajah kanan terlalu kecil. Dekatkan ke kamera.','The right face is too small. Come closer.'),
 ('Wajah kiri kurang jelas.','The left face is not clear.'),
 ('Wajah kanan kurang jelas.','The right face is not clear.')]

def english(error):
    text=str(error)
    for a,b in ENGLISH: text=text.replace(a,b)
    return text

# ---------- drawing helpers: smooth round boxes made with OpenCV ----------
def bgr(colour): return [int(colour[i:i+2],16) for i in (5,3,1)]

def rounded(w,h,r):
    """Smooth mask of a round box, 0 to 1."""
    k=4
    m=np.zeros((h*k,w*k),np.uint8)
    r=min(r,w//2,h//2)*k
    cv.rectangle(m,(r,0),(w*k-r-1,h*k-1),255,-1)
    cv.rectangle(m,(0,r),(w*k-1,h*k-r-1),255,-1)
    for x in (r,w*k-r-1):
        for y in (r,h*k-r-1): cv.circle(m,(x,y),r,255,-1)
    return cv.resize(m,(w,h),interpolation=cv.INTER_AREA).astype(np.float32)/255

def paint(img,x,y,mask,colour,alpha=1.):
    """Put a colour through a mask on a BGR picture."""
    h,w=mask.shape
    part=img[y:y+h,x:x+w]
    m=(mask[:part.shape[0],:part.shape[1]]*alpha)[...,None]
    part[:]=(part*(1-m)+np.array(bgr(colour),np.float32)*m).round().astype(np.uint8)

def picture(name,height):
    """Read a picture from the ui folder. None if it is missing."""
    try: a=cv.imdecode(np.fromfile(UI/name,np.uint8),cv.IMREAD_UNCHANGED)
    except OSError: return None
    if a is None: return None
    return cv.resize(a,(round(a.shape[1]*height/a.shape[0]),height),interpolation=cv.INTER_AREA)

def paste(img,a,x,y):
    if a is None: return
    h,w=a.shape[:2]
    m=a[...,3:].astype(np.float32)/255
    img[y:y+h,x:x+w]=(img[y:y+h,x:x+w]*(1-m)+a[...,:3]*m).round().astype(np.uint8)

def photo(a):
    """OpenCV picture to a Tk picture (also with a transparent background)."""
    if a.ndim==3 and a.shape[2]==4: return tk.PhotoImage(data=cv.imencode('.png',a)[1].tobytes(),format='png')
    if a.ndim==3: return tk.PhotoImage(data=b'P6 %d %d 255\n'%(a.shape[1],a.shape[0])+a[...,::-1].tobytes(),format='PPM')
    return tk.PhotoImage(data=b'P5 %d %d 255\n'%(a.shape[1],a.shape[0])+a.tobytes(),format='PPM')

class Button:
    """Round button on the canvas."""
    def __init__(self,app,x,y,w,h,text,command,fill=TOMATO,ink=PAPER,size=14,depth=3,anchor='center'):
        self.app,self.command,self.on=app,command,True
        c,k=app.canvas,app.k
        self.w,self.h,self.depth=k(w),k(h),k(depth)
        self.x,self.y=k(x),k(y)
        self.tag='b%d'%id(self)
        self.pic=c.create_image(self.x,self.y,anchor='nw',tags=self.tag)
        tx=self.x+(self.w//2 if anchor=='center' else k(12))
        self.label=c.create_text(tx,self.y+self.h//2,text=text,font=app.font(size),tags=self.tag,anchor=anchor)
        self.down=False
        self.style(fill,ink)
        c.tag_bind(self.tag,'<Enter>',lambda e:self.look(True))
        c.tag_bind(self.tag,'<Leave>',lambda e:self.look(False))
        c.tag_bind(self.tag,'<ButtonPress-1>',self.press)
        c.tag_bind(self.tag,'<ButtonRelease-1>',self.release)

    def style(self,fill,ink):
        def make(colour,shade):
            m=rounded(self.w,self.h,self.app.k(11))
            full=self.h+self.depth
            low,top=np.zeros((full,self.w)),np.zeros((full,self.w))
            low[self.depth:]=m                     # the darker edge below
            top[:self.h]=m
            alpha=top+low*(1-top)
            part=(top/np.maximum(alpha,1e-6))[...,None]
            a=np.dstack([np.array(bgr(shade))*(1-part)+np.array(bgr(colour))*part,alpha*255])
            return photo(a.round().astype(np.uint8))
        def mix(colour,other,t):
            a,b=np.array(bgr(colour)),np.array(bgr(other))
            q=(a*(1-t)+b*t).astype(int)
            return '#%02x%02x%02x'%(q[2],q[1],q[0])
        self.ink=ink
        self.pics=[make(fill,mix(fill,'#3A1D06',.38)),make(mix(fill,'#FFFFFF',.16),mix(fill,'#3A1D06',.38)),make('#E9E1D3','#CFC4B2')]
        self.look(False)

    def look(self,hover):
        c=self.app.canvas
        c.itemconfigure(self.pic,image=self.pics[2 if not self.on else int(hover)])
        c.itemconfigure(self.label,fill=self.ink if self.on else '#8C7F6E')
        c.configure(cursor='hand2' if hover and self.on else '')

    def move(self,down):
        if down!=self.down:
            self.app.canvas.move(self.tag,0,self.app.k(2)*(1 if down else -1))
            self.down=down

    def press(self,event):
        if self.on: self.move(True)

    def release(self,event):
        if not self.down: return
        self.move(False)
        inside=self.x<=event.x<self.x+self.w and self.y<=event.y<self.y+self.h+self.depth
        if self.on and inside: self.command()

    def enable(self,on):
        self.on=bool(on)
        self.look(False)

    def text(self,value): self.app.canvas.itemconfigure(self.label,text=value)

class Choice(Button):
    """Round box that opens a small menu."""
    def __init__(self,app,x,y,w,h,values,value='',command=None,empty='Choose'):
        self.values,self.value,self.changed,self.empty=list(values),value,command,empty
        super().__init__(app,x,y,w,h,'',self.open,CREAM,INK,12,2,'w')
        self.arrow=app.canvas.create_text(self.x+self.w-app.k(14),self.y+self.h//2,text='▾',font=('Segoe UI',-app.k(13)),fill=SOFT,tags=self.tag)
        self.set(value)

    def get(self): return self.value

    def set(self,value):
        self.value=value
        self.text(value or self.empty)

    def pick(self,value):
        self.set(value)
        if self.changed: self.changed()

    def open(self):
        menu=tk.Menu(self.app.root,tearoff=0,font=self.app.font(13),bg=PAPER,fg=INK,activebackground=CHEESE,activeforeground=INK,bd=1)
        for value in self.values: menu.add_command(label=value,command=lambda v=value:self.pick(v))
        if not self.values: menu.add_command(label='No port found',state='disabled')
        c=self.app.canvas
        try: menu.tk_popup(c.winfo_rootx()+self.x,c.winfo_rooty()+self.y+self.h)
        finally: menu.grab_release()

class Segment:
    """A row of buttons where one is chosen."""
    def __init__(self,app,x,y,w,h,values,value,command):
        self.value,self.command=value,command
        gap=6
        one=(w-gap*(len(values)-1))/len(values)
        self.buttons={v:Button(app,x+i*(one+gap),y,one,h,v,lambda v=v:self.pick(v),CREAM,INK,12,2) for i,v in enumerate(values)}
        self.paint()

    def get(self): return self.value

    def paint(self):
        for v,b in self.buttons.items(): b.style(*((TOMATO,PAPER) if v==self.value else (CREAM,INK)))

    def pick(self,value):
        self.value=value
        self.paint()
        self.command()

class Studio:
    def __init__(self,root):
        self.root=root
        root.title('Say Cheese!')
        root.resizable(False,False)
        self.scale=min(2.,max(.75,min(root.winfo_screenwidth()/1200,root.winfo_screenheight()/740)))
        self.artist=Artist()
        self.cam=None
        self.fresh=self.camerr=None
        self.latest=self.source=self.data=None
        k=self.k
        self.canvas=tk.Canvas(root,width=k(WIDE),height=k(HIGH),highlightthickness=0,bd=0,bg='#FFC04D')
        self.canvas.pack()
        root.geometry('+%d+0'%max(0,(root.winfo_screenwidth()-k(WIDE))//2))   # top of the screen: the taskbar must not cover the message line
        self.background()
        self.controls()
        self.views=[self.canvas.create_image(k(x),k(142),anchor='nw') for x in (286,726)]
        self.pics=[None,None]
        self.empty(0)
        self.empty(1)
        self.refresh()
        self.change_mode()
        self.say('Choose the camera port and click Go live, or open a photo.')
        root.protocol('WM_DELETE_WINDOW',self.close)
        self.poll()

    # ---------- window ----------
    def k(self,v): return round(v*self.scale)

    def font(self,size): return (FONT,-self.k(size)) if FONT=='SayCheeseUI' else (FONT,-self.k(size),'bold')

    def background(self):
        k=self.k
        a=picture('bg.jpg',k(HIGH)+k(40))
        img=np.full((k(HIGH),k(WIDE),3),bgr('#FFC04D'),np.uint8)
        if a is not None: img=cv.resize(a[...,:3],(k(WIDE),k(HIGH)),interpolation=cv.INTER_AREA)
        def card(x,y,w,h,head=None,colour=TOMATO,r=16):
            m=rounded(k(w),k(h),k(r))
            paint(img,k(x),k(y)+k(6),m,'#C97A1A')
            paint(img,k(x),k(y),m,PAPER)
            if head:
                m=m.copy()
                m[k(head):]=0
                paint(img,k(x),k(y),m,colour)
        card(20,96,236,466,36,ORANGE)
        card(276,96,424,359,36,TOMATO)
        card(716,96,424,359,36,GREEN)
        card(276,471,424,91)
        card(716,471,424,91)
        card(20,578,1120,30,r=12)
        logo=picture('logo.png',k(76))
        paste(img,logo,k(24),k(9))
        mouse=picture('mouse.png',k(84))
        if mouse is not None: paste(img,mouse,k(1040),k(8))
        self.back=photo(img)
        c=self.canvas
        c.create_image(0,0,image=self.back,anchor='nw')
        if logo is None: c.create_text(k(28),k(48),text='Say Cheese!',font=self.font(44),fill=TOMATO,anchor='w')
        c.create_text(k(1022),k(38),text='Your photo, drawn by a robot',font=self.font(19),fill=INK,anchor='e')
        c.create_text(k(1022),k(64),text='Team 18  ·  Hardware Design & Lab',font=self.font(14),fill=SOFT,anchor='e')
        for x,text in ((36,'Settings'),(292,'1.  Smile!'),(732,'2.  Your drawing')):
            c.create_text(k(x),k(114),text=text,font=self.font(17),fill=PAPER,anchor='w')
        self.badges=[c.create_text(k(x),k(114),text='',font=self.font(13),fill=PAPER,anchor='e') for x in (684,1124)]
        self.status=c.create_text(k(36),k(593),text='',font=self.font(13),fill=INK,anchor='w')

    def controls(self):
        c,k=self.canvas,self.k
        def label(x,y,text): return c.create_text(k(x),k(y),text=text,font=self.font(11),fill=SOFT,anchor='w')
        label(36,145,'CAMERA PORT')
        self.cport=Choice(self,34,154,122,28,[])
        Button(self,162,154,80,28,'Refresh',self.refresh,CREAM,INK,12,2)
        self.livebtn=Button(self,34,190,208,34,'Go live',self.connect,TEAL,PAPER,15)
        Button(self,34,234,120,28,'Open photo',self.open,CREAM,INK,12,2)
        Button(self,160,234,82,28,'Sample',lambda:self.load(ROOT/'demo.pgm'),CREAM,INK,12,2)
        label(36,280,'HOW MANY PEOPLE')
        self.people=Segment(self,34,289,208,30,('Single','Duo','Auto'),'Single',self.change_people)
        label(36,337,'DRAWING STYLE')
        self.style=Segment(self,34,346,208,30,('Original','Cartoonize'),'Cartoonize',self.change_mode)
        # Cartoon details. Each person has their own set: 0 = left face, 1 = right face.
        self.personal=[dict(curls='Auto',glasses='Auto',tongue='Auto') for _ in range(2)]
        label(36,395,'HAIR LINES')
        self.hair=Choice(self,34,404,100,27,('On','Off'),'On',self.render)
        label(144,395,'EDIT FACE')
        self.side=Choice(self,142,404,100,27,('Left','Right'),'Left',self.bind_side)
        label(36,447,'CURLY HAIR')
        self.curls=Choice(self,34,456,100,27,('Auto','Yes','No'),'Auto',self.detail)
        label(144,447,'GLASSES')
        self.glasses=Choice(self,142,456,100,27,('Auto','Yes','No'),'Auto',self.detail)
        label(36,499,'TONGUE OUT')
        self.tongue=Choice(self,34,508,100,27,('Auto','No','Left','Right'),'Auto',self.detail)
        self.savebtn=Button(self,142,508,100,27,'Save files',self.save,CREAM,INK,12,2)
        self.shotbtn=Button(self,292,487,392,56,'Take photo',self.capture,TOMATO,PAPER,25,5)
        label(734,487,'MOTOR PORT')
        self.mport=Choice(self,732,498,122,34,[])
        self.sendbtn=Button(self,868,487,256,56,'Draw it!',self.send,GREEN,PAPER,25,5)

    def say(self,text,bad=False):
        c=self.canvas
        c.itemconfigure(self.status,text=text,fill=TOMATO if bad else INK,font=self.font(13))
        box=c.bbox(self.status)
        if box and box[2]-box[0]>self.k(1088):      # long text: smaller, so that it stays inside
            c.itemconfigure(self.status,font=self.font(max(9,13*self.k(1088)/(box[2]-box[0]))))

    def badge(self,i,text): self.canvas.itemconfigure(self.badges[i],text=text)

    def refresh(self):
        ports=[p.device for p in comports()]
        for box in (self.cport,self.mport):
            box.values=ports
            if box.get() not in ports: box.set('')

    def show(self,i,a):
        w,h=self.k(PW),self.k(PH)
        scale=min(w/a.shape[1],h/a.shape[0])
        b=cv.resize(a,(min(w,round(a.shape[1]*scale)),min(h,round(a.shape[0]*scale))),interpolation=cv.INTER_AREA if scale<1 else cv.INTER_LINEAR)
        tile=np.full((h,w),255,np.uint8)
        x,y=(w-b.shape[1])//2,(h-b.shape[0])//2
        tile[y:y+b.shape[0],x:x+b.shape[1]]=b
        self.put(i,photo(tile))

    def put(self,i,img):
        self.canvas.itemconfigure(self.views[i],image=img)
        self.pics[i]=img                           # keep it, or Tk forgets the picture
        self.canvas.delete('empty%d'%i)

    def empty(self,i):
        """Card without a picture yet."""
        k=self.k
        w,h=k(PW),k(PH)
        img=np.full((h,w,3),bgr('#FFEDA6'),np.uint8)
        step=k(18)
        for r,y in enumerate(range(0,h+step,step)):
            for x in range(step//2*(r%2),w+step,step): cv.circle(img,(x,y),max(1,k(2.4)),bgr('#FFD766'),-1,cv.LINE_AA)
        a=picture(('mouse.png','booth.png')[i],k(196))
        if a is not None: paste(img,a,(w-a.shape[1])//2,k(26))
        self.put(i,photo(img))
        x,_=self.canvas.coords(self.views[i])
        self.canvas.create_text(x+w//2,k(142+258),text=('Look at the mouse!','The robot will draw this')[i],font=self.font(19),fill=INK,tags='empty%d'%i)

    # ---------- camera ----------
    def stop(self):
        cam,self.cam=self.cam,None
        if cam:
            self.reader.join(1)                    # the reader stops first, then the port closes
            cam.close()
        self.fresh=self.camerr=None
        self.cport.enable(True)
        self.livebtn.text('Go live')
        self.shotbtn.enable(False)
        self.badge(0,'')

    def reset(self):
        self.data=None
        self.sendbtn.enable(False)
        self.savebtn.enable(False)
        self.badge(1,'')
        self.empty(1)

    def connect(self):
        self.stop()
        try:
            if not self.cport.get(): raise ValueError('Choose the camera port first.')
            cam=serial.Serial(self.cport.get(),BAUD,timeout=0.05)
            # The camera sends 200 KB each second. The normal Windows buffer (4 KB) is full in 20 ms.
            if hasattr(cam,'set_buffer_size'): cam.set_buffer_size(rx_size=1<<20)
            self.cam=cam
            self.cport.enable(False)
            self.livebtn.text('Restart camera')
            self.latest=self.source=None
            self.reset()
            self.empty(0)
            self.say('Waiting for the camera...')
            self.reader=threading.Thread(target=self.read,args=(cam,),daemon=True)
            self.reader.start()
        except Exception as e: self.say(english(e),True)

    def read(self,cam):
        # Own thread: the camera data is still read while the window is busy.
        decoder=Decoder()
        try:
            while self.cam is cam:
                frames=decoder.feed(cam.read(max(1,cam.in_waiting)))
                if frames and self.cam is cam: self.fresh=frames[-1][1]
        except Exception as e:
            if self.cam is cam: self.camerr=str(e)

    def poll(self):
        if self.cam:
            if self.camerr:
                e=self.camerr
                self.stop()
                self.say(e,True)
            elif self.fresh is not None:
                pixels,self.fresh=self.fresh,None
                first=self.latest is None
                self.latest=np.frombuffer(pixels,np.uint8).reshape(240,320)
                self.show(0,self.latest)
                if first:
                    self.shotbtn.enable(True)
                    self.badge(0,'LIVE')
                    self.say('Look at the mouse and smile, then click Take photo.')
        self.root.after(20,self.poll)

    def capture(self):
        if self.cam and self.latest is not None:
            self.source=self.latest.copy()
            self.stop()
            self.render()
        else: self.say('Wait until the live picture appears.',True)

    def open(self):
        f=filedialog.askopenfilename(title='Open a photo',filetypes=[('Photo','*.pgm *.png *.jpg *.jpeg *.bmp')])
        if f: self.load(f)

    def load(self,f):
        try:
            a=cv.imdecode(np.fromfile(f,dtype=np.uint8),cv.IMREAD_GRAYSCALE)
            if a is None: raise ValueError('This file is not a photo.')
            if max(a.shape)>1200:
                scale=1200/max(a.shape)
                a=cv.resize(a,None,fx=scale,fy=scale,interpolation=cv.INTER_AREA)
            self.stop()
            self.source=a
            self.render()
        except Exception as e: self.say(english(e),True)

    # ---------- choices ----------
    def bind_side(self):
        now=self.personal[int(self.side.get()=='Right')]
        for name in now: getattr(self,name).set(now[name])

    def detail(self):
        now=self.personal[int(self.side.get()=='Right')]
        for name in now: now[name]=getattr(self,name).get()
        self.render()

    def change_people(self):
        self.side.set('Left')
        self.bind_side()
        self.change_mode()

    def change_mode(self):
        cartoon=self.style.get()=='Cartoonize'
        for box in (self.curls,self.glasses,self.tongue): box.enable(cartoon)
        self.side.enable(cartoon and self.people.get()!='Single')
        if self.source is not None: self.render()
        elif not self.cam:
            self.shotbtn.enable(False)
            self.sendbtn.enable(False)
            self.savebtn.enable(False)

    # ---------- drawing ----------
    def render(self):
        if self.source is None: return
        self.reset()
        self.show(0,self.source)
        try:
            cartoon=self.style.get()=='Cartoonize'
            choice={'Auto':None,'Yes':True,'No':False}
            tongue={'Auto':'Auto','No':'Tidak','Left':'Kiri','Right':'Kanan'}
            settings=[dict(curls=choice[p['curls']],glasses=choice[p['glasses']],tongue=tongue[p['tongue']]) for p in self.personal]
            points,count=duo.render(self.artist,self.source,self.people.get(),self.hair.get()=='On',cartoon,settings)
            if count==1 and self.people.get()=='Auto':
                self.side.set('Left')
                self.bind_side()
            self.side.enable(count==2 and cartoon)
            self.drawing=preview(points)
            self.data=packet(points)
            self.show(1,self.drawing)
            t=round(seconds(points))
            self.badge(1,'about %d min %02d s'%(t//60,t%60) if t>=60 else 'about %d s'%t)
            self.say('%s, %s, %d lines. Check the drawing, then click Draw it!'%('2 faces' if count==2 else '1 face',self.style.get(),sum(not q[0] for q in points)))
            self.sendbtn.enable(True)
            self.savebtn.enable(True)
        except Exception as e: self.say(english(e),True)

    def save(self):
        if self.data is None: return
        try:
            out=ROOT/'hasil'/datetime.now().strftime('%Y%m%d-%H%M%S-%f')
            out.mkdir(parents=True)
            cv.imencode('.pgm',self.source)[1].tofile(out/'foto.pgm')
            cv.imencode('.png',self.drawing)[1].tofile(out/'preview.png')
            (out/'gambar.pb').write_bytes(self.data)
            self.say('Saved in the folder hasil / '+out.name)
        except Exception as e: self.say(str(e),True)

    def send(self):
        port=self.mport.get()
        if not port or port==self.cport.get():
            self.say('Choose the motor port. It must be different from the camera port.',True)
            return
        if self.data is None: return
        try:
            # 'PG' = store and draw at once; 'PB' = only store, then wait for BTN U.
            data=b'PG'+self.data[2:]
            with serial.Serial(port,115200,write_timeout=3) as s:
                if s.write(data)!=len(data): raise IOError('The transfer stopped too early.')
                s.flush()
            self.say('Sent! The robot starts to draw. If it does not move, check LED4 on the motor board and send again. BTN C stops it.')
        except Exception as e: self.say(str(e),True)

    def close(self):
        self.stop()
        self.root.destroy()

FONT='Segoe UI'

def prepare():
    """Windows: sharp window on a scaled screen, and our own font for this program only."""
    if sys.platform!='win32': return
    import ctypes
    try: ctypes.windll.shcore.SetProcessDpiAwareness(1)
    except Exception: pass
    try: ctypes.windll.gdi32.AddFontResourceExW(str(UI/'SayCheeseUI.ttf'),0x10,0)
    except Exception: pass

if __name__=='__main__':
    from tkinter import font as tkfont
    prepare()
    root=tk.Tk()
    if 'SayCheeseUI' in tkfont.families(root): FONT='SayCheeseUI'
    Studio(root)
    root.mainloop()
