"""Offline-only checks: the Swift self-test exits before creating Bluetooth objects."""
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def test_pairing_policy_self_test():
    result = subprocess.run(
        ["swift", str(ROOT / "pair_translator.swift"), "--self-test"],
        capture_output=True, text=True, timeout=45,
    )
    assert result.returncode == 0, result.stderr
    assert "PAIR POLICY TESTS PASSED" in result.stdout


def test_pairing_has_no_audio_ota_or_credential_access():
    source = (ROOT / "pair_translator.swift").read_text()
    for forbidden in ("readValue(", 'CBUUID(string: "FF12")', "auth.md", "URLSession", "FileHandle"):
        assert forbidden not in source
    assert source.count(".writeValue(") == 1
    assert 'CommandLine.arguments.contains("--execute-once")' in source
    assert "writesIssued < approvedPackets.count" in source
