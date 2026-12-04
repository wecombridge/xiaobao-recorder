"""No BLE: validate the version-query extension and fail-closed parsers."""
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def test_version_policy_self_test():
    result = subprocess.run(
        ["swift", str(ROOT / "inspect_versions.swift"), "--self-test"],
        capture_output=True, text=True, timeout=45,
    )
    assert result.returncode == 0, result.stderr
    assert "VERSION POLICY TESTS PASSED" in result.stdout


def test_only_three_read_commands_after_binding():
    source = (ROOT / "inspect_versions.swift").read_text()
    assert "Data([0x0F]), Data([0x11]), Data([0x12])" in source
    assert "bindingAccepted && pendingQuery == nil" in source
    assert "O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW" in source
    assert "0o600" in source
    assert source.count(".writeValue(") == 1
    for forbidden in ('CBUUID(string: "FF12")', "auth.md", "URLSession", "readValue("):
        assert forbidden not in source
