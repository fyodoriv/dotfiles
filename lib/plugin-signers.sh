#!/bin/bash
# Plugin signers (issue #145, step 5). Shared with agentbrew (#208):
#
#   ${AGENT_PLUGINS_ALLOWED_SIGNERS:-${XDG_CONFIG_HOME:-~/.config}/agent-plugins/allowed_signers}
#
# The file uses git's gpg.ssh.allowedSignersFile format. The principal is
# the plugin name, so a key trusted for one plugin cannot sign another:
#
#   acme namespaces="git" ssh-ed25519 AAAA...
#
# Tags are checked with a scratch allowed-signers file that holds only this
# plugin's keys, so the user's own git config cannot widen trust.

plugin_signers_file() {
  printf '%s' "${AGENT_PLUGINS_ALLOWED_SIGNERS:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-plugins/allowed_signers}"
}

# Prints "<keytype> <base64>" (no comment), or fails for anything else.
plugin_normalize_key() {
  local type b64
  read -r type b64 _ <<< "$1"
  case "$type" in ssh-* | ecdsa-* | sk-*) ;; *) return 1 ;; esac
  [[ "$b64" =~ ^[A-Za-z0-9+/=]+$ ]] || return 1
  printf '%s %s' "$type" "$b64"
}

# Prints the trusted keys for plugin "$1", one per line.
plugin_signers_for() {
  local file
  file="$(plugin_signers_file)"
  [ -f "$file" ] || return 0
  awk -v p="$1" '$1 == p {
      i = 2; if ($i ~ /^namespaces=/) i++
      if ($i != "" && $(i + 1) != "") print $i " " $(i + 1)
    }' "$file"
}

_plugin_write_signer() {
  local action="$1" name="$2" key helper rc=0
  key="$(plugin_normalize_key "$3")" || { echo "not an SSH public key" >&2; return 1; }
  helper="$(dirname "${BASH_SOURCE[0]}")/plugin-signer-write.pl"
  perl "$helper" "$action" "$(plugin_signers_file)" "$name" "$key" || rc=$?
  case "$rc" in
    0 | 75) return "$rc" ;;
    *) return 1 ;;
  esac
}

# Trust this key for the plugin. Repeated trust keeps the existing entry.
plugin_trust_signer() { _plugin_write_signer trust "$@"; }

# Revoke this key for the plugin. Refuse if the key is absent.
plugin_revoke_signer() { _plugin_write_signer revoke "$@"; }

_plugin_key_fingerprint() {
  local tmp fp
  tmp="$(mktemp "${TMPDIR:-/tmp}/plugin-signers.XXXXXX")"
  printf '%s\n' "$1" > "$tmp"
  fp="$(ssh-keygen -lf "$tmp" 2>/dev/null | awk '{ print $2 }')"
  rm -f "$tmp"
  printf '%s' "$fp"
}

# plugin_tag_object <dir> <ref>: prints the object ID of the annotated tag
# at exactly refs/tags/<ref>. Fails, and prints why, when <ref> looks like
# an object ID (git would read it as one, not as a tag name), when there is
# no annotated tag there, or when the tag object names another tag (an old
# signed tag object under a new name).
plugin_tag_object() {
  local dir="$1" ref="$2" oid tagged
  if [[ "$ref" =~ ^[0-9a-fA-F]+$ ]] && { [ "${#ref}" -eq 40 ] || [ "${#ref}" -eq 64 ]; }; then
    echo "$ref looks like an object ID; plugins install only from tag names"
    return 1
  fi
  git check-ref-format "refs/tags/$ref" 2>/dev/null || { echo "$ref is not a valid tag name"; return 1; }
  oid="$(git -C "$dir" rev-parse --verify --quiet "refs/tags/$ref" 2>/dev/null)" &&
    [ "$(git -C "$dir" cat-file -t "$oid" 2>/dev/null)" = tag ] ||
    { echo "$ref is not a signed tag; plugins install only from signed tags"; return 1; }
  tagged="$(git -C "$dir" cat-file tag "$oid" 2>/dev/null | sed -n 's/^tag //p' | head -1)"
  [ "$tagged" = "$ref" ] || { echo "the tag object at $ref names tag $tagged, not $ref"; return 1; }
  printf '%s' "$oid"
}

# plugin_verify_signed_tag <dir> <ref> <name> [<extra key>...]: succeeds and
# prints the signing key when <ref> is an annotated tag signed by a key
# trusted for <name> (or one of the extra keys). Otherwise prints why.
# It checks the exact tag object that plugin_tag_object resolves, so a
# caller that checks out "$(plugin_tag_object ...)" gets the verified code.
plugin_verify_signed_tag() {
  local dir="$1" ref="$2" name="$3" keys scratch out fp key oid
  shift 3
  keys="$( { plugin_signers_for "$name"; for key in "$@"; do plugin_normalize_key "$key" && echo; done; } | sed '/^$/d' | sort -u)"
  [ -n "$keys" ] || { echo "no trusted signer for plugin $name; pass --signer <ssh-public-key>"; return 1; }
  oid="$(plugin_tag_object "$dir" "$ref")" || { echo "$oid"; return 1; }
  scratch="$(mktemp "${TMPDIR:-/tmp}/plugin-signers-scratch.XXXXXX")"
  printf '%s\n' "$keys" | sed "s/^/$name namespaces=\"git\" /" > "$scratch"
  out="$(git -C "$dir" -c gpg.format=ssh -c gpg.ssh.allowedSignersFile="$scratch" verify-tag "$oid" 2>&1)" || {
    rm -f "$scratch"
    echo "tag $ref is not signed by a trusted signer for $name"
    return 1
  }
  rm -f "$scratch"
  fp="$(printf '%s' "$out" | grep -oE 'SHA256:[A-Za-z0-9+/=]+' | head -1)"
  while IFS= read -r key; do
    if [ "$(_plugin_key_fingerprint "$key")" = "$fp" ]; then
      printf '%s' "$key"
      return 0
    fi
  done <<< "$keys"
  echo "could not match the signing key of $ref to a trusted signer"
  return 1
}
