#!/bin/zsh
set -eu
cd "${0:A:h}/codex-pet"
cargo build --locked --target-dir target
install -m 644 install-hooks.py target/debug/install-hooks.py
xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 macos/*.swift -o target/debug/CodexPetBubble
