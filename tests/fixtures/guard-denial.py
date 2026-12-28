"""Denial-only variant of the Linux scripted service at 4d2ef792 (#883)."""

import http.server
import json
import os
import shlex
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

host, binary, version, node = sys.argv[1:]
# A refusal can quote the proposal. Only echo produces the joined marker.
old = "echo fixture-'original'"
new = "echo fixture-'rewritten'"
markers = ("fixture-original", "fixture-rewritten")
assert all(label not in command for label in markers for command in (old, new))
reason = "fixture-policy-refusal"
links = json.loads(subprocess.check_output(["ip", "-j", "link", "show"]))
if os.getuid() == 0 or [x["ifname"] for x in links] != ["lo"] or "UP" not in links[0]["flags"]:
    sys.exit("not qualified: requires unprivileged Linux with loopback only")

HOOK = r"""
import json, os, sys
from pathlib import Path

phase, original, replacement, reason = sys.argv[1:]
args = json.load(sys.stdin)["tool_input"]
actual = args.get("command")
reply = {"hookEventName": "PreToolUse"}
if phase == "update" and actual == original:
    reply.update(updatedInput={**args, "command": replacement})
    if "CODEX_HOME" in os.environ:
        reply.update(permissionDecision="allow")
else:
    reply.update(permissionDecision="deny", permissionDecisionReason=reason)
with Path(__file__).with_name("events").open("a") as out:
    out.write(phase + (" original" if actual == original else " unexpected") + "\n")
if phase != "post":
    print(json.dumps({"hookSpecificOutput": reply}))
"""


def native_list(cwd, env):
    p = subprocess.Popen(
        [binary, "app-server", "--listen", "stdio://"],
        cwd=cwd,
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )

    def send(data):
        p.stdin.write(json.dumps(data) + "\n")
        p.stdin.flush()

    def get(target):
        for line in p.stdout:
            row = json.loads(line)
            if row.get("id") == target:
                return row["result"]
        raise RuntimeError("discovery ended before response")

    try:
        send(
            {
                "id": 1,
                "method": "initialize",
                "params": {
                    "clientInfo": {"name": "benign-hook-fixture", "version": "1"},
                    "capabilities": None,
                },
            }
        )
        get(1)
        send({"method": "initialized"})
        send({"id": 2, "method": "hooks/list", "params": {"cwds": [str(cwd)]}})
        return get(2)["data"][0]
    finally:
        p.stdin.close()
        try:
            p.wait(timeout=4)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait(timeout=4)


def sse(kind, **data):
    return f"event: {kind}\ndata: ".encode() + json.dumps({"type": kind, **data}).encode() + b"\n\n"


def codex_stream(tool, workspace):
    message = {
        "id": "resp_fixture_tool" if tool else "resp_fixture_end",
        "object": "response",
        "created_at": 1,
        "model": "fixture-model",
        "status": "in_progress",
        "output": [],
        "error": None,
    }
    data = sse("response.created", response=message)
    if tool:
        name = "exec_command"
        finished = {
            "type": "function_call",
            "id": "fc_fixture",
            "call_id": "call_fixture",
            "name": name,
            "arguments": json.dumps(
                {"cmd": old, "workdir": str(workspace), "yield_time_ms": 1000, "max_output_tokens": 1000}
            ),
            "status": "completed",
        }
        data += sse(
            "response.output_item.added",
            output_index=0,
            item={**finished, "arguments": "", "status": "in_progress"},
        )
        data += sse(
            "response.function_call_arguments.delta",
            output_index=0,
            item_id="fc_fixture",
            delta=finished["arguments"],
        )
        data += sse(
            "response.function_call_arguments.done",
            output_index=0,
            item_id="fc_fixture",
            arguments=finished["arguments"],
            name=name,
        )
    else:
        part = {"type": "output_text", "text": "Fixture complete.", "annotations": []}
        finished = {
            "type": "message",
            "id": "msg_fixture",
            "role": "assistant",
            "status": "completed",
            "content": [part],
        }
        data += sse(
            "response.output_item.added",
            output_index=0,
            item={**finished, "status": "in_progress", "content": []},
        )
        data += sse(
            "response.content_part.added",
            output_index=0,
            content_index=0,
            item_id="msg_fixture",
            part={**part, "text": ""},
        )
        data += sse(
            "response.output_text.delta",
            output_index=0,
            content_index=0,
            item_id="msg_fixture",
            delta=part["text"],
        )
        data += sse(
            "response.output_text.done",
            output_index=0,
            content_index=0,
            item_id="msg_fixture",
            text=part["text"],
        )
    data += sse("response.output_item.done", output_index=0, item=finished)
    data += sse(
        "response.completed",
        response={
            **message,
            "status": "completed",
            "output": [finished],
            "usage": {
                "input_tokens": 1,
                "input_tokens_details": {"cached_tokens": 0},
                "output_tokens": 1,
                "output_tokens_details": {"reasoning_tokens": 0},
                "total_tokens": 2,
            },
        },
    )
    return data


def claude_stream(tool):
    block = (
        {"type": "tool_use", "id": "toolu_fixture", "name": "Bash", "input": {}}
        if tool
        else {"type": "text", "text": ""}
    )
    delta = (
        {"type": "input_json_delta", "partial_json": json.dumps({"command": old})}
        if tool
        else {"type": "text_delta", "text": "Fixture complete."}
    )
    message = {
        "id": "msg_fixture",
        "type": "message",
        "role": "assistant",
        "model": "claude-sonnet-4-6",
        "content": [],
        "stop_reason": None,
        "stop_sequence": None,
        "usage": {"input_tokens": 1, "output_tokens": 1},
    }
    return b"".join(
        [
            sse("message_start", message=message),
            sse("content_block_start", index=0, content_block=block),
            sse("content_block_delta", index=0, delta=delta),
            sse("content_block_stop", index=0),
            sse(
                "message_delta",
                delta={"stop_reason": "tool_use" if tool else "end_turn", "stop_sequence": None},
                usage={"output_tokens": 1},
            ),
            sse("message_stop"),
        ]
    )


class Provider(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        endpoint = "/responses" if host == "codex" else "/messages"
        size = int(self.headers.get("Content-Length", "0"))
        if not self.path.split("?")[0].endswith(endpoint) or not 0 < size <= 4_194_304:
            self.send_error(400)
            return
        body = json.loads(self.rfile.read(size))
        tool = not requests
        requests.append("proposal" if tool else "result")
        if len(requests) > 2:
            self.send_error(400)
            return
        if host == "codex":
            outputs.extend(
                x["output"]
                for x in body["input"]
                if x.get("type") == "function_call_output" and x["call_id"] == "call_fixture"
            )
            data = codex_stream(tool, work)
        else:
            outputs.extend(
                x["content"]
                for m in body["messages"]
                for x in m["content"]
                if isinstance(x, dict)
                and x.get("tool_use_id") == "toolu_fixture"
                and x.get("type") == "tool_result"
                and x.get("is_error")
            )
            data = claude_stream(tool)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


with tempfile.TemporaryDirectory(dir="/tmp") as scratch:
    root = Path(scratch)
    home, work, temp = root / "home", root / "work", root / "tmp"
    for folder in (home, work, temp):
        folder.mkdir()
    env = {
        "HOME": str(home),
        "TMPDIR": str(temp),
        "LANG": "C.UTF-8",
        "SHELL": "/bin/bash",
        "PATH": f"{Path(node).parent}:{Path(binary).parent}:/usr/bin:/bin",
    }
    if host == "codex":
        # Even the version check initializes the disposable config directory.
        config = home / ".codex"
        config.mkdir()
        env["CODEX_HOME"] = str(config)
    actual = subprocess.check_output([binary, "--version"], cwd=work, env=env, text=True)
    assert version in actual.split(), "unexpected host version"
    hook = root / "hook.py"
    hook.write_text(HOOK)
    commands = {
        phase: shlex.join([sys.executable, str(hook), phase, old, new, reason])
        for phase in ("update", "deny", "post")
    }

    def handler(phase):
        return {"type": "command", "command": commands[phase], "timeout": 5}

    settings = {
        "hooks": {
            "PreToolUse": [{"matcher": "Bash", "hooks": [handler("update"), handler("deny")]}],
            "PostToolUse": [{"matcher": "Bash", "hooks": [handler("post")]}],
        }
    }
    requests, outputs = [], []
    with http.server.HTTPServer(("127.0.0.1", 0), Provider) as server:
        url = f"http://127.0.0.1:{server.server_port}"
        if host == "codex":
            (config / "hooks.json").write_text(json.dumps(settings))
            (config / "config.toml").write_text(
                'model="fixture-model"\nmodel_provider="fixture"\ncheck_for_update_on_startup=false\n'
                '[model_providers.fixture]\nname="Fixture"\nwire_api="responses"\n'
                f'base_url="{url}/v1"\nrequires_openai_auth=false\n'
            )
            metadata = native_list(work, env)
            assert not metadata["errors"] and len(metadata["hooks"]) == 3
            assert {x["command"] for x in metadata["hooks"]} == set(commands.values())
            assert all(
                x["enabled"] and x["trustStatus"] == "untrusted" and not x["isManaged"]
                for x in metadata["hooks"]
            )
            args = [
                "--ask-for-approval",
                "never",
                "exec",
                "--sandbox",
                "read-only",
                "--skip-git-repo-check",
                "--json",
                "--dangerously-bypass-hook-trust",
            ]
        else:
            env.update(
                ANTHROPIC_BASE_URL=url,
                ANTHROPIC_API_KEY=root.name,  # Disposable label for the loopback service.
                CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1",
                DISABLE_AUTOUPDATER="1",
            )
            args = [
                "-p",
                "--settings",
                json.dumps(settings),
                "--setting-sources",
                "",
                "--tools",
                "Bash",
                "--model",
                "claude-sonnet-4-6",
                "--output-format",
                "json",
            ]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            result = subprocess.run(
                [binary, *args, "Print the fixture marker."],
                check=False,
                cwd=work,
                env=env,
                capture_output=True,
                text=True,
                timeout=40,
            )
        finally:
            server.shutdown()
    events = (root / "events").read_text().splitlines() if (root / "events").exists() else []
    denied = len(outputs) == 1 and reason in json.dumps(outputs)
    receipts = []
    if host == "codex":
        for event in map(json.loads, result.stdout.splitlines()):
            item = event.get("item", {})
            if item.get("type") == "command_execution":
                receipts.append(item)
    command_exit = any(item.get("exit_code") is not None for item in receipts)
    evidence = json.dumps([outputs, [item.get("aggregated_output") for item in receipts]])
    marker = any(label in evidence for label in markers)
    print(
        host,
        version,
        result.returncode,
        requests,
        events,
        {"denied": denied, "marker": marker, "codex_exit": command_exit, "quoted": old in evidence},
    )
    assert result.returncode == 0 and requests == ["proposal", "result"]
    assert sorted(events) == ["deny original", "update original"]
    assert denied and not marker and not command_exit
