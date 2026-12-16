#!/usr/bin/python3
"""Ubuntu test adapter for plist fixtures and the hooks' JSON input/output."""

import json
import plistlib
import re
from xml.parsers.expat import ExpatError
import sys
from pathlib import Path


def lookup(value, key):
    return value[int(key)] if isinstance(value, list) else value[key]


def main(args):
    op, path = args[0], Path(args[-1])
    if op == "-create":
        fmt = {"binary1": plistlib.FMT_BINARY, "xml1": plistlib.FMT_XML}[args[1]]
        path.write_bytes(plistlib.dumps({}, fmt=fmt))
        return

    data = sys.stdin.buffer.read() if args[-1] == "-" else path.read_bytes()
    is_json = data.lstrip().startswith((b"{", b"["))
    if is_json:
        value = json.loads(data)
    else:
        # Apple accepts flag names with double hyphens in XML comments.
        if data.lstrip().startswith(b"<"):
            data = re.sub(rb"<!--.*?-->", b"", data, flags=re.DOTALL)
        value = plistlib.loads(data)
    if op == "-lint":
        return
    if op == "-convert":
        result = {"json": json.dumps, "xml1": lambda v: plistlib.dumps(v).decode()}[args[1]](value)
        target = args[args.index("-o") + 1] if "-o" in args else path
        if target == "-":
            print(result)
        else:
            Path(target).write_text(result)
        return

    if op == "-c":
        action, name, *rest = args[1].split(" ", 2)
        key_path = name.lstrip(":").replace(":", ".")
        if action == "Set":
            return main(["-replace", key_path, "-string", rest[0], str(path)])
        if action != "Print":
            raise ValueError("unsupported PlistBuddy operation")
        item = value
        for key in key_path.split("."):
            item = lookup(item, key)
        print("Array {\n" + "\n".join(item) + "\n}" if isinstance(item, list) else item)
        return

    *parents, key = args[1].split(".")
    node = value
    for parent in parents:
        node = lookup(node, parent)
    if op == "-remove":
        del node[int(key) if isinstance(node, list) else key]
        path.write_bytes(plistlib.dumps(value))
        return
    if op in ("-insert", "-replace"):
        item = {"-string": str, "-json": json.loads, "-bool": json.loads,
                "-dictionary": lambda _: {}, "-array": lambda _: [],
                "-xml": lambda xml: plistlib.loads(f"<plist>{xml}</plist>".encode())}[args[2]](args[3])
        if isinstance(node, list):
            if op == "-insert":
                node.insert(int(key), item)
            else:
                node[int(key)] = item
        else:
            if op == "-insert" and key in node:
                raise ValueError("duplicate key")
            node[key] = item
        # Like Apple plutil: -o names the output ("-" is stdout), and a JSON
        # input is written back as compact JSON.
        target = args[args.index("-o") + 1] if "-o" in args else str(path)
        out = (json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()
               if is_json else plistlib.dumps(value))
        if target == "-":
            sys.stdout.buffer.write(out)
        else:
            Path(target).write_bytes(out)
        return

    item = lookup(node, key)
    kind = {str: "string", bool: "bool", int: "integer", list: "array", dict: "dictionary"}[type(item)]
    if "-expect" in args and args[args.index("-expect") + 1] != kind:
        raise ValueError("unexpected type")
    if op == "-type":
        print(kind)
    elif op == "-extract" and args[2] == "xml1":
        target = args[args.index("-o") + 1] if "-o" in args else "-"
        if target == "-":
            sys.stdout.buffer.write(plistlib.dumps(item))
        else:
            Path(target).write_bytes(plistlib.dumps(item))
    elif op == "-extract" and args[2] == "json":
        print(json.dumps(item, separators=(",", ":")))
    elif op == "-extract" and args[2] == "raw":
        if isinstance(item, (dict, list)):
            item = len(item)
        print(json.dumps(item) if isinstance(item, bool) else item)
    else:
        raise ValueError("unsupported operation")


try:
    main(sys.argv[1:])
except (ExpatError, KeyError, IndexError, ValueError, OSError, TypeError, plistlib.InvalidFileException):
    sys.exit(1)
