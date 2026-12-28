#!/bin/bash
# Take the leftovers of removed features out of the home folder (#956).
# Removed: the Obsidian module (its `obsidian` setting) and the pipx/aider
# module (its empty model-download marker). It never removes notes, vaults,
# apps, pipx packages, aider, Ollama or models.
set -euo pipefail

config="${CHEZMOI_CONFIG_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/chezmoi/chezmoi.yaml}"

case "$config" in
  *.yaml | *.yml)
    if [ -f "$config" ] && command -v yq >/dev/null 2>&1 &&
      yq -e '.data | has("obsidian")' "$config" >/dev/null 2>&1; then
      # A swap would turn a link into a plain file, so a linked file is left alone.
      if [ -L "$config" ]; then
        echo "⚠ $config is a link, so it stays as it is. Delete the 'obsidian' line yourself." >&2
      else
        # Write a copy with the same mode, then swap it in: a failed write keeps the file.
        tmp="$config.cut-features.$$"
        cp -p "$config" "$tmp"
        if yq 'del(.data.obsidian)' "$config" >"$tmp" && yq -e '.data' "$tmp" >/dev/null 2>&1; then
          mv -f "$tmp" "$config"
          echo "✓ Removed the old 'obsidian' setting. The Obsidian app and your notes stay."
        else
          rm -f "$tmp"
          echo "⚠ Could not remove the old 'obsidian' setting; your settings file is unchanged." >&2
        fi
      fi
    fi
    ;;
esac

# Only the removed installer read this marker. Keep it if a person wrote in it.
marker="$HOME/.config/dotfiles/.local-llm-bootstrap-confirmed"
if [ -f "$marker" ] && [ ! -s "$marker" ]; then
  rm -f "$marker"
  echo "✓ Removed the old model download marker. Downloaded models stay."
fi
