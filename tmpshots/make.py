import zlib,struct,sys
d=sys.argv[1]
def ch(t,b): return struct.pack('>I',len(b))+t+b+struct.pack('>I',zlib.crc32(t+b))
def png(n,w,h,box):
    c=zlib.compressobj(6); z=b''
    for y in range(h):
        r=bytearray(b'\xff'*((w+7)//8))
        for x0,y0,x1,y1 in box:
            if y0<=y<y1: r[x0//8:x1//8]=b'\0'*(x1//8-x0//8)
        z+=c.compress(b'\0'+bytes(r))
    z+=c.flush()
    open(f'{d}/{n}','wb').write(b'\x89PNG\r\n\x1a\n'+ch(b'IHDR',struct.pack('>IIBBBBB',w,h,1,0,0,0,0))+ch(b'IDAT',z)+ch(b'IEND',b''))
A=[(2000,2000,9000,9000)]
png('photo-a.png',16320,12240,A); png('photo-b.png',16320,12240,A+[(10400,3000,14400,8000)])
png('scan-a.png',40000,40000,[]); png('scan-b.png',40000,40000,[])
png('huge-a.png',60000,60000,[]); png('huge-b.png',60000,60000,[])
