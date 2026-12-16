"""Compare two PiTask CLI builds on independent, disposable workspaces."""

import argparse
import os
import sqlite3
import statistics
import subprocess
import tempfile
import time
from pathlib import Path


def benchmark(baseline, binary, root):
    data = root / "data"
    runtime = root / "runtime"
    env = dict(os.environ, PITASK_DATA_DIR=str(data), PITASK_APP_SUPPORT_DIR=str(runtime))

    def call(program, *args):
        start = time.perf_counter()
        subprocess.run([str(program), *args], env=env, cwd=root, check=True, stdout=subprocess.DEVNULL)
        return 1000 * (time.perf_counter() - start)

    def mtimes():
        return {p: p.stat().st_mtime_ns for p in (data / "snapshots").rglob("*.json")}

    # Seed both runs with the same baseline CLI. No database from the user is used.
    call(baseline, "init")
    call(baseline, "task", "create", "--id", "T-BENCH", "--title", "Benchmark")
    for i in range(30):
        call(baseline, "list", "create", "--task", "T-BENCH", "--key", f"list{i}",
             "--fields", '{"name":{"type":"text","required":false}}')
    db = sqlite3.connect(runtime / "pitask.sqlite")
    try:
        with db:
            ids = [row[0] for row in db.execute("SELECT id FROM lists ORDER BY id")]
            db.executemany("""
                INSERT INTO list_records(list_id, data_json, state, created_at, updated_at)
                VALUES (?, '{"name":"record"}', 'active', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')
            """, ((key,) for key in ids for _ in range(250)))
    finally:
        db.close()
    call(baseline, "init")
    print(binary)
    for args in [
        ("task", "brief", "T-BENCH"),
        ("list", "upsert", "--list-id", "1", "--record-id", "1", "--data", '{"name":"edited"}'),
        ("init",),
    ]:
        call(binary, *args)  # Warm up and apply any schema migration.
        before = mtimes()
        times = [call(binary, *args) for _ in range(7)]
        after = mtimes()
        changed = sum(before.get(p) != after.get(p) for p in before.keys() | after.keys())
        print(f"{' '.join(args[:2]):14} {statistics.median(times):8.2f} ms    {changed} changed snapshots")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path, help="Original pitask binary (v8 schema)")
    parser.add_argument("candidate", type=Path, help="New pitask binary")
    options = parser.parse_args()
    for build in [options.baseline, options.candidate]:
        with tempfile.TemporaryDirectory(prefix="pitask-benchmark-") as workspace:
            benchmark(options.baseline.resolve(strict=True), build.resolve(strict=True), Path(workspace))
