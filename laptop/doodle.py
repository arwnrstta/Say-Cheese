"""Monochrome head-only doodles in pen coordinates."""
import numpy as np
import cv2 as cv

SENYUM=150   # makin besar, senyum makin melengkung
PIPI=True    # False = tanpa 4 garis kecil di pipi (kalau hasil spidolnya jadi titik/ekor)

def draw(p,mask,route,gray,curls=None,glasses=None,tongue="Auto"):
    axis=p[263]-p[33]
    u=axis/np.linalg.norm(axis)
    v=np.array([-u[1],u[0]])
    rot=np.array([u,v])
    origin=p[[33,133,263,362]].mean(0)
    w=np.linalg.norm(p[454]-p[234])
    f=(p-origin)@rot.T/w
    paths=[]

    def stroke(start,*segments):
        a=[np.array(start)]
        t=np.linspace(0,1,20)[:,None]
        for seg in segments:
            q=np.array(seg).reshape(-1,2)
            z=np.vstack([a[-1],q])
            while z.shape[-2]>1:
                z=(1-t[:,None])*z[...,:-1,:]+t[:,None]*z[...,1:,:]
            a.extend(z[:,0,:])
        paths.append(np.array(a))
    long=bangs=False
    part=0
    if mask is not None:
        y,x=np.nonzero(mask.squeeze())
        X,Y=((np.c_[x,y]-origin)@rot.T/w).T
        long=np.count_nonzero((abs(X)>.46)&(abs(X)<.84)&(Y>.19)&(Y<.69))>.026*w*w
        bangs=np.count_nonzero((abs(X)<.28)&(Y>-.39)&(Y<-.14))>.032*w*w
        part=int(np.clip(np.mean(X[(abs(X)<.34)&(Y<-.18)])*-130,-12,12)) if np.any((abs(X)<.34)&(Y<-.18)) else 0
    # Normalize camera scale and head roll before comparing local contrast.
    M=np.column_stack((rot.T*w/160,origin-np.array([150,170])@rot*w/160))
    patch=cv.warpAffine(gray,M,(300,300),flags=cv.INTER_LINEAR|cv.WARP_INVERSE_MAP)
    if glasses is None:
        # A dark bridge plus two lower rims, away from eyelashes.
        ink=cv.morphologyEx(patch,cv.MORPH_BLACKHAT,cv.getStructuringElement(cv.MORPH_ELLIPSE,(15,15)))
        threshold=max(12,np.std(patch[135:220,90:210])*.65)
        def coverage(a): return np.mean(a.max(axis=0)>threshold)
        bridge=coverage(ink[150:181,142:159])
        rims=min(coverage(ink[182:209,x:x+36]) for x in (91,173))
        glasses=bridge>.55 and rims>.42
    if curls is None and mask is not None:
        hair=cv.warpAffine(mask.squeeze().astype('uint8'),M,(300,300),flags=cv.INTER_NEAREST|cv.WARP_INVERSE_MAP)
        core=cv.erode(hair,np.ones((11,11),np.uint8))
        core[154:]=0
        # Dense bends in the silhouette or varied short strands inside hair.
        boundary=cv.findContours(hair[:154],cv.RETR_EXTERNAL,cv.CHAIN_APPROX_SIMPLE)[0]
        bends=max([len(cv.approxPolyDP(c,3.0,True)) for c in boundary]+[0])
        edges=cv.Canny(cv.GaussianBlur(patch,(5,5),1),24,55)
        density=np.mean(edges[core>0]>0) if core.sum()>300 else 0
        curls=bends>=39 or (density>.103 and bends>=33)
    def smooth(points,n=3):
        for _ in range(n):
            a,b=points[:-1],points[1:]
            points=np.vstack([points[0],np.stack((.75*a+.25*b,.25*a+.75*b),1).reshape(-1,2),points[-1]])
        return points
    face=f*[112,102]
    jawline=smooth(face[[127,234,93,132,58,172,136,150,149,176,148,152,377,400,378,379,365,397,288,361,323,454,356]])
    paths.append(jawline)
    chin=face[152,1]
    gaze=np.mean([f[k,0]-(f[o,0]+f[j,0])/2 for k,o,j in [(468,33,133),(473,263,362)]])
    gaze=int(np.clip(np.round(gaze*165),-4,4))
    for sign,outer,inner,top,bottom,brow,end in [(-1,33,133,159,145,105,107),(1,263,362,386,374,334,336)]:
        if not long and (mask is None or curls):
            stroke((sign*56,-5),(sign*78,-22,sign*77,34,sign*52,31))
            stroke((sign*66,6),(sign*60,10,sign*59,18))
        eye=(f[outer]+f[inner])/2
        x=eye[0]*112
        y=eye[1]*105+2
        span=np.clip(abs(f[outer,0]-f[inner,0])*67,8,17)
        tilt=np.clip((f[outer,1]-f[inner,1])*45,-3,3)
        # Open lower lid. Both ends of the hollow pupil meet the upper arc.
        span*=.95
        height=np.clip(np.linalg.norm(f[top]-f[bottom])*73,1.2,7)
        stroke((x-span,y+1-sign*tilt),
               (x-.85*span,y-1.42*height,x+.85*span,y-1.42*height,x+span,y+1+sign*tilt))
        lid=paths[-1]
        lo,hi=6+gaze,13+gaze
        a,b=lid[lo],lid[hi]
        base=y+1.48*height
        stroke(a,(a[0]-.5,base,b[0]+.5,base,*b))
        # Kelopak dan pupil jadi satu goresan: pena tidak terangkat di mata.
        pupil=paths.pop()
        paths[-1]=np.vstack([lid[:hi+1],pupil[::-1],lid[lo:]]) if height>2.2 else lid

        ids=[70,63,105,66,107,55,65,52,53,46,70] if sign<0 else [300,293,334,296,336,285,295,282,283,276,300]
        browline=face[ids].copy()
        browline[:,1]=browline[:,1]*.74
        if glasses: browline[:,1]-=max(0,browline[:,1].max()+14)
        paths.append(smooth(browline))
        if glasses:
            def g(a,b):return (sign*a,b)
            stroke(g(6,0),(*g(5,-10),*g(23,-10)),(*g(48,-12),*g(48,-2)),
                   (*g(48,17),*g(30,17)),(*g(8,19),*g(6,0)))
            stroke(g(48,-3),g(56,-6))
        for offset in (0,7) if PIPI else ():
            xx=sign*(31+offset)
            yy=23 if glasses else 16
            stroke((xx-1,yy),(xx+1.7,yy+5))
    if glasses: stroke((-6,0),(0,-4,6,0))
    # Preserve nose width, lip separation, corner asymmetry and smile.
    tip=face[1]
    nose=face[[98,97,2,326,327]]
    nose=tip+(nose-tip)*[.59,.72]
    nose[2,1]+=2.2
    stroke(tuple(tip-[3,6]),(*tuple(tip-[6,1]),*tuple(nose[1])))
    paths.append(smooth(nose[1:]))
    mouth=face[[61,78,80,81,82,13,312,311,310,308,291]].copy()
    mid=(face[61]+face[291])/2
    gap=face[14,1]-face[13,1]
    shift=mid[0]-(.55*face[1,0]+.45*face[152,0])
    auto=gap>4 and abs(shift)>2.5 and abs(face[13,0]-face[1,0])>3
    protrude=auto if tongue=='Auto' else tongue in ('Kiri','Kanan')
    mouth[:,1]=mid[1]+(mouth[:,1]-mid[1])*np.clip(SENYUM/140,.7,1.5)
    paths.append(smooth(mouth))
    if protrude:
        d=(-1 if shift<0 else 1) if tongue=='Auto' else (-1 if tongue=='Kiri' else 1)
        c=mouth[5]
        length=np.clip((chin-c[1])*.54,9,19)
        def lip(dx,dy):return tuple(c+[d*dx,dy])

        other=mouth[-1 if d<0 else 0]
        stroke(tuple(other),(*lip(-7,10),*lip(2,10)))
        stroke(lip(-4,0),(*lip(2,length*.45),*lip(9,length*1.3),*lip(16,length*.77)),
               (*lip(23,length*.28),*lip(13,-4),*lip(4,0)))
    elif gap>2.5:
        paths.append(smooth(face[[61,78,95,88,178,87,14,317,402,318,324,308,291]]))
    # Trace the actual hair silhouette, keeping only the head and hairline.
    traced=False
    if mask is not None and not curls:
        binary=cv.morphologyEx(mask.squeeze().astype('uint8'),cv.MORPH_CLOSE,np.ones((5,5),np.uint8))
        binary[:2]=binary[-2:]=0
        binary[int(min(gray.shape[0]-2,max(origin[1]+w*.38, p[152,1]-w*.12))):,max(0,int(origin[0]-w*.18)):int(origin[0]+w*.18)]=0
        contours=cv.findContours(binary,cv.RETR_EXTERNAL,cv.CHAIN_APPROX_NONE)[0]
        if contours:
            contour=max(contours,key=cv.contourArea)[:,0,:]
            pts=(contour-origin)@rot.T/w*[112,102]
            valid=(abs(pts[:,0])<105)&(pts[:,1]<chin+3)&(pts[:,1]>-123)
            valid&=(contour.min(1)>1)&(contour[:,0]<gray.shape[1]-2)&(contour[:,1]<gray.shape[0]-3)
            # Eliminate duplicate contours where hair lies against the cheek.
            dist=np.linalg.norm(pts[:,None]-jawline[None,::4],axis=2).min(axis=1)
            valid&=(pts[:,1]<-9)|((abs(pts[:,0])>49)&(dist>4))
            start=np.argmin(valid)
            pts=np.roll(pts,-start,axis=0)
            valid=np.roll(valid,-start)
            for a,b in np.flatnonzero(np.diff(np.r_[False,valid,False])).reshape(-1,2):
                seg=pts[a:b]
                if np.linalg.norm(np.diff(seg,axis=0),axis=1).sum()<32: continue
                line=cv.approxPolyDP(seg.astype('float32'),2.2,False)[:,0,:]
                paths.append(smooth(line))
                traced=True
    # Topi atau rambut yang terpotong: kalau tidak ada garis di atas dahi, tutup dengan garis dahi.
    if traced and not any(((abs(q[:,0])<25)&(q[:,1]<-42)).any() for q in paths):
        paths.append(smooth(face[[127,162,21,54,103,67,109,10,338,297,332,284,251,389,356]]))
    if traced:
        if long:
            for side in (-1,1):
                strand=[]
                for level in np.arange(6,chin-2,5):
                    band=side*X[(abs(Y*102-level)<2.5)&(side*X>.48)&(side*X<.97)]*112
                    if len(band)>4 and np.ptp(band)>14:
                        strand.append([side*np.percentile(band,38),level])
                if len(strand)>6:
                    paths.append(smooth(np.array(strand[::2])))
    elif mask is None:
        stroke((-56,-9),(-60,-108,60,-108,56,-9))
    elif curls:
        # Rounded locks along an arc; the two ends meet hair or temples.
        def scallop(nodes,depth):
            seg=[]
            for i,(a,b) in enumerate(zip(nodes,nodes[1:])):
                delta=b-a
                normal=np.array([delta[1],-delta[0]])/np.linalg.norm(delta)
                d=depth*(1+.16*np.sin(2.3*i))
                seg.append((* (a+.10*delta+d*normal),* (b-.10*delta+d*normal),*b))
            stroke(nodes[0],*seg)
        t=np.linspace(-np.pi,0,12)
        outer=np.c_[np.cos(t)*(74 if long else 64),-15+72*np.sin(t)]
        if long:
            outer=np.vstack([[-52,34],[-73,45],[-78,24],[-74,4],outer,[76,6],[80,25],[74,46],[52,34]])
        else:
            outer[0]=[-56,-9]
            outer[-1]=[56,-9]
        scallop(outer,11)
        fringe=np.array([[-56,-9],[-49,-31],[-35,-45],[-16,-42],[3,-49],[20,-42],[38,-44],[50,-29],[56,-9]])
        scallop(fringe,-8)
        for x,y in [(-39,-57),(4,-68),(37,-55)]:
            stroke((x-8,y),(x-6,y-12,x+12,y-7,x+6,y+1),(x+3,y+6,x-3,y+3,x,y-1))
    elif long:
        stroke(jawline[15],(-51,58),(-66,55),(-69,29),(-72,56),(-79,51),
               (-81,-59,-64,-93,part,-96),(69,-96,82,-51,76,50),
               (65,57),(65,32),(60,61),(47,60),tuple(jawline[-16]))
        if bangs:
            stroke((-56,-9),(-56,-25),(-39,-22),(-36,-46),(-34,-23),
                   (-14,-22),(-8,-43),(-9,-22),(15,-22),(25,-50),(23,-23),(48,-27),(50,-10),(56,-9))
        else:
            stroke((-56,-9),(-50,-41,part-20,-37,part,-70),
                   (part+2,-46,35,-44,49,-33),(56,-22,56,-9))
            stroke((part,-69),(part-9,-49,part-6,-36,part+3,-29))
            stroke((part+8,-66),(part+18,-51,part+32,-50))
        stroke((56,-9),(57,9,60,9),(65,-18))
    else:
        stroke((-56,-9),(-66,-42),(-74,-38),(-68,-56,-48,-68),(-57,-67),
               (-39,-85,-14,-86),(-21,-92),(19,-92,46,-73),(43,-80),
               (65,-66,72,-40),(65,-45),(56,-9))
        if bangs:
            stroke((-56,-9),(-51,-33),(-46,-24),(-25,-25),(-20,-43),(-21,-24),
                   (6,-23),(2,-44),(14,-23),(34,-26),(30,-44),(49,-26),(56,-9))
        else:
            stroke((-56,-9),(-53,-41),(-41,-52),(-43,-41),(-10,-49),(-15,-40),
                   (16,-49),(10,-35),(43,-50),(53,-39),(56,-9))
    allpts=np.vstack(paths)@rot
    scale=min(np.array([245,192])/np.ptp(allpts,axis=0))
    shift=[160,134]-(allpts.min(0)+allpts.max(0))*scale/2
    out=[]
    for path in paths:
        a=cv.approxPolyDP((path@rot*scale+shift).astype('float32'),.32,False)[:,0,:]
        if np.linalg.norm(path[0]-path[-1])<.01: a=np.vstack([a,a[0]])
        b=[a[0]]
        for first,last in zip(a,a[1:]):
            b.extend(np.linspace(first,last,1+int(np.ceil(np.linalg.norm(last-first)/5)))[1:])
        b=np.rint(b).astype(int)
        out.append(b[np.r_[True,np.any(np.diff(b,axis=0),axis=1)]])
    return route(out,True)
