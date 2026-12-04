"""Synthetic-only tests: never read a machine's private build profile."""
import json
import os
from pathlib import Path
from unittest.mock import patch

import pytest

from private_build_profile import load_profile

UUID = "12345678-1234-5678-9abc-123456789abc"
BUNDLE = "org.example.synthetic-recorder"
FINGERPRINT = "AB" * 20


def document(**changes):
    return dict(schemaVersion=1, deviceUUID=UUID, bundleIdentifier=BUNDLE, **changes)


def profile_file(tmp_path, data=None):
    path = tmp_path.resolve() / "profile.json"
    path.write_text(json.dumps(document() if data is None else data))
    path.chmod(0o600)
    return path


def test_loads_exact_schema_with_redacted_representation(tmp_path):
    profile = load_profile(profile_file(tmp_path, document(signingIdentity=FINGERPRINT)))
    assert profile.device_uuid == UUID
    assert profile.bundle_identifier == BUNDLE
    assert profile.signing_identity == FINGERPRINT
    assert profile.device_document() == {"schemaVersion": 1, "deviceUUID": UUID}
    for value in (UUID, BUNDLE, FINGERPRINT):
        assert value not in repr(profile)
        assert value not in str(profile)


def test_optional_signing_identity(tmp_path):
    assert load_profile(profile_file(tmp_path)).signing_identity is None


@pytest.mark.parametrize("change", [
    {"schemaVersion": True}, {"schemaVersion": 2}, {"schemaVersion": "1"},
    {"deviceUUID": "00000000-0000-0000-0000-000000000000"},
    {"deviceUUID": UUID.replace("-", "")}, {"deviceUUID": " " + UUID},
    {"deviceUUID": None}, {"deviceUUID": 42},
    {"bundleIdentifier": "not-reverse-dns"}, {"bundleIdentifier": "org..example"},
    {"bundleIdentifier": "org.example/path"}, {"bundleIdentifier": "org.-example"},
    {"bundleIdentifier": "org.example_thing"}, {"bundleIdentifier": "org." + "a" * 64},
    {"bundleIdentifier": None}, {"signingIdentity": "A" * 39},
    {"signingIdentity": "-"}, {"signingIdentity": None},
    {"signingIdentity": "AB" * 20 + "\n"}, {"unknown": "not allowed"},
])
def test_rejects_invalid_values_without_echoing_private_input(tmp_path, change):
    data = document()
    data.update(change)
    with pytest.raises(ValueError) as error:
        load_profile(profile_file(tmp_path, data))
    assert UUID not in str(error.value)
    assert BUNDLE not in str(error.value)


@pytest.mark.parametrize("data", [[], None, 1, "secret", {}, {"schemaVersion": 1}])
def test_rejects_wrong_shape_and_missing_fields(tmp_path, data):
    path = profile_file(tmp_path)
    path.write_text(json.dumps(data))
    with pytest.raises(ValueError):
        load_profile(path)


@pytest.mark.parametrize("mode", [0o400, 0o644, 0o666, 0o700])
def test_rejects_non_0600_files(tmp_path, mode):
    path = profile_file(tmp_path)
    path.chmod(mode)
    with pytest.raises(ValueError):
        load_profile(path)


def test_rejects_nonowner(tmp_path):
    path = profile_file(tmp_path)
    with patch("private_build_profile.os.getuid", return_value=os.getuid() + 1):
        with pytest.raises(ValueError):
            load_profile(path)


def test_rejects_links_including_ancestors(tmp_path):
    path = profile_file(tmp_path)
    link = path.parent / "link.json"
    link.symlink_to(path)
    with pytest.raises(ValueError):
        load_profile(link)
    directory_link = path.parent / "linked-directory"
    directory_link.symlink_to(path.parent, target_is_directory=True)
    with pytest.raises(ValueError):
        load_profile(directory_link / path.name)
    hardlink = path.parent / "hardlink.json"
    os.link(path, hardlink)
    with pytest.raises(ValueError):
        load_profile(path)


def test_rejects_relative_and_repository_paths(tmp_path):
    with pytest.raises(ValueError):
        load_profile(Path("profile.json"))
    with pytest.raises(ValueError):
        load_profile(Path(__file__).resolve())


def test_rejects_source_directory_alias_even_with_double_slash(tmp_path, monkeypatch):
    path = profile_file(tmp_path)
    monkeypatch.setattr("private_build_profile.SOURCE_ROOT", path.parent)
    alias = Path("//" + str(path).lstrip("/"))
    with pytest.raises(ValueError):
        load_profile(alias)


def test_rejects_directory_fifo_and_missing_file(tmp_path):
    path = tmp_path.resolve() / "profile.json"
    for candidate in (tmp_path.resolve(), path):
        with pytest.raises(ValueError):
            load_profile(candidate)
    os.mkfifo(path, 0o600)
    with pytest.raises(ValueError):
        load_profile(path)


@pytest.mark.parametrize("content", [b"{bad json", b"\xff", b" " * (16 * 1024 + 1),
    b'{"schemaVersion":1,"schemaVersion":1}'])
def test_rejects_invalid_encoding_json_duplicates_and_size(tmp_path, content):
    path = profile_file(tmp_path)
    path.write_bytes(content)
    with pytest.raises(ValueError):
        load_profile(path)


def test_loader_never_modifies_input(tmp_path):
    path = profile_file(tmp_path)
    before = path.stat()
    content = path.read_bytes()
    load_profile(path)
    after = path.stat()
    assert path.read_bytes() == content
    assert (before.st_mode, before.st_mtime_ns, before.st_ino) == (after.st_mode, after.st_mtime_ns, after.st_ino)
