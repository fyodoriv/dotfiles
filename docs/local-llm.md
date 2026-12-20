# Local coding tools

Ollama serves local text models. Follow the [model setup and migration steps](../README.md#local-ai-models)
to install Ollama and pull the models your apps reserve.

## Shell startup

The legacy MLX text server is off by default and unsupported.
The `shell_mlx_autostart` setting also gates its setup when `use_local_ai` is on.
A saved true value can start an installed MLX server from eligible
interactive shells, subject to the endpoint policy. Set `shell_mlx_autostart`
to `false` and run `dotfiles apply` to keep future shells from starting it.
Older configurations can retain a saved true value.
This setting leaves installed packages, caches, and running processes in place.

Apps can still use MLX in process for image models.

## Agent CLIs

On a personal Mac with `owner_machine: true`, `dotfiles apply` installs missing
Kimi Code (npm under `~/.local`), OpenHands (uv with Python 3.12 and `authlib`) and
aider (pipx). This runs even when `use_local_ai` is off. Set
`local_ai_agents: false` to skip it. Enterprise machines skip this step.

Python 3.13 removed `audioop`. If pipx aider fails to import `pyaudioop`,
apply adds `audioop-lts` to its environment. Check startup without a login
or model request with `kimi --version && openhands --version && aider --version`.

## Connect aider to Ollama

Start Ollama and install your reserved model with `local-models ensure`.
Run aider with the current Qwen tag:

```bash
aider --model "ollama_chat/$(local-models current qwen)"
```

Run `dotfiles doctor --module local-llm` to check pipx and aider.
Run `dotfiles doctor --module local-ai` to check Ollama and model reservations.
