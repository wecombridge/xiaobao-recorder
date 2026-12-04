"""Independent local oracle vectors, not the legacy FFmpeg PCM as golden."""
from array import array
from pathlib import Path
import math
import sys
import pytest
from test_native_siren import helper, run, assert_frames, RAW

VECTORS=Path(__file__).with_name('Tests')/'Fixtures/SirenReference'

def samples(data):
    values=array('h',data)
    if sys.byteorder!='little':values.byteswap()
    return values

def assert_reference(actual,expected):
    assert len(actual)==len(expected)
    a,b=samples(actual),samples(expected)
    maximum=max((abs(x-y) for x,y in zip(a,b)),default=0)
    assert maximum<=1, f'oracle max error {maximum} LSB (expected <=1); no audio samples logged'

@pytest.mark.parametrize('name',['checknetwork_en','power_not_good_en'])
def test_public_full_pcm_matches_independent_reference(helper,name):
    raw=(RAW/(name+'.g722')).read_bytes();result=run(helper,raw)
    assert_frames(result,len(raw)//40)
    assert_reference(result.stdout,(VECTORS/(name+'.s16le')).read_bytes())

@pytest.mark.parametrize('name',['tone0','tone1'])
def test_generated_tones_match_reference_not_legacy_phase(helper,name):
    raw=(VECTORS/(name+'.g722')).read_bytes();result=run(helper,raw)
    assert_frames(result,50)
    expected=(VECTORS/(name+'.ref.s16le')).read_bytes()
    assert_reference(result.stdout,expected)
    a,b=samples(result.stdout),samples(expected)
    dot=sum(x*y for x,y in zip(a,b));energy=math.sqrt(sum(x*x for x in a)*sum(y*y for y in b))
    assert dot/energy>0.999999

def test_encoder_generated_saturation_is_full_valid_frame(helper):
    result=run(helper,(VECTORS/'synthetic_encoder_saturation.g722').read_bytes())
    assert_frames(result,1)
    assert b'SIREN_VALID_SATURATION frame=0\n' in result.stderr
    assert_reference(result.stdout,(VECTORS/'synthetic_encoder_saturation.s16le').read_bytes())
