"""Two synthetic array layers with independent block identities."""
from pathlib import Path
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'tools'))
from match_art import lower, lz4, decode, eligible
for n in (8,16):
    # 16x8, 8x4, 4x2, 2x1, 1x1
    chains=[[bytes([i+10*j])*n*b for i,b in enumerate([8,2,1,1,1])] for j in range(2)]
    data=b''.join(q for c in chains for q in c)
    for drop in (1,2):
        expected=b''.join(q for c in chains for q in c[drop:])
        result=lower(data,2,16,8,5,n,drop)
        assert result==expected
        assert decode(lz4(result),len(result),2)==expected
    try:
        lower(data[:-n],2,16,8,5,n,1)
    except AssertionError:
        pass
    else:
        raise AssertionError('Truncated array accepted')
assert eligible('art-characters-male-player_assets_all.bundle')
assert eligible('match-assets_assets_all.bundle')
for unwanted in ('../../../match-assets_assets_all.bundle','art-stadiums-pitch_test.fm','ui-icons.bundle','art-stadiums-pitch_..bundle'):
    assert not eligible(unwanted)
print('Independent mip chains, tiny blocks, truncation and graphics selection passed')
