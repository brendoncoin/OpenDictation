#!/bin/sh
# Build the CPU engine and its speech detector. The English model is optional in Settings.
set -eu
cd "$(dirname "$0")/.."
revision=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
src=deps/tinyasr
resources="$src/TinyASR"
if ! command -v cargo >/dev/null; then
    # Some macOS environments have a Rust toolchain but no rustup shims on PATH.
    export PATH="$HOME/.cargo/bin:$HOME/.rustup/toolchains/stable-aarch64-apple-darwin/bin:$PATH"
fi
if ! command -v cargo >/dev/null; then
    echo "TinyASR requires Rust and Cargo (stable). Install Rust via https://rustup.rs/." >&2
    exit 1
fi
if [ ! -d "$src/.git" ]; then
    git init -q "$src"
    git -C "$src" remote add origin https://github.com/dkaraush/tinyasr.git
fi
# Avoid downloading the full collection of language packs.
if [ "$(git -C "$src" rev-parse --verify HEAD 2>/dev/null || true)" != "$revision" ]; then
    git -C "$src" sparse-checkout set --no-cone '/src/' '/include/' '/Cargo.toml' '/LICENSE' \
        '/models/silero_vad.onnx.gz'
    git -C "$src" fetch --depth=1 --filter=blob:none origin "$revision"
    git -C "$src" checkout --detach "$revision"
fi

MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --offline --release --features c-api --lib \
    --manifest-path "$src/Cargo.toml" --target-dir "$src/target"
cat > "$src/include/module.modulemap" <<'MODULE'
module CTinyASR {
    header "tinyasr.h"
    link "tinyasr"
    export *
}
MODULE
mkdir -p "$resources"
gzip -dc "$src/models/silero_vad.onnx.gz" > "$resources/silero_vad.onnx"
cp "$src/LICENSE" "$resources/TinyASR-LICENSE.txt"
cp Scripts/Silero-LICENSE.txt "$resources/"
