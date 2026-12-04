"""Signing policy tests never access private keys or invoke codesign."""
import os
from pathlib import Path
import subprocess
import pytest
from test_build_app import load_builder

IDENTITY='A1'*20


def test_unconfigured_build_must_not_silently_use_adhoc(tmp_path):
    with pytest.raises(ValueError):load_builder().signing_identity(tmp_path)


@pytest.mark.parametrize('value',['-','', 'Apple Development', '0'*39, '0'*41,'Z'*40, 'A'*40+'\n--deep'])
def test_rejects_ambiguous_or_invalid_identity(tmp_path,value):
    with pytest.raises(ValueError):load_builder().signing_identity(tmp_path,requested=value)


def test_explicit_fingerprint_and_adhoc_opt_in(tmp_path):
    b=load_builder()
    assert b.signing_identity(tmp_path,requested=IDENTITY.lower())==IDENTITY
    assert b.signing_identity(tmp_path,ad_hoc=True)=='-'
    with pytest.raises(ValueError):b.signing_identity(tmp_path,requested=IDENTITY,ad_hoc=True)


def config(path,value=IDENTITY+'\n',mode=0o600):
    p=path/'.signing-identity';p.write_text(value);p.chmod(mode);return p


def test_remembered_public_fingerprint_is_reused(tmp_path):
    config(tmp_path)
    assert load_builder().signing_identity(tmp_path)==IDENTITY


@pytest.mark.parametrize('mode',[0o400,0o644,0o666,0o700])
def test_refuses_nonprivate_configuration(tmp_path,mode):
    config(tmp_path,mode=mode)
    with pytest.raises(ValueError):load_builder().signing_identity(tmp_path)


def test_refuses_symlink_directory_oversized_and_invalid_config(tmp_path):
    b=load_builder();target=tmp_path/'outside';target.write_text(IDENTITY)
    for case in ['symlink','directory','oversized','invalid']:
        root=tmp_path/case;root.mkdir();p=root/'.signing-identity'
        if case=='symlink':p.symlink_to(target)
        elif case=='directory':p.mkdir()
        elif case=='oversized':config(root,'A'*200)
        else:config(root,'-\n')
        with pytest.raises(ValueError):b.signing_identity(root)


def test_only_the_selected_available_identity_is_accepted(monkeypatch):
    b=load_builder();calls=[]
    def output(args,**kw):
        calls.append(args);return f'  1) {IDENTITY} "Example permitted identity"\n 1 valid identities found\n'
    monkeypatch.setattr(b.subprocess,'check_output',output)
    b.require_available_identity(IDENTITY)
    assert calls==[['/usr/bin/security','find-identity','-v','-p','codesigning']]
    with pytest.raises(ValueError):b.require_available_identity('B2'*20)
    calls.clear();b.require_available_identity('-');assert calls==[]


def test_keychain_lookup_failure_never_falls_back(monkeypatch):
    b=load_builder()
    def fail(*a,**kw):raise subprocess.CalledProcessError(1,a[0])
    monkeypatch.setattr(b.subprocess,'check_output',fail)
    with pytest.raises(ValueError):b.require_available_identity(IDENTITY)


def test_sign_command_does_not_weaken_designated_requirements(tmp_path):
    args=load_builder().signing_command(tmp_path/'Example.app',IDENTITY)
    assert args==['/usr/bin/codesign','--force','--sign',IDENTITY,'--timestamp=none',str(tmp_path/'Example.app')]
    assert '--requirements' not in args and '-r' not in args


def test_builder_uses_selected_certificate_without_launch_or_key_export(tmp_path,monkeypatch):
    b=load_builder();binary=tmp_path/'bin';binary.mkdir();(binary/'B01AKeeper').write_bytes(b'fake-code-test-only')
    calls=[]
    def output(args,**kw):
        if args[0]=='/usr/bin/security':return f' 1) {IDENTITY} "Test"\n'
        return str(binary)+'\n'
    monkeypatch.setattr(b.subprocess,'check_output',output)
    monkeypatch.setattr(b.subprocess,'run',lambda args,**kw:calls.append(args))
    def native(output):
        output.parent.mkdir(parents=True);output.write_bytes(b'test-only-native');return output
    monkeypatch.setattr(b,'build_helper',native)
    b.main(['--release-dir',str(tmp_path/'release'),'--signing-identity',IDENTITY])
    signing=[x for x in calls if x[0]=='/usr/bin/codesign' and '--sign' in x]
    assert len(signing)==2 and all(x[x.index('--sign')+1]==IDENTITY for x in signing)
    assert signing[0][-1].endswith('/Contents/Helpers/B01ASirenDecoder')
    assert signing[1][-1].endswith('/小豹连接助手.app')
    sources=tmp_path/'release/小豹连接助手.app/Contents/Resources/SirenDecoderSource'
    assert (sources/'NativeSiren/runtime.inc').is_file() and (sources/'NativeSiren/COPYING.LGPLv2.1').is_file()
    assert (sources/'build_native_decoder.py').is_file()
    assert not (sources/'.signing-identity').exists()
    assert not any(x[0].endswith('/open') or 'export' in x or 'set-key-partition-list' in x for x in calls)
    with pytest.raises(SystemExit):b.main(['--release-dir',str(tmp_path/'release'),'--signing-identity',IDENTITY])
