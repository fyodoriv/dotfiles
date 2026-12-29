"""Time hosted Bats files without inferring runtimes from buffered TAP."""

import csv
import os
from pathlib import Path
import subprocess
import sys
import time


root = Path(os.environ["RUNNER_TEMP"])
history = root / "bats-history.tsv"
current = root / "bats-times.tsv"


def times(path):
    if not path.exists():
        return {}
    rows = csv.reader(path.read_text().splitlines(), delimiter="\t")
    return {name: float(seconds) for seconds, name in rows}


def record(name, seconds):
    # Affected tests run in separate processes. Append each short row at once.
    with current.open("a") as output:
        print(f"{seconds:.3f}\t{os.path.relpath(name)}", file=output)


def run(args):
    first = next(i for i, arg in enumerate(args) if arg.endswith(".bats"))
    flags, files = args[:first], args[first:]
    # With one job Bats never calls GNU Parallel to create a job log.
    jobs = flags[flags.index("--jobs") + 1] if "--jobs" in flags else "1"
    if len(files) == 1 or jobs == "1":
        # Doctor runs alone. The affected runner also passes one file per call.
        result = 0
        for name in files:
            start = time.monotonic()
            status = subprocess.call(["bats", *flags, name])
            record(name, time.monotonic() - start)
            result = result or status
        return result

    # Run 52485745756: case count underestimated the longest file by far.
    # Only reorder the current selection, even when the timing list is stale.
    previous = times(history) or times(Path(__file__).with_name("bats-seed.tsv"))
    files.sort(key=lambda name: previous.get(name, 0), reverse=True)
    log = root / "bats-parallel.tsv"
    wrapper = Path(__file__).with_suffix(".sh")
    status = subprocess.call(
        ["bats", "--parallel-binary-name", str(wrapper), *flags, *files],
        env=dict(os.environ, BATS_JOBLOG=str(log)),
    )
    # GNU Parallel's Seq is the one-based input position, even on failure.
    if log.exists():
        seen = set()
        with log.open() as stream:
            for row in csv.DictReader(stream, delimiter="\t", quoting=csv.QUOTE_NONE):
                seq = int(row["Seq"])
                record(files[seq - 1], float(row["JobRuntime"]))
                seen.add(seq)
        if len(seen) == len(files):
            return status
    print("Incomplete Bats file timings", file=sys.stderr)
    return status or 1


def summary():
    measured = times(current)
    if not measured:
        return
    ranked = sorted(measured, key=lambda name: (-measured[name], name))
    print(f"### Slowest Bats files ({len(measured)} measured)\n")
    print("| Seconds | File |\n| ---: | --- |")
    for name in ranked[:20]:
        print(f"| {measured[name]:.3f} | `{name}` |")
    if os.environ.get("GITHUB_EVENT_NAME") != "pull_request":
        history.write_bytes(current.read_bytes())


if __name__ == "__main__":
    if sys.argv[1] == "summary":
        summary()
    else:
        sys.exit(run(sys.argv[1:]))
