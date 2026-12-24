<a id="readme-top"></a>

<div align="center">
  <h1>KeyForge</h1>
  <p><strong>A privacy-first, offline-first custom iOS keyboard with a memory-safe Rust core and native UIKit/SwiftUI shell.</strong></p>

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

1. **Fast offline typing & glide decoding:** Combines adaptive spatial hitboxes, tap-vs-glide disambiguation, geometric swipe decoding with double-letter dwell scoring, URL/code suppression, and a local undo ring.
2. **On-device language model:** Runs a memory-mapped 45k frequency dictionary (`KFD1`), an extension-private SQLite personal dictionary, offline contextual grammar reranking, and guarded retroactive repair.
3. **Built-in offline utilities:** Includes CLDR emoji search, prefix-trie text expansion (`//iso`, `//date`, `//time`, custom snippets), and an inline `=` calculator, unit converter, and timezone engine.
4. **Native tactile iOS shell:** Renders sculpted 2.5D/3D mechanical keycaps (`KeyCapButton`), customizable swipe trails, per-key flick symbols, `.` quick-symbol popups, and a spacebar trackpad.
5. **Optional Full Access drawers (off by default):** Adds explicit-action Wikipedia reference cards, BYOK Giphy GIF search, explicit clipboard capture, and opt-in BYOK AI/MCP transforms with payload previews and OTP/secret detection.

## Why Use KeyForge

- **100% functional offline:** Typing, swipe decoding, personal dictionary learning, emoji search, snippets, and inline math work with **Allow Full Access: OFF** and zero outbound network connections.
- **Zero telemetry or passive keystroke logging:** KeyForge collects no analytics and never writes keystrokes, clipboard entries, dictionary words, or API keys to diagnostics. See [PRIVACY.md](PRIVACY.md).
- **Memory-safe Rust core:** All logic crates enforce `#![forbid(unsafe_code)]` behind a `catch_unwind`-isolated C ABI boundary (`KeyForgeFFI.xcframework`).
- **Explicit opt-in for network tools:** No embedded provider keys and no background requests. Optional Full Access tools run only when you tap them, with per-provider consent and HTTPS-only enforcement.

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
