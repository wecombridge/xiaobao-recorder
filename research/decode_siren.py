"""Experimental offline decoder for stripped, contiguous 40-byte Siren frames.

Requires an existing FFmpeg with its generic `siren` decoder. Does not execute
any APK code, contact cloud services, or access Bluetooth. Not a BLE receiver.
Compatibility is tested only against selected packaged App audio, not B01A
recordings or bit-exact output from the App decoder.
"""
from __future__ import annotations

import argparse
import io
import struct
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

FRAME_BYTES = 40
SAMPLES_PER_FRAME = 320
SAMPLE_RATE = 16000
MAX_INPUT_BYTES = 4_000_000


class DecodeError(Exception):
    """Decoding failed or output was incomplete; no partial result is returned."""


def wrap_frames(data: bytes) -> bytes:
    """Put frames in a temporary WAV carrier without modifying their payload.

    0x028E is ONLY a demuxing carrier tag (normally MSN Siren); the decoder must
    explicitly be overridden to generic `siren`. Do not play this carrier as-is.
    Each demuxer packet must be constrained to 40 bytes, not a whole BLE group.
    """
    if not data or len(data) % FRAME_BYTES or len(data) > MAX_INPUT_BYTES:
        raise ValueError('Expected nonempty contiguous 40-byte frames, at most 4 MB')
    samples = len(data) // FRAME_BYTES * SAMPLES_PER_FRAME
    fmt = struct.pack('<HHIIHHH', 0x028E, 1, SAMPLE_RATE, 2000, FRAME_BYTES, 0, 0)
    body = (
        b'WAVEfmt ' + struct.pack('<I', len(fmt)) + fmt
        + b'fact' + struct.pack('<II', 4, samples)
        + b'data' + struct.pack('<I', len(data)) + data
    )
    return b'RIFF' + struct.pack('<I', len(body)) + body


def decode_frames(data: bytes, ffmpeg: str = 'ffmpeg') -> bytes:
    """Decode strictly and reject any diagnostic or missing output samples."""
    carrier = wrap_frames(data)
    expected_samples = len(data) // FRAME_BYTES * SAMPLES_PER_FRAME
    with tempfile.TemporaryDirectory(prefix='xiaobao-siren-') as directory:
        root = Path(directory)
        source = root / 'carrier.wav'
        target = root / 'decoded.wav'
        source.write_bytes(carrier)
        command = [
            ffmpeg, '-nostdin', '-hide_banner', '-v', 'warning', '-xerror', '-n',
            '-max_size', str(FRAME_BYTES), '-c:a', 'siren', '-i', str(source),
            '-c:a', 'pcm_s16le', str(target),
        ]
        try:
            result = subprocess.run(command, capture_output=True, text=True, timeout=120)
        except (OSError, subprocess.TimeoutExpired) as error:
            raise DecodeError(f'Could not run FFmpeg: {error}') from error
        if result.returncode or result.stderr.strip():
            raise DecodeError(f'FFmpeg rejected stream: {result.stderr.strip()}')
        try:
            decoded = target.read_bytes()
            with wave.open(io.BytesIO(decoded), 'rb') as wav:
                valid = (
                    wav.getnchannels() == 1 and wav.getsampwidth() == 2
                    and wav.getframerate() == SAMPLE_RATE
                    and wav.getnframes() == expected_samples
                    and len(wav.readframes(expected_samples)) == expected_samples * 2
                )
        except (OSError, wave.Error, EOFError) as error:
            raise DecodeError(f'Invalid PCM output: {error}') from error
        if not valid:
            raise DecodeError('Wrong PCM format or incomplete sample count')
        return decoded


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('input', type=Path, help='Raw contiguous 40-byte frames, NOT BLE packets')
    parser.add_argument('output', type=Path, help='New PCM WAV file; existing files are never overwritten')
    args = parser.parse_args(argv)
    try:
        if args.output.exists():
            raise FileExistsError(f'Output already exists: {args.output}')
        if args.input.stat().st_size > MAX_INPUT_BYTES:
            raise ValueError('Input exceeds the 4 MB experimental limit')
        decoded = decode_frames(args.input.read_bytes())
        with args.output.open('xb') as stream:
            stream.write(decoded)
    except (OSError, ValueError, DecodeError) as error:
        print(f'ERROR: {error}', file=sys.stderr)
        return 1
    print('Decoded offline PCM WAV (16000 Hz, mono, 16-bit); live B01A compatibility unverified.')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
