"""Only the exact, documented public codec vectors may pass the audio publication gate."""
from pathlib import Path
import hashlib
import importlib.util
import json
import pytest

ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('publication_gate',ROOT/'tools/privacy_gate.py')
gate=importlib.util.module_from_spec(spec);spec.loader.exec_module(gate)

@pytest.mark.parametrize('name',['checknetwork_en','power_not_good_en'])
def test_public_compressed_prompt_is_explicitly_allowed_and_matches_provenance(name):
 folder=ROOT/'tools/B01AKeeper/Tests/Fixtures/SirenReference'
 path=folder/(name+'.g722');relative=path.relative_to(ROOT).as_posix()
 assert not gate.sensitive_name(relative)
 entry=json.loads((folder/'provenance.json').read_text())['files'][name+'.g722']
 data=path.read_bytes()
 assert hashlib.sha256(data).hexdigest()==entry['sha256']
 assert len(data)==entry['bytes'] and len(data)%40==0
 assert len(data)*16==(folder/(name+'.s16le')).stat().st_size
 assert gate.sensitive_name('personal-recording.g722')

@pytest.mark.parametrize('relative',[
 'tools/B01AKeeper/test_native_siren.py',
 'tools/B01AKeeper/test_finite_decoder.py',
 'research/test_decode_siren.py'])
def test_offline_tests_do_not_depend_on_ignored_apk_tree(relative):
 text=(ROOT/relative).read_text()
 assert 'jadx/resources/res/raw' not in text
 assert 'Fixtures/SirenReference' in text
