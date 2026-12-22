"""Select existing lower mip levels in separate, private graphics resources.
Only read pre-verified FM27 Mac art. Never write to the source or career data.
"""
import subprocess, ctypes, hashlib, json, os, plistlib, re, struct, sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from match_exit import BACKDROPS, MATCH, SCENES, probe_settings, backdrops
from local_unity import Bundle, R, align, decode, lib
if not __debug__:
    raise RuntimeError("Verification requires assertions")
enc=lib.LZ4_compress_default
enc.argtypes=[ctypes.c_char_p,ctypes.c_void_p,ctypes.c_int,ctypes.c_int]
enc.restype=ctypes.c_int
def lz4(payload):
    capacity=len(payload)+len(payload)//255+16
    out=ctypes.create_string_buffer(capacity)
    n=enc(payload,out,len(payload),capacity)
    assert n>0
    return out.raw[:n]

def lower(chain,layers,w,h,levels,block,drop):
    # Each slice stores its entire mip chain, including the tiny last blocks.
    assert 0<drop<levels<=16 and block in (8,16) and 0<layers<=256
    sizes=[max(1,((w>>j)+3)//4)*max(1,((h>>j)+3)//4)*block for j in range(levels)]
    skip=sum(sizes[:drop])
    stride=sum(sizes)
    assert stride*layers==len(chain)
    out=b''.join(chain[a+skip:a+stride] for a in range(0,len(chain),stride))
    assert len(out)==layers*(stride-skip)
    return out

def u32(data,p):
    return struct.unpack_from('<I',data,p)[0]

def textures(bundle,face_tool=None):
    assert len(bundle.files)==2
    (start,total,mode,tag),(resource,capacity,kind,ref)=bundle.files
    assert start==0 and mode==4 and kind==0 and ref==tag+b'.resS' and resource>=total
    expected=b'archive:/'+tag+b'/'+ref
    for cid,pos,length in bundle.objects(start):
        if cid not in (28,187) or length>640:
            continue
        assert pos>=0 and pos+length<=total
        data=bundle.read(pos,length)
        base=align(4+u32(data,0))
        row=data[base:]
        if len(row)<92:continue
        levels=u32(row,24)
        if levels==1 and cid==28 and face_tool is not None:
            w,h,n,stripped,fmt=struct.unpack_from('<5I',row,4)
            if w!=2048 or h!=2048:continue
            assert n==4194304 and stripped==0 and fmt==12 and u32(row,28)==0
            g=u32(row,32)
            group=row[36:36+g]
            assert group in (b'',b'ManagerMaps')
            meta=36+align(g)
            stream=meta+52
            assert row[meta]==0 and u32(row,meta+8)==1 and u32(row,meta+12)==2 and not u32(row,stream)
            srgb=u32(row,meta+44)
            assert srgb==int(not group)
            off,size,plen=struct.unpack_from('<QII',row,stream+4)
            assert row[stream+20:stream+20+plen]==expected and size==n and off+size<=capacity
            pixels=resource+off
            small=subprocess.run([str(face_tool),'bc3srgb' if srgb else 'bc3','2048'],
                   input=bundle.read(pixels,size),stdout=subprocess.PIPE,check=True).stdout
            assert len(small)==512*512*4
            fields={4:512,8:512,12:len(small),20:4,stream+12:len(small)}
            yield cid,[(pos+base+k,struct.pack('<I',v)) for k,v in fields.items()],(pixels,size,small),w,h,1
        if levels<2:continue
        if cid==28:
            w,h,n,stripped,fmt=struct.unpack_from('<5I',row,4)
            if stripped or fmt not in (10,12,25,26,27):continue
            layers=1
            block=8 if fmt in (10,26) else 16
            g=u32(row,32)
            meta=36+align(g)
            if g>64 or row[meta] or u32(row,meta+8)!=1 or u32(row,meta+12)!=2:continue
            stream=meta+52
            fields=[4,8,12,24]
        else:
            fmt,w,h,layers=struct.unpack_from('<4I',row,8)
            if fmt not in (96,101) or u32(row,28)!=0 or layers<=1:continue
            n=u32(row,32)
            block=8 if fmt==96 else 16
            stream=72
            fields=[12,16,32,24]
        if min(w,h)<128 or max(w,h)>8192 or max(w,h)<=512:continue
        if w&(w-1) or h&(h-1) or levels!=max(w,h).bit_length():continue
        if len(row)<stream+20 or u32(row,stream):continue
        off,size,plen=struct.unpack_from('<QII',row,stream+4)
        assert row[stream+20:stream+20+plen]==expected
        assert n==size and off+size<=capacity and 0<size<=128*2**20
        drop=min(max(w,h).bit_length()-10,2)
        if cid==187 and layers==20 and fmt==96 and w==h==1024:
            assert data[4:4+u32(data,0)] in (b'PlayerMale_SkinTones',b'PlayerFemale_SkinTones')
            drop=2
        pixels=resource+off
        small=lower(bundle.read(pixels,n),layers,w,h,levels,block,drop)
        # Preserve the file table and original .resS offsets; unused space
        # compresses to little more than a run of zeros in the staged copy.
        fields.append(stream+12)
        edits=[(pos+base+field,struct.pack('<I',val)) for field,val in
               zip(fields,[w>>drop,h>>drop,len(small),levels-drop,len(small)])]
        yield cid,edits,(pixels,n,small),w,h,layers

def sky_asset(name):
    return name.startswith(('art-lighting-skies_assets_','scenes_scenes_changingroom')) or name=='shaders_assets_fm_environment_blendableskybox.bundle'

def skies(b,program):
    (start,total,mode,tag),(resource,capacity,kind,ref)=b.files[:2]
    assert start==0 and mode==4 and kind==0 and ref==tag+b'.resS' and resource>=total
    expected=b'archive:/'+tag.split(b'.')[0]+b'/'+ref
    for cid,pos,length in b.objects(0):
        if cid!=89 or length>1024:continue
        data=b.read(pos,length)
        base=align(4+u32(data,0))
        row=data[base:]
        if len(row)<108 or u32(row,4)<512:continue
        edge,h,face,stripped,fmt,levels=struct.unpack_from('<6I',row,4)
        assert edge==h and edge in (512,1024,2048) and stripped==0 and fmt in (10,24)
        assert (u32(row,32),u32(row,44),u32(row,48),u32(row,88))==(0,6,2,0)
        assert u32(row,80)==int(fmt==10)
        off,size,plen=struct.unpack_from('<QII',row,92)
        assert size==face*6 and off+size<=capacity and row[108:108+plen]==expected
        pixels=resource+off
        src=b.read(pixels,size)
        if levels in (10,11):
            assert (edge,levels,fmt,face) in ((1024,11,24,1398128),(512,10,24,349552),(512,10,10,174776))
            small=lower(src,6,edge,h,levels,16 if fmt==24 else 8,levels-9)
            newEdge,newFormat,newLevels=256,fmt,9
        else:
            assert levels==1 and face==edge*edge//(1 if fmt==24 else 2)
            newEdge,newFormat,newLevels=edge//4,(17 if fmt==24 else 4),1
            small=subprocess.run([str(program),'bc6h' if fmt==24 else 'bc1',str(edge)],
                                 input=src,stdout=subprocess.PIPE,check=True).stdout
            assert len(small)==6*newEdge*newEdge*(8 if fmt==24 else 4) and any(small)
        assert 0<len(small)<size and len(small)%6==0
        changes={4:newEdge,8:newEdge,12:len(small)//6,20:newFormat,24:newLevels,100:len(small)}
        yield cid,[(pos+base+k,struct.pack('<I',v)) for k,v in changes.items()],(pixels,size,small),edge,h,6

GRAPHICS = "graphics_assets_all.bundle"

def kitSetting(b,desired=256):
    # FM.Graphics.Settings.SettingsHolder has one MaxTextureSize per platform.
    # Check this release's name, field order and values before making a private copy.
    assert len(b.files)==1 and b.files[0][:3]==(0,21912,4)
    assert b.flags==579 and len(b.blocks)==1
    stream=b.read(0,b.files[0][1])
    fields=(b'm_defaultPlatform',b'MaxTextureSize',b'm_pcPlatform',b'm_iOSPlatform',
            b'm_tvOSPlatform',b'm_switchPlatform',b'm_ps5Platform',b'm_xboxSeriesPlatform')
    start=0
    for name in fields:
        assert stream.count(name+bytes(1))==1
        start=stream.index(name+bytes(1),start)+len(name)+1
    matches=[o for cid,o,n in b.objects(0) if cid==114 and n==72 and
             stream[o+28:o+44]==struct.pack('<I',12)+b'SettingsData']
    assert matches==[21840]
    p=matches[0]+44
    values=struct.unpack_from('<7I',stream,p)
    assert values==(1024,2048,256,256,256,512,512) and desired==values[2]
    yield 114,[],(p+4,4,struct.pack('<I',desired)),0,0,0

def skin(name):
    return bool(re.fullmatch(r'art-characters-(male|female)-skin_assets_(?:skin[a-z]+_(?:male|female))?\.bundle',name))

def character(name):
    return bool(re.fullmatch(r'art-characters-(male|female)-skin_assets_skin[a-z]+_(male|female)\.bundle',name) or
                re.fullmatch(r'art-characters-(male|female)-outfits_assets_assets_art_materials_characters_(male|female)_clothes_manager\.bundle',name))

def eligible(name):
    if name in BACKDROPS or name==MATCH:return True
    if name==GRAPHICS or character(name) or skin(name):return True
    if sky_asset(name):
        return bool(re.fullmatch(r'[a-z0-9_-]+\.bundle',name))

    return (re.fullmatch(r'(?:art-|match-)[a-z0-9_.-]+\.bundle',name) is not None and '..' not in name
       and name.startswith(('art-characters-male-player_', 'art-characters-female-player_',
       'art-characters-shared-player_', 'art-environments-', 'art-props-stadiums_',
       'art-props-electricals_', 'art-props-sportsaccessories_', 'art-props-vehicles_',
       'art-props-people_', 'art-vegetation-', 'art-stadiums-pitch_', 'match-assets_',
       'match-cutscenes_', 'match-crowd_')))

def adjustments(b,name,program):
    if name==GRAPHICS:
        yield from kitSetting(b)
    elif name in BACKDROPS:
        yield from backdrops(b,name,program.with_name("mac_backdrop"))
    elif sky_asset(name):
        yield from skies(b,program)
    elif name!=MATCH:
        yield from textures(b,program if skin(name) else None)
        if name=='match-assets_assets_all.bundle':
            yield from skies(b,program)
    if name in SCENES:
        yield from probe_settings(b,name)

def convert(original,target,program=None):
    assert eligible(original.name) and not original.is_symlink() and not target.exists()
    with original.open('rb') as f:
        b=Bundle(f)
        is_sky=sky_asset(original.name)
        is_kit=original.name==GRAPHICS
        if is_kit:
            assert len(b.files)==1
            before=b.read(0,b.files[0][1])
        elif original.name==MATCH:
            assert len(b.files)==2 and all(m==4 for _,_,m,_ in b.files)
        else:
            if len(b.files)<2 or not b.files[1][3].endswith(b'.resS'):return
            assert len(b.files)==2 or (is_sky and len(b.files)==3)
        assert b.flags==579 and len(b.blocks)<=10000
        f.seek(0)
        hdr=R(f.read(64)); hdr.z();hdr.get('I');hdr.z();hdr.z()
        dims=hdr.p
        total,csize,usize,flags=hdr.get('QIII')
        assert align(hdr.p,16)==64 and total==original.stat().st_size
        table=bytearray(decode(f.read(csize),usize,flags))
        assert table[:16]==bytes(16)
        obj=arr=0
        spans=[]
        cubes=scene=0
        for cid,edits,payload,w,h,layers in adjustments(b,original.name,program):
            cubes+=int(cid==89)
            scene+=int(cid in (104,215))
            obj+=1
            arr+=int(cid==187)
            spans.extend((p,len(val),val) for p,val in edits)
            spans.append(payload)
        if obj==0:return
        spans.sort()
        assert all(a+n<=bpos for (a,n,_),(bpos,_,_) in zip(spans,spans[1:]))
        expected=[]
        segments=[]
        ix=0
        for k,(co,n,c,fl) in enumerate(b.blocks):
            start=b.index[k]
            assert n<=131072 and fl in (0,3,2)
            f.seek(co)
            raw=f.read(c)
            block=bytearray(decode(raw,n,fl))
            changed=False
            while ix<len(spans):
                p,size,image=spans[ix]
                if p>=start+n:break
                a=max(start,p)
                last=min(start+n,p+size)
                assert last>a
                block[a-start:last-start]=image[a-p:last-p].ljust(last-a,b'\0')
                changed=True
                if p+size>last:break
                ix+=1
            expected.append(hashlib.sha256(block).digest())
            if changed:
                raw=lz4(bytes(block))
                raw,fl=(raw,2) if len(raw)<n else (bytes(block),0)
            struct.pack_into('>IIH',table,20+k*10,n,len(raw),fl)
            segments.append(raw)
        assert ix==len(spans)
        compressed=lz4(bytes(table))
        header=bytearray(hdr.b)
        data_start=align(len(header)+len(compressed),16)
        struct.pack_into('>QI',header,dims,data_start+sum(map(len,segments)),len(compressed))
        with target.open('xb') as out:
            out.write(header)
            out.write(compressed)
            out.write(bytes(data_start-out.tell()))
            out.writelines(segments)
        files=b.files
        b.readblock.cache_clear()
        del segments,spans
    with target.open('rb') as f:
        verify=Bundle(f)
        assert verify.files==files and len(verify.blocks)==len(expected)
        for k,check in enumerate(expected):
            assert hashlib.sha256(verify.readblock(k)).digest()==check
        if is_kit:
            after=verify.read(0,verify.files[0][1])
            assert after==before[:21888]+struct.pack('<I',256)+before[21892:]
            print('Verified only PC kit texture size changed from 2048 to iOS 256',flush=True)
        verify.readblock.cache_clear()
    return dict(objects=obj,arrays=arr,cubes=cubes,scene=scene,original=total,size=target.stat().st_size)

def stage(src,out,program):
    assert src.is_dir() and src.name=='StandaloneOSX' and not out.exists()
    out.mkdir(mode=0o700)
    stats={}
    for p in sorted(src.glob('*.bundle')):
        if not eligible(p.name):continue
        entry=convert(p,out/(p.name+'.bin'),program)
        if entry:stats[p.name]=entry
    chars=[v['objects'] for p,v in stats.items() if character(p) or skin(p)]
    assert len(chars)==16 and sum(chars)==288 and stats[GRAPHICS]['objects']==1
    print('Verified 16 character bundles with 288 smaller textures',flush=True)
    assert all(stats[n]['objects']==count for n,count in BACKDROPS.items())
    assert sum(v['scene'] for v in stats.values())==14
    assert len(stats)==97
    print('Verified 64 backgrounds and 14 reflection settings',flush=True)
    counts=[v['cubes'] for p,v in stats.items() if v['cubes']]
    print('Verified sky and reflection maps',len(counts),sum(counts),flush=True)
    assert len(counts)==49 and sum(counts)==57
    sums={k:sum(s[k] for s in stats.values()) for k in ('objects','arrays','size','original')}
    print('Verified local match art',len(stats),sums,flush=True)
    assert sums['arrays']>=10 and sums['objects']>200 and 0<sums['size']<sums['original']
    return stats
if __name__=='__main__':
    work=Path(sys.argv[1]).resolve(strict=True)
    assert work.parent.parent==Path('/private/tmp') and work.parent.name.startswith('FM27Stage.') and work.name=='work'
    assert (work/'lab.plist').is_file() and (work/'FM27Assets/version.txt').read_text().strip()=='27.2.1.2536568'
    assert plistlib.loads((work/'FM27.app/Info.plist').read_bytes())['CFBundleIdentifier'].endswith('.fm27dev')
    assert plistlib.loads((work/'lab.plist').read_bytes()).get('get-task-allow')
    stage(work/'FM27Assets/StreamingAssets/aa/StandaloneOSX',work/'FM27.app/FM27MatchArt',work/'mac_sky')
