# /// script
# requires-python = ">=3.11"
# ///
"""Bench the hook socket against the timing shape that used to lose CodeArts asks.

Each iteration: connect, wait a random gap, write, then wait for the reply.
The gap is the whole point — CodeArts' plugin runs inside Bun, which fires the
`connect` callback a tick *after* the kernel has already handed the app the
fd. A bash helper has usually finished writing before the app is scheduled, so
only the plugin ever lost this race.

Run it against the build you want to measure, then read the app-side delta it
prints. A pre-2026-11-20 build (non-blocking recv treating EAGAIN as EOF)
reports ~all writes as errno 32 (EPIPE) with `conn-drop` ~= iterations; the
fixed build reports every iteration acked and zero drops.

  uv run scripts/hook-transport-bench.py 200
"""
import collections
import json
import os
import random
import socket
import sys
import time

HOOK_SOCK = os.path.expanduser("~/.coder-island/hook.sock")
LIFECYCLE_LOG = os.path.expanduser("~/Library/Logs/CoderIsland/lifecycle.log")


def count_lines(path: str) -> int:
    try:
        with open(path, "rb") as fh:
            return sum(1 for _ in fh)
    except OSError:
        return 0


def tail_matches(path: str, since_line: int, needle: str) -> int:
    try:
        with open(path, "r", errors="replace") as fh:
            return sum(
                1
                for i, line in enumerate(fh, start=1)
                if i > since_line and needle in line
            )
    except OSError:
        return 0


def main() -> int:
    iterations = int(sys.argv[1]) if len(sys.argv) > 1 else 200
    max_gap_ms = 80.0
    for i, arg in enumerate(sys.argv):
        if arg == "--max-gap-ms" and i + 1 < len(sys.argv):
            max_gap_ms = float(sys.argv[i + 1])

    # `session-ca` is chosen on purpose: it drives the same read loop as
    # `permission-ca` but draws no card, so a 200-iteration bench does not put
    # 200 dialogs on the user's screen.
    body = json.dumps({"session_id": "ses_transport_bench", "cwd": "/tmp"})
    before = count_lines(LIFECYCLE_LOG)
    tally: collections.Counter = collections.Counter()
    gaps: list[float] = []

    for _ in range(iterations):
        gap = random.uniform(0.0, max_gap_ms / 1000)
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            s.connect(HOOK_SOCK)
        except OSError as e:
            tally[f"connect:{errno_name(e)}"] += 1
            s.close()
            continue
        time.sleep(gap)
        try:
            s.sendall(f"session-ca {os.getpid()}\n{body}".encode())
            s.shutdown(socket.SHUT_WR)
        except OSError as e:
            tally[f"write:{errno_name(e)}"] += 1
            s.close()
            continue
        s.settimeout(3)
        try:
            data = s.recv(4096)
        except socket.timeout:
            tally["no-reply"] += 1
            s.close()
            continue
        except OSError as e:
            tally[f"read:{errno_name(e)}"] += 1
            s.close()
            continue
        if data:
            tally["acked"] += 1
            gaps.append(gap)
        else:
            tally["eof-no-reply"] += 1
        s.close()

    print(f"iterations={iterations} max_gap_ms={max_gap_ms} {dict(tally)}")
    if gaps:
        gaps.sort()
        print(
            f"acked gaps: min={gaps[0]*1000:.1f}ms "
            f"median={gaps[len(gaps)//2]*1000:.1f}ms max={gaps[-1]*1000:.1f}ms"
        )
    print(
        "app side: "
        f"conn-accept={tail_matches(LIFECYCLE_LOG, before, 'conn-accept')} "
        f"conn-handled-session-ca={tail_matches(LIFECYCLE_LOG, before, 'conn-handled action=session-ca')} "
        f"conn-drop={tail_matches(LIFECYCLE_LOG, before, 'conn-drop')}"
    )
    return 0 if tally["acked"] == iterations else 1


def errno_name(e: OSError) -> str:
    import errno as _errno

    return _errno.errorcode.get(e.errno, str(e.errno))


sys.exit(main())
