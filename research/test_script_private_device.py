"""Legacy probes must not embed a person's device or activate without an explicit pin."""
from pathlib import Path
import os
import subprocess
import pytest

ROOT=Path(__file__).resolve().parents[1]
SCRIPTS=['inspect_translator.swift','inspect_versions.swift','pair_translator.swift']

@pytest.mark.parametrize('name',SCRIPTS)
def test_static_private_target_gate_is_required(name):
 source=(ROOT/name).read_text()
 assert 'B01A_DEVICE_UUID' in source
 assert 'DEVICE_CONFIGURATION_REQUIRED' in source
 assert source.index('DEVICE_CONFIGURATION_REQUIRED')<source.index('final class ')

@pytest.mark.parametrize('name',SCRIPTS)
def test_execute_requires_private_target_before_bluetooth(name):
 env=dict(os.environ);env.pop('B01A_DEVICE_UUID',None)
 result=subprocess.run(['swift',str(ROOT/name),'--execute-once'],env=env,capture_output=True,text=True,timeout=60)
 assert result.returncode==2
 assert 'DEVICE_CONFIGURATION_REQUIRED' in result.stdout
 assert 'Bluetooth state:' not in result.stdout

@pytest.mark.parametrize('name',SCRIPTS)
def test_policy_tests_are_synthetic_and_do_not_need_private_configuration(name):
 env=dict(os.environ,B01A_DEVICE_UUID='not-a-device')
 result=subprocess.run(['swift',str(ROOT/name),'--self-test'],env=env,capture_output=True,text=True,timeout=60)
 assert result.returncode==0
 assert 'POLICY TESTS PASSED' in result.stdout
 assert 'Bluetooth state:' not in result.stdout
