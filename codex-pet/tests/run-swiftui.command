#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
source scripts/swift-sources.sh
fixture_dir="$(mktemp -d)"
trap 'rm -rf -- "$fixture_dir"' EXIT
mkdir -p "$fixture_dir/runtime" "$fixture_dir/history" "$fixture_dir/codex"
chmod 700 "$fixture_dir/runtime"
cargo build --locked --manifest-path codex-pet/Cargo.toml
cp codex-pet/target/debug/codex-pet-core "$fixture_dir/"
cp codex-pet/tests/routes.py "$fixture_dir/codex-fixture"
chmod 700 "$fixture_dir/codex-fixture"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path .build/module-cache \
    $swift_library_sources codex-pet/tests/swiftui/main.swift -framework AppKit -framework AVFoundation \
    -framework CoreImage -framework Metal -lsqlite3 -o "$fixture_dir/swiftui-test"
BAILONG_CODEX_BIN="$fixture_dir/codex-fixture" BAILONG_DATA_DIR="$fixture_dir/history" \
    CODEX_HOME="$fixture_dir/codex" CODEX_PET_RUNTIME="$fixture_dir/runtime" "$fixture_dir/swiftui-test"
