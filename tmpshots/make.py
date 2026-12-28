import zlib,struct,sys
d=sys.argv[1]
def ch(t,b): return struct.pack('>I',len(b))+t+b+struct.pack('>I',zlib.crc32(t+b))
def png(n,w,h,orient=None):
    row=b'\0'+b'\xff'*((w+7)//8); c=zlib.compressobj(9); z=b''.join(c.compress(row) for _ in range(h))+c.flush()
    ex=b''
    if orient: ex=ch(b'eXIf',b'MM\0*\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01'+struct.pack('>HH',orient,0)+b'\0\0\0\0')
    b=b'\x89PNG\r\n\x1a\n'+ch(b'IHDR',struct.pack('>IIBBBBB',w,h,1,0,0,0,0))+ex+ch(b'IDAT',z)+ch(b'IEND',b'')
    open(f'{d}/{n}','wb').write(b); print(n,w,h,len(b),'bytes')
png('big-a.png',40000,40000); png('big-b.png',40000,39999)
png('rot-a.png',30000,30000,6); png('rot-b.png',30000,29999,6)
png('wide.png',50000,1); png('tall.png',1,50000)
png('photo-a.png',11648,8736); png('photo-b.png',11648,8735)
for n in 'ab':
    s=30000 if n=='a' else 29999
    p=f'%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 {s} {s}]/Contents 4 0 R>>endobj\n4 0 obj<</Length 30>>stream\n1 0 0 rg 0 0 9000 9000 re f    \nendstream endobj\ntrailer<</Root 1 0 R>>\n'
    open(f'{d}/pdf-{n}.png','w').write(p); print('pdf',s,len(p),'bytes')
