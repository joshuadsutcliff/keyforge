# KeyForge

Privacy-first, offline-first custom iOS keyboard with a Rust core (`#![forbid(unsafe_code)]` on all logic crates) and a thin native UIKit/SwiftUI shell.

## Architecture

- **Rust Core (`crates/`):**
  - `keyforge-core`: Adaptive spatial hitboxes, tap-vs-glide disambiguation, geometric swipe decoding with double-letter dwell scoring, URL/code suppression, and local undo ring.
  - `keyforge-lm`: Memory-mapped `KFD1` 45k frequency-ranked dictionary, extension-private SQLite personal dictionary (`user_dict.sqlite`, 5,000-word LRU, 2,000-bigram LRU, 500 swipe templates), offline POS/contextual grammar reranking, and guarded retroactive repair.
  - `keyforge-utils`: Offline CLDR emoji search and prediction, prefix-trie text expander (`//iso`, `//date`, `//time`, custom snippets), inline `=` calculator/unit/timezone engine, and OTP/secret detection.
  - `keyforge-ffi`: Isolated C ABI boundary wrapped in `catch_unwind`, built into `KeyForgeFFI.xcframework` with `-DSQLITE_OMIT_LOAD_EXTENSION=1`.
- **iOS Shell (`ios/`):**
  - `KeyForgeKeyboard`: UIKit `UIInputViewController` extension with sculpted 2.5D/3D mechanical keycaps (`KeyCapButton`), customizable swipe trails, per-key flick symbols, `.` quick-symbol popup, spacebar trackpad, and optional Full Access drawers (Wikipedia reference cards, Giphy GIFs, explicit clipboard capture, and BYOK AI transforms).
  - `KeyForgeApp`: SwiftUI settings studio, live keyboard preview, guided setup sandbox, and custom `.txt` wordlist compiler.

## Building From Source

Prerequisites: Rust (`aarch64-apple-ios`, `aarch64-apple-ios-sim`), Xcode, and XcodeGen (`brew install xcodegen`).

```bash
cargo test --workspace
./scripts/build-ios-rust.sh
cd ios && xcodegen generate
open KeyForge.xcodeproj
```

## Installing Early with Sideloadly (macOS / Windows)

If you want to test KeyForge on your iPhone before App Store release, you can sideload a `.ipa` build with [Sideloadly](https://sideloadly.io):

1. **Get the `.ipa`:** Download `KeyForge.ipa` from this repository's **Releases** page (or archive in Xcode and export an unsigned `.ipa`).
2. **Connect your iPhone:** Plug your iPhone into your Mac or PC over USB, unlock it, and tap **Trust**.
3. **Sideload:** Open Sideloadly, drag `KeyForge.ipa` into the IPA box, enter your Apple ID, and click **Start**.
   - *Free Apple ID note:* KeyForge includes both the host app and the keyboard extension, which uses 2 of Apple's 3 active free-account app slots and renews every 7 days (Sideloadly's Wi-Fi refresh handles this automatically).
4. **Trust & enable on iPhone:**
   - Turn on **Developer Mode** under `Settings -> Privacy & Security -> Developer Mode` (reboot if prompted).
   - Trust your signing certificate under `Settings -> General -> VPN & Device Management`.
   - Enable the keyboard under `Settings -> General -> Keyboard -> Keyboards -> Add New Keyboard -> KeyForge` (optionally toggle **Allow Full Access** for GIFs, Wikipedia Search, Clipboard, and AI tools).

## Privacy

KeyForge works offline with **Allow Full Access** turned OFF. See [PRIVACY.md](PRIVACY.md) for full details on local storage and optional Full Access features.
