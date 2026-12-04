#!/usr/bin/env python3
"""Read-only macOS resource evidence, never a recording controller.

Run only after the user independently starts the desired recording. This tool
cannot verify recording state; idle observations are NOT recording evidence.
No audio, credentials, command arguments, or full-machine process list is read.
Only metadata for the requested PID and its direct children is inspected.

JSONL is exclusively created (0600, no final-component symlink), never replaced.
Every record is flushed; no sample history is retained. At most 32 direct child
PIDs and 64 KiB command output are accepted. Each metadata command has a 2s
limit; a slow snapshot may overrun the requested duration by its bounded work.
CPU deltas omit CPU before the first observation and after the last observation.
Child deltas cover only consecutive observations of the same identity. RSS is
sampled, not an allocation high-water mark; short-lived children can be missed.
No child observation means null, never a claimed zero. Decoder presence alone
(B01ASirenDecoder or legacy ffmpeg) also does not prove recording. PID/start-time/comm checks reduce PID-reuse risk;
ps lstart has only one-second resolution and snapshots are not atomic.

Example (placeholders; do not run without selecting the intended process):
  python3 resource_probe.py --pid PID --expected-executable \
    /Applications/Example.app/Contents/MacOS/B01AKeeper \
    --output NEW_FILE --seconds 600 --interval 5
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import math
import os
from pathlib import PurePosixPath
import re
import select
import subprocess
import sys
import time
from typing import Optional

MAX_CHILDREN = 32
MAX_OUTPUT = 65536
COMMAND_TIMEOUT = 2.0
FFMPEG = frozenset(("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"))


def is_decoder(comm: str) -> bool:
    """Recognize decoder metadata only; callers must also enforce direct parent PID."""
    return comm in FFMPEG or PurePosixPath(comm).name == "B01ASirenDecoder"


class ProbeError(Exception):
    """Only static, non-sensitive reason codes may cross the CLI boundary."""


@dataclass(frozen=True)
class Process:
    pid: int
    ppid: int
    start: str
    rss_kib: int
    cpu_seconds: float
    comm: str

    @property
    def identity(self):
        return self.pid, self.start, self.comm


def validate(pid: int, expected: str, seconds: float, interval: float) -> None:
    path = PurePosixPath(expected)
    parts = path.parts
    if (pid <= 0 or not math.isfinite(seconds) or not 0 < seconds <= 3600
            or not math.isfinite(interval) or interval < 1
            or not path.is_absolute() or str(path) != expected
            or ".." in parts or len(parts) < 5
            or parts[-1] != "B01AKeeper" or parts[-2] != "MacOS"
            or parts[-3] != "Contents" or not parts[-4].endswith(".app")
            or any(ord(c) < 32 for c in expected)):
        raise ProbeError("invalid_arguments")


def parse_cpu(value: str) -> float:
    match = re.fullmatch(r"(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+(?:\.\d+)?)", value)
    if not match:
        raise ProbeError("metadata_error")
    days, hours, minutes, seconds = match.groups()
    if float(seconds) >= 60 or (hours is not None and int(minutes) >= 60):
        raise ProbeError("metadata_error")
    result = (int(days or 0) * 86400 + int(hours or 0) * 3600
              + int(minutes) * 60 + float(seconds))
    if not math.isfinite(result):
        raise ProbeError("metadata_error")
    return result


def parse_process(text: str, pid: int) -> Optional[Process]:
    if not text.strip():
        return None
    # lstart is five whitespace-separated tokens; comm is the untouched remainder.
    fields = text.strip().split(None, 9)
    try:
        if len(fields) != 10 or "\n" in fields[-1]:
            raise ValueError
        found_pid, ppid = int(fields[0]), int(fields[1])
        rss = int(fields[7])
        if found_pid != pid or ppid < 0 or rss < 0:
            raise ValueError
        start = " ".join(fields[2:7])
        # Normalize only whitespace in lstart, never in the executable path.
        start = re.sub(r" (\d) ", r"  \1 ", start, count=1)
        return Process(found_pid, ppid, start, rss, parse_cpu(fields[8]), fields[9])
    except (ValueError, OverflowError):
        raise ProbeError("metadata_error") from None


def read_bounded(child) -> bytes:
    """Read a bounded pipe with a monotonic timeout, including a hung producer."""
    deadline = time.monotonic() + COMMAND_TIMEOUT
    data = bytearray()
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not select.select([child.stdout], [], [], remaining)[0]:
            raise ProbeError("metadata_timeout")
        block = os.read(child.stdout.fileno(), min(4096, MAX_OUTPUT + 1 - len(data)))
        if not block:
            return bytes(data)
        data.extend(block)
        if len(data) > MAX_OUTPUT:
            raise ProbeError("metadata_limit")


def command(args: list[str]) -> tuple[int, str]:
    """Fixed executable callers only; never inherit credentials or a shell."""
    try:
        with subprocess.Popen(args, shell=False, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              # C escapes non-ASCII comm on macOS; this fixed
                              # locale keeps paths UTF-8 and lstart dates English.
                              env={"LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8"}) as child:
            try:
                output = read_bounded(child)
                code = child.wait(timeout=COMMAND_TIMEOUT)
            except (ProbeError, OSError, subprocess.TimeoutExpired):
                # Only terminate this ps/pgrep helper, never the observed process.
                child.kill()
                child.wait(timeout=COMMAND_TIMEOUT)
                raise
        return code, output.decode("utf-8", errors="strict")
    except ProbeError:
        raise
    except (OSError, UnicodeError, subprocess.SubprocessError):
        raise ProbeError("metadata_error") from None


class MacSource:
    def __init__(self, expected: Optional[str] = None):
        self.expected = expected
        self.identity = None

    def process(self, pid: int) -> Optional[Process]:
        code, text = command(["/bin/ps", "-ww", "-p", str(pid), "-o",
                              "pid=,ppid=,lstart=,rss=,time=,comm="])
        if code == 1 and not text.strip():
            return None
        if code != 0:
            raise ProbeError("metadata_error")
        return parse_process(text, pid)

    def snapshot(self, pid: int) -> tuple[Optional[Process], list[Process]]:
        own = self.process(pid)
        if own is None:
            return None, []
        # Validate before child discovery, including a PID reused between samples.
        if ((self.expected is not None and own.comm != self.expected)
                or (self.identity is not None and own.identity != self.identity)):
            raise ProbeError("identity_changed")
        self.identity = own.identity
        code, text = command(["/usr/bin/pgrep", "-P", str(pid)])
        if code == 1 and not text.strip():
            return own, []
        tokens = text.split()
        if code != 0 or any(not x.isdecimal() or int(x) <= 0 for x in tokens):
            raise ProbeError("metadata_error")
        if len(tokens) > MAX_CHILDREN:
            raise ProbeError("child_limit")
        children = []
        for child_pid in sorted(set(map(int, tokens))):
            child = self.process(child_pid)
            if child and child.ppid == pid and is_decoder(child.comm):
                children.append(child)
        # Narrow the parent exit/reuse race while enumerating children.
        checked = self.process(pid)
        if checked is None:
            raise ProbeError("process_gone")
        if checked.identity != own.identity:
            raise ProbeError("identity_changed")
        return own, children


def open_output(path):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        os.fchmod(fd, 0o600)
        return os.fdopen(fd, "w", encoding="utf-8")
    except BaseException:
        os.close(fd)
        raise


def emit(handle, record: dict) -> None:
    handle.write(json.dumps(record, separators=(",", ":"), allow_nan=False) + "\n")
    handle.flush()


def collect(pid: int, expected: str, output, seconds: float, interval: float = 5,
            *, source=None, clock=time.monotonic, sleep=time.sleep) -> str:
    validate(pid, expected, seconds, interval)
    source = source if source is not None else MacSource(expected)
    try:
        handle = open_output(output)
    except OSError:
        return "output_io_error"
    reason = "completed"
    identity = None
    first_cpu = last_cpu = peak_own = peak_child = peak_combined = None
    previous = {}
    child_observed = False
    child_delta = None
    count = 0
    start = clock()
    deadline = start + seconds
    try:
        emit(handle, {"type": "metadata", "schemaVersion": 1,
                      "recordingVerified": False, "scope": "app_and_direct_decoder_only",
                      "childCPUAccounting": "observed_contiguous_deltas_only",
                      "intervalSeconds": interval, "requestedSeconds": seconds})
        # Bounded count as well as bounded monotonic duration; no catch-up bursts.
        for _ in range(min(3601, math.floor(seconds / interval) + 1)):
            if clock() > deadline:
                break
            own, children = source.snapshot(pid)
            if own is None:
                raise ProbeError("process_gone")
            if own.pid != pid or own.comm != expected or (identity and own.identity != identity):
                raise ProbeError("identity_changed")
            identity = own.identity
            if last_cpu is not None and own.cpu_seconds < last_cpu:
                raise ProbeError("cpu_counter_regressed")
            current = {child.pid: child for child in children}
            if len(current) > MAX_CHILDREN:
                raise ProbeError("child_limit")
            for child_pid, old in previous.items():
                if child_pid not in current:
                    raise ProbeError("child_process_gone")
                new = current[child_pid]
                if new.identity != old.identity or new.ppid != pid:
                    raise ProbeError("child_identity_changed")
                if new.cpu_seconds < old.cpu_seconds:
                    raise ProbeError("cpu_counter_regressed")
            if any(c.ppid != pid or not is_decoder(c.comm) for c in children):
                raise ProbeError("child_identity_changed")
            delta = sum(current[p].cpu_seconds - old.cpu_seconds for p, old in previous.items())
            if previous:
                child_delta = (child_delta or 0) + delta
            own_rss = own.rss_kib
            child_rss = sum(c.rss_kib for c in children) if children else None
            cpu = sum(c.cpu_seconds for c in children) if children else None
            elapsed = clock() - start
            emit(handle, {"type": "sample", "relativeSeconds": round(elapsed, 6),
                          "ownRSSKiB": own_rss, "childRSSKiB": child_rss,
                          "combinedRSSKiB": own_rss + child_rss if child_rss is not None else None,
                          "ownCPUSeconds": own.cpu_seconds, "childCPUSeconds": cpu,
                          "childCount": len(children) if children else None})
            first_cpu = own.cpu_seconds if first_cpu is None else first_cpu
            last_cpu = own.cpu_seconds
            peak_own = max(peak_own or 0, own_rss)
            if child_rss is not None:
                child_observed = True
                peak_child = max(peak_child or 0, child_rss)
                peak_combined = max(peak_combined or 0, own_rss + child_rss)
            previous = current
            count += 1
            remaining = deadline - clock()
            if remaining <= 0:
                break
            sleep(min(interval, remaining))
    except ProbeError as error:
        reason = str(error)
    except KeyboardInterrupt:
        reason = "interrupted"
    except OSError:
        reason = "output_io_error"
    try:
        if reason != "output_io_error":
            emit(handle, {"type": "summary", "reason": reason, "samples": count,
                          "relativeSeconds": round(clock() - start, 6),
                          "ownCPUDeltaSeconds": last_cpu - first_cpu if count else None,
                          "childCPUDeltaSeconds": child_delta,
                          "peakOwnRSSKiB": peak_own, "peakChildRSSKiB": peak_child,
                          "peakCombinedRSSKiB": peak_combined, "childObserved": child_observed,
                          "recordingVerified": False,
                          "childCPUAccounting": "observed_contiguous_deltas_only"})
    except OSError:
        reason = "output_io_error"
    finally:
        try:
            handle.close()
        except OSError:
            reason = "output_io_error"
    return reason


class StaticParser(argparse.ArgumentParser):
    def error(self, message):
        # argparse normally echoes untrusted values and output paths.
        raise ProbeError("invalid_arguments")


def arguments(argv=None):
    parser = StaticParser(description="Read-only metadata; recording state is never verified.")
    parser.add_argument("--pid", type=int, required=True)
    parser.add_argument("--expected-executable", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--seconds", type=float, required=True)
    parser.add_argument("--interval", type=float, default=5)
    return parser.parse_args(argv)


def main(argv=None) -> int:
    try:
        args = arguments(argv)
        validate(args.pid, args.expected_executable, args.seconds, args.interval)
        if sys.platform != "darwin":
            raise ProbeError("unsupported_platform")
        reason = collect(args.pid, args.expected_executable, args.output, args.seconds, args.interval)
    except ProbeError as error:
        reason = str(error)
    if reason != "completed":
        print(reason, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
