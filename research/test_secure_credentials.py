"""Tests use synthetic credentials only, never the user's auth.md."""
import os
from unittest.mock import patch

import pytest

import secure_credentials as secure


@pytest.mark.parametrize('text', [
    '用户名：sample-user\n密码：sample-password',
    '- **账号**: sample-user\n- **密码**: sample-password',
    '# Local credentials\nusername=sample-user\npassword=sample-password',
])
def test_parses_explicit_labels_without_exposing_values(text):
    value = secure.parse_credentials(text)
    assert value.username == 'sample-user'
    assert value.password == 'sample-password'
    assert 'sample-user' not in repr(value)
    assert 'sample-password' not in repr(value)


@pytest.mark.parametrize('text', [
    '', 'username: sample-user', 'password: sample-password',
    'username: sample-user\npassword:',
    'username: sample-user\npassword: x\npassword: y',
    'username: sample-user\nphone: other\npassword: x',
    'sample-user\nsample-password',
])
def test_rejects_missing_ambiguous_or_unlabelled_data_without_echoing(text):
    with pytest.raises(secure.CredentialError) as error:
        secure.parse_credentials(text)
    assert 'sample-user' not in str(error.value)
    assert 'sample-password' not in str(error.value)


def test_loads_only_private_regular_file(tmp_path):
    source = tmp_path / 'auth.md'
    source.write_text('用户名：sample-user\n密码：sample-password')
    source.chmod(0o600)
    value = secure.load_credentials(source)
    assert value.username == 'sample-user'
    assert value.password == 'sample-password'


def test_rejects_public_file_before_reading(tmp_path):
    source = tmp_path / 'auth.md'
    source.write_text('username: sample-user\npassword: x')
    source.chmod(0o644)
    with pytest.raises(secure.CredentialError):
        secure.load_credentials(source)


def test_rejects_symlink(tmp_path):
    source = tmp_path / 'auth.md'
    source.write_text('username: sample-user\npassword: x')
    source.chmod(0o600)
    link = tmp_path / 'link.md'
    link.symlink_to(source)
    with pytest.raises(secure.CredentialError):
        secure.load_credentials(link)


def test_rejects_oversized_file(tmp_path):
    source = tmp_path / 'auth.md'
    source.write_bytes(b'x' * (secure.MAX_CREDENTIAL_BYTES + 1))
    source.chmod(0o600)
    with pytest.raises(secure.CredentialError):
        secure.load_credentials(source)


def test_rejects_wrong_owner(tmp_path):
    source = tmp_path / 'auth.md'
    source.touch(mode=0o600)
    with patch('secure_credentials.os.getuid', return_value=os.getuid() + 1):
        with pytest.raises(secure.CredentialError):
            secure.load_credentials(source)


def test_invalid_encoding_returns_generic_error(tmp_path):
    source = tmp_path / 'auth.md'
    source.write_bytes(b'\xff\xfe')
    source.chmod(0o600)
    with pytest.raises(secure.CredentialError):
        secure.load_credentials(source)


def test_missing_file_returns_generic_error(tmp_path):
    with pytest.raises(secure.CredentialError):
        secure.load_credentials(tmp_path / 'missing.md')
