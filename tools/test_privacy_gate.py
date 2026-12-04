"""All repositories and private values here are disposable synthetic fixtures."""
import contextlib
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

GATE = Path(__file__).with_name("privacy_gate.py")
spec = importlib.util.spec_from_file_location("privacy_gate", GATE)
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


def fake_token():
    return "ghp_" + "Q7" * 20


class GateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name).resolve()
        self.repo = self.base / "repo"
        self.repo.mkdir()
        self.git("init", "-q")
        self.git("config", "user.name", "Example")
        self.git("config", "user.email", "test@example.invalid")

    def git(self, *args, env=None):
        environment = dict(os.environ, GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
        if env:
            environment.update(env)
        return subprocess.run(["git", *args], cwd=self.repo, env=environment,
                              check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout

    def put(self, path, text="safe\n", stage=False):
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(text.encode() if isinstance(text, str) else text)
        if stage:
            self.git("add", "--", path)
        return target

    def run_gate(self, *args):
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            result = gate.main(list(args), repo=self.repo)
        return result, output.getvalue()

    def test_ignore_and_forced_sensitive(self):
        self.put(".gitignore", "hidden/\n.env\n", stage=True)
        self.put("hidden/secret.txt", fake_token())
        self.put(".env", fake_token())
        self.assertEqual(self.run_gate("--working-tree")[0], 0)
        self.git("add", "-f", ".env")
        code, out = self.run_gate("--working-tree")
        self.assertEqual(code, 1)
        self.assertIn("sensitive-filename", out)
        self.assertNotIn(fake_token(), out)

    def test_index_reads_complete_staged_blobs(self):
        path = self.put("source.py", fake_token(), stage=True)
        path.write_text("safe")
        self.assertEqual(self.run_gate()[0], 1)
        self.assertEqual(self.run_gate("--working-tree")[0], 0)
        self.git("add", "source.py")
        path.write_text(fake_token())
        self.assertEqual(self.run_gate("--index")[0], 0)
        self.assertEqual(self.run_gate("--working-tree")[0], 1)

    def test_history_old_blob_but_not_unreachable(self):
        self.put("source.py", fake_token(), stage=True)
        self.git("commit", "-qm", "first")
        self.put("source.py", "safe", stage=True)
        self.git("commit", "-qm", "second")
        self.assertEqual(self.run_gate()[0], 0)
        self.assertEqual(self.run_gate("--history")[0], 1)
        self.git("checkout", "--orphan", "clean")
        self.git("commit", "-qm", "clean")
        self.git("branch", "-D", "master")
        self.assertEqual(self.run_gate("--history")[0], 0)

    def test_history_commit_message_old_secret_and_unreachable_exclusion(self):
        self.put("source.py", stage=True)
        self.git("commit", "-qm", "old message\n\n" + fake_token())
        self.git("commit", "--allow-empty", "-qm", "clean message")
        code, out = self.run_gate("--history")
        self.assertEqual(code, 1)
        self.assertIn("credential-token", out)
        self.assertNotIn(fake_token(), out)
        self.assertNotIn("old message", out)
        for line in out.splitlines():
            self.assertRegex(line, r"^[0-9a-f]{12} [a-z-]+$")
        self.git("checkout", "--orphan", "clean")
        self.git("commit", "-qm", "clean message")
        self.git("branch", "-D", "master")
        self.assertEqual(self.run_gate("--history")[0], 0)

    def test_history_annotated_tag_message_and_tagger(self):
        self.put("source.py", stage=True)
        self.git("commit", "-qm", "clean message")
        self.git("tag", "-a", "clean-tag", "-m", "clean tag message")
        self.assertEqual(self.run_gate("--history")[0], 0)
        self.git("tag", "-a", "secret-tag", "-m", fake_token())
        code, out = self.run_gate("--history")
        self.assertEqual(code, 1)
        self.assertIn("credential-token", out)
        self.assertNotIn(fake_token(), out)
        self.git("tag", "-d", "secret-tag")
        self.assertEqual(self.run_gate("--history")[0], 0)
        address = "synthetic-person@" + "mail.unit"
        self.git("tag", "-a", "identity-tag", "-m", "clean tag message", env={
            "GIT_COMMITTER_NAME": "Synthetic Person", "GIT_COMMITTER_EMAIL": address})
        code, out = self.run_gate("--history")
        self.assertEqual(code, 1)
        self.assertIn("tagger-metadata", out)
        self.assertNotIn(address, out)
        self.assertNotIn("Synthetic Person", out)
        for line in out.splitlines():
            self.assertRegex(line, r"^[0-9a-f]{12} [a-z-]+$")
        self.git("tag", "-d", "identity-tag")
        self.assertEqual(self.run_gate("--history")[0], 0)

    def test_history_messages_check_exact_profile_values(self):
        profile = mock.Mock(device_uuid="12345678-1234-5678-9abc-123456789abc",
                            bundle_identifier="org.example.synthetic-device", signing_identity=None)
        self.put("source.py", stage=True)
        self.git("commit", "-qm", "message " + profile.bundle_identifier)
        with mock.patch.object(gate, "load_private_profile", return_value=profile):
            code, out = self.run_gate("--history", "--private-profile", str(self.base / "profile"))
        self.assertEqual(code, 1)
        self.assertIn("private-profile-value", out)
        self.assertNotIn(profile.bundle_identifier, out)
        self.git("commit", "--amend", "-qm", "clean message")
        self.git("tag", "-a", "profile-tag", "-m", profile.device_uuid)
        with mock.patch.object(gate, "load_private_profile", return_value=profile):
            code, out = self.run_gate("--history", "--private-profile", str(self.base / "profile"))
        self.assertEqual(code, 1)
        self.assertIn("private-profile-value", out)
        self.assertNotIn(profile.device_uuid, out)

    def test_history_direct_tree_tag_sensitive_filename(self):
        for path in ("auth.md", "research/private/notes.txt"):
            self.put(path, "synthetic artifact", stage=True)
        tree = self.git("write-tree").strip().decode()
        self.git("tag", "tree-tag", tree)
        code, output = self.run_gate("--history")
        self.assertEqual(code, 1)
        self.assertIn("sensitive-filename", output)
        self.assertNotIn("synthetic artifact", output)

    def test_history_direct_tree_tag_audio(self):
        self.put("private.wav", "synthetic audio", stage=True)
        tree = self.git("write-tree").strip().decode()
        self.git("tag", "-a", "tree-tag", tree, "-m", "clean message")
        code, output = self.run_gate("--history")
        self.assertEqual(code, 1)
        self.assertIn("sensitive-filename", output)

    def test_history_direct_tree_tag_symlink(self):
        (self.repo / "link.txt").symlink_to("unavailable-target")
        self.git("add", "link.txt")
        tree = self.git("write-tree").strip().decode()
        self.git("tag", "tree-tag", tree)
        code, output = self.run_gate("--history")
        self.assertEqual(code, 1)
        self.assertIn("unsafe-candidate", output)

    def test_history_direct_tree_tag_clean_exact_fixture(self):
        self.put("public/source.txt", "safe", stage=True)
        email = "synthetic-author@" + "credits.unit"
        self.put("tools/B01AKeeper/NativeSiren/B01ASirenDecoder.c",
                 "/*\n * Copyright (c) 2020 Example <" + email + ">\n */\n", stage=True)
        self.put("tools/B01AKeeper/Tests/Fixtures/SirenReference/tone0.g722", "synthetic fixture", stage=True)
        tree = self.git("write-tree").strip().decode()
        self.git("tag", "tree-tag", tree)
        self.git("tag", "-a", "annotated-tree", tree, "-m", "clean message")
        self.assertEqual(self.run_gate("--history")[0], 0)

    def test_history_metadata(self):
        self.put("source.py", stage=True)
        address = "synthetic-person@" + "mail.unit"
        self.git("commit", "-qm", "first", env={"GIT_AUTHOR_NAME": "Synthetic Person",
                 "GIT_AUTHOR_EMAIL": address})
        code, out = self.run_gate("--history")
        self.assertEqual(code, 1)
        self.assertIn("author-metadata", out)
        self.assertNotIn(address, out)
        self.assertNotIn("Synthetic Person", out)

    def test_no_follow_symlinks(self):
        outside = self.base / "outside"
        outside.write_text(fake_token())
        (self.repo / "link.py").symlink_to(outside)
        self.assertEqual(self.run_gate("--working-tree")[0], 1)
        self.git("add", "link.py")
        self.assertEqual(self.run_gate()[0], 1)
        (self.repo / "link.py").unlink()
        (self.repo / "dir").symlink_to(self.base, target_is_directory=True)
        with self.assertRaises(gate.GateError):
            gate.read_candidate(self.repo, "dir/outside")

    def test_rules_and_boundaries(self):
        bad = [fake_token(), "sk-" + "aB3" * 16, "AKIA" + "Q" * 16,
               "LTAI" + "Q" * 20, "-" * 5 + "BEGIN PRIVATE KEY" + "-" * 5,
               "/Users/" + "synthetic-person" + "/work", ":".join(("20", "31", "42", "53", "64", "75")),
               "synthetic-person@" + "mail.unit"]
        for text in bad:
            with self.subTest(kind=text[:3]):
                self.assertTrue(gate.scan_bytes("source.txt", text.encode(), ()))
        good = ["https://github.com/example-organization", "sk-short",
                "/Users/example/work /Users/test/work /Users/Shared/work /Users/<user>/work",
                "00:00:00:00:00:00 00:11:22:33:44:55 AA:BB:CC:DD:EE:FF",
                "test@example.com user@example.org a@example.invalid test@unit.local",
                "12345678-1234-5678-9abc-123456789abc"]
        for text in good:
            self.assertFalse(gate.scan_bytes("source.txt", text.encode(), ()))

    def test_sensitive_names_and_exact_fixture(self):
        for name in ("auth.md", ".env", ".env.local", "config.json", "local-profile.json",
                     "DeviceProfile.json", ".signing-identity", "WAV-siren-b01araw.dat", "private.wav"):
            self.assertTrue(gate.scan_bytes(name, b"", ()))
        fixture = "tools/B01AKeeper/Tests/Fixtures/SirenReference/tone0.g722"
        self.assertFalse(gate.scan_bytes(fixture, b"", ()))
        self.assertTrue(gate.scan_bytes(fixture.replace("tone0", "private"), b"", ()))

    def test_forced_ignored_private_artifacts_never_pass(self):
        paths = ("capture.siren", "capture.pcm16le", "capture.raw", "identity.p12",
                 "identity.pfx", "login.keychain", "login.keychain-db", "identity.pem",
                 "identity.key", "localconfig.js", "settings.private.json", "transcript.txt",
                 "transcript.json", "summary.md", "minutes.md", "research/private/notes.txt",
                 "research/evidence/sample.bin", ".build/output.bin", "dist/app.bin",
                 "nested/.build/output.bin", "nested/dist/app.bin")
        self.put(".gitignore", "*\n!.gitignore\n", stage=True)
        for path in paths:
            with self.subTest(path=path):
                self.put(path, b"synthetic artifact")
                self.assertEqual(self.run_gate("--working-tree")[0], 0)
                self.git("add", "-f", "--", path)
                for mode in ("--working-tree", "--index"):
                    code, output = self.run_gate(mode)
                    self.assertEqual(code, 1)
                    self.assertIn("sensitive-filename", output)
                    self.assertNotIn("synthetic artifact", output)
                self.git("rm", "--cached", "--", path)

    def test_artifact_mentions_and_public_helpers_are_not_filenames(self):
        public_path = "tools/B01AKeeper/private_build_profile.py"
        text = b"research/private research/evidence dist/ .build/ localconfig.js summary.md"
        self.assertFalse(gate.scan_bytes(public_path, text, ()))
        self.assertFalse(gate.scan_bytes("research/public/notes.md", text, ()))
        for fixture in gate.CODEC_FIXTURES:
            self.assertFalse(gate.scan_bytes(fixture, b"synthetic codec fixture", ()))

    def test_copyright_email_context_is_narrow(self):
        path = "tools/B01AKeeper/NativeSiren/FFmpeg-siren-n8.1.2.c"
        email = "synthetic-author@" + "copyright.unit"
        header = "/*\n * Copyright (c) 2020 Example <" + email + ">\n */\n"
        self.assertFalse(gate.scan_bytes(path, header.encode(), ()))
        self.assertTrue(gate.scan_bytes("other.c", header.encode(), ()))
        self.assertTrue(gate.scan_bytes(path, (header + email).encode(), ()))
        self.assertTrue(gate.scan_bytes(path, ("\n" * 40 + header).encode(), ()))

    def test_derived_decoder_copyright_is_header_only(self):
        path = "tools/B01AKeeper/NativeSiren/B01ASirenDecoder.c"
        email = "synthetic-author@" + "copyright.unit"
        header = "/*\n * Copyright (c) 2020 Example <" + email + ">\n */\n"
        self.put(path, header, stage=True)
        self.assertEqual(self.run_gate()[0], 0)
        self.put(path, header + email, stage=True)
        self.assertEqual(self.run_gate()[0], 1)

    def test_adapted_attribution_is_exact_path_and_header_context(self):
        path = "research/reference/libg7221-decode.c"
        email = "synthetic-author@" + "copyright.unit"
        line = " * Adapted by Example <" + email + "> from the reference\n"
        header = "/*\n" + line + " */\n"
        self.assertFalse(gate.scan_bytes(path, header.encode(), ()))
        for candidate, data in (("other.c", header), (path, header + email),
                                (path, "\n" * 40 + header),
                                (path, "/*\n * Adapted by " + email + "\n */")):
            self.assertTrue(gate.scan_bytes(candidate, data.encode(), ()))
        self.assertTrue(gate.scan_bytes(path, (header + fake_token()).encode(), ()))

    def test_retina_icon_filename_email_exemption_never_skips_bytes(self):
        prefix = "tools/B01AKeeper/Assets/AppIcon.iconset/"
        name = "icon_128x128" + "@" + "2x.png"
        self.assertFalse(gate.scan_bytes(prefix + name, b"public image bytes", ()))
        for path in ("other/" + name, prefix + "personal" + "@" + "2x.png"):
            self.assertTrue(gate.scan_bytes(path, b"", ()))
        email = "synthetic-person@" + "mail.unit"
        for secret in (fake_token(), "-" * 5 + "BEGIN PRIVATE KEY" + "-" * 5, email):
            self.assertTrue(gate.scan_bytes(prefix + name, secret.encode(), ()))
        self.put(prefix + name, "public image bytes", stage=True)
        self.assertEqual(self.run_gate("--working-tree")[0], 0)
        self.put(prefix + name, fake_token(), stage=True)
        self.assertEqual(self.run_gate("--index")[0], 1)

    def test_uri_userinfo_placeholder_is_narrow(self):
        host = b"dashscope" + b".aliyuncs.com"
        for local in (b"test", b"example"):
            uri = b"https://" + local + b"@" + host + b"/api"
            self.assertFalse(gate.scan_bytes("source.txt", uri, ()))
        real = b"https://" + b"real-person" + b"@" + b"real-company" + b".tld/api"
        self.assertIn(("personal-email", 1), gate.scan_bytes("source.txt", real, ()))
        for local in (b"username", b"noreply", b"placeholder", b"////test", b"x/test"):
            uri = b"https://" + local + b"@" + host
            self.assertTrue(gate.scan_bytes("source.txt", uri, ()))

    def test_hyphen_mac_and_mixed_separator_boundary(self):
        private = "-".join(("20", "31", "42", "53", "64", "75"))
        self.assertIn(("mac-address", 1), gate.scan_bytes("source.txt", private.encode(), ()))
        for parts in (("00",) * 6, ("00", "11", "22", "33", "44", "55"),
                      ("AA", "BB", "CC", "DD", "EE", "FF")):
            self.assertFalse(gate.scan_bytes("source.txt", "-".join(parts).encode(), ()))
        mixed = private.replace("-", ":", 1)
        self.assertFalse(gate.scan_bytes("source.txt", mixed.encode(), ()))

    def test_profile_exact_values_and_sanitized_failure(self):
        profile = mock.Mock(device_uuid="12345678-1234-5678-9abc-123456789abc",
                            bundle_identifier="org.example.synthetic-device",
                            signing_identity="F" * 40)
        values = gate.profile_denylist(profile)
        self.assertIn((profile.bundle_identifier + ".cloud").encode(), values)
        for value in values:
            self.assertTrue(gate.scan_bytes("source.txt", value, values))
        with mock.patch.object(gate, "load_private_profile", side_effect=ValueError("PRIVATE-PATH-AND-VALUE")):
            code, output = self.run_gate("--private-profile", str(self.base / "profile"))
        self.assertEqual(code, 2)
        self.assertNotIn("PRIVATE-PATH-AND-VALUE", output)
        self.assertNotIn(str(self.base), output)

    def test_export_is_snapshot_and_preserves_mode(self):
        source = self.put("bin/run", "safe", stage=True)
        source.chmod(0o755)
        self.put(".gitignore", "ignored/\n", stage=True)
        self.put("ignored/data", fake_token())
        destination = self.base / "export"
        original = gate.export_snapshot
        def mutate_then_export(*args):
            source.write_text(fake_token())
            return original(*args)
        with mock.patch.object(gate, "export_snapshot", side_effect=mutate_then_export):
            code, out = self.run_gate("--working-tree", "--export", str(destination))
        self.assertEqual(code, 0, out)
        self.assertEqual((destination / "bin/run").read_text(), "safe")
        self.assertEqual(destination.stat().st_mode & 0o777, 0o700)
        self.assertEqual((destination / "bin/run").stat().st_mode & 0o777, 0o755)
        self.assertFalse((destination / ".git").exists())
        self.assertFalse((destination / "ignored").exists())
        self.assertNotIn(str(self.repo), out)

    def test_export_rejects_unsafe_targets_and_scan_failure(self):
        self.put("source.py", stage=True)
        nonempty = self.base / "nonempty"
        nonempty.mkdir(mode=0o700)
        (nonempty / "keep").write_text("keep")
        link = self.base / "link"
        link.symlink_to(nonempty, target_is_directory=True)
        for destination in (nonempty, link, self.repo / "export", Path("relative")):
            self.assertEqual(self.run_gate("--working-tree", "--export", str(destination))[0], 2)
        empty = self.base / "empty"
        empty.mkdir(mode=0o700)
        self.assertEqual(self.run_gate("--working-tree", "--export", str(empty))[0], 0)
        self.put("source.py", fake_token())
        target = self.base / "blocked"
        self.assertEqual(self.run_gate("--working-tree", "--export", str(target))[0], 1)
        self.assertFalse(target.exists())
        self.assertEqual(self.run_gate("--index", "--export", str(target))[0], 2)
        self.assertEqual(self.run_gate("--history", "--working-tree")[0], 2)

    def test_profile_safe_loader_with_synthetic_external_document(self):
        import json
        document = {"schemaVersion": 1, "deviceUUID": "12345678-1234-5678-9abc-123456789abc",
                    "bundleIdentifier": "org.example.synthetic-device", "signingIdentity": "F" * 40}
        profile = self.base / "synthetic-profile"
        profile.write_text(json.dumps(document))
        profile.chmod(0o600)
        self.put("source.py", document["bundleIdentifier"])
        code, output = self.run_gate("--working-tree", "--private-profile", str(profile))
        self.assertEqual(code, 1)
        self.assertNotIn(document["bundleIdentifier"], output)
        for destination in (self.repo / "local-profile.json", self.base / "profile-link"):
            destination.symlink_to(profile)
            code, output = self.run_gate("--private-profile", str(destination))
            self.assertEqual(code, 2)
            self.assertNotIn(str(destination), output)
        profile.chmod(0o644)
        self.assertEqual(self.run_gate("--private-profile", str(profile))[0], 2)
        self.assertEqual(self.run_gate("--private-profile", "relative")[0], 2)

    def test_history_direct_blob_tag_is_reachable(self):
        target = self.put("temporary", fake_token())
        oid = self.git("hash-object", "-w", "temporary").strip().decode()
        target.unlink()
        self.git("tag", "blob-tag", oid)
        self.assertEqual(self.run_gate("--history")[0], 1)
        self.git("tag", "-d", "blob-tag")
        self.assertEqual(self.run_gate("--history")[0], 0)

    def test_export_rejects_symlink_ancestor_and_loose_permissions(self):
        self.put("source.py", stage=True)
        parent = self.base / "parent"
        parent.mkdir()
        link = self.base / "alias"
        link.symlink_to(parent, target_is_directory=True)
        self.assertEqual(self.run_gate("--working-tree", "--export", str(link / "new"))[0], 2)
        empty = self.base / "loose"
        empty.mkdir(mode=0o755)
        self.assertEqual(self.run_gate("--working-tree", "--export", str(empty))[0], 2)
        self.assertEqual(self.run_gate("--working-tree", "--export", "/")[0], 2)

    def test_unmerged_index_and_nonregular_candidates_fail_closed(self):
        self.put("source.py", "base", stage=True)
        self.git("commit", "-qm", "base")
        self.git("checkout", "-qb", "side")
        self.put("source.py", "side", stage=True)
        self.git("commit", "-qm", "side")
        self.git("checkout", "master")
        self.put("source.py", "main", stage=True)
        self.git("commit", "-qm", "main")
        result = subprocess.run(["git", "merge", "side"], cwd=self.repo, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.run_gate()[0], 2)
        os.mkfifo(self.repo / "fifo")
        # Git does not enumerate untracked FIFOs; exact-reader still fails closed.
        with self.assertRaises(gate.GateError):
            gate.read_candidate(self.repo, "fifo")

    def test_cli_subprocess_and_invalid_options(self):
        self.put("source.py", stage=True)
        result = subprocess.run([sys.executable, str(GATE.resolve()), "--index"], cwd=self.repo,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.run_gate("--unknown-private-value")[0], 2)
        self.assertEqual(gate.scan_bytes("source.txt", b"one\ntwo", (b"one\ntwo",)),
                         [("private-profile-value", 1)])

    def test_gate_and_synthetic_tests_are_publishable_in_clean_repo(self):
        for source in (GATE, Path(__file__)):
            self.put("tools/" + source.name, source.read_bytes(), stage=True)
        publication = GATE.parent.parent / "PUBLICATION.md"
        self.put(publication.name, publication.read_bytes(), stage=True)
        self.assertEqual(self.run_gate("--working-tree")[0], 0)
        self.assertEqual(self.run_gate("--index")[0], 0)

    def test_private_values_in_filenames_are_blocked_without_echo(self):
        token = fake_token()
        self.put(token + ".txt", "safe")
        code, output = self.run_gate("--working-tree")
        self.assertEqual(code, 1)
        self.assertNotIn(token, output)

    def test_failure_diagnostics_never_echo_paths_or_exceptions(self):
        with mock.patch.object(gate, "git", side_effect=OSError("sensitive-value")):
            code, out = self.run_gate()
        self.assertEqual(code, 2)
        self.assertNotIn("sensitive-value", out)
        self.put("bad\nname.txt", fake_token())
        code, out = self.run_gate("--working-tree")
        self.assertNotIn("bad\nname", out)


if __name__ == "__main__":
    unittest.main()
