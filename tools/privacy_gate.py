#!/usr/bin/env python3
"""Offline, fail-closed publication checks. Diagnostics never include matched text."""
import argparse
import importlib.util
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys


class GateError(Exception):
    """A sanitized operational failure."""


FIXTURE_ROOT = "tools/B01AKeeper/Tests/Fixtures/SirenReference/"
CODEC_FIXTURES = frozenset(FIXTURE_ROOT + name for name in (
    "checknetwork_en.s16le", "power_not_good_en.s16le", "checknetwork_en.g722", "power_not_good_en.g722", "tone0.g722",
    "tone1.g722", "tone0.ref.s16le", "tone1.ref.s16le",
    "synthetic_encoder_saturation.g722", "synthetic_encoder_saturation.s16le"))
COPYRIGHT_FILES = frozenset((
    "tools/B01AKeeper/NativeSiren/FFmpeg-siren-n8.1.2.c",
    "tools/B01AKeeper/NativeSiren/B01ASirenDecoder.c",
    "research/reference/ffmpeg-siren.c",
    "research/reference/libg7221-decode.c", "research/reference/pjsip-g7221.c"))
TOKEN = re.compile(rb"(?<![A-Za-z0-9_])(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,}|sk-(?:proj-|ant-)?[A-Za-z0-9_-]{32,}|(?:AKIA|ASIA)[A-Z0-9]{16}|LTAI[A-Za-z0-9]{16,})(?![A-Za-z0-9_])")
PRIVATE_KEY = re.compile(rb"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----")
EMAIL = re.compile(rb"[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+")
USER_PATH = re.compile(rb"/" rb"Users/([^/\s\"'`]+)")
MAC = re.compile(rb"(?<![0-9A-Fa-f:-])(?:[0-9A-Fa-f]{2}(?P<separator>[:-]))(?:[0-9A-Fa-f]{2}(?P=separator)){4}[0-9A-Fa-f]{2}(?![0-9A-Fa-f:-])")
RETINA_ICON = re.compile(r"tools/B01AKeeper/Assets/AppIcon\.iconset/icon_(?:16x16|32x32|128x128|256x256|512x512)@2x\.png")
COPYRIGHT_CREDIT = re.compile(rb"\s*\*\s*Copyright(?:\s|\()", re.IGNORECASE)
ADAPTED_CREDIT = re.compile(rb"\s*\*\s*Adapted by [^<>\r\n]+ <[^<>\s]+> from the reference\s*")


def git(repo, *args):
    env = dict(os.environ, GIT_NO_REPLACE_OBJECTS="1", GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_OPTIONAL_LOCKS="0",
               GIT_NO_LAZY_FETCH="1", GIT_TERMINAL_PROMPT="0",
               GIT_ALLOW_PROTOCOL="")
    result = subprocess.run(["git", "--no-pager", "-C", str(repo), *args],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    if result.returncode:
        raise GateError("git-failure")
    return result.stdout


def sensitive_name(path):
    parts = PurePosixPath(path).parts
    if not parts or any(p.lower() in ("..", ".git") for p in parts) or path.startswith("/"):
        return True
    lowered = tuple(part.lower() for part in parts)
    if (any(part in (".build", "dist") for part in lowered[:-1])
            or lowered[:2] in (("research", "private"), ("research", "evidence"))):
        return True
    name = lowered[-1]
    if name in {"auth.md", "config.json", "local-profile.json", "deviceprofile.json",
                ".signing-identity", "localconfig.js", "transcript.txt", "transcript.json",
                "summary.md", "minutes.md"} or name == ".env" or name.startswith(".env."):
        return True
    if name.endswith((".private.json", ".p12", ".pfx", ".keychain", ".keychain-db", ".pem", ".key")):
        return True
    if "wav-siren-b01araw" in name or "b01araw" in name:
        return True
    audio = name.endswith((".wav", ".wave", ".m4a", ".mp3", ".aac", ".pcm", ".s16le", ".g722",
                           ".siren", ".pcm16le", ".raw"))
    return audio and path not in CODEC_FIXTURES


def placeholder_email(address):
    local, domain = address.lower().rsplit(b"@", 1)
    return (domain in (b"example.com", b"example.org", b"example.net")
            or domain.endswith((b".invalid", b".example", b".test"))
            or domain == b"invalid"
            or local in (b"test", b"example", b"placeholder", b"noreply", b"no-reply")
            # EMAIL can capture a URI's // prefix. Only these exact fake userinfos
            # are placeholders; do not strip arbitrary slash/path components.
            or local in (b"//test", b"//example")
            or domain == b"users.noreply.github.com")


def scan_bytes(path, data, denylist, check_path=True, skip_email=False):
    """Return only (category, line) pairs; never retain matched substrings."""
    issues = []
    if check_path:
        issues.extend(scan_bytes("candidate-filename", os.fsencode(path), denylist,
                                 check_path=False, skip_email=bool(RETINA_ICON.fullmatch(path))))
    if sensitive_name(path):
        issues.append(("sensitive-filename", 1))
    header_comment = data.startswith(b"/*")
    header_end = data.find(b"*/") if header_comment else -1
    offset = 0
    for number, line in enumerate(data.split(b"\n"), 1):
        categories = set()
        if TOKEN.search(line):
            categories.add("credential-token")
        if PRIVATE_KEY.search(line):
            categories.add("private-key")
        if any(value and value in line for value in denylist):
            categories.add("private-profile-value")
        for match in USER_PATH.finditer(line):
            user = match[1].lower()
            if user not in (b"example", b"test", b"shared", b"user", b"username", b"yourname", b"your-user") and not (user.startswith(b"<") and user.endswith(b">")) and not user.startswith(b"${"):
                categories.add("personal-absolute-path")
        for match in MAC.finditer(line):
            if match[0].lower().replace(b"-", b":") not in (b"00:00:00:00:00:00", b"00:11:22:33:44:55", b"aa:bb:cc:dd:ee:ff"):
                categories.add("mac-address")
        attribution = (COPYRIGHT_CREDIT.match(line)
                       or (path == "research/reference/libg7221-decode.c"
                           and ADAPTED_CREDIT.fullmatch(line)))
        copyright_line = (path in COPYRIGHT_FILES and number <= 30 and header_comment
                          and 0 <= offset < header_end and bool(attribution))
        if not skip_email and not copyright_line:
            for match in EMAIL.finditer(line):
                if not placeholder_email(match[0]):
                    categories.add("personal-email")
        issues.extend((category, number) for category in sorted(categories))
        offset += len(line) + 1
    # Exact values can include newlines (future profile versions): match full bytes too.
    for value in denylist:
        if value and b"\n" in value and value in data:
            issues.append(("private-profile-value", 1))
    return issues


def load_private_profile(path):
    # Reuse the existing safe loader, not a second, weaker JSON implementation.
    module_path = Path(__file__).parent / "B01AKeeper" / "private_build_profile.py"
    spec = importlib.util.spec_from_file_location("_privacy_profile_loader", module_path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module.load_profile(path)


def profile_denylist(profile):
    values = [profile.device_uuid, profile.bundle_identifier,
              profile.bundle_identifier + ".cloud"]
    for name in ("signing_identity", "derived_service"):
        value = getattr(profile, name, None)
        if isinstance(value, str):
            values.append(value)
    # UUID and signing fingerprints can be represented with either hex case.
    values += [profile.device_uuid.lower(), profile.device_uuid.upper()]
    if profile.signing_identity:
        values += [profile.signing_identity.lower(), profile.signing_identity.upper()]
    return tuple(value.encode("utf-8") for value in values if value)


def valid_path(path):
    parts = PurePosixPath(path).parts
    if not parts or path.startswith("/") or any(p.lower() in ("..", ".git") for p in parts):
        raise GateError("unsafe-candidate")
    return parts


def read_candidate(repo, path):
    """Open an exact Git-listed file, with no symlink following at any level."""
    parts = valid_path(path)
    directory = os.open(repo, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        for part in parts[:-1]:
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
            os.close(directory)
            directory = child
        fd = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode):
                raise GateError("nonregular-candidate")
            chunks = []
            while True:
                chunk = os.read(fd, 1024 * 1024)
                if not chunk:
                    break
                chunks.append(chunk)
            after = os.fstat(fd)
            if (info.st_size, info.st_mtime_ns, info.st_mode, info.st_ino) != (after.st_size, after.st_mtime_ns, after.st_mode, after.st_ino):
                raise GateError("changed-candidate")
            return b"".join(chunks), 0o755 if info.st_mode & 0o111 else 0o644
        finally:
            os.close(fd)
    except OSError:
        raise GateError("unsafe-candidate") from None
    finally:
        os.close(directory)


def report(path, issues, commit=None, export=False, denylist=()):
    # Only safe public relative filenames are printable; never values or private paths.
    safe = (not sensitive_name(path) and re.fullmatch(r"[A-Za-z0-9_./-]+", path)
            and not TOKEN.search(path.encode()) and not EMAIL.search(path.encode())
            and not any(value and value in path.encode() for value in denylist))
    for category, line in issues:
        location = (commit[:12] + " " if commit else "")
        if safe and not export:
            location += path + ":" + str(line) + " "
        print(location + category)


def scan_working(repo, denylist, exporting):
    names = git(repo, "ls-files", "-z", "--cached", "--others", "--exclude-standard")
    snapshot, failed = [], False
    for raw in sorted(set(names.split(b"\0")) - {b""}):
        path = os.fsdecode(raw)
        if sensitive_name(path):
            issues = [("sensitive-filename", 1)]
        else:
            try:
                data, mode = read_candidate(repo, path)
                issues = scan_bytes(path, data, denylist)
                snapshot.append((path, data, mode))
            except GateError:
                issues = [("unsafe-candidate", 1)]
        report(path, issues, export=exporting, denylist=denylist)
        failed |= bool(issues)
    return failed, snapshot


def scan_tree_records(repo, records, denylist, commit=None, seen=None):
    failed = False
    for record in records.split(b"\0"):
        if not record:
            continue
        metadata, rawpath = record.split(b"\t", 1)
        fields = metadata.split()
        mode, oid = fields[0], fields[-1] if commit else fields[1]
        path = os.fsdecode(rawpath)
        if seen is not None and mode in (b"100644", b"100755", b"120000"):
            seen.add(oid)
        if mode in (b"100644", b"100755", b"120000"):
            issues = scan_bytes(path, git(repo, "cat-file", "blob", oid.decode("ascii")), denylist)
            if mode == b"120000":
                issues.append(("unsafe-candidate", 1))
        else:
            issues = [("unsafe-candidate", 1)]
        report(path, issues, commit, denylist=denylist)
        failed |= bool(issues)
    return failed


def scan_history_document(document, oid, roles, denylist):
    """Inspect object identities and message without ever printing either."""
    failed = False
    header, separator, message = document.partition(b"\n\n")
    for line in header.splitlines():
        role = next((r for r in roles if line.startswith(r + b" ")), None)
        if role:
            match = re.fullmatch(rb"(?:author|committer|tagger) (.*?) <([^<>]+)> -?\d+ [+-]\d{4}", line)
            generic_name = match and match[1].lower() in (b"example", b"test", b"user", b"developer", b"placeholder", b"github", b"github actions", b"github-actions[bot]")
            noreply = match and (match[2].lower().endswith(b"@users.noreply.github.com") or match[2].lower().split(b"@", 1)[0] in (b"noreply", b"no-reply"))
            if not match or not (noreply or (generic_name and placeholder_email(match[2]))):
                print(oid[:12] + " " + role.decode() + "-metadata")
                failed = True
            if any(v and v in line for v in denylist):
                print(oid[:12] + " private-profile-value")
                failed = True
    issues = scan_bytes("git-object-message", message, denylist)
    report("git-object-message", issues, commit=oid, export=True)
    return failed or bool(issues)


def scan_history(repo, denylist):
    failed = False
    seen = set()
    commits = git(repo, "rev-list", "--all").splitlines()
    for oid in commits:
        commit = oid.decode("ascii")
        document = git(repo, "cat-file", "commit", commit)
        failed |= scan_history_document(document, commit, (b"author", b"committer"), denylist)
        failed |= scan_tree_records(repo, git(repo, "ls-tree", "-rz", "--full-tree", commit), denylist, commit, seen)
    # A tree published as a ref/tag target needs its own root-relative path checks.
    # Do not treat every nested tree as another root: that would destroy exact
    # fixture/copyright path context and spuriously reject clean public trees.
    tree_roots = set()
    for ref in git(repo, "for-each-ref", "--format=%(objecttype) %(objectname)").splitlines():
        kind, identifier = ref.split()
        if kind == b"tree":
            tree_roots.add(identifier.decode("ascii"))
    # Tags may point directly at blobs/trees that are not in a commit tree.
    objects = git(repo, "rev-list", "--objects", "--all", "--no-object-names").splitlines()
    remaining_blobs = []
    for oid in set(objects) - seen:
        identifier = oid.decode("ascii")
        kind = git(repo, "cat-file", "-t", identifier).strip()
        if kind == b"blob":
            remaining_blobs.append(identifier)
        elif kind == b"tag":
            document = git(repo, "cat-file", "tag", identifier)
            failed |= scan_history_document(document, identifier, (b"tagger",), denylist)
            header = document.partition(b"\n\n")[0].splitlines()
            if b"type tree" in header:
                target = next((line[7:] for line in header if line.startswith(b"object ")), None)
                if target is None:
                    raise GateError("git-failure")
                tree_roots.add(target.decode("ascii"))
    for tree in sorted(tree_roots):
        failed |= scan_tree_records(repo, git(repo, "ls-tree", "-rz", "--full-tree", tree), denylist, tree, seen)
    for identifier in remaining_blobs:
        if identifier.encode("ascii") not in seen:
            issues = scan_bytes("reachable-blob", git(repo, "cat-file", "blob", identifier), denylist)
            report("reachable-blob", issues, commit=identifier, export=True)
            failed |= bool(issues)
    return failed


def export_snapshot(repo, destination, snapshot):
    """Write only the already-scanned bytes through no-follow directory descriptors."""
    path = Path(destination)
    if not path.is_absolute() or ".." in path.parts or path == Path("/"):
        raise GateError("unsafe-export")
    source_info = repo.stat()
    directory = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    try:
        for part in path.parts[1:-1]:
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
            os.close(directory)
            directory = child
            info = os.fstat(directory)
            if (info.st_dev, info.st_ino) == (source_info.st_dev, source_info.st_ino):
                raise GateError("unsafe-export")
        try:
            os.mkdir(path.name, 0o700, dir_fd=directory)
        except FileExistsError:
            pass
        target = os.open(path.name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
        try:
            info = os.fstat(target)
            if ((info.st_dev, info.st_ino) == (source_info.st_dev, source_info.st_ino)
                    or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700
                    or os.listdir(target)):
                raise GateError("unsafe-export")
            for name, data, mode in snapshot:
                parts = valid_path(name)
                parent = os.dup(target)
                try:
                    for part in parts[:-1]:
                        try:
                            os.mkdir(part, 0o700, dir_fd=parent)
                        except FileExistsError:
                            pass
                        child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
                        os.close(parent)
                        parent = child
                    fd = os.open(parts[-1], os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                                 0o600, dir_fd=parent)
                    with os.fdopen(fd, "wb") as stream:
                        stream.write(data)
                        os.fchmod(stream.fileno(), mode)
                finally:
                    os.close(parent)
        finally:
            os.close(target)
    except OSError:
        raise GateError("unsafe-export") from None
    finally:
        os.close(directory)


class SafeParser(argparse.ArgumentParser):
    def error(self, message):
        raise GateError("arguments")


def main(argv=None, repo=None):
    try:
        parser = SafeParser(description=__doc__)
        modes = parser.add_mutually_exclusive_group()
        modes.add_argument("--working-tree", action="store_true")
        modes.add_argument("--index", action="store_true")
        modes.add_argument("--history", action="store_true")
        parser.add_argument("--private-profile", metavar="ABSOLUTE_PATH")
        parser.add_argument("--export", metavar="NEW_ABSOLUTE_DIRECTORY")
        args = parser.parse_args(argv)
        if args.export and not args.working_tree:
            raise GateError("arguments")
        root = Path(os.fsdecode(git(repo or Path.cwd(), "rev-parse", "--show-toplevel")).strip())
        denylist = ()
        if args.private_profile:
            try:
                profile_path = Path(args.private_profile)
                if not profile_path.is_absolute() or profile_path.is_relative_to(root):
                    raise GateError("private-profile-error")
                denylist = profile_denylist(load_private_profile(args.private_profile))
            except Exception:
                raise GateError("private-profile-error") from None
        if args.working_tree:
            failed, snapshot = scan_working(root, denylist, bool(args.export))
            if not failed and args.export:
                export_snapshot(root, args.export, snapshot)
        elif args.history:
            failed = scan_history(root, denylist)
        else:
            # --stage prints every index entry, including files ignored after staging.
            records = git(root, "ls-files", "--stage", "-z")
            for record in records.split(b"\0"):
                if record and record.split(b"\t", 1)[0].split()[-1] != b"0":
                    raise GateError("unmerged-index")
            failed = scan_tree_records(root, records, denylist)
        if failed:
            return 1
        print("privacy-gate: pass")
        return 0
    except GateError as error:
        # Exception text is never used; even Git and loader errors can contain secrets.
        category = error.args[0] if error.args and error.args[0] in {
            "arguments", "private-profile-error", "unmerged-index", "unsafe-export",
            "git-failure", "unsafe-candidate", "changed-candidate"} else "operation-failed"
        print("privacy-gate: " + category)
        return 2
    except Exception:
        print("privacy-gate: operation-failed")
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
