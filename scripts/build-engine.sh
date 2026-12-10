#!/bin/sh
# Build the Rust engine (engine/) into engine/build/libwren_engine.a, the static library WrenKit links.
#   scripts/build-engine.sh             for this Mac (arm64 and x86_64 in one library), or this machine elsewhere
#   scripts/build-engine.sh --bindings  also write its Swift bindings, after changing what Rust shares with Swift
#                                       (Sources/WrenEngine and Sources/wren_engineFFI; CI checks they're current)
# bundle.sh and CI run it. Run it once before `swift build` or building in Xcode. Needs Rust (https://rustup.rs).
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.cargo/bin:$PATH"
if ! command -v cargo >/dev/null 2>&1; then
  echo "error: Wren's engine needs Rust. Install it from https://rustup.rs, then build again." >&2
  exit 1
fi
manifest=engine/Cargo.toml
out=engine/build
mkdir -p "$out"

case "$(uname -s)" in
  Darwin)
    # The app's lowest macOS, so the linker doesn't warn that the library needs a newer one.
    export MACOSX_DEPLOYMENT_TARGET=14.0
    targets="aarch64-apple-darwin x86_64-apple-darwin"
    installed=$(rustup target list --installed 2>/dev/null || true)
    for target in $targets; do
      echo "$installed" | grep -qx "$target" || rustup target add "$target"
    done
    for target in $targets; do
      cargo build --manifest-path "$manifest" --release --lib --target "$target"
    done
    lipo -create engine/target/aarch64-apple-darwin/release/libwren_engine.a \
      engine/target/x86_64-apple-darwin/release/libwren_engine.a -output "$out/libwren_engine.a.new"
    library=engine/target/aarch64-apple-darwin/release/libwren_engine.dylib
    ;;
  *)
    cargo build --manifest-path "$manifest" --release --lib
    cp engine/target/release/libwren_engine.a "$out/libwren_engine.a.new"
    library=engine/target/release/libwren_engine.so
    ;;
esac
# Replaced only when it changed, so Xcode doesn't relink for nothing.
if cmp -s "$out/libwren_engine.a.new" "$out/libwren_engine.a"; then rm "$out/libwren_engine.a.new"; else mv "$out/libwren_engine.a.new" "$out/libwren_engine.a"; fi

if [ "${1:-}" = "--bindings" ]; then
  rm -rf "$out/swift"
  # uniffi-bindgen reads the crate's metadata from the folder it runs in.
  (cd engine && cargo run --release --features bindgen --bin uniffi-bindgen -- \
    generate --library "../$library" --language swift --no-format --out-dir build/swift)
  mkdir -p Sources/WrenEngine Sources/wren_engineFFI/include
  cp "$out/swift/wren_engine.swift" Sources/WrenEngine/wren_engine.swift
  cp "$out/swift/wren_engineFFI.h" Sources/wren_engineFFI/include/wren_engineFFI.h
  echo "Wrote the Swift bindings"
fi
echo "Built $out/libwren_engine.a"
