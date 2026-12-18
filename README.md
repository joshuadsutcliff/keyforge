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

## Privacy

KeyForge works offline with **Allow Full Access** turned OFF. See [PRIVACY.md](PRIVACY.md) for full details on local storage and optional Full Access features.
