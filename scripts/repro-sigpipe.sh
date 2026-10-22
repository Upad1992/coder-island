#!/usr/bin/env bash
#
# Stress the hook socket with session-ca requests whose peer hangs up
# immediately, and report whether Coder Island survives.
#
# Why this exists: launchd recorded three exits of Coder Island as
#   exited due to SIGPIPE | sent by Coder Island[pid]
# each 16-31ms after a session-ca from the CodeArts plugin. Waiting for that
# to happen naturally costs ~5 minutes per attempt; this drives the same
# request path once per --pause milliseconds.
#
# What it already proved (2026-10-22): 17 replies returned EPIPE (errno 32)
# while the process stayed alive, so the reply write on this path cannot be
# the source of the historical SIGPIPE — SO_NOSIGPIPE does its job.
#
# It deliberately kills the running app if the bug is still there, so it
# refuses to do anything without --yes-kill.
#
# Liveness is decided by pgrep, not by connecting: this app accepts roughly
# 3 connections/s, so a fast blast overflows the listener backlog (16) and
# produced ECONNREFUSED / BROKEN PIPE that look exactly like a dead process.
# Single-round socket errors are counted, not treated as failure.
#
# Usage: scripts/repro-sigpipe.sh --yes-kill [--rounds N] [--pause MS]

set -euo pipefail

ROUNDS=100
PAUSE_MS=300
YES_KILL=0
SOCK="${HOME}/.coder-island/hook.sock"

while [ $# -gt 0 ]; do
  case "$1" in
    --rounds) ROUNDS="${2:-}"; shift 2 ;;
    --pause)  PAUSE_MS="${2:-}"; shift 2 ;;
    --yes-kill) YES_KILL=1; shift ;;
    -h|--help)
      sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *)
      echo "unknown argument: $1" >&2
      exit 2 ;;
  esac
done

if [ "$YES_KILL" -ne 1 ]; then
  cat <<EOF
This script will connect to ${SOCK} ${ROUNDS} times (${PAUSE_MS}ms apart),
send a session-ca and hang up immediately. If the SIGPIPE bug is still
present, Coder Island dies — by design, that is the result we are looking for.

Nothing was done. Re-run with:

  $0 --yes-kill --rounds ${ROUNDS}
EOF
  exit 0
fi

exec python3 - "$SOCK" "$ROUNDS" "$PAUSE_MS" <<'PY'
import json, os, socket, struct, subprocess, sys, time

sock_path, rounds, pause_ms = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
payload = json.dumps({"sessionId": "ses_sigpipe_repro", "cwd": "/private/tmp"}).encode()
header = ("session-ca %d\n" % os.getpid()).encode()


def app_alive():
    return subprocess.run(["pgrep", "-x", "Coder Island"],
                          stdout=subprocess.DEVNULL).returncode == 0


if not app_alive():
    print("Coder Island is not running — start it first.")
    sys.exit(3)

refused = broken = 0
for i in range(1, rounds + 1):
    conn = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    conn.settimeout(5)
    try:
        conn.connect(sock_path)
        conn.sendall(header + payload)
        if i % 2:
            # RST: the peer is gone outright.
            conn.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
    except ConnectionRefusedError:
        refused += 1
    except (BrokenPipeError, ConnectionResetError):
        broken += 1
    finally:
        # FIN (plain close) on the other half of the rounds, which is what
        # the CodeArts plugin actually does.
        conn.close()

    time.sleep(pause_ms / 1000.0)

    if i % 25 == 0:
        print("%d/%d (refused=%d broken=%d)" % (i, rounds, refused, broken), flush=True)

    if not app_alive():
        print("FAILED at round %d: Coder Island is gone." % i)
        print("See ~/Library/Logs/CoderIsland/lifecycle.log for sigpipe-caught.")
        sys.exit(1)

print("OK: Coder Island survived %d rounds (refused=%d broken=%d)"
      % (rounds, refused, broken))
PY
