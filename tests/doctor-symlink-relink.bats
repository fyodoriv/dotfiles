#!/usr/bin/env bats
# check_symlink --fix must replace a stale symlink in place. Backing up the
# old link as `<dst>.backup` leaves a dangling link once its old target goes.

REPO_ROOT="$BATS_TEST_DIRNAME/.."

setup() {
  TEST_DIR="$(mktemp -d)"
  mkdir -p "$TEST_DIR/old" "$TEST_DIR/new" "$TEST_DIR/extra/relink-module"
  echo old > "$TEST_DIR/old/rc"
  echo new > "$TEST_DIR/new/rc"
  DST="$TEST_DIR/home-rc"
  cat > "$TEST_DIR/extra/relink-module/doctor.sh" <<DOCTOR
check_symlink "relink-module.rc" "$TEST_DIR/new/rc" "$DST"
DOCTOR
  export DOTFILES_DOCTOR_FIXTURE_DIR="$TEST_DIR/extra"
  # --fix only acts from the chezmoi source checkout, so report this repo as it.
  mkdir -p "$TEST_DIR/bin"
  cat > "$TEST_DIR/bin/chezmoi" <<STUB
#!/usr/bin/env bash
[ "\$1" = source-path ] && echo "$REPO_ROOT"
STUB
  chmod +x "$TEST_DIR/bin/chezmoi"
  export PATH="$TEST_DIR/bin:$PATH"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "symlink relink: stale symlink is replaced without a .backup link" {
  ln -s "$TEST_DIR/old/rc" "$DST"
  "$REPO_ROOT/bin/dotfiles-doctor" --module relink-module --fix >/dev/null 2>&1 || true
  [ "$(readlink "$DST")" = "$TEST_DIR/new/rc" ]
  [ ! -e "$DST.backup" ] && [ ! -L "$DST.backup" ]
}

@test "symlink relink: regular file is still backed up before linking" {
  echo mine > "$DST"
  "$REPO_ROOT/bin/dotfiles-doctor" --module relink-module --fix >/dev/null 2>&1 || true
  [ "$(readlink "$DST")" = "$TEST_DIR/new/rc" ]
  [ "$(cat "$DST.backup")" = "mine" ]
}

@test "symlink relink: repeated repairs preserve and report both regular files" {
  echo original > "$DST"
  run "$REPO_ROOT/bin/dotfiles-doctor" --module relink-module --fix
  [ "$(readlink "$DST")" = "$TEST_DIR/new/rc" ]
  first_output="$output"

  echo replacement > "$TEST_DIR/replacement"
  mv "$TEST_DIR/replacement" "$DST"
  run "$REPO_ROOT/bin/dotfiles-doctor" --module relink-module --fix
  [ "$(cat "$DST.backup")" = original ]
  [ "$(cat "$DST.backup.1")" = replacement ]
  [ "$(readlink "$DST")" = "$TEST_DIR/new/rc" ]
  [[ "$first_output" == *"$DST.backup"* ]]
  [[ "$output" == *"$DST.backup.1"* ]]
}

@test "symlink relink: skip a dangling backup link and a numbered directory" {
  ln -s "$TEST_DIR/missing" "$DST.backup"
  mkdir "$DST.backup.1"
  echo mine > "$DST"
  run "$REPO_ROOT/bin/dotfiles-doctor" --module relink-module --fix
  [ "$(readlink "$DST.backup")" = "$TEST_DIR/missing" ]
  [ "$(cat "$DST.backup.2")" = mine ]
  [ "$(readlink "$DST")" = "$TEST_DIR/new/rc" ]
}
