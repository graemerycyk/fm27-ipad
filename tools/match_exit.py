"""Texture limits specific to the verified local 27.2.1 content layout."""
import struct
import subprocess
from local_unity import align

BACKDROPS = {'ui-backgrounds_assets_.bundle':36, 'ui-backgrounds_assets_common.bundle':28}
MATCH = 'scenes_scenes_matchplayback.bundle'
ROOMS = {'scenes_scenes_changingroom'+name+'.bundle':shape for name,shape in {
    'basic': ((1,1024,1),[512,1024]),
    'highend': ((0,256,1),[512,1024]),
    'standard': ((0,1024,1),[64,512,1024]),
    'stateoftheart': ((0,1024,1),[128,128,512,1024])
}.items()}
SCENES = dict(ROOMS)
SCENES[MATCH] = ((0,1024,2), [64]*8+[512]*2)

def probe_settings(b, name):
    """Lower only the large reflection resolutions. Retain lighting, modes and all references."""
    start,total,mode,tag=b.files[-1]
    assert mode==4 and total>0 and len(b.files)==(2 if name==MATCH else 3)
    expected,probes=SCENES[name]
    observed=[]
    settings=[]
    for cid,pos,n in b.objects(start):
        if cid not in (104,215):continue
        assert start<=pos and pos+n<=start+total
        row=b.read(pos,n)
        if cid==104:
            assert n==333 and struct.unpack_from('<iii',row,156)==expected
            field=160
            settings.append(pos)
        else:
            assert n==140
            field=32
            observed.append(struct.unpack_from('<I',row,field)[0])
        size=struct.unpack_from('<I',row,field)[0]
        if size>256:
            yield cid,[],(pos+field,4,struct.pack('<I',256)),0,0,0
    assert len(settings)==1 and sorted(observed)==probes

def backdrops(b,name,tool):
    (start,total,mode,tag),(resource,capacity,kind,ref)=b.files
    assert start==0 and mode==4 and kind==0 and ref==tag+b'.resS' and resource>=total
    expected=b'archive:/'+tag+b'/'+ref
    count=0
    for cid,pos,n in b.objects(0):
        if cid!=28:continue
        data=b.read(pos,n)
        base=align(4+struct.unpack_from('<I',data)[0])
        row=data[base:]
        w,h,size,drop,fmt,levels,flags,group,stream=struct.unpack_from('<9I',row,4)
        if w<3840:continue
        assert (w,h) in ((3840,2160),(4096,2304)) and size==w*h//2
        assert (drop,fmt,levels,flags,group,stream)==(0,10,1,0,0,0)
        assert struct.unpack_from('<II',row,44)==(1,2)
        assert struct.unpack_from('<I',row,80)[0]==1
        inline,off,length,plen=struct.unpack_from('<IQII',row,88)
        assert not inline and length==size and off+length<=capacity and row[108:108+plen]==expected
        small=subprocess.run([str(tool),str(w)],input=b.read(resource+off,length),
                             stdout=subprocess.PIPE,check=True).stdout
        assert len(small)==1280*720*4<size and small[3::4]==b'\xff'*(1280*720)
        fields={4:1280,8:720,12:len(small),20:4,100:len(small)}
        edits=[(pos+base+k,struct.pack('<I',v)) for k,v in fields.items()]
        count+=1
        yield cid,edits,(resource+off,length,small),w,h,1
    assert count==BACKDROPS[name]
