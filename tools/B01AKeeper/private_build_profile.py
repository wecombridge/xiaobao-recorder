"""Read an explicitly selected, external machine-local build profile, never write it.

Example (synthetic only):
{"schemaVersion": 1, "deviceUUID": "12345678-1234-5678-9abc-123456789abc",
 "bundleIdentifier": "org.example.synthetic-recorder"}
"""
from dataclasses import dataclass, field
import json
import os
from pathlib import Path
import re
import stat
import uuid

MAX_PROFILE_BYTES = 16 * 1024
SOURCE_ROOT = Path(__file__).resolve().parents[2]


@dataclass(frozen=True)
class PrivateBuildProfile:
    device_uuid: str = field(repr=False)
    bundle_identifier: str = field(repr=False)
    signing_identity: str | None = field(default=None, repr=False)

    def device_document(self):
        """Only these device fields belong in the signed application resources."""
        return {"schemaVersion": 1, "deviceUUID": self.device_uuid}


def _unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Duplicate profile fields are not allowed.")
        result[key] = value
    return result


def _read_private_file(path):
    """Walk open directory descriptors; never follow a symlink at any level."""
    source_info = SOURCE_ROOT.stat()
    directory = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    try:
        for component in path.parts[1:-1]:
            child = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
            os.close(directory)
            directory = child
            info = os.fstat(directory)
            # Compare inode identity too: case-insensitive/volume aliases and //
            # spellings must not bypass the outside-checkout requirement.
            if (info.st_dev, info.st_ino) == (source_info.st_dev, source_info.st_ino):
                raise ValueError("Profile must be outside the source checkout.")
        fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        try:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                    or stat.S_IMODE(info.st_mode) != 0o600 or info.st_nlink != 1
                    or info.st_size > MAX_PROFILE_BYTES):
                raise ValueError("Profile must be an owned 0600 single-link regular file, at most 16 KiB.")
            content = bytearray()
            while len(content) <= MAX_PROFILE_BYTES:
                chunk = os.read(fd, MAX_PROFILE_BYTES + 1 - len(content))
                if not chunk:
                    break
                content.extend(chunk)
            after = os.fstat(fd)
            if (len(content) > MAX_PROFILE_BYTES or after.st_uid != info.st_uid
                    or after.st_mode != info.st_mode or after.st_nlink != 1
                    or after.st_size != len(content) or after.st_mtime_ns != info.st_mtime_ns):
                raise ValueError("Profile changed while reading.")
            return bytes(content)
        finally:
            os.close(fd)
    finally:
        os.close(directory)


def _validate_document(data):
    required = {"schemaVersion", "deviceUUID", "bundleIdentifier"}
    if (not isinstance(data, dict) or not required <= data.keys()
            or data.keys() - required - {"signingIdentity"}):
        raise ValueError("Profile fields do not match schema version 1.")
    if type(data["schemaVersion"]) is not int or data["schemaVersion"] != 1:
        raise ValueError("Profile schema version must be 1.")
    device = data["deviceUUID"]
    if (not isinstance(device, str)
            or re.fullmatch(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", device) is None
            or uuid.UUID(device).int == 0):
        raise ValueError("Profile device UUID must be a nonzero canonical UUID string.")
    bundle = data["bundleIdentifier"]
    label = r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
    if (not isinstance(bundle, str) or len(bundle) > 253
            or re.fullmatch(label + r"(?:\." + label + r")+", bundle) is None):
        raise ValueError("Profile bundle identifier must be a reverse-DNS identifier.")
    identity = data.get("signingIdentity")
    if "signingIdentity" in data and (not isinstance(identity, str)
            or re.fullmatch(r"[0-9a-fA-F]{40}", identity) is None):
        raise ValueError("Profile signing identity must be an exact 40-hex SHA-1 fingerprint.")
    return PrivateBuildProfile(device, bundle, identity)


def load_profile(path):
    """Load an external absolute path; diagnostics never include its values or path."""
    try:
        path = Path(path)
        if not path.is_absolute() or ".." in path.parts or path.is_relative_to(SOURCE_ROOT):
            raise ValueError("Profile must use an absolute path outside the source checkout.")
        content = _read_private_file(path)
        return _validate_document(json.loads(content.decode("utf-8"), object_pairs_hook=_unique_object))
    except (OSError, UnicodeError, ValueError, TypeError, RecursionError):
        raise ValueError("Invalid local build profile: require an external absolute path, no symlinks, an owned 0600 single-link file, and valid schema version 1 (maximum 16 KiB).") from None
