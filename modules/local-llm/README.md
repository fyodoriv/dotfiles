# Local coding tools doctor

This module checks pipx and aider when local AI is enabled. See the
[local coding tools guide](../../docs/local-llm.md) for setup.

Ollama is the supported text engine. Run `dotfiles doctor --module local-ai`
to verify the engine and model setup. The legacy MLX text server is off by
default and unsupported. In-process MLX for image models in other apps is
outside this policy.
