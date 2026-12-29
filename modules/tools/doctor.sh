#!/bin/bash
# Doctor checks for tools module
for tool in fzf eza bat fd rg zoxide tree htop jq gum delta fastfetch topgrade gtimeout; do
  case "$tool" in
    rg)    brew_pkg="ripgrep" ;;
    delta) brew_pkg="git-delta" ;;
    # Timeout wrappers in bin/dotfiles-doctor and bin/morning prefer gtimeout.
    gtimeout) brew_pkg="coreutils" ;;
    *)     brew_pkg="$tool" ;;
  esac
  check "tool.$tool" "$tool installed" "command -v $tool" "brew install $brew_pkg 2>/dev/null" "" "$brew_pkg"
done

# Docker Desktop's Resource Saver stops its Linux VM when no container runs
# (#835); bin/dotfiles-podman-idle-stop covers Podman. Docker 4.35+ writes
# settings-store.json, older releases settings.json. A missing key means
# Docker's default: on, after 5 minutes. A setting of false must not fall
# back to the default, so read keys with has(), not //.
docker_resource_saver_ok() {
  jq -e '
    def pick($new; $old; $default):
      if has($new) then .[$new] elif has($old) then .[$old] else $default end;
    pick("UseResourceSaver"; "useResourceSaver"; true) == true and
      pick("AutoPauseTimeoutSeconds"; "autoPauseTimeoutSeconds"; 300) <= 1800
  ' "$1" >/dev/null
}
_docker_dir="$HOME/Library/Group Containers/group.com.docker"
for _docker_settings in "$_docker_dir/settings-store.json" "$_docker_dir/settings.json"; do
  [ -f "$_docker_settings" ] || continue
  printf -v _docker_settings_q '%q' "$_docker_settings"
  check_advisory "tools.docker_resource_saver" \
    "Docker Desktop Resource Saver stops the idle VM within 30 minutes" \
    "docker_resource_saver_ok $_docker_settings_q" \
    "You: open Docker Desktop, go to Settings → Resources, turn on Resource Saver, and set it to 30 minutes or less."
  break
done
unset _docker_dir _docker_settings _docker_settings_q

# topgrade config — managed by dotfiles. The wrapper script + LaunchAgent
# both depend on this file existing at the path topgrade actually reads.
# topgrade reads ~/.config/topgrade.toml (file directly under .config),
# NOT ~/.config/topgrade/topgrade.toml (subdir). PR #126 shipped the wrong
# path and topgrade silently ran with defaults — disabled steps like
# chezmoi / git_repos / containers all fired. Verified via the actual
# topgrade 17.5.1 behaviour: `topgrade --edit-config` opens
# "~/.config/topgrade.toml".
check_managed "managed.topgrade" \
  "$DOTFILES_DIR/dot_config/topgrade.toml.tmpl" \
  "$HOME/.config/topgrade.toml"
