"""Local-only credential loading; no network, logging, or real credential tests."""
from __future__ import annotations

import os
import re
import stat
from dataclasses import dataclass, field
from pathlib import Path

MAX_CREDENTIAL_BYTES = 16_384
LABELS = {
    '用户名': 'username', '账号': 'username', '账户': 'username',
    '手机号': 'username', 'username': 'username', 'user': 'username',
    'account': 'username', 'phone': 'username',
    '密码': 'password', 'password': 'password', 'pwd': 'password',
}
LABEL_PATTERN = re.compile(
    r'^\s*(?:[-*]\s+)?(?:\*\*)?('
    + '|'.join(re.escape(label) for label in LABELS)
    + r')(?:\*\*)?\s*[:：=]\s*(.*?)\s*$', re.IGNORECASE,
)


class CredentialError(Exception):
    """Safe generic error that must not contain account or password values."""


@dataclass(frozen=True)
class Credentials:
    username: str = field(repr=False)
    password: str = field(repr=False)


def parse_credentials(text: str) -> Credentials:
    """Require one explicitly labelled account and password; never guess lines."""
    values: dict[str, str] = {}
    for line in text.splitlines():
        match = LABEL_PATTERN.fullmatch(line)
        if match is None:
            continue
        name = LABELS[match.group(1).lower()]
        value = match.group(2)
        if name in values or not value:
            raise CredentialError('Credential fields are empty or ambiguous')
        values[name] = value
    if set(values) != {'username', 'password'}:
        raise CredentialError('Expected exactly one labelled username and password')
    return Credentials(**values)


def load_credentials(path: Path) -> Credentials:
    """Read only a private, owned, regular file; reject symlinks and large data."""
    try:
        flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
        descriptor = os.open(path, flags)
        with os.fdopen(descriptor, 'rb') as source:
            info = os.fstat(source.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                    or stat.S_IMODE(info.st_mode) & 0o077):
                raise CredentialError('Credential file must be owned, regular and private (0600)')
            if info.st_size > MAX_CREDENTIAL_BYTES:
                raise CredentialError('Credential file exceeds safe size limit')
            data = source.read(MAX_CREDENTIAL_BYTES + 1)
            if len(data) > MAX_CREDENTIAL_BYTES:
                raise CredentialError('Credential file exceeds safe size limit')
            text = data.decode('utf-8-sig')
    except (OSError, UnicodeError):
        raise CredentialError('Could not securely read the UTF-8 credential file') from None
    return parse_credentials(text)
