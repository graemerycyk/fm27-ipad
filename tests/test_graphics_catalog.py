import sys,struct
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'tools'))
import graphics_catalog as gc
name='art-stadiums-pitch_assets_all.bundle'
a=struct.pack('<II',1234,87654)
b=struct.pack('<II',4321,34567)
base=b'X'*105+name.encode()+b'X'*60+a+b'other'
assert gc.updated(base,[(name,a,b)])==base.replace(a,b)
for data,items in [(base+a,[(name,a,b)]),(base,[('other-file',a,b)]),(base,[(name,a,b)]*2),(base,[(name,a,bytes(8))])]:
    try:gc.updated(data,items)
    except AssertionError:pass
    else:raise AssertionError('Ambiguous, disabled or unrelated entry accepted')
print('Local graphics catalogue scope and verification checks passed')
