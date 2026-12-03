# Builds the rig pieces (front + side views) from the turnaround sheet. Usage: python3 gen_pieces.py
from PIL import Image, ImageDraw, ImageFilter
import numpy as np, math, cv2
from scipy import ndimage as ndi
D='/private/tmp/claude-502/-Users-vijai/2a0d1d56-ef20-4316-90ed-f735ee1555f2/scratchpad/'
sheet=Image.open(D+'sheet_alpha.png').convert('RGBA')
S=np.array(sheet); H,W=S.shape[:2]
rows=np.arange(H)[:,None]*np.ones((1,W),int); cols=np.ones((H,1),int)*np.arange(W)[None,:]
def poly(pts):
    m=Image.new('L',(W,H),0); ImageDraw.Draw(m).polygon(pts,fill=255); return np.array(m)>0
def piece(mask,src=S):
    o=np.zeros_like(src); o[mask]=src[mask]; return o
def tint(arr,f=(0.78,0.7,0.7)):
    o=arr.copy(); o[...,:3]=(o[...,:3]*np.array(f)).astype('uint8'); return o
def save(arr,name,box): Image.fromarray(arr).crop(box).save(name)
def inpaint(base,fillmask):
    rgb=base[...,:3].copy(); a=base[...,3]
    rgb[a<128]=(200,20,30)
    m=ndi.binary_dilation(fillmask,iterations=2).astype('uint8')*255
    out=cv2.inpaint(rgb,m,9,cv2.INPAINT_TELEA)
    o=base.copy(); o[fillmask,:3]=out[fillmask]; o[fillmask,3]=255
    return o
alpha=S[...,3]>40
# ---------- PROFILE ----------
pbox=(470,0,690,570); inprof=(cols>=470)&(cols<690)
arm=poly([(528,212),(600,216),(612,260),(618,330),(622,360),(620,408),(566,408),(560,372),(528,352),(525,300)])&alpha&inprof
legs=(rows>=408)&alpha&inprof
torsoM=alpha&inprof&~arm&(rows<428)
base=piece(torsoM|arm)           # arm region still present -> will be overpainted
filled=inpaint(piece(torsoM|arm),arm)
# inpaint source must not contain the arm: blank arm pixels first
tmp=piece(torsoM); tmp[arm,:3]=(200,20,30)
filled=inpaint(np.where(arm[...,None],np.concatenate([np.full((H,W,3),(200,20,30),np.uint8),np.full((H,W,1),255,np.uint8)],2),np.where((torsoM)[...,None],S,0)).astype(np.uint8),arm)
filled[~(torsoM|arm)]=0
save(filled,'sp_torso.png',pbox)
save(piece(arm),'sp_armNear.png',pbox); save(tint(piece(arm)),'sp_armFar.png',pbox)
save(piece(legs),'sp_legNear.png',pbox); save(tint(piece(legs)),'sp_legFar.png',pbox)
# ---------- FRONT ----------
fbox=(60,0,380,570); infr=(cols>=60)&(cols<380)
Lpts=[(60,250),(110,235),(150,255),(150,300),(147,340),(140,372),(128,396),(60,396)]
armR=poly([(435-x,y) for x,y in Lpts])&alpha&infr
bodyF=alpha&infr&~armR
fillm=armR&(cols<=298)
src=np.where(bodyF[...,None],S,0).astype(np.uint8)
src[fillm]=(200,20,30,255)
Bf=inpaint(src,fillm)
Bf[~(bodyF|fillm)]=0
save(Bf,'sf_body.png',fbox); save(piece(armR),'sf_armR.png',fbox)
# ---------- sad face (front) ----------
im=Image.fromarray(Bf)
box=(198,158,264,200); arr=Bf
sub=arr[box[1]:box[3],box[0]:box[2],:3].astype(int)
R,G=sub[...,0],sub[...,1]
mouth=((R-G)>55)|((sub[...,0]<110)&(G<70))
mouth=ndi.binary_closing(mouth,iterations=4); mouth=ndi.binary_fill_holes(mouth); mouth[:4,:]=False
mouth=ndi.binary_dilation(mouth,iterations=3)
mask=Image.fromarray((mouth*255).astype('uint8')).filter(ImageFilter.GaussianBlur(1.5))
srcp=im.crop((box[0],box[1]+30,box[2],box[3]+30)); reg=im.crop(box); reg.paste(srcp,(0,0),mask)
out=im.copy(); out.paste(reg,(box[0],box[1]))
a2=np.array(out); skin=a2[96:110,215:240,:3].reshape(-1,3).mean(0)*np.array([0.97,0.93,0.92])
SS=4
def P(pts): return [(x*SS,y*SS) for x,y in pts]
lid=Image.new('RGBA',(W*SS,H*SS),(0,0,0,0)); d=ImageDraw.Draw(lid)
col=tuple(int(c) for c in skin)+(255,)
d.polygon(P([(181,117),(217,115),(217,118),(182,131)]),fill=col); d.polygon(P([(240,115),(274,115),(274,130),(241,118)]),fill=col)
d.line(P([(182,131),(217,118)]),fill=(170,100,80,170),width=10); d.line(P([(241,118),(274,130)]),fill=(170,100,80,170),width=10)
out=Image.alpha_composite(out,lid.resize((W,H),Image.LANCZOS).filter(ImageFilter.GaussianBlur(0.5)))
fr=Image.new('RGBA',(W*SS,H*SS),(0,0,0,0)); fd=ImageDraw.Draw(fr)
pts=[((209+u*40)*SS,(191-10*math.sin(u*math.pi))*SS) for u in [i/30 for i in range(31)]]
fd.line(pts,fill=(110,45,40,255),width=14,joint='curve')
for (x,y) in (pts[0],pts[-1]): fd.ellipse([x-7,y-7,x+7,y+7],fill=(110,45,40,255))
out=Image.alpha_composite(out,fr.resize((W,H),Image.LANCZOS))
a3=np.array(out); a3[...,3]=Bf[...,3]; Image.fromarray(a3).crop(fbox).save('sf_bodySad.png')
