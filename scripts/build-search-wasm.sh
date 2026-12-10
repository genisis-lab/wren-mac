#!/bin/sh
# Build Wren's search parser (engine/search) as WebAssembly for the web's server, genisis-lab/mail, which loads it
# as src/server/mail/wren-search.wasm. Run it after changing how a search is read, and commit the file there too,
# so the Mac and the web read searches the same way.
#   scripts/build-search-wasm.sh                      writes engine/build/wren-search.wasm
#   scripts/build-search-wasm.sh ../mail/src/server/mail/wren-search.wasm
# Needs Rust (https://rustup.rs); the wasm32-unknown-unknown target is added if it's missing.
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.cargo/bin:$PATH"
rustup target list --installed 2>/dev/null | grep -qx wasm32-unknown-unknown || rustup target add wasm32-unknown-unknown
cargo rustc --manifest-path engine/search/Cargo.toml --release --target wasm32-unknown-unknown --crate-type cdylib
mkdir -p engine/build
cp engine/search/target/wasm32-unknown-unknown/release/wren_search.wasm engine/build/wren-search.wasm
if [ -n "${1:-}" ]; then cp engine/build/wren-search.wasm "$1"; fi
echo "Built ${1:-engine/build/wren-search.wasm} ($(wc -c < engine/build/wren-search.wasm) bytes)"
