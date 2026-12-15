"""Safety checks for the fixture benchmark without starting a process."""

from contextlib import redirect_stdout
import importlib.util
from io import BytesIO, StringIO
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/app-priority-synthetic-benchmark.py"
SHELL_BASELINE = "e438e7c45825ee9d70ce7609a19f374478d11966"
SPEC = importlib.util.spec_from_file_location("app_priority_benchmark", SCRIPT)
benchmark = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(benchmark)

OWNED_SPEC = importlib.util.spec_from_file_location(
    "app_priority_owned_benchmark", SCRIPT.with_name("app-priority-owned-benchmark.py")
)
owned_benchmark = importlib.util.module_from_spec(OWNED_SPEC)
OWNED_SPEC.loader.exec_module(owned_benchmark)


class OwnedBenchmarkTests(unittest.TestCase):
    def test_timing_report_counts_the_checked_actions(self):
        trace = (
            b"taskpolicy -B -t 0 -l 0 -p 101\n"
            b"taskpolicy -b -p 102\nrenice 10 -p 102\n"
            b"taskpolicy -b -p 103\nrenice 10 -p 103\n"
            b"taskpolicy -b -p 104\nrenice 10 -p 104\n"
            b"renice 10 -p 105\n"
        )
        children = [
            SimpleNamespace(pid=pid, stdin=BytesIO(), stdout=BytesIO(b"R"), wait=lambda timeout: 0)
            for pid in range(101, 106)
        ]
        elapsed_ns = 0

        def launcher(command, *, env, **_):
            nonlocal elapsed_ns
            launcher_path = Path(command[-1])
            self.assertEqual(launcher_path.name, "app-priority")
            tree = launcher_path.parents[1].name
            self.assertIn(tree, {"base", "candidate"})
            elapsed_ns += 2_000_000 if tree == "candidate" else 10_000_000
            Path(env["ACTION_LOG"]).write_bytes(trace)
            return SimpleNamespace(returncode=0, stdout=b"", stderr=b"")

        args = ["owned-benchmark", "--base", "base", "--candidate", "candidate", "--child", "probe"]
        runner = {"GITHUB_ACTIONS": "true", "RUNNER_ENVIRONMENT": "github-hosted", "RUNNER_OS": "macOS"}
        output = StringIO()
        with (patch.object(sys, "argv", args), patch.dict(os.environ, runner, clear=True),
              patch.object(owned_benchmark.subprocess, "Popen", side_effect=children),
              patch.object(owned_benchmark.subprocess, "run", side_effect=launcher) as launch,
              patch.object(owned_benchmark.time, "perf_counter_ns", side_effect=lambda: elapsed_ns),
              redirect_stdout(output)):
            owned_benchmark.main()
        result = json.loads(output.getvalue())
        self.assertEqual(result["pairs"], 30)
        self.assertEqual(launch.call_count, 60)
        self.assertEqual(result["actions_per_pair"], len(trace.splitlines()))


class BenchmarkTests(unittest.TestCase):
    def test_workflow_cancels_superseded_branch_runs(self):
        workflow = SCRIPT.parents[1] / ".github/workflows/app-priority-linux.yml"
        data = subprocess.check_output([
            "ruby", "-rjson", "-ryaml", "-e",
            "puts JSON.dump(YAML.safe_load(File.read(ARGV.fetch(0)), aliases: true))", str(workflow)
        ], text=True)
        concurrency = json.loads(data).get("concurrency")
        self.assertEqual(concurrency, {
            "group": "${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}",
            "cancel-in-progress": "${{ github.event_name == 'pull_request' }}",
        })

    def test_only_hosted_macos_is_admitted(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertFalse(benchmark.hosted())
        with patch.dict(os.environ, {"GITHUB_ACTIONS": "true", "RUNNER_OS": "macOS",
                                    "RUNNER_ENVIRONMENT": "github-hosted"}, clear=True):
            self.assertTrue(benchmark.hosted())

    def test_linux_comparison_requires_explicit_hosted_preflight(self):
        environment = {"GITHUB_ACTIONS": "true", "RUNNER_OS": "Linux",
                       "RUNNER_ENVIRONMENT": "github-hosted"}
        with patch.dict(os.environ, environment, clear=True):
            self.assertFalse(benchmark.hosted())
        environment["APP_PRIORITY_LINUX_PREFLIGHT"] = "1"
        with patch.dict(os.environ, environment, clear=True):
            self.assertTrue(benchmark.hosted())
        environment["RUNNER_ENVIRONMENT"] = "self-hosted"
        with patch.dict(os.environ, environment, clear=True):
            self.assertFalse(benchmark.hosted())

    def test_action_and_output_changes_refuse(self):
        base = (benchmark.EXPECTED_ACTIONS, b"", b"")
        benchmark.compare(base, base)
        for candidate in [(b"", b"", b""), (b"renice 10\n", b"", b""),
                          (base[0], b"different", b""), (base[0], b"", b"error")]:
            with self.assertRaises(RuntimeError):
                benchmark.compare(base, candidate)

    def test_sample_uses_only_mock_action_commands_and_isolated_home(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            home, config, mockbin = benchmark.prepare(root)
            class Result:
                returncode = 0
                stdout = b""
                stderr = b""
            def fake_run(command, *, env, **kwargs):
                self.assertEqual(command[0], "/bin/bash")
                self.assertEqual(env["HOME"], str(home))
                self.assertEqual(env["XDG_CONFIG_HOME"], str(config))
                self.assertEqual(env["PATH"], str(mockbin) + ":/usr/bin:/bin")
                self.assertEqual(env["DOTFILES_STATS_LOG"], "0")
                self.assertNotIn("BASH_ENV", env)
                for name in ("pgrep", "ps", "taskpolicy", "renice"):
                    self.assertTrue((mockbin / name).is_file())
                Path(env["ACTION_LOG"]).write_bytes(b"taskpolicy -b -p 101\n")
                return Result()
            with patch.object(benchmark.subprocess, "run", side_effect=fake_run):
                _, actions, _, _ = benchmark.sample(root, root, home, config, mockbin)
            self.assertEqual(actions, b"taskpolicy -b -p 101\n")


def hosted_fixture():
    return (os.environ.get("GITHUB_ACTIONS") == "true"
            and os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
            and os.environ.get("RUNNER_OS") in {"Linux", "macOS"})


def reviewed_shell(tree):
    for relative in ("bin/app-priority", "lib/stats.sh", "lib/colors.sh"):
        target = tree / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(subprocess.check_output(
            ["git", "show", f"{SHELL_BASELINE}:{relative}"], cwd=SCRIPT.parents[1]
        ))
    return tree


@unittest.skipUnless(hosted_fixture() and os.environ.get("APP_PRIORITY_RUST_FIXTURE_BINARY"),
                     "compiled Rust fixture runs only on hosted runners")
class RustFixtureTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="app-priority-rust-")
        self.root = Path(self.temporary.name)
        self.home, self.config, self.mockbin = benchmark.prepare(self.root)
        self.baseline = reviewed_shell(self.root / "baseline")
        self.candidate = self.root / "candidate"
        (self.candidate / "bin").mkdir(parents=True)
        shutil.copyfile(os.environ["APP_PRIORITY_RUST_FIXTURE_BINARY"],
                        self.candidate / "bin/app-priority-rust-fixture")
        (self.candidate / "bin/app-priority-rust-fixture").chmod(0o755)
        (self.candidate / "bin/app-priority").write_text(
            '#!/bin/bash\nexec "${0%/*}/app-priority-rust-fixture"\n')

    def tearDown(self):
        self.temporary.cleanup()

    def test_default_fixture_keeps_ordered_actions(self):
        base = benchmark.sample(self.baseline, self.root, self.home, self.config, self.mockbin)[1:]
        candidate = benchmark.sample(self.candidate, self.root, self.home,
                                     self.config, self.mockbin)[1:]
        benchmark.compare(base, candidate)

    def test_modified_priority_mock_is_refused_before_actions(self):
        (self.mockbin / "renice").write_text("#!/bin/bash\nexit 0\n")
        with self.assertRaisesRegex(RuntimeError, "fixture command failed"):
            benchmark.sample(self.candidate, self.root, self.home, self.config, self.mockbin)
        self.assertEqual((self.root / "actions").read_bytes(), b"")

    def test_custom_configuration_matches_shell_actions(self):
        config = self.config / "dotfiles/priority-apps.txt"
        config.parent.mkdir()
        config.write_text("  Slack # foreground\nnode.*runner\n  # ignored\n\n")
        base = benchmark.sample(self.baseline, self.root, self.home,
                                self.config, self.mockbin)[1:]
        candidate = benchmark.sample(self.candidate, self.root, self.home,
                                     self.config, self.mockbin)[1:]
        self.assertEqual(base, candidate)
        self.assertEqual(base[0], b"taskpolicy -B -t 0 -l 0 -p 301\n"
                                  b"taskpolicy -B -t 0 -l 0 -p 501\n")

    def test_empty_custom_configuration_matches_shell(self):
        config = self.config / "dotfiles/priority-apps.txt"
        config.parent.mkdir()
        config.write_text("")
        base = benchmark.sample(self.baseline, self.root, self.home,
                                self.config, self.mockbin)[1:]
        candidate = benchmark.sample(self.candidate, self.root, self.home,
                                     self.config, self.mockbin)[1:]
        self.assertEqual(base, candidate)
        self.assertEqual(base[0], b"")


@unittest.skipUnless(hosted_fixture(), "physical fixture runs only on hosted runners")
class CandidateFixtureTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="app-priority-candidate-")
        self.root = Path(self.temporary.name)
        self.home, self.config, self.mockbin = benchmark.prepare(self.root)
        self.repo = SCRIPT.parents[1]
        self.baseline = reviewed_shell(self.root / "baseline")
        self.candidate = self.root / "candidate"
        (self.candidate / "bin").mkdir(parents=True)
        (self.candidate / "lib").mkdir()
        shutil.copyfile(self.repo / "scripts/app-priority-candidate.sh",
                        self.candidate / "bin/app-priority")
        for name in ("stats.sh", "colors.sh"):
            shutil.copyfile(self.repo / "lib" / name, self.candidate / "lib" / name)

    def tearDown(self):
        self.temporary.cleanup()

    def observe(self, tree):
        return benchmark.sample(tree, self.root, self.home, self.config, self.mockbin)[1:]

    def test_default_fixture_keeps_all_actions_and_output(self):
        benchmark.compare(self.observe(self.baseline), self.observe(self.candidate))

    def test_malformed_grouped_output_falls_back_to_individual_queries(self):
        pgrep = self.mockbin / "pgrep"
        source = pgrep.read_text()
        source = source.replace('printf "101 claude\\\\n201 codex\\\\n301 Slack\\\\n401 bats\\\\n"',
                                'printf "invalid\\n"')
        self.assertNotEqual(source, pgrep.read_text())
        pgrep.write_text(source)
        benchmark.compare(self.observe(self.baseline), self.observe(self.candidate))

    def test_duplicate_grouped_pid_falls_back_to_individual_queries(self):
        pgrep = self.mockbin / "pgrep"
        source = pgrep.read_text()
        expected = 'printf "101 claude\\\\n201 codex\\\\n301 Slack\\\\n401 bats\\\\n"'
        replacement = 'printf "101 claude\\n101 claude\\n"'
        self.assertIn(expected, source)
        pgrep.write_text(source.replace(expected, replacement))
        benchmark.compare(self.observe(self.baseline), self.observe(self.candidate))

    def test_malformed_grouped_pattern_output_falls_back(self):
        pgrep = self.mockbin / "pgrep"
        source = pgrep.read_text()
        expected = 'printf "601 node_modules/vitest\\n"'
        self.assertIn(expected, source)
        pgrep.write_text(source.replace(expected, 'printf "invalid\\n"'))
        benchmark.compare(self.observe(self.baseline), self.observe(self.candidate))

    def test_explicit_config_uses_original_selection(self):
        folder = self.config / "dotfiles"
        folder.mkdir()
        (folder / "priority-apps.txt").write_text("Slack\n")
        self.assertEqual(self.observe(self.baseline), self.observe(self.candidate))
        self.assertEqual(self.observe(self.candidate)[0], b"taskpolicy -B -t 0 -l 0 -p 301\n")


if __name__ == "__main__":
    unittest.main()
