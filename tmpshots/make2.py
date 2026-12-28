import zlib,struct,sys
d,which=sys.argv[1:3]
def ch(t,b): return struct.pack('>I',len(b))+t+b+struct.pack('>I',zlib.crc32(t+b))
def rgba(n,w,h,box):
    c=zlib.compressobj(1)
    z=[]
    plain=b'\0'+bytes((40,90,200,255))*w
    cut=b'\0'
    if box: x0,y0,x1,y1=box; cut+=bytes((40,90,200,255))*x0+bytes((90,10,20,128))*(x1-x0)+bytes((40,90,200,255))*(w-x1)
    for y in range(h): z.append(c.compress(cut if box and y0<=y<y1 else plain))
    z.append(c.flush())
    open(f'{d}/{n}','wb').write(b'\x89PNG\r\n\x1a\n'+ch(b'IHDR',struct.pack('>IIBBBBB',w,h,8,6,0,0,0))+ch(b'IDAT',b''.join(z))+ch(b'IEND',b''))
def pdf(n,w,h,extra):
    body=f'0.2 0.4 0.8 rg 0 0 {w} {h} re f 1 1 0 rg 2000 2000 3000 3000 re f {extra}'.encode()
    objs=[b'<</Type/Catalog/Pages 2 0 R>>',b'<</Type/Pages/Kids[3 0 R]/Count 1>>',f'<</Type/Page/Parent 2 0 R/MediaBox[0 0 {w} {h}]/Contents 4 0 R/Resources<<>>>>'.encode(),b'<</Length %d>>stream\n'%len(body)+body+b'\nendstream']
    o=b'%PDF-1.4\n'; off=[]
    for i,b in enumerate(objs): off.append(len(o)); o+=b'%d 0 obj'%(i+1)+b+b'endobj\n'
    x=len(o); o+=b'xref\n0 5\n0000000000 65535 f \n'+b''.join(b'%010d 00000 n \n'%f for f in off)+b'trailer<</Size 5/Root 1 0 R>>\nstartxref\n%d\n%%%%EOF'%x
    open(f'{d}/{n}','wb').write(o)
if which=='rgba': rgba('a.png',24000,24000,None); rgba('b.png',24000,24000,(8000,8000,12000,12000))
if which=='pdf': pdf('a.png',25000,25000,''); pdf('b.png',25000,25000,'1 0 0 rg 12000 12000 4000 4000 re f')
if which=='hatch': rgba('a.png',16384,16000,None); rgba('b.png',16000,16384,(6000,6000,10000,10000))
