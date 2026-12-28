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
assert len(rows) >= 148
assert not keys.intersection({
    "LSQuarantine", "skip-verify", "skip-verify-locked", "skip-verify-remote",
    "SignNewEmailsByDefault", "BlocklistURL", "MagnetOpenAsk", "DownloadAsk",
})
assert any(r.get("host") == "current" and r["key"] == "com.apple.mouse.tapBehavior"
           and type(r["value"]) is int for r in rows)
assert any(r["key"] == "AutoOpenSafeDownloads" and r["value"] is False for r in rows)
assert all("community.toml" not in f.read_text() for f in preset.resolve().parents[2].glob("config*.toml"))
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
