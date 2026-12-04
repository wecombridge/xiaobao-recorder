"""Safety-first tests; no app, audio, Bluetooth, or long recording is used."""
import importlib.util
import io
import json
import os
from pathlib import Path
import stat
import sys
from unittest.mock import Mock

import pytest

SPEC = importlib.util.spec_from_file_location(
    "resource_probe", Path(__file__).with_name("resource_probe.py")
)
probe = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = probe
SPEC.loader.exec_module(probe)

APP = "/Applications/Example Space.app/Contents/MacOS/B01AKeeper"
START = "Wed Dec  2 10:20:00 2026"


def row(pid=101, ppid=1, start=START, rss=1024, cpu=2.0, comm=APP):
    return probe.Process(pid, ppid, start, rss, cpu, comm)


class Clock:
    def __init__(self):
        self.now = 10.0

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        assert seconds >= 0
        self.now += seconds


class Source:
    def __init__(self, frames):
        self.frames = iter(frames)

    def snapshot(self, pid):
        assert pid == 101
        frame = next(self.frames)
        if isinstance(frame, BaseException):
            raise frame
        return frame


def sample(tmp_path, frames, seconds=2):
    clock = Clock()
    output = tmp_path / "probe.jsonl"
    reason = probe.collect(101, APP, output, seconds, 1,
                           source=Source(frames), clock=clock, sleep=clock.sleep)
    lines = [json.loads(line) for line in output.read_text().splitlines()]
    return reason, lines, output


@pytest.mark.parametrize("value", ["0:02.50", "01:02:03.25", "2-03:04:05.50"])
def test_cpu_formats(value):
    expected = {"0:02.50": 2.5, "01:02:03.25": 3723.25,
                "2-03:04:05.50": 183845.5}
    assert probe.parse_cpu(value) == expected[value]


@pytest.mark.parametrize("value", ["bad", "nan", "1:60", "-1:00", "1:2:3:4"])
def test_reject_cpu(value):
    with pytest.raises(probe.ProbeError):
        probe.parse_cpu(value)


def test_ps_parser_preserves_spaces_and_exact_executable():
    text = f" 101 1 {START} 1024 0:02.50 {APP}\n"
    assert probe.parse_process(text, 101) == row(cpu=2.5)
    assert probe.parse_process("", 101) is None
    for bad in ["nonsense", text.replace("101", "102", 1),
                text.replace("1024", "-1")]:
        with pytest.raises(probe.ProbeError):
            probe.parse_process(bad, 101)


@pytest.mark.parametrize("path", ["B01AKeeper", "/tmp/B01AKeeper",
    "/tmp/X.app/Contents/MacOS/Other", "/tmp/X.app/Else/B01AKeeper",
    "/tmp/X.app/Contents/MacOS/sub/B01AKeeper", "/tmp/X.app/Contents/MacOS/../B01AKeeper"])
def test_reject_executable(path):
    with pytest.raises(probe.ProbeError, match="invalid_arguments"):
        probe.validate(101, path, 2, 1)


@pytest.mark.parametrize("pid,seconds,interval", [(0,2,1),(-1,2,1),(1,0,1),
    (1,3601,1),(1,2,0.9),(1,float('nan'),1),(1,2,float('inf'))])
def test_validate_bounds(pid, seconds, interval):
    with pytest.raises(probe.ProbeError):
        probe.validate(pid, APP, seconds, interval)


def test_valid_arguments():
    probe.validate(101, APP, 3600, 5)
    args = probe.arguments(["--pid", "101", "--expected-executable", APP,
                            "--output", "unused", "--seconds", "2"])
    assert args.interval == 5


def test_fixed_ps_and_child_scope(monkeypatch):
    commands = []
    def command(args):
        commands.append(args)
        if args[0] == "/usr/bin/pgrep":
            return 0, "202\n203\n204\n"
        pid = int(args[args.index("-p") + 1])
        if pid == 101:
            return 0, f"101 1 {START} 10 0:01.00 {APP}\n"
        comm = {202: "/opt/homebrew/bin/ffmpeg", 203: "/bin/unrelated",
                204: "/usr/local/bin/ffmpeg"}[pid]
        parent = 101 if pid != 204 else 999
        return 0, f"{pid} {parent} {START} 5 0:00.50 {comm}\n"
    monkeypatch.setattr(probe, "command", command)
    own, children = probe.MacSource().snapshot(101)
    assert own.pid == 101
    assert [p.pid for p in children] == [202]
    for args in commands:
        assert args[0] in ("/bin/ps", "/usr/bin/pgrep")
        assert not any(x in args for x in ["args", "command", "-A", "-e"])
        if args[0] == "/bin/ps":
            assert "-ww" in args
            assert args[-1] == "pid=,ppid=,lstart=,rss=,time=,comm="


@pytest.mark.parametrize("helper", [
    "/Applications/Example Space.app/Contents/Helpers/B01ASirenDecoder",
    "/tmp/dev build/.build/native/B01ASirenDecoder",
    "B01ASirenDecoder",
])
def test_native_decoder_child_scope_with_mock_ps(monkeypatch, helper):
    processes = {
        101: row(),
        202: row(202, 101, comm=helper),
        203: row(203, 999, comm=helper),  # Same basename, unrelated parent.
        204: row(204, 101, comm=helper + "-other"),
        205: row(205, 101, comm=helper + "/worker"),
        206: row(206, 101, comm="/opt/homebrew/bin/ffmpeg"),
        207: row(207, 101, comm="/usr/local/bin/ffmpeg"),
        208: row(208, 999, comm="/usr/local/bin/ffmpeg"),
    }
    commands = []
    def command(args):
        commands.append(args)
        if args[0] == "/usr/bin/pgrep":
            return 0, "202\n203\n204\n205\n206\n207\n208\n"
        process = processes[int(args[args.index("-p") + 1])]
        return 0, (f"{process.pid} {process.ppid} {START} 1024 0:02.00 "
                   f"{process.comm}\n")
    monkeypatch.setattr(probe, "command", command)
    own, children = probe.MacSource(APP).snapshot(101)
    assert own == row()
    assert [child.pid for child in children] == [202, 206, 207]
    assert all(args[0] in ("/bin/ps", "/usr/bin/pgrep") for args in commands)
    assert all("-A" not in args and "-e" not in args for args in commands)


def test_native_decoder_sampling_is_accounted_without_claiming_recording(tmp_path):
    helper = "/Applications/Example Space.app/Contents/Helpers/B01ASirenDecoder"
    child = lambda cpu: row(202, 101, cpu=cpu, rss=10, comm=helper)
    reason, records, output = sample(tmp_path, [
        (row(), [child(2)]), (row(), [child(3)]), (row(), [child(5)])])
    assert reason == "completed"
    assert records[0]["scope"] == "app_and_direct_decoder_only"
    assert records[-1]["childCPUDeltaSeconds"] == 3
    assert records[-1]["peakChildRSSKiB"] == 10
    assert records[-1]["recordingVerified"] is False
    assert helper not in output.read_text()


def test_native_decoder_with_wrong_parent_is_rejected_by_collector(tmp_path):
    child = row(202, 999, comm="/tmp/B01ASirenDecoder")
    reason, records, _ = sample(tmp_path, [(row(), [child])])
    assert reason == "child_identity_changed"
    assert records[-1]["samples"] == 0


def test_pgrep_no_children_and_failure(monkeypatch):
    source = probe.MacSource()
    monkeypatch.setattr(source, "process", lambda pid: row())
    monkeypatch.setattr(probe, "command", lambda args: (1, ""))
    assert source.snapshot(101)[1] == []
    for result in [(2, "secret"), (0, "invalid"),
                   (0, "\n".join(str(x) for x in range(1, 35)))]:
        monkeypatch.setattr(probe, "command", lambda args, r=result: r)
        with pytest.raises(probe.ProbeError):
            source.snapshot(101)


def test_wrong_app_and_reused_pid_never_discover_children(monkeypatch):
    source = probe.MacSource(APP)
    metadata = Mock(return_value=row(comm="/tmp/unrelated"))
    monkeypatch.setattr(source, "process", metadata)
    discover = Mock(side_effect=AssertionError("must not inspect unrelated children"))
    monkeypatch.setattr(probe, "command", discover)
    with pytest.raises(probe.ProbeError, match="identity_changed"):
        source.snapshot(101)
    discover.assert_not_called()
    source.identity = row().identity
    metadata.return_value = row(start="reused")
    with pytest.raises(probe.ProbeError, match="identity_changed"):
        source.snapshot(101)
    discover.assert_not_called()


def test_missing_process_does_not_discover_children(monkeypatch):
    source = probe.MacSource()
    monkeypatch.setattr(source, "process", lambda pid: None)
    monkeypatch.setattr(probe, "command", Mock(side_effect=AssertionError))
    assert source.snapshot(101) == (None, [])


def test_sampling_and_summary_are_private_and_no_child_is_unknown(tmp_path):
    reason, lines, output = sample(tmp_path, [(row(cpu=x, rss=100+x), []) for x in [2,3,5]])
    assert reason == "completed"
    assert stat.S_IMODE(output.stat().st_mode) == 0o600
    samples = [x for x in lines if x["type"] == "sample"]
    assert [x["relativeSeconds"] for x in samples] == [0,1,2]
    assert all(x["childRSSKiB"] is None and x["childCPUSeconds"] is None for x in samples)
    summary = lines[-1]
    assert summary["ownCPUDeltaSeconds"] == 3
    assert summary["peakOwnRSSKiB"] == 105
    assert summary["childObserved"] is False
    assert summary["childCPUDeltaSeconds"] is None
    assert summary["peakChildRSSKiB"] is None
    assert summary["recordingVerified"] is False
    text = output.read_text()
    assert APP not in text and START not in text
    assert "101" not in text and "Applications" not in text


def test_children_observed_cpu_delta_and_peak(tmp_path):
    child = lambda cpu, rss: row(202,101,rss=rss,cpu=cpu,comm="/opt/homebrew/bin/ffmpeg")
    _, lines, _ = sample(tmp_path, [(row(cpu=2),[child(4,10)]),
                                    (row(cpu=3),[child(6,30)]),
                                    (row(cpu=4),[child(7,20)])])
    summary = lines[-1]
    assert summary["childObserved"] is True
    assert summary["childCPUDeltaSeconds"] == 3
    assert summary["peakChildRSSKiB"] == 30
    assert summary["peakCombinedRSSKiB"] == 1054
    assert summary["childCPUAccounting"] == "observed_contiguous_deltas_only"


@pytest.mark.parametrize("second,reason", [
    ((None,[]), "process_gone"),
    ((row(start="Thu Dec  3 10:20:00 2026"),[]), "identity_changed"),
    ((row(comm=APP + " suffix"),[]), "identity_changed"),
    (probe.ProbeError("metadata_error"), "metadata_error"),
    ((row(cpu=1),[]), "cpu_counter_regressed"),
])
def test_stop_on_disappearance_identity_or_metadata(tmp_path, second, reason):
    actual, lines, _ = sample(tmp_path, [(row(),[]),second])
    assert actual == reason
    assert lines[-1]["reason"] == reason
    assert lines[-1]["samples"] == 1


def test_first_identity_mismatch_has_no_sample(tmp_path):
    reason, lines, _ = sample(tmp_path, [(row(comm="/tmp/not-app"),[])])
    assert reason == "identity_changed"
    assert lines[-1]["samples"] == 0
    assert lines[-1]["ownCPUDeltaSeconds"] is None


def test_child_disappearance_and_reuse_stop(tmp_path):
    child = row(202,101,comm="/usr/local/bin/ffmpeg")
    for i, (children, reason) in enumerate([([], "child_process_gone"),
        ([row(202,101,start="different",comm=child.comm)], "child_identity_changed")]):
        directory = tmp_path / str(i)
        directory.mkdir()
        actual, _, _ = sample(directory, [(row(),[child]),(row(),children)])
        assert actual == reason


def test_exclusive_and_symlink_outputs(tmp_path):
    target = tmp_path / "existing"
    target.write_text("untouched")
    link = tmp_path / "symlink"
    link.symlink_to(target)
    for output in [target, link]:
        source = Mock()
        assert probe.collect(101, APP, output, 1, 1, source=source) == "output_io_error"
        source.snapshot.assert_not_called()
    assert target.read_text() == "untouched"


def test_output_failure_stops_without_disclosing_exception(monkeypatch):
    handle = Mock()
    handle.write.side_effect = OSError("secret path and credentials")
    monkeypatch.setattr(probe, "open_output", lambda path: handle)
    source = Source([(row(),[])])
    assert probe.collect(101, APP, "unused", 1, 1, source=source) == "output_io_error"
    handle.close.assert_called_once()


def test_command_environment_and_shell_false(monkeypatch):
    calls = []
    class Child:
        stdout = io.BytesIO(b"safe\n")
        def __enter__(self): return self
        def __exit__(self, *args): pass
        def wait(self, timeout): return 0
    def popen(args, **kwargs):
        calls.append((args,kwargs))
        return Child()
    monkeypatch.setattr(probe.subprocess, "Popen", popen)
    monkeypatch.setattr(probe, "read_bounded", lambda child: b"safe\n")
    assert probe.command(["/bin/ps", "-p", "1"]) == (0,"safe\n")
    assert calls[0][1]["shell"] is False
    assert calls[0][1]["env"] == {"LC_ALL":"en_US.UTF-8", "LANG":"en_US.UTF-8"}


def test_main_static_errors_and_no_paths(monkeypatch, capsys):
    monkeypatch.setattr(probe.sys, "platform", "darwin")
    argv = ["--pid","101","--expected-executable",APP,"--output","secret-output","--seconds","1"]
    monkeypatch.setattr(probe, "collect", lambda *args: "completed")
    assert probe.main(argv) == 0
    monkeypatch.setattr(probe, "collect", lambda *args: "output_io_error")
    assert probe.main(argv) == 1
    monkeypatch.setattr(probe.sys, "platform", "linux")
    assert probe.main(argv) == 1
    assert APP not in capsys.readouterr().err


@pytest.mark.parametrize("mode", ["timeout", "limit", "eof"])
def test_bounded_pipe(monkeypatch, mode):
    child = Mock()
    child.stdout.fileno.return_value = 3
    monkeypatch.setattr(probe.select, "select", lambda *args: ([],[],[]) if mode == "timeout" else ([3],[],[]))
    monkeypatch.setattr(probe.os, "read", lambda *args: b"x" * 4096 if mode == "limit" else b"")
    if mode == "eof":
        assert probe.read_bounded(child) == b""
    else:
        with pytest.raises(probe.ProbeError, match="metadata_" + mode):
            probe.read_bounded(child)


def test_command_helper_error_is_static_and_kills_only_helper(monkeypatch):
    child = Mock()
    child.__enter__ = Mock(return_value=child)
    child.__exit__ = Mock(return_value=False)
    monkeypatch.setattr(probe.subprocess, "Popen", lambda *args, **kwargs: child)
    monkeypatch.setattr(probe, "read_bounded", Mock(side_effect=probe.ProbeError("metadata_timeout")))
    with pytest.raises(probe.ProbeError, match="metadata_timeout"):
        probe.command(["/bin/ps"])
    child.kill.assert_called_once()
    child.wait.assert_called_once()
    monkeypatch.setattr(probe.subprocess, "Popen", Mock(side_effect=OSError("private path")))
    with pytest.raises(probe.ProbeError, match="^metadata_error$"):
        probe.command(["/bin/ps"])


@pytest.mark.parametrize("code,text,reason", [(1,"",None),(2,"private", "metadata_error")])
def test_process_exit_codes(monkeypatch, code, text, reason):
    monkeypatch.setattr(probe, "command", lambda args: (code,text))
    if reason:
        with pytest.raises(probe.ProbeError, match=reason):
            probe.MacSource().process(101)
    else:
        assert probe.MacSource().process(101) is None


def test_parent_rechecked_after_child_discovery(monkeypatch):
    source = probe.MacSource()
    monkeypatch.setattr(probe, "command", lambda args: (0,"202"))
    for checked, reason in [(None,"process_gone"), (row(start="changed"),"identity_changed")]:
        monkeypatch.setattr(source, "process", Mock(side_effect=[row(),None,checked]))
        with pytest.raises(probe.ProbeError, match=reason):
            source.snapshot(101)


def test_flush_and_close_errors_are_static(monkeypatch):
    for failing in ["flush", "close"]:
        handle = Mock()
        getattr(handle, failing).side_effect = OSError("private path")
        monkeypatch.setattr(probe, "open_output", lambda path: handle)
        assert probe.collect(101, APP, "unused", 1, 1,
                             source=Source([(None,[])])) == "output_io_error"
        handle.close.assert_called_once()


def test_cli_invalid_arguments_do_not_echo(monkeypatch, capsys):
    monkeypatch.setattr(probe.sys, "platform", "darwin")
    assert probe.main(["--pid", "private-secret"]) == 1
    assert capsys.readouterr().err == "invalid_arguments\n"


def test_child_counter_regression_stops(tmp_path):
    child = lambda cpu: row(202,101,cpu=cpu,comm="/usr/local/bin/ffmpeg")
    reason, _, _ = sample(tmp_path, [(row(),[child(2)]),(row(),[child(1)])])
    assert reason == "cpu_counter_regressed"


def test_interrupted_summary(tmp_path):
    reason, lines, _ = sample(tmp_path, [KeyboardInterrupt()])
    assert reason == "interrupted"
    assert lines[-1]["reason"] == "interrupted"


def test_unicode_executable_locale_roundtrip(monkeypatch, tmp_path):
    """Model macOS ps escaping non-ASCII comm under the plain C locale."""
    expected = "/Applications/中文 测试.app/Contents/MacOS/B01AKeeper"
    class Child:
        def __init__(self, args, env):
            self.code = 1 if args[0] == "/usr/bin/pgrep" else 0
            comm = expected if env["LC_ALL"] == "en_US.UTF-8" else "M-dM-8M-- escaped"
            self.stdout = io.BytesIO(b"" if self.code else
                f"101 1 {START} 10 0:01.00 {comm}\n".encode("utf-8"))
        def __enter__(self): return self
        def __exit__(self, *args): pass
        def wait(self, timeout): return self.code
    monkeypatch.setattr(probe.subprocess, "Popen",
                        lambda args, **kwargs: Child(args, kwargs["env"]))
    monkeypatch.setattr(probe, "read_bounded", lambda child: child.stdout.read())
    clock = Clock()
    output = tmp_path / "unicode.jsonl"
    reason = probe.collect(101, expected, output, 1, 1,
                           clock=clock, sleep=clock.sleep)
    assert reason == "completed"
    records = [json.loads(line) for line in output.read_text().splitlines()]
    assert records[-1]["samples"] == 2
    assert records[-1]["reason"] == "completed"
    assert expected not in output.read_text()


@pytest.mark.skipif(sys.platform != "darwin", reason="macOS metadata format")
def test_finite_self_metadata_integration(monkeypatch):
    """Read only this interpreter's metadata, never launch a copied app/binary."""
    real_popen = probe.subprocess.Popen
    environments = []
    def checked_popen(args, **kwargs):
        environments.append(kwargs["env"])
        return real_popen(args, **kwargs)
    monkeypatch.setattr(probe.subprocess, "Popen", checked_popen)
    metadata = probe.MacSource().process(os.getpid())
    assert metadata.pid == os.getpid()
    assert metadata.rss_kib > 0
    assert metadata.cpu_seconds >= 0
    assert bool(metadata.comm)
    assert environments == [{"LC_ALL":"en_US.UTF-8", "LANG":"en_US.UTF-8"}]
    date = metadata.start.split()
    assert date[0] in {"Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"}
    assert date[1] in {"Jan", "Feb", "Mar", "Apr", "May", "Jun",
                       "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
