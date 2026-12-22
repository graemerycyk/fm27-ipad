"""Build a local Unity Addressables catalogue for the staged match graphics."""
import struct
import sys
import zlib
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from local_unity import Bundle
if not __debug__:
    raise RuntimeError('Verification requires assertions')

def entry(bundle):
    # Standard UnityFS CRC32 covers the uncompressed file contents.
    with bundle.open('rb') as stream:
        reader=Bundle(stream)
        crc=0
        for k in range(len(reader.blocks)):
            crc=zlib.crc32(reader.readblock(k),crc)
        reader.readblock.cache_clear()
        return struct.pack('<II',crc,bundle.stat().st_size)

def updated(original,records):
    result=bytearray(original)
    positions=set()
    for name,old,new in records:
        assert len(old)==len(new)==8 and old!=new and all(struct.unpack('<II',new))
        assert original.count(old)==1
        p=original.index(old)
        assert p>=100 and name.encode('ascii') in original[max(0,p-224):p]
        assert not positions.intersection(range(p,p+8))
        positions.update(range(p,p+8))
        result[p:p+8]=new
    assert len(result)==len(original)
    assert all(i in positions for i,c in enumerate(result) if c!=original[i])
    return bytes(result)

def build(src,art):
    catalog=(src.parent/'catalog.bin').read_bytes()
    assert struct.unpack_from('<II',catalog,0)==(0x0de38942,2)
    outputs=sorted(art.glob('*.bundle.bin'))
    assert len(outputs)==97
    rows=[(p.name[:-4],entry(src/p.name[:-4]),entry(p)) for p in outputs]
    data=updated(catalog,rows)
    with (art/'catalog.bin.bin').open('xb') as out:out.write(data)
    again=(art/'catalog.bin.bin').read_bytes()
    for key,previous,current in rows:
        assert again[catalog.index(previous):catalog.index(previous)+8]==current
    print('Verified 97 local catalogue CRC32 and size records. Other entries unchanged.')

if __name__=='__main__':
    work=Path(sys.argv[1]).resolve(strict=True)
    assert work.parent.parent==Path('/private/tmp') and work.parent.name.startswith('FM27Stage.') and work.name=='work'
    assert (work/'lab.plist').is_file() and (work/'FM27Assets/version.txt').read_text().strip()=='27.2.1.2536568'
    build(work/'FM27Assets/StreamingAssets/aa/StandaloneOSX',work/'FM27.app/FM27MatchArt')
