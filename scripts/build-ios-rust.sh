#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
export IPHONEOS_DEPLOYMENT_TARGET="17.0"
export LIBSQLITE3_FLAGS="-DSQLITE_OMIT_LOAD_EXTENSION=1"
export CFLAGS_aarch64_apple_ios="-DSQLITE_OMIT_LOAD_EXTENSION=1"
export CFLAGS_aarch64_apple_ios_sim="-DSQLITE_OMIT_LOAD_EXTENSION=1"

echo "==> Building keyforge-ffi for aarch64-apple-ios and aarch64-apple-ios-sim (release)..."
cargo build --manifest-path "$ROOT_DIR/Cargo.toml" -p keyforge-ffi --release --target aarch64-apple-ios
cargo build --manifest-path "$ROOT_DIR/Cargo.toml" -p keyforge-ffi --release --target aarch64-apple-ios-sim

OUT_XCFRAMEWORK="$ROOT_DIR/ios/Frameworks/KeyForgeFFI.xcframework"
rm -rf "$OUT_XCFRAMEWORK"
mkdir -p "$ROOT_DIR/ios/Frameworks"

echo "==> Creating KeyForgeFFI.xcframework..."
xcodebuild -create-xcframework \
  -library "$ROOT_DIR/target/aarch64-apple-ios/release/libkeyforge_ffi.a" \
  -headers "$ROOT_DIR/crates/keyforge-ffi/include" \
  -library "$ROOT_DIR/target/aarch64-apple-ios-sim/release/libkeyforge_ffi.a" \
  -headers "$ROOT_DIR/crates/keyforge-ffi/include" \
  -output "$OUT_XCFRAMEWORK"

echo "==> Auditing undefined symbols for Apple Required-Reason APIs..."
for lib in \
  "$ROOT_DIR/target/aarch64-apple-ios/release/libkeyforge_ffi.a" \
  "$ROOT_DIR/target/aarch64-apple-ios-sim/release/libkeyforge_ffi.a"; do
  undef_syms="$({ nm -u "$lib" 2>/dev/null || true; })"
  printf '%s\n' "$undef_syms" \
    | grep -E "stat|mach_absolute_time|NSUserDefaults|statfs|getattrlist|_dlopen|_dlsym" \
    | sort -u | head -n 30 || true
  if printf '%s\n' "$undef_syms" | grep -qE "^[[:space:]]*(_dlopen|_dlsym)[[:space:]]*$"; then
    echo "ERROR: Forbidden dynamic-loading symbols (_dlopen/_dlsym) found in $lib" >&2
    exit 1
  fi
done

echo "==> Done: $OUT_XCFRAMEWORK"
