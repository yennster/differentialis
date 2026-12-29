import zlib,struct,sys,os
d=sys.argv[1]
def ch(t,b): return struct.pack('>I',len(b))+t+b+struct.pack('>I',zlib.crc32(t+b))
COL=[(40,90,200),(230,160,40),(60,170,90),(200,60,70)]
def png(n,w,h,depth,ct,box=None):
    def px(c,a=255):
        v=list(c)+[a] if ct==6 else list(c) if ct==2 else [sum(c)//3]
        return bytes(x for q in v for x in ((q,) if depth==8 else (q,q)))
    T=1000
    def row(by,cut):
        r=b''.join(px(COL[(by+bx)%4])*min(T,w-bx*T) for bx in range((w+T-1)//T))
        if cut:
            p=len(px(COL[0])); r=r[:box[0]*p]+px((250,250,250))*(box[2]-box[0])+r[box[2]*p:]
        return b'\0'+r
    c=zlib.compressobj(1); z=[]; last=None; r=None
    for y in range(h):
        k=(y//T, bool(box) and box[1]<=y<box[3])
        if k!=last: r=row(*k); last=k
        z.append(c.compress(r))
    z.append(c.flush())
    open(f'{d}/{n}','wb').write(b'\x89PNG\r\n\x1a\n'+ch(b'IHDR',struct.pack('>IIBBBBB',w,h,depth,ct,0,0,0))+ch(b'IDAT',b''.join(z))+ch(b'IEND',b''))
S={'rgba':(16000,16384,8,6),'rgb':(16000,16384,8,2),'gray':(17000,17000,8,0),'deep':(12000,12000,16,6),'wide':(60000,2000,8,6),'big':(24000,24000,8,6),'hatch':(14000,18000,8,2),'side17':(17000,1000,8,2),'tall20':(1400,20000,8,2),'side30':(30000,1000,8,2),'side60':(60000,2000,8,2),'m983':(15000,16384,8,6),'m1016':(15500,16384,8,6),'d814':(11648,8736,16,6),'p490':(11100,11000,8,6),'d490':(8900,6850,16,6),'p784':(14000,14000,8,6),'p610':(12350,12350,8,6),'d793':(11400,8700,16,6),'d610':(10000,7600,16,6),'small':(4000,3000,8,6),'huge':(40000,40000,8,2)}
for k in sys.argv[2:]:
    w,h,b,c=S[k]
    png(f'{k}-a.png',w,h,b,c); 
    png(f'{k}-b.png',w,h,b,c,(w//3,h//3,w//3+w//5,h//3+h//5)) if k!='hatch' else png('hatch-b.png',18000,13000,8,2,(6000,6000,9000,9000))
good=open(f'{d}/small-a.png','rb').read() if 'small' in sys.argv else None
if good:
    i=good.index(b'IDAT')
    open(f'{d}/bad-sig.png','wb').write(b'\x89PNG\r\n\x1a\nnot an image')
    open(f'{d}/bad-header.png','wb').write(good[:i-4])
    open(f'{d}/bad-half.png','wb').write(good[:len(good)//2])
    open(f'{d}/bad-data.png','wb').write(good[:i+4]+b'\x55'*(len(good)-i-20)+good[-16:])
    open(f'{d}/bad-empty.png','wb').write(b'')
