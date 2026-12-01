#!/bin/zsh
set -eu
cd "${0:A:h}/.."
core="$PWD/target/debug/codex-pet-core"
if [[ ! -x "$core" ]]; then
    print -u2 '请先运行仓库根目录的 ./build.command'
    exit 1
fi
test_dir="$(mktemp -d)"
trap 'rm -rf -- "$test_dir"' EXIT
mkdir "$test_dir/project"
cp install-hooks.py "$test_dir/install-hooks.py"
xcrun swiftc -swift-version 5 macos/CorePipe.swift macos/ProjectHooksView.swift tests/hook_ui.swift -o "$test_dir/hook-ui-test"
CODEX_PET_CLI="$PWD/tests/hook_fixture.py" "$test_dir/hook-ui-test" "$test_dir/project" "$core"
