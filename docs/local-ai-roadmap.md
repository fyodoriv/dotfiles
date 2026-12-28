# Local-AI Upstream Roadmap

This is a watch-list of upstream Ollama PRs/issues that may impact our local-AI stack. Check this list monthly. When a relevant change lands, file a [follow-up task](constitution.md#task-queue) to enable the feature with `gh issue create --repo fyodoriv/dotfiles --label tasks.md`.

## Speculative decoding

- [Ollama PR #8134](https://github.com/ollama/ollama/pull/8134) (closed, Jan 2025): Initial speculative decoding implementation, but only for Gemma 4.
- [Ollama PR #15980](https://github.com/ollama/ollama/pull/15980) (May 2026): Adds speculative decoding for Gemma 4 only. If qwen3-coder support lands, expect ~33% speedup.

## MLX support for qwen3-coder

Current MLX paths in Ollama 0.21 only cover Gemma 4. Track when qwen3-coder MLX support lands.

## Constrained / structured tool-call decoding

- [Ollama Issue #8095](https://github.com/ollama/ollama/issues/8095) (open): Combining structured output with tool calls yields an empty `tool_calls` array — the schema constraint suppresses them. Watch for a fix.

## True batching API

- [Ollama Issue #10699](https://github.com/ollama/ollama/issues/10699) (open): Currently only concurrency, not true batching. Requesting real batching support.

## How to check the watch list

```bash
# `gh` does not accept multiple positional ids — fetch one at a time.
for n in 8134 15980; do
  gh pr view "$n" --repo ollama/ollama --json state,title,updatedAt
done
for n in 8095 10699; do
  gh issue view "$n" --repo ollama/ollama --json state,title,updatedAt
done
# No github.com gh auth on this host? The anonymous API works too:
#   curl -sf https://api.github.com/repos/ollama/ollama/pulls/15980 | jq '{state, merged}'
```