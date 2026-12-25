<a id="readme-top"></a>

<div align="center">
  <h1>KeyForge</h1>
  <p><strong>A privacy-first, offline-first custom iOS keyboard built on a memory-safe Rust core.</strong></p>

[![Status][status-shield]][install-anchor]
[![License][license-shield]][license-anchor]
[![Platform][platform-shield]][install-anchor]
[![Rust][rust-shield]][build-anchor]

  <p>
    <a href="#install-early-with-sideloadly"><strong>Install (Sideloadly)</strong></a>
    &nbsp;&middot;&nbsp;
    <a href="#build-from-source"><strong>Build from Source</strong></a>
    &nbsp;&middot;&nbsp;
    <a href="https://joshuasutcliff.com/projects/keyforge"><strong>Project Page</strong></a>
    &nbsp;&middot;&nbsp;
    <a href="PRIVACY.md"><strong>Privacy Contract</strong></a>
    &nbsp;&middot;&nbsp;
    <a href="https://github.com/joshuadsutcliff/keyforge/issues/new?template=bug_report.md"><strong>Report Bug</strong></a>
    &nbsp;&middot;&nbsp;
    <a href="https://github.com/joshuadsutcliff/keyforge/issues/new?template=feature_request.md"><strong>Request Feature</strong></a>
  </p>
</div>

---

## What KeyForge Does

- **Types and swipes offline:** Predicts taps and glide gestures quickly with zero cloud lookups.
- **Learns privately on device:** Stores your personal words and phrases locally inside the keyboard extension.
- **Adds built-in typing tools:** Includes offline emoji search, custom text snippets, and an inline calculator.
- **Feels native on iOS:** Features sculpted keycaps, swipe trails, flick symbols, and a spacebar trackpad.
- **Offers opt-in Full Access tools:** Adds manual Wikipedia lookup, GIFs, clipboard capture, and BYOK AI.

### Offline vs. Optional Tools

- **Always offline (Full Access OFF):** Typing, swipe, personal dictionary, emoji search, snippets, and inline math.
- **Optional (Full Access ON):** Wikipedia lookup, BYOK Giphy search, clipboard capture, and opt-in BYOK AI.

## Why Use KeyForge

- **Works with Full Access off:** Every core typing feature runs locally with zero network connections.
- **Zero telemetry or logging:** Never collects analytics or records keystrokes, clipboard items, or API keys.
- **Memory-safe core:** Built in Rust with unsafe code forbidden across all logic crates.
- **No hidden network calls:** Optional online tools run only when you tap them explicitly.

---

## Architecture

| Layer | Component | Responsibility |
|---|---|---|
| **Rust Core** (`crates/`) | `keyforge-core` | Adaptive spatial hitboxes, tap-vs-glide disambiguation, geometric swipe decoding, URL/code suppression, local undo ring |
| | `keyforge-lm` | Memory-mapped `KFD1` 45k dictionary, extension-private SQLite personal dictionary (`user_dict.sqlite`: 5k words, 2k bigrams, 500 swipe templates), offline POS/grammar reranking, guarded retroactive repair |
| | `keyforge-utils` | Offline CLDR emoji search, prefix-trie text expander (`//iso`, `//date`, `//time`), inline `=` calculator/unit/timezone engine, OTP/secret detection |
| | `keyforge-ffi` | `catch_unwind`-wrapped C ABI boundary built into `KeyForgeFFI.xcframework` with `-DSQLITE_OMIT_LOAD_EXTENSION=1` |
| **iOS Shell** (`ios/`) | `KeyForgeKeyboard` | UIKit `UIInputViewController` extension with sculpted keycaps, swipe trails, flick symbols, spacebar trackpad, and optional Full Access drawers |
| | `KeyForgeApp` | SwiftUI settings studio, live keyboard preview, guided setup sandbox, and custom `.txt` wordlist compiler |

---

## Privacy

KeyForge works offline with **Allow Full Access** turned OFF. Optional Full Access features (Wikipedia search, BYOK Giphy, clipboard capture, and opt-in BYOK AI/MCP webhooks) never run in the background and require explicit user action.

Read the full breakdown in [PRIVACY.md](PRIVACY.md).

---

## Install Early with Sideloadly

Before App Store release, test KeyForge on an iPhone by sideloading an `.ipa` with [Sideloadly](https://sideloadly.io) on macOS or Windows:

1. **Get the `.ipa`:** Download `KeyForge.ipa` from [Releases](https://github.com/joshuadsutcliff/keyforge/releases) (when published) or archive in Xcode and export an unsigned `.ipa`.
2. **Connect your iPhone:** Plug your iPhone into your Mac or PC over USB, unlock it, and tap **Trust**.
3. **Sideload:** Open Sideloadly, drag `KeyForge.ipa` into the IPA box, enter your Apple ID, and click **Start**.
   - *Free Apple ID note:* KeyForge ships both the host app and the keyboard extension, using 2 of Apple's 3 active free-account app slots and renewing every 7 days (Sideloadly's Wi-Fi refresh handles renewal automatically).
4. **Trust & enable on iPhone:**
   - Enable **Developer Mode** under `Settings -> Privacy & Security -> Developer Mode` (reboot if prompted).
   - Trust your signing certificate under `Settings -> General -> VPN & Device Management`.
   - Add the keyboard under `Settings -> General -> Keyboard -> Keyboards -> Add New Keyboard -> KeyForge` (optionally toggle **Allow Full Access** for Wikipedia, GIFs, Clipboard, and AI tools).

## Build from Source

Prerequisites: Rust (`aarch64-apple-ios` and `aarch64-apple-ios-sim` targets), Xcode, and XcodeGen (`brew install xcodegen`).

```bash
cargo test --workspace
./scripts/build-ios-rust.sh
cd ios && xcodegen generate
open KeyForge.xcodeproj
```

See [docs/APP-STORE-PREFLIGHT.md](docs/APP-STORE-PREFLIGHT.md) for the App Store review and physical-device verification checklist.

---

## License

MIT (see `Cargo.toml`).

<!-- MARKDOWN LINKS & IMAGES -->
[status-shield]: https://img.shields.io/badge/status-pre--release-0A84FF
[license-shield]: https://img.shields.io/badge/license-MIT-green
[license-anchor]: #license
[platform-shield]: https://img.shields.io/badge/platform-iOS-lightgrey
[install-anchor]: #install-early-with-sideloadly
[rust-shield]: https://img.shields.io/badge/rust-edition%202024-orange
[build-anchor]: #build-from-source
