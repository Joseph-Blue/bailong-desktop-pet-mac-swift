#!/bin/zsh
set -eu
cd "${0:A:h}"
bin="$PWD/codex-pet/target/debug"
if [[ ! -x "$bin/CodexPetBubble" || ! -x "$bin/codex-pet-core" || ! -r "$bin/install-hooks.py" ]]; then
    print -u2 '先运行 ./build.command 构建桌宠。'
    exit 1
fi
exec "$bin/CodexPetBubble" "$bin/codex-pet-core"
