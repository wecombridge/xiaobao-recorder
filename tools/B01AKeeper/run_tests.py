"""Build the local native helper, then run offline swift test on macOS 14+/arm64.

All remaining arguments are forwarded to swift test (for example,
--enable-code-coverage or --filter SirenTimelineDecoderTests). No dependencies
are downloaded or installed; no signing profile, app, or device is accessed.
"""
import argparse
from pathlib import Path
import subprocess
import sys

from build_native_decoder import build_helper


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    _, swift_args = parser.parse_known_args(argv)
    if swift_args[:1] == ['--']:
        swift_args = swift_args[1:]
    package_root = Path(__file__).resolve().parent
    if sys.platform != 'darwin':
        print('Tests require Apple Silicon macOS 14+; other platforms are unsupported.', file=sys.stderr)
        return 2
    try:
        # platform.machine() reports x86_64 under Rosetta, not the host hardware.
        hardware = subprocess.run(
            ['/usr/sbin/sysctl', '-n', 'hw.optional.arm64'],
            cwd=package_root, capture_output=True, text=True, check=True,
        )
        if hardware.stdout.strip() != '1':
            print('Tests require Apple Silicon macOS 14+; Intel is not validated.', file=sys.stderr)
            return 2
        build_helper(package_root / '.build/native/B01ASirenDecoder')
        # Reset Rosetta Python's inherited binpref before Swift launches xctest.
        subprocess.run(
            ['/usr/bin/arch', '-arm64', '/usr/bin/xcrun', 'swift', 'test', *swift_args],
            cwd=package_root, check=True,
        )
    except subprocess.CalledProcessError as error:
        return error.returncode
    return 0


if __name__ == '__main__':
    sys.exit(main())
