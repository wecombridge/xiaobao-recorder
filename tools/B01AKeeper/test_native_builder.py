"""Building a helper never downloads, installs, signs, or starts a microphone."""
from pathlib import Path
import importlib.util


def builder():
    path=Path(__file__).with_name('build_native_decoder.py')
    spec=importlib.util.spec_from_file_location('native_build',path)
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module);return module


def test_native_build_uses_only_existing_public_avutil(tmp_path,monkeypatch):
    b=builder();calls=[]
    def run(args,**kw):
        calls.append(args);Path(args[args.index('-o')+1]).write_bytes(b'test-only')
    monkeypatch.setattr(b.subprocess,'run',run)
    output=tmp_path/'Helpers/B01ASirenDecoder'
    result=b.build_helper(output)
    assert result==output
    assert len(calls)==1
    assert calls[0][0]=='/usr/bin/clang'
    assert '-ffp-contract=off' in calls[0]
    assert '-lavutil' in calls[0] and '-lavcodec' not in calls[0]
    assert not any('curl' in x or 'wget' in x or 'brew'==x for x in calls[0])
    assert not any('codesign' in x for x in calls[0])
