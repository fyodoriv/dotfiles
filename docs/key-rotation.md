# Key Rotation

Credentials have a shelf life. Rotating keys limits the blast radius of a compromise and keeps your setup aligned with your organization's security policy. This guide covers rotating both the age encryption key (used by chezmoi for enterprise SSH config) and SSH keys (used for Git and remote access).

**Quick check**: run `dotfiles doctor --module security` to see if anything needs attention right now.

---

## When to Rotate

| Trigger | What to rotate |
|---------|---------------|
| Age key (`~/.config/chezmoi/key.txt`) exposed or copied to an insecure location | Age key |
| Team member with access to the key leaves the organization | Age key |
| Annual rotation as security hygiene | Age key + SSH key |
| SSH key compromised or needs upgrading (e.g., RSA to Ed25519) | SSH key |

---

## Age Key Rotation

The age identity key at `~/.config/chezmoi/key.txt` decrypts any `encrypted_*.age` files chezmoi manages. The base repo ships none. The org overlay carries the encrypted enterprise SSH config. Age encryption is opt-in — set `use_encryption: true` in chezmoi config. The recipient (public key) is stored in `~/.config/chezmoi/chezmoi.yaml`.

### Steps

Pause automatic applies on every affected machine. Back up the old identity,
configuration and **all** encrypted source files together in secure storage
outside the checkout. Confirm that you can restore them. Stop on any error.

1. Generate a separate identity with `age-keygen -o ~/.config/chezmoi/key-new.txt`.
   Get its public key with `age-keygen -y ~/.config/chezmoi/key-new.txt`.
2. In `~/.config/chezmoi/chezmoi.yaml`, set **both** `age.recipient` (used
   now) and `data.age_recipient` (used by the next init) to that public key.
   Leave `age.identity` pointing to the old `key.txt`.
3. For each encrypted source, set `file` to its actual path. Run this block
   in Bash. It streams the plaintext directly into encryption and tests
   the replacement with only the new identity before changing the source.

```bash
(
  set -euo pipefail
  umask 077
  replacement=$(mktemp "${file}.XXXXXX")
  trap 'rm -f -- "$replacement"' EXIT
  chezmoi decrypt "$file" | chezmoi encrypt > "$replacement"
  age --decrypt -i ~/.config/chezmoi/key-new.txt "$replacement" > /dev/null
  mv "$replacement" "$file"
  trap - EXIT
)
```

4. Only after **every** file passes, install the new identity on each
   machine that needs it. Keep the backups until verification is complete.

```bash
chmod 600 ~/.config/chezmoi/key-new.txt &&
  mv ~/.config/chezmoi/key-new.txt ~/.config/chezmoi/key.txt
```

### Verify after rotation

Run `chezmoi decrypt "$file" > /dev/null` for each source using the active
configuration. If any step fails, restore the matching files, configuration
and key from backup before applying. Once all checks pass, run
`dotfiles doctor --module security` and `chezmoi apply`. Commit only the
re-encrypted sources. Keep the old identity secure for historical backups.
If it was exposed, rotate the secrets it could decrypt, including in Git history.

---

## SSH Key Rotation

### Generating a New SSH Key

```bash
ssh-keygen -t ed25519 -C "your.email@example.com"
```

Accept the default location (`~/.ssh/id_ed25519`) or specify a custom path. Use a passphrase — macOS Keychain will remember it.

### Loading into macOS Keychain

```bash
ssh-add --apple-use-keychain ~/.ssh/id_ed25519
```

This persists across reboots. The SSH config already includes `AddKeysToAgent yes` and `UseKeychain yes`.

### Registering with GitHub

Add the **public** key (`~/.ssh/id_ed25519.pub`) to both:

- **GitHub.com**: <https://github.com/settings/keys>
- **GitHub Enterprise**: `https://<your-ghe-host>/settings/keys` (requires VPN)

Remove the old public key from both after confirming the new key works.

### Updating Chezmoi-Managed SSH Config

The SSH config is managed by chezmoi. If you change key filenames:

1. Edit `private_dot_ssh/private_config.tmpl` in the dotfiles source
2. Run `dotfiles apply` to deploy the updated config
3. Run `dotfiles doctor --module ssh` to verify

### Verifying SSH Access

```bash
ssh -T git@github.com
ssh -T git@<your-ghe-host>  # requires VPN
```

Both should return a "successfully authenticated" message.

---

## Doctor Checks

The security module validates SSH key hygiene automatically:

| Check | What it verifies |
|-------|-----------------|
| `security.ssh_permissions` | `~/.ssh/` directory is 700, private keys are 600 |
| `security.no_agent_forwarding` | No global `ForwardAgent yes` in SSH config |
| `ssh.config_managed` | SSH config is managed by chezmoi |

Run:

```bash
dotfiles doctor --module security
```

---

## Troubleshooting

### "Permission denied (publickey)" after rotation

Key not loaded into the agent.

**Fix:**

```bash
ssh-add --apple-use-keychain ~/.ssh/id_ed25519
```

If that doesn't help, verify the public key is registered on the remote (GitHub, GitHub Enterprise).

### Age decryption fails after rotation

Keep both identities. Restore the matching backup set and repeat
[age key rotation](#age-key-rotation). If the original identity is lost,
recover the contents from a trusted plaintext source before encrypting again.

### Doctor reports wrong permissions

**Fix:**

```bash
dotfiles doctor --fix --module security
```

This auto-fixes permissions: 600 for private keys, 700 for `~/.ssh/`.

---

## Further Reading

- [Security model](security-model.md) — full encryption model and trust boundaries
- Your organization's overlay onboarding doc — enterprise encryption setup
- [Troubleshooting](troubleshooting.md) — general troubleshooting guide
