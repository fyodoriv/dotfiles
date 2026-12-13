#!/bin/bash
# Doctor checks for ssh module
check_managed "managed.ssh" "$DOTFILES_DIR/private_dot_ssh/config.tmpl" "$HOME/.ssh/config"
check "security.ssh_permissions" "SSH config permissions (600)" \
  "[ \"\$(stat -f '%A' $HOME/.ssh/config 2>/dev/null)\" = '600' ]" \
  "chmod 600 $HOME/.ssh/config 2>/dev/null"
check "ssh.sockets_dir" "SSH control socket directory (700)" \
  '[ -n "$(find "$HOME/.ssh/sockets" -prune -type d -perm 0700 -print 2>/dev/null)" ]' \
  '[ ! -L "$HOME/.ssh/sockets" ] && mkdir -p -m 700 "$HOME/.ssh/sockets" && chmod 700 "$HOME/.ssh/sockets"'
