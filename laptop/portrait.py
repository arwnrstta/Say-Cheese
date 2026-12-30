from pathlib import Path
import re
import cv2 as cv
import numpy as np
import mediapipe as mp
from mediapipe.tasks.python import vision as v

ROOT = Path(__file__).resolve().parent
def options(file):
    return mp.tasks.BaseOptions(model_asset_buffer=(ROOT/file).read_bytes())

LATAR=.7    # wajah lain yang lebarnya di bawah 70% wajah utama dianggap latar belakang

def own_hair(mask,p,w,others=()):
    """Rambut orang utama saja: gumpalan rambut yang menempel di wajahnya."""
    mask=mask.squeeze().astype('uint8')
    # Rambut yang lebih dekat ke wajah lain adalah milik orang di belakang.
    y,x=np.indices(mask.shape)
    mid=(p[234]+p[454])/2
    mine=np.hypot(x-mid[0],y-mid[1])/w
    for ox,oy,ow in others:
        theirs=np.hypot(x-ox,y-oy)/ow
        mask[(theirs<1.15)&(theirs<mine)]=0
    area=np.zeros_like(mask)
    cv.fillConvexPoly(area,cv.convexHull(np.rint(p).astype(np.int32)),1)
    k=2*max(2,int(.13*w))+1
    area=cv.dilate(area,cv.getStructuringElement(cv.MORPH_ELLIPSE,(k,k)))
    n,label=cv.connectedComponents(mask)
    keep=np.zeros(n,bool)
    keep[np.unique(label[(area>0)&(mask>0)])]=True
    keep[0]=False
    return keep[label].astype('uint8')

class Artist:
    def __init__(self):
        self.face=v.FaceLandmarker.create_from_options(v.FaceLandmarkerOptions(
            base_options=options('face_landmarker.task'),num_faces=6))
        self.seg=v.ImageSegmenter.create_from_options(v.ImageSegmenterOptions(
            base_options=options('hair.tflite'),output_category_mask=True,output_confidence_masks=False))

    def draw(self,gray,hair=True,cartoon=False,curls=None,glasses=None,tongue="Auto"):
        if np.unique(gray).size<9:
            raise ValueError("Frame garis. Aktifkan SW3 di board kamera atau kembali ke live.")
        def image(a):
            return mp.Image(image_format=mp.ImageFormat.SRGB,data=cv.cvtColor(a,cv.COLOR_GRAY2RGB))
        frame=image(gray)
        faces=self.face.detect(frame).face_landmarks
        if not faces:
            frame=image(cv.createCLAHE(2,(6,6)).apply(gray))
            faces=self.face.detect(frame).face_landmarks
        if not faces:
            raise ValueError("Pastikan satu wajah terlihat jelas, cukup dekat dan terang.")
        # Orang di latar belakang: ambil wajah terbesar, abaikan yang jauh lebih kecil.
        sizes=[np.hypot((f[234].x-f[454].x)*gray.shape[1],(f[234].y-f[454].y)*gray.shape[0]) for f in faces]
        order=np.argsort(sizes)[::-1]
        if len(order)>1 and sizes[order[1]]>LATAR*sizes[order[0]]:
            raise ValueError("Ada dua wajah yang sama besar. Pakai Duo, atau minta yang lain mundur.")
        p=np.array([(q.x,q.y) for q in faces[order[0]]])*gray.shape[::-1]
        others=[((faces[i][234].x+faces[i][454].x)/2*gray.shape[1],(faces[i][234].y+faces[i][454].y)/2*gray.shape[0],max(1,sizes[i])) for i in order[1:]]
        w=np.linalg.norm(p[234]-p[454])
        if w<55: raise ValueError("Dekatkan wajah ke kamera.")
        if cartoon:
            from doodle import draw
            segmentation=self.seg.segment(frame) if hair else None
            mask=own_hair(segmentation.category_mask.numpy_view()==1,p,w,others).astype(bool) if hair else None
            return draw(p,mask,route,gray,curls,glasses,tongue)
        paths=[]
        def add(a,loops=2):
            for _ in range(loops):
                x,y=a[:-1],a[1:]
                a=np.vstack([a[0],np.stack([.75*x+.25*y,.25*x+.75*y],1).reshape(-1,2),a[-1]])
            paths.append(a)
        def line(ids): add(p[ids])
        # Mata dibesarkan sedikit terhadap titik tengahnya supaya jelas dengan ujung spidol.
        for eye,iris in ([33,246,161,160,159,158,157,173,133,155,154,153,145,144,163,7],468),([263,466,388,387,386,385,384,398,362,382,381,380,374,373,390,249],473):
            ids=eye+list(range(iris,iris+5))
            mid=p[eye].mean(0)
            p[ids]=mid+[EYE,EYE*TALL]*(p[ids]-mid)
        line([127,234,93,132,58,172,136,150,149,176,148,152,377,400,378,379,365,397,288,361,323,454,356])
        for eye,iris,brow in [
          ([33,246,161,160,159,158,157,173,133,155,154,153,145,144,163,7,33],468,[70,63,105,66,107,55,65,52,53,46,70]),
          ([263,466,388,387,386,385,384,398,362,382,381,380,374,373,390,249,263],473,[300,293,334,296,336,285,295,282,283,276,300])]:
            line(brow)
            # Satu mata = satu goresan: kelopak, iris (busur U dari kelopak atas), lalu pupil.
            # Mulai di atas iris dan berakhir di pupil, jadi sisa ekor pena tertutup.
            c=p[iris]
            r=np.mean(np.linalg.norm(p[iris+1:iris+5]-c,axis=1))
            loop=smooth(p[eye])
            poly=loop.astype('float32')
            t=np.linspace(-.5*np.pi,1.5*np.pi,72,endpoint=False)   # searah: atas, kanan, bawah, kiri
            ring=c+r*np.c_[np.cos(t),np.sin(t)]
            inside=np.array([cv.pointPolygonTest(poly,tuple(map(float,q)),False)>=0 for q in ring])
            half=np.arange(72)
            right=[k for k in half[:36] if inside[k]]
            left=[k for k in half[36:] if inside[k]]
            if len(right)>3 and len(left)>3:
                # bagian iris yang keluar kelopak bawah diganti garis kelopak itu sendiri
                body=np.array([ring[k] if inside[k] else loop[np.argmin(np.linalg.norm(loop-ring[k],axis=1))] for k in range(right[0],left[-1]+1)])
                k=np.argmin(np.linalg.norm(loop-body[0],axis=1))
                a=turn(loop,k)
                up=loop[loop[:,1]<=c[1]]
                top=up[np.argmin(abs(up[:,0]-c[0]))] if len(up) else c-[0,r]
                q=np.linspace(-.5*np.pi,1.5*np.pi,9)
                dot=c+.3*r*np.c_[np.cos(q),np.sin(q)]
                paths.append(np.vstack([a,body,along(a,body[-1],top),dot,c[None]]))
            else: paths.append(loop)
        line([193,122,196,3,51,45])
        line([48,64,98,97,2,326,327,294,278])          # kedua lubang hidung, satu goresan
        mouth=[61,185,40,39,37,0,267,269,270,409,291]
        inner=[291,308,415,310,311,312,13,82,81,80,191,78,61]
        lower=[61,146,91,181,84,17,314,405,321,375,291]
        whole=[smooth(p[q]) for q in (mouth,inner,lower)]  # bibir bolak-balik, satu goresan
        if np.linalg.norm(p[13]-p[14])>.028*w: whole.append(smooth(p[[291,308,324,318,402,317,14,87,178,88,95,78]]))
        paths.append(np.vstack(whole))

        got=False
        if hair:
            res=self.seg.segment(frame)
            mask=own_hair(res.category_mask.numpy_view()==1,p,w,others)
            mask=cv.morphologyEx(mask,cv.MORPH_CLOSE,np.ones((3,3),np.uint8))
            for contour in cv.findContours(mask,cv.RETR_LIST,cv.CHAIN_APPROX_SIMPLE)[0]:
                if cv.contourArea(contour)<.034*w*w or cv.pointPolygonTest(contour,tuple(p[10]),True)<-.55*w: continue
                a=cv.approxPolyDP(contour,.012*w,True)[:,0,:]
                a=np.vstack([a,a[0]])
                near=(abs(a[:,0]-p[1,0])<w*.92)&(a[:,1]<p[152,1]+NECK*w)&(a.min(1)>1)&(a[:,0]<gray.shape[1]-2)&(a[:,1]<gray.shape[0]-2)
                for part in np.split(a,np.where(~near)[0]):
                    part=part[(part.min(1)>1)&(part[:,0]<gray.shape[1]-2)&(part[:,1]<gray.shape[0]-2)&(abs(part[:,0]-p[1,0])<w*.92)&(part[:,1]<p[152,1]+NECK*w)]
                    if len(part)>=3: add(part); got=True
            if got:
                k=max(3,int(.085*w))
                core=cv.erode(mask,np.ones((k,k),np.uint8))
                edges=cv.Canny(cv.GaussianBlur(gray,(5,5),1.4),14,35)*core
                candidates=[]
                for c in cv.findContours(edges,cv.RETR_EXTERNAL,cv.CHAIN_APPROX_NONE)[0]:
                    if len(c)<w*.32: continue
                    a=c[:,0,:].astype(float)
                    a=np.roll(a,-np.argmax(np.linalg.norm(a-a[0],axis=1)),axis=0)
                    a=a[:1+np.argmax(np.linalg.norm(a-a[0],axis=1))]
                    dist=np.linalg.norm(a[0]-a[-1])
                    if dist>.16*w and len(a)<dist*1.6 and np.max(np.linalg.norm(a-p[10],axis=1))<w*.85:
                        candidates.append((dist,a))
                for _,a in sorted(candidates,key=lambda pair:-pair[0])[:5]:
                    add(cv.approxPolyDP(a.astype('float32'),.011*w,False)[:,0,:])
        if not got: line([127,162,21,54,103,67,109,10,338,297,332,284,251,389,356])
        pts=np.vstack(paths)
        center=(pts.min(0)+pts.max(0))/2
        scale=min(np.array([282,200])/np.ptp(pts,axis=0))
        strokes=[]
        for a in paths:

            a=(a-center)*scale+[160,120+DOWN]
            closed=np.linalg.norm(a[0]-a[-1])<.1
            a=cv.approxPolyDP(a.astype('float32'),.37,closed)[:,0,:]
            if closed: a=np.vstack([a,a[0]])
            b=[a[0]]
            for x,y in zip(a,a[1:]):
                b.extend(np.linspace(x,y,1+int(np.ceil(np.linalg.norm(y-x)/5)))[1:])
            b=np.rint(b).astype(int)
            b=b[np.r_[True,np.any(np.diff(b,axis=0),axis=1)]]
            if len(b)>1: strokes.append(b)
        return route(strokes,cartoon)

def smooth(a,loops=2):
    for _ in range(loops):
        x,y=a[:-1],a[1:]
        a=np.vstack([a[0],np.stack([.75*x+.25*y,.25*x+.75*y],1).reshape(-1,2),a[-1]])
    return a

def turn(loop,k):
    """Putar titik awal garis tertutup ke titik k, lalu kembali ke situ."""
    a=loop[:-1]
    return np.vstack([a[k:],a[:k],a[k:k+1]])

def along(loop,start,end):
    """Bagian terpendek dari garis tertutup antara dua titik."""
    a=loop[:-1]
    i,j=(int(np.argmin(np.linalg.norm(a-q,axis=1))) for q in (start,end))
    n=len(a)
    f=[(i+k)%n for k in range((j-i)%n+1)]
    b=[(i-k)%n for k in range((i-j)%n+1)]
    return a[f if len(f)<=len(b) else b]

EYE=1.3     # besar mata: 1 = ukuran asli
TALL=1.15   # mata dibuka sedikit lebih tinggi supaya iris muat
DOWN=17     # piksel (0,8 mm): seluruh gambar digeser turun
NECK=.06    # rambut/leher yang digambar di bawah dagu (dibagi lebar wajah)
GAP=3       # piksel (2,4 mm): celah sekecil ini disambung tanpa mengangkat pena
SHORT=10    # piksel (8 mm): goresan yang lebih pendek dibuang

def route(paths,cartoon=False):
    paths=[a for a in paths if np.linalg.norm(np.diff(a,axis=0),axis=1).sum()>=(5 if cartoon else SHORT)]
    pos=np.array([160,120])
    out=[]
    while paths:
        gap,i,d=min((np.linalg.norm(pos-a[j]),i,d) for i,a in enumerate(paths) for j,d in [(0,1),(-1,-1)])
        a=paths.pop(i)[::d]
        joined=bool(out) and gap<=(1 if cartoon else GAP)
        out.extend((int(k>0 or joined),int(x),int(y)) for k,(x,y) in enumerate(a))
        pos=a[-1]
    return out

def packet(points):
    if not 1<=len(points)<=8191: raise ValueError('Jumlah titik di luar kapasitas')
    b=bytearray(len(points).to_bytes(2,'big'))
    for pen,x,y in points:
        if not (pen in (0,1) and 0<=x<320 and 0<=y<240): raise ValueError('Koordinat invalid')
        b.extend([pen*128+(x>>8),x&255,y])
    return b'PB'+bytes(b)+(sum(b)&65535).to_bytes(2,'big')

def preview(points):
    canvas=np.full((720,960),255,np.uint8)
    pos=(480,360)
    for pen,x,y in points:
        q=(3*x,3*y)
        if pen: cv.line(canvas,pos,q,20,2,cv.LINE_AA)
        pos=q
    return canvas

def seconds(points):
    lut=[(-1 if sign else 1)*int(n) for sign,n in re.findall(r"<=\s*(-?)14'sd(\d+)",(ROOT/'belt_lut.sv').read_text())]
    def belt(x,y):
        i=x//16+y//16*22
        a,b=x%16,y%16
        return (1024+sum(lut[i+j]*k for j,k in [(0,(16-a)*(16-b)),(1,a*(16-b)),(22,(16-a)*b),(23,a*b)]))//2048
    l=r=pen=0
    t=0
    for down,x,y in points+[(0,0,0)]:
        m,n=(belt(x,y),belt(320-x,y)) if x or y else (0,0)
        t+=max(abs(m-l),abs(n-r))/300+.3*(pen!=down)+1/300
        l,r,pen=m,n,down
    return t
