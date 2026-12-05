# Rime 配置单元（当前仅 macOS 有运行时）

rime_squirrel_binary() {
    local app
    for app in "/Library/Input Methods/Squirrel.app" "/Applications/Squirrel.app"; do
        if [ -x "$app/Contents/MacOS/Squirrel" ]; then
            printf '%s\n' "$app/Contents/MacOS/Squirrel"
            return 0
        fi
    done
    return 1
}

check_rime_available() {
    [ "${DEPLOY_PLATFORM:-}" = "macos" ] || return 1
    rime_squirrel_binary >/dev/null
}

install_rime() {
    install_software_key rime.squirrel || return 1
    rime_repair_squirrel_app
}

rime_repair_squirrel_app() {
    local binary app shared
    binary="$(rime_squirrel_binary)" || return 0
    app="$(cd "$(dirname "$binary")/../.." && pwd)"
    shared="$app/Contents/SharedSupport"

    if [ -e "$shared/build" ] || [ -e "$shared/installation.yaml" ] || [ -e "$shared/user.yaml" ]; then
        step "清理 Squirrel.app 内的安装残留"
        sudo rm -rf "$shared/build" "$shared/installation.yaml" "$shared/user.yaml" || {
            warn "清理失败，请手动删除：$shared"
            return 1
        }
    fi

    if ! codesign --verify --strict "$app" >/dev/null 2>&1; then
        warn "Squirrel 签名校验失败"
        return 1
    fi
}

prepare_rime_config() {
    if [ -e "$REPO_ROOT/rime/config/.git" ]; then
        return 0
    fi

    step "初始化 Rime 配置子模块"
    git -C "$REPO_ROOT" submodule update --init rime/config || {
        error "Rime 配置子模块初始化失败"
        return 1
    }
}

render_rime_config() {
    local config_dir="$REPO_ROOT/rime/config"
    local local_dir="$REPO_ROOT/rime/local"
    local output_dir="$REPO_ROOT/generated/rime"

    if [ ! -f "$config_dir/scripts/render.sh" ]; then
        error "缺少 Rime 配置子模块：$config_dir"
        return 1
    fi

    if [ ! -d "$local_dir" ]; then
        error "缺少 Rime 私有层：$local_dir"
        return 1
    fi

    command -v python3 >/dev/null 2>&1 || {
        error "缺少 python3"
        return 1
    }

    command -v rsync >/dev/null 2>&1 || {
        error "缺少 rsync"
        return 1
    }

    step "更新 Rime 词库"
    python3 "$config_dir/scripts/fetch-dicts.py" || {
        error "Rime 词库更新失败"
        return 1
    }

    step "渲染 Rime 用户目录"
    sh "$config_dir/scripts/render.sh" "$local_dir" "$output_dir"
}

link_rime_config() {
    link_item "$HOME/Library/Rime" "$REPO_ROOT/generated/rime"
}

update_rime_config() {
    local squirrel config_dir="$REPO_ROOT/rime/config"

    if squirrel="$(rime_squirrel_binary)"; then
        step "重载 Squirrel"
        "$squirrel" --reload || warn "Squirrel 重载失败，请手动重启输入法"
    fi

    step "校验 Rime 构建"
    RIME_USER_DIR="$REPO_ROOT/generated/rime" \
        sh "$config_dir/scripts/verify.sh" --build || {
        warn "Rime 配置校验未通过"
        return 1
    }
}
