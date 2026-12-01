# 共用 Cargo 缓存，随主程序构建相同架构的核心。
bailong_build_pet_core() {
    local destination="$1" triple
    if ! command -v cargo >/dev/null; then
        bailong_error "请安装 Rust 1.89 或更高版本（含 Cargo），再运行构建。"
        return 1
    fi
    case "$target_arch" in
        arm64) triple=aarch64-apple-darwin ;;
        x86_64) triple=x86_64-apple-darwin ;;
        *) bailong_error "Rust core 不支持该架构：$target_arch"; return 1 ;;
    esac
    MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --locked --release --manifest-path codex-pet/Cargo.toml \
        --target "$triple" --target-dir .build/pet-core
    mkdir -p "$destination"
    install -m 755 ".build/pet-core/$triple/release/codex-pet-core" "$destination/codex-pet-core"
}
