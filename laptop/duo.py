import cv2 as cv
import numpy as np
import mediapipe as mp

def detect(artist, gray, ratio=0):
    h,w=gray.shape
    found=[]
    def scan(left,right,contrast=False):
        part=gray[:,left:right]
        if contrast:
            part=cv.createCLAHE(2,(6,6)).apply(part)
        rgb=cv.cvtColor(part,cv.COLOR_GRAY2RGB)
        faces=artist.face.detect(mp.Image(image_format=mp.ImageFormat.SRGB,data=rgb)).face_landmarks
        for face in faces:
            pts=np.array([(face[i].x*(right-left)+left,face[i].y*h) for i in (234,454)])
            width=np.linalg.norm(pts[1]-pts[0])
            x,y=pts.mean(0)
            if width<26 or x<0 or x>=w: continue
            if all(np.hypot(x-a,y-b)>.58*max(width,c) for a,b,c in found):
                found.append((x,y,width))
    scan(0,w)
    if len(found)<2:
        scan(0,round(.6*w))
        scan(round(.4*w),w)
    if len(found)<2: scan(0,w,True)
    # Ambil dua wajah terbesar. Auto juga membuang wajah yang jauh lebih kecil (latar belakang).
    if found:
        big=max(q[2] for q in found)
        found=sorted((q for q in found if q[2]>ratio*big),key=lambda q:-q[2])[:2]
    return sorted(found)

def place(points,center):
    if not points: raise ValueError('Jalur kosong. Ulangi foto.')
    coords=np.array([q[1:] for q in points])
    mid=(coords.min(0)+coords.max(0))/2
    factor=min(1.,*(np.array([132,190])/np.maximum(1,np.ptp(coords,axis=0))))
    coords=np.rint((coords-mid)*factor+[center,134]).astype(int)
    out=[]
    for (pen,_,__),(x,y) in zip(points,coords):
        x,y=int(x),int(y)
        if pen and out and out[-1][1:]==(x,y): continue
        out.append((pen if out else 0,x,y))
    return out

def render(artist,gray,mode,hair,cartoon,settings):
    if mode=='Single':
        return artist.draw(gray,hair,cartoon=cartoon,**settings[0]),1
    if np.unique(gray).size<9: raise ValueError('Gunakan foto asli, bukan preview garis.')
    faces=detect(artist,gray,.65 if mode=='Auto' else 0)
    if mode=='Auto' and len(faces)<2:
        return artist.draw(gray,hair,cartoon=cartoon,**settings[0]),1
    if len(faces)!=2:
        raise ValueError('Duo perlu dua wajah jelas. Posisikan satu di kiri dan satu di kanan.')
    (x1,_,w1),(x2,_,w2)=faces
    if x2-x1<.43*(w1+w2):
        raise ValueError('Beri jarak antara kedua wajah agar tidak tumpang tindih.')
    split=round((x1+w1*.5+x2-w2*.5)/2)
    h,w=gray.shape
    result=[]
    for i,(x,y,size) in enumerate(faces):
        side=('kiri','kanan')[i]
        if size<36: raise ValueError('Wajah '+side+' terlalu kecil. Dekatkan ke kamera.')
        left=max(split if i else 0,round(x-1.05*size))
        right=min(w if i else split,round(x+1.05*size))
        crop=gray[max(0,round(y-1.18*size)):min(h,round(y+1.03*size)),left:right]
        if size<110:
            crop=cv.resize(crop,None,fx=120/size,fy=120/size,interpolation=cv.INTER_CUBIC)
        try:
            points=artist.draw(crop,hair,cartoon=cartoon,**settings[i])
        except ValueError as exc:
            raise ValueError('Wajah '+side+' kurang jelas. '+str(exc)) from exc
        result.extend(place(points,(86,234)[i]))
    return result,2

