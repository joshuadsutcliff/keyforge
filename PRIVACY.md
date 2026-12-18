# KeyForge Privacy Contract

KeyForge is an offline-first iOS keyboard. It collects zero telemetry, zero analytics, and zero passive keystroke data.

## Offline Mode (Allow Full Access: OFF)
- Outbound network endpoints: **None.**
- Tap prediction, swipe decoding, personal dictionary learning (extension-private SQLite), `UILexicon` contacts/shortcuts, CLDR emoji search, prefix-trie text expansion, inline calculator/unit/time-zone conversion, and simultaneous multilingual scoring run 100% offline.

## Optional Network Features (Allow Full Access: ON)
No network request runs in the background. Outbound traffic occurs only on explicit user action:
- **Reference search:** Wikipedia public OpenSearch endpoint (`https://en.wikipedia.org/w/api.php`). Results insert as plain text. Opt-out: do not tap the Search button, or disable Full Access.
- **Optional GIF search:** User-supplied Giphy API key stored in iOS Keychain (`https://api.giphy.com/v1/gifs/search`). Zero embedded provider keys. Opt-out: leave the Giphy key empty, or disable Full Access.
- **Optional BYOK AI and MCP webhooks (off by default):** Only user-configured HTTPS endpoints (OpenAI, Anthropic, OpenRouter, or user-owned HTTPS server via `tailscale serve`/TLS) after enabling the setting, accepting per-provider consent, and reviewing the 1-line payload preview. Opt-out: keep Optional AI disabled in KeyForge Settings.

## Diagnostics
- Local diagnostics never record keystrokes, clipboard entries, personal dictionary words, or API keys.
