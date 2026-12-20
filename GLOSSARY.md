# RelayBar Glossary

Domain terms and non-obvious invariants for this repo. Follow these names in UI copy, issues, and reviews.

## Providers

- **Codex** (`UpstreamType.chatGPT`, wire/SQLite raw value `"chatgpt"`): The user-facing name for the ChatGPT OAuth / Codex subscription upstream across all UI surfaces (`LunarFormatting.upstreamShortLabel`). Preserve `"chatgpt"` in persisted config, SQLite rows, and JSON wire keys for backward compatibility.
- **OpenAI** (`UpstreamType.openAI`, raw value `"openai"`): OpenAI-compatible API key upstreams.
- **Bailian** (`UpstreamType.bailian`, raw value `"bailian"`): Alibaba Bailian / Coding Plan upstreams (supports OpenAI and Anthropic protocols).

## Token & Performance Accounting

- **Normalized token usage** (`NormalizedTokenUsage`): Cross-protocol canonical split used for stats, cache hit rate, and pricing.
  - **Input** (`uncachedInputTokens`): Non-cached input tokens. OpenAI Responses and Chat Completions subtract `cacheReadTokens` from reported `input_tokens`; Anthropic Messages uses reported `input_tokens` directly.
  - **Cache Read** (`cacheReadTokens`): Cached prompt tokens read from prefix cache.
  - **Output** (`outputTokens`): Total completion tokens (includes `reasoningTokens`).
  - **Reasoning** (`reasoningTokens`): Subset of `outputTokens` extracted from `output_tokens_details.reasoning_tokens` or `completion_tokens_details.reasoning_tokens`; never double-counted into total tokens.
  - **Cache Hit**: `cacheReadTokens / (uncachedInputTokens + cacheReadTokens + cacheWriteTokens)`.
- **Output Speed**: Mean `tokens_per_second` filtered strictly to `TokensPerSecondBasis.generationWindow` (streaming generation window only).
- **Median TTFT**: Exact P50 of non-null `ttft_ms` across streaming requests in the selected window.
- **Estimated Cost (`≈ Cost`)**: Dynamic API-equivalent USD estimate computed from `ModelPricingCatalog` across all providers (including subscription upstreams). Returns `$0.00` when zero requests exist, and `nil` (`—`) when tokenized requests exist with zero priced matches.

## Menu Bar Panel Constraints

- **FloatingVibrancyPanel**: Borderless, non-activating transient `NSPanel` that dismisses on `windowDidResignKey`. Pickers inside `MenuBarPanelView` must use inline expandable rows rather than native `Menu` popups so focus changes never dismiss the panel.
