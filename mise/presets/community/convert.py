"""Convert the reviewed Mathias Bynens .macos snapshot as data, never as shell."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import shlex
import tomllib

REV = "b7c7894e7bb2de5d60bfb9a2f5e46d01a61300ea"
SOURCE = f"https://github.com/mathiasbynens/dotfiles/blob/{REV}/.macos"
DIGEST = "2402ddbfac955d497b02846578a0f5f748ff756a0ef05bf5507bebf860129433"

# Source line numbers are valid only for the byte-for-byte reviewed snapshot.
# A pin change requires a new policy review, including changes of polarity.
SKIP = {
    69: "Keep download quarantine",
    97: "Avoid exposing host details before login",
    228: "Requires shell expansion of a user path",
    256: "Requires a user-specific file URL",
    286: "Keep the extension change warning",
    299: "Keep disk image verification",
    300: "Keep locked image verification",
    301: "Keep remote image verification",
    304: "Avoid opening read-only images automatically",
    305: "Avoid opening writable images automatically",
    306: "Avoid opening removable media automatically",
    336: "Keep the Trash confirmation",
    339: "Avoid extending AirDrop discovery to other interfaces",
    582: "Volume configuration file outside preferences",
    691: "Keep the quit confirmation",
    698: "Keep backup reminders",
    728: "Avoid enabling Dashboard developer mode",
    775: "Avoid automatic restarts that could lose unsaved work",
    822: "Keep email signing",
    861: "Depends on the omitted download directory",
    862: "Requires shell expansion of a user path",
    868: "Keep the download confirmation",
    869: "Keep the magnet link confirmation",
    875: "Avoid automatic file removal",
    880: "Keep the legal warning",
    884: "Depends on the omitted untrusted list",
    885: "Unencrypted third-party blocklist",
    886: "Avoid automatic downloads of an untrusted list",
    921: "Avoid bypassing link redirects",
}

# Apple's device management schema documents keys, not local write behavior.
APPLE = {
    97: "loginwindow", 149: "universalaccess", 170: "loginwindow",
    224: "screensaver", 225: "screensaver",
    259: "finder", 260: "finder", 261: "finder", 262: "finder", 336: "finder",
    366: "dock", 369: "dock", 372: "dock", 378: "dock", 389: "dock",
    413: "dock", 419: "dock",
    757: "softwareupdate", 763: "softwareupdate", 766: "softwareupdate",
    769: "softwareupdate",
}


def commands(source):
    lines = enumerate(source.splitlines(), 1)
    for number, line in lines:
        if not re.match(r"^(sudo )?defaults (-currentHost )?write ", line):
            continue
        while line.endswith("\\"):
            line = line[:-1] + next(lines)[1]
        prefix, args = line.split(" write ", 1)
        domain, key, *tokens = shlex.split(args)
        row = {"domain": domain.removeprefix("~/Library/Preferences/"), "key": key}
        if "-currentHost" in prefix:
            row["host"] = "current"
        if prefix.startswith("sudo"):
            row["scope"] = "system"
            row["domain"] = domain.removeprefix("/Library/Preferences/")
        yield number, row, tokens


def value(tokens):
    flag, *args = tokens
    if flag == "-array":
        if args[0].startswith("{"):
            # Spotlight uses OpenStep dictionaries inside an array.
            items = []
            for arg in args:
                match = re.fullmatch(r'\{"enabled" = ([01]);"name" = "(\w+)";\}', arg)
                if not match:
                    raise ValueError(arg)
                items.append({"enabled": int(match[1]), "name": match[2]})
            return items
        return args
    if flag == "-dict":
        return {args[i]: value(args[i+1:i+3]) for i in range(0, len(args), 3)}
    if flag == "()":
        return []
    if not args:
        return flag.replace(r"\U21a9", "↩")
    arg, = args
    return {"-bool": json.loads, "-boolean": json.loads, "-string": str,
            "-int": int, "-float": float}[flag](arg)


def toml(item):
    if isinstance(item, dict):
        return "{ " + ", ".join(f"{k} = {toml(v)}" for k, v in item.items()) + " }"
    if isinstance(item, list):
        return "[" + ", ".join(map(toml, item)) + "]"
    return json.dumps(item, ensure_ascii=False)


def convert(source):
    config = [f"# Mathias Bynens (MIT, see LICENSE-MIT.txt)\n# {SOURCE}"]
    skipped = ["| Line | Domain | Key | Reason | Apple schema |",
               "| --- | --- | --- | --- | --- |"]
    keys, mapped, macos = set(), set(), set()
    for number, row, tokens in commands(source):
        identity = tuple(row.items())
        keys.add(identity)
        domain, key = row["domain"], row["key"]
        if domain.startswith(("com.apple.", "NSGlobalDomain", "/.Spotlight")):
            macos.add(identity)
        schema = APPLE.get(number, "not checked")
        if schema == "softwareupdate":
            schema += " (deprecated)"
        reason = SKIP.get(number)
        if domain == "com.twitter.twitter-mac":
            reason = "Excluded third-party client"
        if reason:
            skipped.append(f"| [{number}]({SOURCE}#L{number}) | {domain} | {key} | {reason} | {schema} |")
            continue
        if tokens[0] == "-dict-add":
            row["path"] = [tokens[1]]
            tokens = tokens[2:]
        row["value"] = value(tokens)
        if number in (224, 763, 766, 769):
            # Apple specifies booleans for these integer switches.
            row["value"] = bool(row["value"])
        mapped.add(identity)
        block = [f"# L{number} | Apple schema: {schema}",
                 "[[bootstrap.settings.macos.defaults_entries]]"]
        block.extend(f"{name} = {toml(item)}" for name, item in row.items())
        config.append("\n".join(block))

    def coverage(group):
        count = len(mapped & group)
        return f"{count}/{len(group)} keys ({count / len(group):.1%})" if group else "0 keys"

    summary = (f"All domains mapped {coverage(keys)}. macOS mapped {coverage(macos)}. "
               f"{len(config)-1} entries, {len(skipped)-2} skipped writes.")
    report = ["# Skipped community preferences", "", summary, "",
              f"[Mathias Bynens, .macos]({SOURCE}) ([MIT](LICENSE-MIT.txt)).", "", *skipped]
    return "\n\n".join(config) + "\n", "\n".join(report) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    args = parser.parse_args()
    raw = args.source.read_bytes()
    if hashlib.sha256(raw).hexdigest() != DIGEST:
        parser.error(f"SHA-256 mismatch. Expected the reviewed .macos at {REV}")
    preset, report = convert(raw.decode())
    tomllib.loads(preset)
    Path("community.toml").write_text(preset, encoding="utf-8")
    Path("skipped.md").write_text(report, encoding="utf-8")
    print(report.splitlines()[2])


if __name__ == "__main__":
    main()
