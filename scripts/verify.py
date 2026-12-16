#!/usr/bin/env python3
"""Serial macOS checks. Pass SwiftPM build options after the script name."""
import argparse
import os
from pathlib import Path
import resource
import signal
import subprocess
import sys
import tempfile
import time


def check_children(root, registry):
    # CWD also covers children that outlive an interrupted runner. Registered
    # PIDs still work when a test has already deleted its working directory.
    pids = {int(p) for p in registry.read_text().splitlines() if p.isdecimal() and int(p) > 1}
    time.sleep(0.25)
    try:
        report = subprocess.run(["/usr/sbin/lsof", "-nP", "-d", "cwd", "-Fpn"],
                                capture_output=True, text=True, errors="replace", timeout=15)
        paths = report.stdout if report.returncode == 0 else ""
    except (OSError, subprocess.TimeoutExpired):
        paths = ""
    if not paths:
        print("Cannot verify test working directories", file=sys.stderr)
    roots = (str(root), "/tmp/" + root.name)
    prefixes = tuple(path + "/" for path in roots)
    pid = None
    for row in paths.splitlines():
        if row.startswith("p") and row[1:].isdecimal():
            pid = int(row[1:])
        elif pid and row.startswith("n") and (row[1:] in roots or row[1:].startswith(prefixes)):
            pids.add(pid)

    remaining = []
    for pid in sorted(pids):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            continue
        except PermissionError:
            pass
        remaining.append(pid)
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    print(f"Checked {len(pids)} test PIDs. Working directory scan {'ok' if paths else 'unavailable'}. "
          f"Child CPU time {usage.ru_utime + usage.ru_stime:.2f}s. Remaining PIDs {remaining}", flush=True)
    # Never signal a potentially reused PID or an unrelated user process.
    return bool(paths) and not remaining


def verify():
    os.chdir(Path(__file__).resolve().parents[1])
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--filter", help="Run only matching Swift tests")
    args, extra = parser.parse_known_args()
    options = ["--jobs", "2", *extra]
    tests = ["--filter", args.filter] if args.filter else []
    subprocess.run(["swift", "build", *options], check=True, timeout=900)
    with tempfile.TemporaryDirectory(prefix="pitask-verify.", dir="/tmp") as directory:
        root = Path(directory).resolve()
        registry = root / "children"
        registry.touch(mode=0o600)
        env = dict(os.environ, TMPDIR=str(root) + "/", PITASK_TEST_PID_FILE=str(registry))
        try:
            swift = subprocess.run(["swift", "test", "--no-parallel", *options, *tests], env=env, timeout=300)
            node = subprocess.run(["node", "--test", "Tests/Bridge/discovery.test.mjs"], env=env, timeout=60)
        finally:
            clean = check_children(root, registry)
        return 0 if clean and not swift.returncode and not node.returncode else 1


if __name__ == "__main__":
    def interrupt(*_):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, interrupt)
    signal.signal(signal.SIGHUP, interrupt)
    sys.exit(verify())
