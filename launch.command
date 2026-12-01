#!/bin/zsh
set -eu
cd "${0:A:h}"
if (( $# == 0 )) && [[ -t 0 && -t 1 ]]; then export BAILONG_INTERACTIVE="${BAILONG_INTERACTIVE:-1}"; fi
source scripts/terminal-ui.sh
source scripts/build-preflight.sh
source scripts/build-options.sh
bailong_entry=launch; bailong_entry_command=launch.command
bailong_parse_options "$@"
version="$(<VERSION)"
output="$PWD/dist/$version/$target_arch"
case "${BAILONG_BUILD_PROFILE:-auto}" in
    auto) ;;
    full|glass|plain) output="$output/$BAILONG_BUILD_PROFILE" ;;
    *) bailong_usage_error "未知档位：$BAILONG_BUILD_PROFILE" ;;
esac
app="$output/白龙桌宠Swift.app"
if [[ ! -d "$app" ]]; then
    bailong_header "打开应用" "$target_arch"
    print -r -- "应用：$app"
    print -u2 "未找到此应用。先构建：./build.command $target_arch"
    print -u2 '中文环境教程：https://developer.apple.com/cn/documentation/xcode/installing-the-command-line-tools'
    exit 1
fi
plist="$app/Contents/Info.plist"
# 正式版和旧版应用只带部分构建字段。
bundle_field() {
    local value
    if value="$(/usr/bin/plutil -extract "$1" raw -o - "$plist" 2>/dev/null)"; then print -r -- "$value"; fi
}
version="$(bundle_field BailongVersion)"
if [[ -z "$version" ]]; then version="$(bundle_field CFBundleShortVersionString)"; fi
if [[ -z "$version" ]]; then bailong_error "无法从应用读取版本：$plist"; exit 1; fi
bailong_build_commit="$(bundle_field BailongLocalBuildCommit)"
bailong_build_branch="$(bundle_field BailongLocalBuildBranch)"
bailong_build_dirty=0
if [[ "$(bundle_field BailongLocalBuildDirty)" == true ]]; then bailong_build_dirty=1; fi
if [[ "$(bundle_field BailongReleaseBuild)" == true ]]; then bailong_release_build=1; fi
bailong_header "打开应用" "$target_arch" "$(bailong_source_label)" "$version"
print -r -- "应用：$app"
open "$app"
bailong_ok "已提交打开请求"
