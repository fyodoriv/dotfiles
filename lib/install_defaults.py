"""Whole-domain snapshots for dotfiles-install, plus typed per-host keys."""

import json
from pathlib import Path
import plistlib
import subprocess
import sys
from xml.parsers.expat import ExpatError

from macos_defaults import defaults_record, defaults_restore, entries


def read_domain(domain, data):
    try:
        values = plistlib.loads(data)
    except (plistlib.InvalidFileException, ExpatError, ValueError) as error:
        raise ValueError(f"invalid settings backup for {domain}") from error
    if not isinstance(values, dict):
        raise ValueError(f"expected a settings dictionary for {domain}")
    return values


def export(domain):
    return subprocess.run(["defaults", "export", domain, "-"],
                          capture_output=True, check=True).stdout


def backup(root):
    folder = root / "defaults"
    folder.mkdir(exist_ok=True)
    # macos.sh writes orderedItems outside the declarative defaults list.
    domains = {"com.apple.Spotlight"}
    host_keys = []
    for key, _, _ in entries(None, set()):
        if key[2]:
            host_keys.append(key)
        else:
            domains.add(key[0])

    with (root / "defaults-absent.txt").open("w") as absent:
        for domain in sorted(domains):
            data = export(domain)
            path = folder / f"{domain}.plist"
            if read_domain(domain, data):
                path.write_bytes(data)
            else:
                # Even a missing domain exports successfully as an empty dict.
                path.unlink(missing_ok=True)
                print(domain, file=absent)
    (root / "defaults-host.json").write_text(json.dumps(defaults_record(host_keys)))
    print(f"  ✓ {len(domains)} macOS settings domain(s), {len(host_keys)} per-host key(s)")


def restore_domain(domain, path):
    saved = read_domain(domain, path.read_bytes()) if path else {}
    live = read_domain(domain, export(domain))
    # Compare typed plists. Python dictionary equality treats True and 1 as equal.
    expected = plistlib.dumps(saved)
    if expected == plistlib.dumps(live):
        return
    # Import merges, so remove keys added since the backup first.
    if live:
        subprocess.run(["defaults", "delete", domain], capture_output=True, check=True)
    if saved:
        subprocess.run(["defaults", "import", domain, str(path)], capture_output=True, check=True)
    if plistlib.dumps(read_domain(domain, export(domain))) != expected:
        raise ValueError(f"settings still differ for {domain}")


def restore(root):
    domains = {name: None for name in (root / "defaults-absent.txt").read_text().splitlines() if name}
    domains.update({path.stem: path for path in (root / "defaults").glob("*.plist")})
    failures = []
    for domain, path in domains.items():
        try:
            restore_domain(domain, path)
        except (OSError, ValueError, subprocess.CalledProcessError):
            failures.append(domain)
    host = root / "defaults-host.json"
    if host.exists():  # Older backups only saved whole domains.
        defaults_restore(json.loads(host.read_text()), set())
    if failures:
        raise ValueError("could not restore settings domains " + ", ".join(failures))
    print(f"  ✓ Checked {len(domains)} macOS settings domains, 0 differ from backup")


if __name__ == "__main__":
    try:
        action, directory = sys.argv[1:]
        {"backup": backup, "restore": restore}[action](Path(directory))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"macOS settings: {error}")
