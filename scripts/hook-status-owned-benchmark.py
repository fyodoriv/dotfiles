"""Compare a native shortcut with the existing guard on hosted macOS."""
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]


def main():
    if not (os.environ.get("GITHUB_ACTIONS") == "true"
            and os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
            and os.environ.get("RUNNER_OS") == "macOS"):
        raise SystemExit("hosted macOS required")
    guard = ROOT / "agent-hooks/block-dangerous-git.sh"
    if os.environ.get("HOOK_STATUS_INSTALLED") != "1":
        raise SystemExit("scratch entry point required")
    original = guard.with_name("block-dangerous-git-legacy.sh").read_bytes()
    modified = guard.read_bytes()
    command = ["/bin/bash", str(guard)]

    def is_base(label):
        # One test for every base sample: "base" in the parity and timing
        # loops, "base_first" and "base_second" in the memory loop (#1029).
        return label.startswith("base")

    def invoke(label, payload, env, *, memory=False):
        guard.write_bytes(original if is_base(label) else modified)
        argv = ["/usr/bin/time", "-l", *command] if memory else command
        return subprocess.run(argv, input=payload, env=env_for(label, env), capture_output=True, check=False)

    def env_for(label, env):
        # The base is the shell guard. The default-branch copy also dispatches
        # to the installed shortcut since #680, so switch that off for it, as
        # the shortcut's own fallback does (issue #1020).
        return {**env, "DOTFILES_NATIVE_GUARD_BYPASS": "1"} if is_base(label) else env
    inputs = [b'{"tool_input":{"command":"git status"},"cwd":"/tmp"}',
              b'{"tool_input":{"command":"git status --short"}}',
              b'{"tool_input":{"command":"git status; echo safe"}}',
              b'{"tool_input":{"command":"git status","command":"echo safe"}}',
              b'{"tool_input":{"comm\\u0061nd":"git status"}}', b'{}', b'not-json',
              b'{"tool_input":{"command":"git status -s -b"}}',
              b'{"tool_input":{"command":"git status --porcelain=v1"}}']
    with tempfile.TemporaryDirectory(prefix="hook-status-fixture-") as home:
        env = os.environ.copy()
        env["HOME"] = home
        for index, payload in enumerate(inputs):
            expected = invoke("base", payload, env)
            actual = invoke("candidate", payload, env)
            if (expected.returncode, expected.stdout, expected.stderr) != (actual.returncode, actual.stdout, actual.stderr):
                if index in (0, 5):
                    def safe_error(result):
                        return result.stderr.decode("utf-8", "replace").replace(str(ROOT), "<checkout>").replace(home, "<home>")[:300]
                    print(f"fixed-input result: expected={expected.returncode} actual={actual.returncode} expected_stderr={safe_error(expected)!r} actual_stderr={safe_error(actual)!r}")
                raise SystemExit(f"guard parity mismatch case {index}: status_equal={expected.returncode == actual.returncode} stdout_equal={expected.stdout == actual.stdout} stderr_equal={expected.stderr == actual.stderr}")
        times = {}
        for index in (0, 1, 7, 8):
            times[index] = {"base": [], "candidate": []}
            for pair in range(15):
                for label in (("base", "candidate") if pair % 2 == 0 else ("candidate", "base")):
                    guard.write_bytes(original if is_base(label) else modified)
                    start = time.monotonic_ns()
                    result = subprocess.run(command, input=inputs[index], env=env_for(label, env), capture_output=True, check=False)
                    times[index][label].append((time.monotonic_ns() - start) / 1_000_000)
                    if result.returncode != 0 or result.stdout or result.stderr:
                        raise SystemExit("timing sample failed")
        memory = {"base_first": [], "base_second": [], "candidate": []}
        for label in memory:
            for _ in range(15):
                result = invoke(label, inputs[0], env, memory=True)
                sample = re.search(rb"^\s*(\d+)\s+maximum resident set size\s*$", result.stderr, re.MULTILINE)
                if result.returncode != 0 or result.stdout or sample is None:
                    raise SystemExit("memory sample failed")
                memory[label].append(int(sample.group(1)))
        time_ratios = {index: statistics.median(samples["candidate"]) / statistics.median(samples["base"])
                       for index, samples in times.items()}
        first, second = (statistics.median(memory[k]) for k in ("base_first", "base_second"))
        baseline_ratio = second / first
        memory_ratio = statistics.median(memory["candidate"]) / min(first, second)
        guard.write_bytes(modified)
        print(json.dumps({"time_ms": times, "time_ratios": time_ratios, "memory": memory,
                          "baseline_memory_ratio": baseline_ratio, "candidate_memory_ratio": memory_ratio}))
        if (time_ratios[0] > 0.50 or any(time_ratios[i] > 0.80 for i in (1, 7, 8))
                or not 0.95 <= baseline_ratio <= 1.05 or memory_ratio > 1.10):
            raise SystemExit("fixture threshold missed")


if __name__ == "__main__":
    main()
