"""Packaging metadata checks; importing the builder must not build or launch."""
import importlib.util
import json
import plistlib
import subprocess
import sys
from pathlib import Path

import pytest


def load_builder():
    path = Path(__file__).with_name("build_app.py")
    spec = importlib.util.spec_from_file_location("keeper_build", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_bundle_has_bluetooth_purpose_and_regular_window():
    info = load_builder().bundle_info()
    assert info["CFBundleExecutable"] == "B01AKeeper"
    assert info["CFBundlePackageType"] == "APPL"
    assert "B01A" in info["NSBluetoothAlwaysUsageDescription"]
    assert info["NSBluetoothPeripheralUsageDescription"]
    assert info["LSMinimumSystemVersion"] == "14.0"
    assert not info.get("LSUIElement", False)
    assert info["CFBundleDisplayName"] == "小豹录音"
    assert info["CFBundleShortVersionString"] == "0.4.3"
    assert info["CFBundleVersion"] == "20"
    assert "分段" in info["NSBluetoothAlwaysUsageDescription"]
    assert "不自动上传" in info["NSBluetoothAlwaysUsageDescription"]
    assert "另行确认" in info["NSBluetoothAlwaysUsageDescription"]
    assert "点击" in info["NSBluetoothAlwaysUsageDescription"]
    assert "不录音" not in info["NSBluetoothAlwaysUsageDescription"]


def test_bundle_declares_a_real_multiresolution_app_icon():
    info = load_builder().bundle_info()
    assert info.get("CFBundleIconFile") == "AppIcon.icns"
    icon = Path(__file__).with_name("Assets") / "AppIcon.icns"
    assert icon.is_file()
    data = icon.read_bytes()
    assert data[:4] == b"icns"
    assert int.from_bytes(data[4:8], "big") == len(data)
    assert len(data) > 10000


def test_builder_does_not_install_or_launch_on_import():
    builder = load_builder()
    assert callable(builder.main)
    assert builder.BUNDLE_ID == "org.xiaobao.recorder"


def test_profile_signing_precedence_and_explicit_adhoc_conflict(tmp_path):
    builder = load_builder()
    profile_identity = "AB" * 20
    explicit_identity = "CD" * 20
    assert builder.signing_identity(tmp_path, profile_identity=profile_identity) == profile_identity
    assert builder.signing_identity(tmp_path, requested=explicit_identity, profile_identity=profile_identity) == explicit_identity
    with pytest.raises(ValueError):
        builder.signing_identity(tmp_path, profile_identity=profile_identity, ad_hoc=True)


def test_output_rejects_source_tree_but_allows_ignored_and_external_locations(tmp_path):
    builder = load_builder()
    root = Path(__file__).resolve().parent
    for location in (root, root / "Sources", root / "Core" / "generated", root.parent / "generated"):
        with pytest.raises(ValueError):
            builder.validate_release_directory(location, root)
    for location in (root / "dist" / "synthetic", root / ".build" / "synthetic", tmp_path.resolve() / "release"):
        assert builder.validate_release_directory(location, root) == location.resolve()


@pytest.mark.parametrize("private,profile_signing,explicit_signing", [
    (False, False, False), (True, False, False), (True, True, False), (True, True, True),
])
def test_mocked_packaging_seals_only_device_fields_and_never_private_build_profile(tmp_path, monkeypatch, capsys, private, profile_signing, explicit_signing):
    builder = load_builder()
    binary_dir = tmp_path / "bin"
    binary_dir.mkdir()
    (binary_dir / "B01AKeeper").write_bytes(b"synthetic-code")
    calls = []
    verified_identities = []
    monkeypatch.setattr(builder, "require_available_identity", lambda identity: verified_identities.append(identity))
    monkeypatch.setattr(builder.subprocess, "check_output", lambda *a, **kw: str(binary_dir))
    def run(args, **kwargs):
        if args[0] == "/usr/bin/codesign" and "--sign" in args and args[-1].endswith(".app"):
            resource = Path(args[-1]) / "Contents" / "Resources" / "DeviceProfile.json"
            assert resource.exists() == private
            if private:
                assert json.loads(resource.read_text()) == {"schemaVersion": 1, "deviceUUID": data["deviceUUID"]}
        calls.append(args)
    monkeypatch.setattr(builder.subprocess, "run", run)
    def native(output):
        output.parent.mkdir(parents=True)
        output.write_bytes(b"synthetic-native-code")
        return output
    monkeypatch.setattr(builder, "build_helper", native)
    release = tmp_path.resolve() / "release"
    args = ["--release-dir", str(release)]
    if not profile_signing:
        args += ["--ad-hoc"]
    if explicit_signing:
        args += ["--signing-identity", "CD" * 20]
    data = {"schemaVersion": 1, "deviceUUID": "12345678-1234-5678-9abc-123456789abc", "bundleIdentifier": "org.example.synthetic-recorder"}
    if profile_signing:
        data["signingIdentity"] = "AB" * 20
    if private:
        path = tmp_path.resolve() / "profile.json"
        path.write_text(json.dumps(data))
        path.chmod(0o600)
        args += ["--local-profile", str(path)]
    builder.main(args)
    assert verified_identities == (["CD" * 20] if explicit_signing else ["AB" * 20] if profile_signing else ["-"])
    output = capsys.readouterr()
    for value in (*data.values(), "CD" * 20):
        if isinstance(value, str):
            assert value not in output.out + output.err
    contents = release / "小豹连接助手.app" / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    assert info["CFBundleIdentifier"] == (data["bundleIdentifier"] if private else "org.xiaobao.recorder")
    resource = contents / "Resources" / "DeviceProfile.json"
    if private:
        assert json.loads(resource.read_text()) == {"schemaVersion": 1, "deviceUUID": data["deviceUUID"]}
        assert resource.stat().st_mode & 0o777 == 0o600
        assert resource.stat().st_nlink == 1
    else:
        assert not resource.exists()
    # Resource exists before the outer signature, not injected after signing.
    outer_sign = [call for call in calls if call[0] == "/usr/bin/codesign" and "--sign" in call][-1]
    assert outer_sign[-1] == str(contents.parent)
    assert not (contents / "Resources" / "profile.json").exists()


@pytest.mark.parametrize("case", ["profile-adhoc", "invalid-profile", "source-output"])
def test_invalid_private_build_inputs_fail_before_any_subprocess(tmp_path, monkeypatch, case):
    builder = load_builder()
    calls = []
    monkeypatch.setattr(builder.subprocess, "run", lambda *args, **kwargs: calls.append(args))
    monkeypatch.setattr(builder.subprocess, "check_output", lambda *args, **kwargs: calls.append(args))
    data = {"schemaVersion": 1, "deviceUUID": "12345678-1234-5678-9abc-123456789abc", "bundleIdentifier": "org.example.synthetic-recorder", "signingIdentity": "AB" * 20}
    if case == "invalid-profile":
        data["unknown"] = "private-value"
    profile = tmp_path.resolve() / "profile.json"
    profile.write_text(json.dumps(data))
    profile.chmod(0o600)
    release = Path(__file__).resolve().parent / "Sources" if case == "source-output" else tmp_path.resolve() / "release"
    args = ["--local-profile", str(profile), "--release-dir", str(release)]
    if case == "profile-adhoc":
        args += ["--ad-hoc"]
    with pytest.raises(SystemExit) as error:
        builder.main(args)
    assert error.value.code == 2
    assert calls == []
    assert not (release / "小豹连接助手.app").exists()


@pytest.mark.parametrize("stage", ["helper", "outer"])
@pytest.mark.parametrize("failure", ["nonzero", "oserror"])
def test_cli_signing_failure_is_fixed_redacted_exit(tmp_path, monkeypatch, capsys, stage, failure):
    builder = load_builder()
    fingerprint = "AB" * 20
    profile = tmp_path.resolve() / "synthetic-private-profile.json"
    profile.write_text(json.dumps({"schemaVersion": 1, "deviceUUID": "12345678-1234-5678-9abc-123456789abc", "bundleIdentifier": "org.example.synthetic-recorder", "signingIdentity": fingerprint}))
    profile.chmod(0o600)
    binary = tmp_path / "bin"
    binary.mkdir()
    (binary / "B01AKeeper").write_bytes(b"synthetic-code")
    monkeypatch.setattr(builder, "require_available_identity", lambda identity: None)
    monkeypatch.setattr(builder.subprocess, "check_output", lambda *a, **kw: str(binary))
    signing_calls = []
    secret_output = fingerprint + " " + str(profile)
    def run(args, **kwargs):
        if args[0] != "/usr/bin/codesign" or "--sign" not in args:
            return
        signing_calls.append(args)
        # Model OS-level inherited output unless the builder explicitly captures it.
        captured = kwargs.get("capture_output") or (
            kwargs.get("stdout") == subprocess.PIPE and kwargs.get("stderr") == subprocess.PIPE)
        if not captured:
            print(secret_output)
            print(secret_output, file=sys.stderr)
        target = "outer" if args[-1].endswith(".app") else "helper"
        if target == stage:
            if failure == "oserror":
                raise OSError(secret_output)
            raise subprocess.CalledProcessError(1, args, output=secret_output, stderr=secret_output)
    monkeypatch.setattr(builder.subprocess, "run", run)
    def native(output):
        output.parent.mkdir(parents=True)
        output.write_bytes(b"synthetic-helper")
        return output
    monkeypatch.setattr(builder, "build_helper", native)
    with pytest.raises(SystemExit) as error:
        builder.main(["--local-profile", str(profile), "--release-dir", str(tmp_path.resolve() / "release")])
    assert str(error.value) == "Code signing failed; private signing diagnostics were withheld."
    assert error.value.__cause__ is None
    assert error.value.__suppress_context__ is True
    # Python's CLI prints only the SystemExit message, never its suppressed context.
    print(error.value, file=sys.stderr)
    output = capsys.readouterr()
    for forbidden in (fingerprint, str(profile), "CalledProcessError", "Traceback"):
        assert forbidden not in output.out + output.err
    assert len(signing_calls) == (1 if stage == "helper" else 2)
    assert all(call[1:-1] == ["--force", "--sign", fingerprint, "--timestamp=none"] for call in signing_calls)


def test_swift_compilation_failure_keeps_diagnostics_visible(tmp_path, monkeypatch, capsys):
    builder = load_builder()
    calls = []
    def run(args, **kwargs):
        calls.append((args, kwargs))
        print("synthetic Swift compiler diagnostic", file=sys.stderr)
        raise subprocess.CalledProcessError(1, args)
    monkeypatch.setattr(builder.subprocess, "run", run)
    with pytest.raises(subprocess.CalledProcessError):
        builder.main(["--ad-hoc", "--release-dir", str(tmp_path.resolve() / "release")])
    assert "synthetic Swift compiler diagnostic" in capsys.readouterr().err
    assert len(calls) == 1 and calls[0][0][0] == "swift"
    assert not calls[0][1].get("capture_output")
    assert "stdout" not in calls[0][1] and "stderr" not in calls[0][1]


def test_application_identity_routes_service_and_loggers_without_private_prefix():
    sources = Path(__file__).with_name("Sources")
    identity = (sources / "ApplicationIdentity.swift").read_text()
    assert "Bundle.main.bundleIdentifier" in identity
    assert '"org.xiaobao.recorder"' in identity
    assert 'bundleIdentifier + ".cloud"' in identity
    assert "ApplicationIdentity.credentialService" in (sources / "CloudCredentialVault.swift").read_text()
    for name in ("ControlDiagnostics.swift", "RecordingFailureOperations.swift"):
        assert "subsystem:ApplicationIdentity.bundleIdentifier" in (sources / name).read_text()
