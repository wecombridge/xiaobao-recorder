"""Public-fixture regression tests; compile only into pytest's private tmp directory."""
from pathlib import Path
import re
import subprocess
import zlib

import pytest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = Path(__file__).with_name('NativeSiren') / 'B01ASirenDecoder.c'
RAW = Path(__file__).with_name('Tests') / 'Fixtures/SirenReference'
MAGIC = b'B01ASIRN1\n'

@pytest.fixture(scope='session')
def helper(tmp_path_factory):
    out = tmp_path_factory.mktemp('native-siren') / 'decoder'
    subprocess.run(['clang', '-O2', '-ffp-contract=off', '-Wall', '-Wextra', '-Werror',
                    '-I/opt/homebrew/include', str(SOURCE), '-L/opt/homebrew/lib',
                    '-lavutil', '-lm', '-o', str(out)], check=True)
    return out

def run(helper, frames=b'', magic=MAGIC, args=('--stream',)):
    return subprocess.run([str(helper), *args], input=magic + frames,
                          capture_output=True, timeout=10)

def reference(data):
    return subprocess.run(['ffmpeg', '-hide_banner', '-loglevel', 'error',
        '-f', 'g722', '-c:a', 'siren', '-raw_packet_size', '40',
        '-i', 'pipe:0', '-f', 's16le', 'pipe:1'], input=data,
        capture_output=True, timeout=10)

def rows(result):
    return [tuple(int(x, 0) for x in m.groups()) for m in re.finditer(
        rb'^0, (\d+), (\d+), 320, 640, (0x[0-9a-f]{8})$', result.stderr, re.M)]

def assert_frames(result, count):
    assert result.returncode == 0, result.stderr
    assert len(result.stdout) == count * 640, result.stderr
    parsed = rows(result)
    assert len(parsed) == count
    for i, (pts, dts, crc) in enumerate(parsed):
        assert pts == dts == i * 320
        assert crc == zlib.adler32(result.stdout[i*640:(i+1)*640], 0)
    assert b'SIREN_INVALID' not in result.stderr

def test_public_network_complete_not_legacy_transform(helper):
    data = (RAW / 'checknetwork_en.g722').read_bytes()
    assert len(data) == 226 * 40
    r = run(helper, data)
    assert_frames(r, 226)
    assert b'SIREN_VALID_SATURATION frame=66\n' in r.stderr
    ref = reference(data[:66*40])
    assert ref.returncode == 0, ref.stderr
    # Legacy output is demonstrably not the oracle: its inverse-transform
    # coordinates differ. Independent reference acceptance is tested separately.
    assert r.stdout[:66*640] != ref.stdout

def test_public_power_replaces_legacy_transform(helper):
    data = (RAW / 'power_not_good_en.g722').read_bytes()
    assert len(data) == 149 * 40
    r = run(helper, data)
    assert_frames(r, 149)
    ref = reference(data)
    assert ref.returncode == 0, ref.stderr
    assert r.stdout != ref.stdout

@pytest.mark.parametrize('payload', [b'', b'B01ASIRN0\n', MAGIC[:-1], MAGIC+b'\0'])
def test_bad_header_or_partial_frame(helper, payload):
    r = run(helper, magic=payload)
    assert r.returncode != 0
    assert not r.stdout
    assert b'SIREN_FATAL reason=' in r.stderr

@pytest.mark.parametrize('args', [(), ('--wat',), ('--stream', 'x')])
def test_unknown_argv(helper, args):
    r = run(helper, args=args)
    assert r.returncode != 0
    assert not r.stdout

def test_empty_stream(helper):
    assert_frames(run(helper), 0)

# Encoder-generated compressed frame only, not PCM. Independent reference:
# Lastique/libg7221 e7db1cc39e3fe37d8dda328a69eb523115f0fd32, float encoder
# (16000,16000), seed=1 LCG x=x*1664525+1013904223, int16(x>>16), frame292.
SYNTHETIC = bytes.fromhex(
    'd538c91f3d5e94bd39da5956a420c1e45c0c1ee06e43896523fc631bfbf1f11f3bc9117d7c62a9ad')

@pytest.mark.parametrize('position', [0, 2, 4])
@pytest.mark.parametrize('synthetic', [False, True])
def test_saturation_head_middle_tail(helper, position, synthetic):
    data = (RAW / 'checknetwork_en.g722').read_bytes()
    sat = SYNTHETIC if synthetic else data[66*40:67*40]
    frames = [data[:40]] * 5
    frames[position] = sat
    r = run(helper, b''.join(frames))
    assert_frames(r, 5)
    assert r.stderr.count(b'SIREN_VALID_SATURATION') == 1
    assert f'SIREN_VALID_SATURATION frame={position}\n'.encode() in r.stderr
    assert any(r.stdout[position*640:(position+1)*640])

@pytest.mark.parametrize('rate', range(15))
def test_nonmax_mutated_frame_rejected(helper, rate):
    data = (RAW / 'checknetwork_en.g722').read_bytes()[66*40:67*40]
    binary = list(''.join(f'{x:08b}' for x in data))
    binary[46:50] = f'{rate:04b}'
    frame = int(''.join(binary), 2).to_bytes(40, 'big')
    r = run(helper, frame)
    assert r.returncode == 0
    assert not r.stdout
    reason = 'padding' if rate < 4 else 'bits'
    assert f'SIREN_INVALID_FRAME frame=0 reason={reason}\n'.encode() in r.stderr
    assert b'SIREN_VALID_SATURATION' not in r.stderr


def test_padding_invalid_does_not_commit_state(helper):
    data = (RAW / 'checknetwork_en.g722').read_bytes()
    good = data[65*40:66*40]
    assert good[-1] & 1
    bad = good[:-1] + bytes([good[-1] & ~1])
    r = run(helper, good + bad + good)
    assert r.returncode == 0
    assert r.stdout == run(helper, good + good).stdout
    assert b'SIREN_INVALID_FRAME frame=1 reason=padding\n' in r.stderr
    assert [row[0] for row in rows(r)] == [0, 640]

@pytest.mark.parametrize('length', [1, 20, 39])
def test_truncated_frame_after_valid_output(helper, length):
    good = (RAW / 'power_not_good_en.g722').read_bytes()[:40]
    r = run(helper, good + good[:length])
    assert r.returncode != 0
    assert len(r.stdout) == 640
    assert b'SIREN_FATAL reason=partial_frame\n' in r.stderr

@pytest.mark.parametrize('path', sorted(RAW.glob('*.g722')), ids=lambda p: p.name)
def test_all_public_fixtures(helper, path):
    data = path.read_bytes()
    assert len(data) % 40 == 0
    assert_frames(run(helper, data), len(data)//40)


@pytest.mark.parametrize('prefix', ['111110100', '000001000'])
def test_unclipped_envelope_outside_reference_range(helper, prefix):
    # First power=24 then +1 =>25, or first=-7 then -12 =>-19.
    frame = int(prefix + '1' * (320-len(prefix)), 2).to_bytes(40, 'big')
    r = run(helper, frame)
    assert r.returncode == 0
    assert not r.stdout
    assert b'SIREN_INVALID_FRAME frame=0 reason=envelope\n' in r.stderr


def test_vector_unit_boundaries(tmp_path):
    # Include the implementation in an isolated C unit harness (no extra product argv).
    harness = tmp_path / 'unit.c'
    harness.write_text('#define main product_main\n#include "' + str(SOURCE) + '"\n'
        '#undef main\n#include <assert.h>\n' + r'''
int main(void) {
    uint8_t data[40]={0};
    float dev[14], coefs[320];
    int cats[14];
    uint32_t dw[4];
    for (int i=0;i<14;i++) { dev[i]=2; cats[i]=0; }
    for (int rate=0;rate<16;rate++) {
        Bits b={data,320}; int sat=0;
        for(int i=0;i<4;i++) dw[i]=1;
        for(int i=0;i<320;i++) coefs[i]=123;
        const char *why=decode_vectors(&b,rate,dev,cats,coefs,dw,&sat);
        if(rate<15) { assert(why && !strcmp(why,"bits")); assert(!sat); }
        else {
            assert(!why && sat);
            for(int i=0;i<280;i++) assert(fabsf(coefs[i])==2*0.70711f*22);
        }
    }
    Bits b={data,0}; int sat=0;
    cats[0]=8;
    assert(!strcmp(decode_vectors(&b,15,dev,cats,coefs,dw,&sat),"categories"));
    cats[0]=-1;
    assert(!strcmp(decode_vectors(&b,15,dev,cats,coefs,dw,&sat),"categories"));
    int next;
    assert(tree_branch(0,-1,0,&next)<0);
    assert(tree_branch(0,360,0,&next)<0);
    assert(tree_branch(7,0,0,&next)<0);
    assert(tree_branch(1,186,0,&next)<0); /* unreachable zero/corrupt-tree edge */
    assert(!tree_branch(0,0,1,&next) && next==1);
    b.pos=320; assert(bit(&b)==-1); assert(bits(&b,1)==-1);
    return 0;
}
''')
    exe = tmp_path / 'unit'
    subprocess.run(['clang', '-O1', '-g', '-ffp-contract=off',
        '-fsanitize=address,undefined', '-fno-sanitize-recover=all',
        '-I/opt/homebrew/include', str(harness), '-L/opt/homebrew/lib',
        '-lavutil', '-lm', '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True, timeout=10, capture_output=True)
