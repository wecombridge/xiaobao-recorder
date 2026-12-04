"""Offline tests: no Bluetooth, network, or APK code execution."""
import io
import struct
import subprocess
import wave
from pathlib import Path
from unittest.mock import patch

import pytest

import decode_siren as codec

ROOT = Path(__file__).resolve().parent
PUBLIC_VECTORS = ROOT.parent / 'tools/B01AKeeper/Tests/Fixtures/SirenReference'


def pcm_wav(samples: int, rate: int = 16000) -> bytes:
    buffer = io.BytesIO()
    with wave.open(buffer, 'wb') as wav:
        wav.setparams((1, 2, rate, 0, 'NONE', 'not compressed'))
        wav.writeframes(b'\x00\x00' * samples)
    return buffer.getvalue()


@pytest.mark.parametrize('size', [0, 1, 39, 41, 79])
def test_rejects_incomplete_frames(size):
    with pytest.raises(ValueError):
        codec.wrap_frames(bytes(size))


def test_rejects_oversized_input():
    with pytest.raises(ValueError):
        codec.wrap_frames(bytes(codec.MAX_INPUT_BYTES + 40))


def test_wrapper_has_exact_frame_alignment_and_unchanged_payload():
    data = bytes(range(40)) * 2
    wrapped = codec.wrap_frames(data)
    assert wrapped[:4] == b'RIFF'
    assert struct.unpack_from('<I', wrapped, 4)[0] == len(wrapped) - 8
    assert struct.unpack_from('<HHIIHHH', wrapped, 20) == (0x28E, 1, 16000, 2000, 40, 0, 0)
    assert wrapped.endswith(data)
    assert struct.unpack_from('<I', wrapped, 46)[0] == 640


def fake_run(result_data: bytes, returncode: int = 0, stderr: str = ''):
    def run(command, **kwargs):
        assert command[command.index('-max_size') + 1] == '40'
        assert '-xerror' in command
        assert command[command.index('-c:a') + 1] == 'siren'
        Path(command[-1]).write_bytes(result_data)
        return subprocess.CompletedProcess(command, returncode, '', stderr)
    return run


def test_validates_decoded_sample_count():
    with patch('decode_siren.subprocess.run', side_effect=fake_run(pcm_wav(320))):
        assert codec.decode_frames(bytes(40)) == pcm_wav(320)


@pytest.mark.parametrize('wav', [pcm_wav(0), pcm_wav(319), pcm_wav(320, 8000), b'not a wav'])
def test_rejects_incomplete_or_wrong_format_output(wav):
    with patch('decode_siren.subprocess.run', side_effect=fake_run(wav)):
        with pytest.raises(codec.DecodeError):
            codec.decode_frames(bytes(40))


@pytest.mark.parametrize('returncode,stderr', [(1, 'bad data'), (0, 'decoder warning')])
def test_rejects_decoder_errors_even_when_ffmpeg_exits_zero(returncode, stderr):
    with patch('decode_siren.subprocess.run', side_effect=fake_run(pcm_wav(320), returncode, stderr)):
        with pytest.raises(codec.DecodeError):
            codec.decode_frames(bytes(40))


@pytest.mark.parametrize('error', [FileNotFoundError('ffmpeg missing'), subprocess.TimeoutExpired('ffmpeg', 120)])
def test_reports_missing_decoder_or_timeout(error):
    with patch('decode_siren.subprocess.run', side_effect=error):
        with pytest.raises(codec.DecodeError):
            codec.decode_frames(bytes(40))


def test_cli_does_not_overwrite_existing_output(tmp_path):
    target = tmp_path / 'already.wav'
    target.write_bytes(b'keep')
    assert codec.main([str(tmp_path / 'missing'), str(target)]) == 1
    assert target.read_bytes() == b'keep'


def test_cli_success(tmp_path):
    source = tmp_path / 'data.raw'
    target = tmp_path / 'out.wav'
    source.write_bytes(bytes(40))
    with patch('decode_siren.decode_frames', return_value=pcm_wav(320)):
        assert codec.main([str(source), str(target)]) == 0
    assert target.read_bytes() == pcm_wav(320)


def test_cli_invalid_input_leaves_no_output(tmp_path):
    source = tmp_path / 'empty.raw'
    target = tmp_path / 'out.wav'
    source.write_bytes(b'')
    assert codec.main([str(source), str(target)]) == 1
    assert not target.exists()


@pytest.mark.parametrize('name', ['tone0.g722', 'power_not_good_en.g722'])
def test_actual_ffmpeg_decodes_public_or_synthetic_audio_with_full_sample_count(name):
    data = (PUBLIC_VECTORS / name).read_bytes()
    decoded = codec.decode_frames(data)
    with wave.open(io.BytesIO(decoded), 'rb') as wav:
        assert wav.getnframes() == len(data) // 40 * 320


def test_known_problem_sample_is_not_silently_accepted():
    data = (PUBLIC_VECTORS / 'checknetwork_en.g722').read_bytes()
    with pytest.raises(codec.DecodeError):
        codec.decode_frames(data)
