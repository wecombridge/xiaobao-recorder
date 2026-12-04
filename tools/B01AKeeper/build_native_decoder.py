"""Compile the auditable local decoder against an already-installed public libavutil.
No downloads, system installation, private keys, application launch, or audio capture.
"""
from pathlib import Path
import argparse
import subprocess


def build_helper(output):
    root=Path(__file__).resolve().parent
    prefix=next((p for p in [Path('/opt/homebrew'),Path('/usr/local')]
                 if (p/'include/libavutil/tx.h').is_file() and (p/'lib/libavutil.dylib').is_file()),None)
    if prefix is None:
        raise SystemExit('Existing FFmpeg public libavutil headers/library unavailable; nothing will be downloaded or installed.')
    output=Path(output)
    output.parent.mkdir(parents=True,exist_ok=True)
    subprocess.run(['/usr/bin/clang','-O2','-ffp-contract=off','-Wall','-Wextra','-Werror',
                    '-I'+str(prefix/'include'),str(root/'NativeSiren/B01ASirenDecoder.c'),
                    '-L'+str(prefix/'lib'),'-lavutil','-lm','-o',str(output)],check=True)
    if not output.is_file() or output.is_symlink():
        raise SystemExit('Native decoder build did not produce a regular executable.')
    output.chmod(0o755)
    return output


def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output',type=Path,default=Path(__file__).resolve().parent/'.build/native/B01ASirenDecoder')
    args=parser.parse_args(argv)
    print('Built local decoder:',build_helper(args.output))


if __name__=='__main__':
    main()
