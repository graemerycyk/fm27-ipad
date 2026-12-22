import struct,ctypes,sys,bisect,re
from pathlib import Path
from collections import Counter, defaultdict
from functools import lru_cache
import os
lib_path=Path(os.environ.get('LZ4_LIB','/opt/homebrew/opt/lz4/lib/liblz4.dylib'))
if not lib_path.is_absolute() or not lib_path.is_file():
    raise SystemExit('Install lz4 with Homebrew or set LZ4_LIB to an absolute path to liblz4.dylib.')
lib=ctypes.CDLL(str(lib_path))
unlz=lib.LZ4_decompress_safe
unlz.argtypes=[ctypes.c_char_p,ctypes.c_void_p,ctypes.c_int,ctypes.c_int]
unlz.restype=ctypes.c_int
def decode(b,n,flags):
    assert 0<n<100000000
    if flags&63==0:
        assert len(b)==n
        return b
    assert flags&63 in (2,3),flags
    a=ctypes.create_string_buffer(n)
    assert unlz(b,a,len(b),n)==n
    return a.raw
def align(p,n=4):return (p+n-1)&~(n-1)
class R:
    def __init__(self,b,endian='>'):self.b=b;self.p=0;self.e=endian
    def get(self,f):
        fmt=self.e+f
        a=struct.unpack_from(fmt,self.b,self.p)
        self.p+=struct.calcsize(fmt)
        return a if len(a)>1 else a[0]
    def z(self):
        n=self.b.index(b'\0',self.p)
        val=self.b[self.p:n]
        self.p=n+1
        return val
class Bundle:
    def __init__(self,f):
        self.f=f
        h=R(f.read(256))
        assert h.z()==b'UnityFS' and h.get("I")==8
        h.z();h.z()
        total,cs,us,flags=h.get('QIII')
        self.flags=flags
        start=align(h.p,16)
        f.seek(total-cs if flags&128 else start)
        r=R(decode(f.read(cs),us,flags));r.p=16
        co=start if flags&128 else start+cs
        if flags&512:co=align(co,16)
        uo=0
        self.index=[];self.blocks=[]
        for _ in range(r.get('I')):
            n,c,fl=r.get('IIH')
            self.index.append(uo)
            self.blocks.append((co,n,c,fl));co+=c;uo+=n
        self.files=[(*r.get('QQI'),r.z()) for _ in range(r.get('I'))]
        self.readblock=lru_cache(maxsize=6)(self._readblock)
    def _readblock(self,i):
        pos,n,c,fl=self.blocks[i]
        self.f.seek(pos);return decode(self.f.read(c),n,fl)
    def read(self,off,n):
        out=bytearray()
        while n>0:
            i=bisect.bisect_right(self.index,off)-1
            j=off-self.index[i];assert i>=0
            a=self.readblock(i)[j:j+n];assert a
            out+=a;n-=len(a);off+=len(a)
        return bytes(out)
    def objects(self,base):
        h=R(self.read(base,64))
        _,_,ver,_,endian=h.get('IIIIB'); h.p=20
        assert ver==22 and endian==0,(ver,endian)
        meta,size,start=h.get('IQQ')
        assert 48<=start<size and start<65000000
        r=R(self.read(base+48,start-48),'<')
        r.z();platform,tree,count=r.get('iBi')
        assert 0<count<5000
        types=[]
        for _ in range(count):
            cid,strip,idx=r.get('iBh')
            r.p+=32 if cid==114 else 16
            if tree:
                nodes,strings=r.get('ii')
                r.p+=32*nodes+strings
                deps=r.get('i')
                r.p+=4*deps
            types.append(cid)
        n=r.get('i'); assert 0<=n<2000000
        r.p=align(r.p)
        for _ in range(n):
            pid,off,sz,idx=r.get('qqIi')
            assert 0<=idx<len(types)
            yield types[idx],base+start+off,sz
    def textures(self):
        for off,n,flags,name in self.files:
            if not flags&4:continue
            for cid,rel,sz in self.objects(off):
                if cid in (28,89,117,187,188):
                    b=self.read(rel,min(sz,512))
                    np=align(4+struct.unpack_from('<i',b)[0])
                    yield cid,b[np:],sz-np
