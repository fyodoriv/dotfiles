#!/usr/bin/env bats

setup() {
  cd "$BATS_TEST_DIRNAME/../mise/presets/community"
}

@test "community preset stays opt-in and excludes attempts to lower protections" {
  python3 - <<'PY'
import pathlib
import tomllib

preset = pathlib.Path("community.toml")
rows = tomllib.loads(preset.read_text())["bootstrap"]["settings"]["macos"]["defaults_entries"]
keys = {r["key"] for r in rows}
assert len(rows) == 179
assert len({(r["domain"], r["key"], r.get("host"), r.get("scope")) for r in rows}) == 175
skips = pathlib.Path("skipped.md").read_text().splitlines()
reasons = [line.split("|") for line in skips if line.startswith("| [")]
assert len(reasons) == 36 and all(fields[4].strip() for fields in reasons)
assert any(fields[3].strip() == "AutoUpdateRestartRequired" for fields in reasons)
assert len(rows) + len(reasons) == 215
assert not keys.intersection({
    "LSQuarantine", "skip-verify", "skip-verify-locked", "skip-verify-remote",
    "SignNewEmailsByDefault", "BlocklistURL", "MagnetOpenAsk", "DownloadAsk",
    "auto-open-ro-root", "auto-open-rw-root", "WarnOnEmptyTrash",
    "FXEnableExtensionChangeWarning", "OpenWindowForNewRemovableDisk",
    "AutoUpdateRestartRequired",
})
settings = {r["key"]: r["value"] for r in rows}
assert settings["askForPassword"] is True and settings["askForPasswordDelay"] == 0
assert all(settings[k] is True for k in ("AutoUpdate", "AutomaticCheckEnabled", "AutomaticDownload",
                                        "CriticalUpdateInstall", "ConfigDataInstall"))
assert any(r.get("host") == "current" and r["key"] == "com.apple.mouse.tapBehavior"
           and type(r["value"]) is int for r in rows)
assert any(r["key"] == "AutoOpenSafeDownloads" and r["value"] is False for r in rows)
assert all("community.toml" not in f.read_text() for f in preset.resolve().parents[2].glob("config*.toml"))
PY
}

@test "community converter preserves types, dictionary paths and scopes" {
  python3 -B - <<'PY'
import tomllib
from convert import convert

source = r"""
# defaults write example Ignored -int 0
defaults -currentHost write example "Two words" -float 0
sudo defaults write /Library/Preferences/example Items -array "one item" two
defaults write example Options -dict-add "a" -bool false
defaults write example Options -dict-add "b" -string "true"
defaults write example Panes -dict \
    Visible -bool true
"""
config, report = convert(source)
rows = tomllib.loads(config)["bootstrap"]["settings"]["macos"]["defaults_entries"]
assert len(rows) == 5 and "4/4 keys" in report
assert rows[0]["host"] == "current" and rows[0]["key"] == "Two words"
assert type(rows[0]["value"]) is float
assert rows[1] == dict(scope="system", domain="example", key="Items", value=["one item", "two"])
assert rows[2]["path"] == ["a"] and rows[2]["value"] is False
assert rows[3]["path"] == ["b"] and rows[3]["value"] == "true"
assert rows[4]["value"] == {"Visible": True}
PY
}

@test "converter rejects unreviewed input without executing shell commands" {
  printf 'defaults write example Unsafe -string "$(touch marker)"\n' > "$BATS_TEST_TMPDIR/input"
  cd "$BATS_TEST_TMPDIR"
  run python3 "$BATS_TEST_DIRNAME/../mise/presets/community/convert.py" input
  [ "$status" -ne 0 ]
  [[ "$output" == *"SHA-256"* ]]
  [ ! -e marker ]
  [ ! -e community.toml ]
}
