#!/usr/bin/env python3
"""Run a command with a hard timeout, live output, and a useful failure tail."""
from __future__ import annotations

import os
import signal
import subprocess
import sys
import threading
from pathlib import Path


def main() -> int:
    if len(sys.argv) < 4:
        print("Usage: ci-run-with-timeout.py <seconds> <log-path> <command> [args...]", file=sys.stderr)
        return 2
    timeout = int(sys.argv[1])
    log_path = Path(sys.argv[2])
    command = sys.argv[3:]
    log_path.parent.mkdir(parents=True, exist_ok=True)
    process = subprocess.Popen(
        command,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
        bufsize=1,
        start_new_session=True,
    )

    def copy_output() -> None:
        assert process.stdout is not None
        with log_path.open("w", encoding="utf-8", errors="replace") as log:
            for line in process.stdout:
                log.write(line)
                log.flush()
                sys.stdout.write(line)
                sys.stdout.flush()

    output_thread = threading.Thread(target=copy_output, daemon=True)
    output_thread.start()
    try:
        return_code = process.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        print(f"Command exceeded its {timeout}s timeout; terminating process group.", file=sys.stderr)
        try:
            os.killpg(process.pid, signal.SIGTERM)
            process.wait(timeout=8)
        except (ProcessLookupError, subprocess.TimeoutExpired):
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
        return_code = 124
    output_thread.join(timeout=10)
    if return_code:
        print(f"Command exited with status {return_code}; last 100 log lines follow:", file=sys.stderr)
        try:
            tail = log_path.read_text(encoding="utf-8", errors="replace").splitlines()[-100:]
        except OSError as error:
            print(f"Could not read command log: {error}", file=sys.stderr)
        else:
            for line in tail:
                print(line[:500], file=sys.stderr)
    return return_code


if __name__ == "__main__":
    raise SystemExit(main())
