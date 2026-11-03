# routeproxy 部署单元（POSIX 公共）
# 平台差异只保留资产后缀和服务/自启钩子。

ROUTEPROXY_RELEASE_REPO="${ROUTEPROXY_RELEASE_REPO:-milk2715093695/routeproxy}"
ROUTEPROXY_VERSION_FILE="${ROUTEPROXY_VERSION_FILE:-$REPO_ROOT/routeproxy/VERSION}"
ROUTEPROXY_BIN="$HOME/.local/bin/routeproxy"

routeproxy_version() {
    local version

    version="$(tr -d '[:space:]' < "$ROUTEPROXY_VERSION_FILE")"
    if [ -z "$version" ]; then
        error "routeproxy/VERSION 为空"
        return 1
    fi
    printf '%s\n' "$version"
}

# 资产名由平台后缀拼出；其余发布流程共用。
routeproxy_asset_name() {
    local version="$1"

    if [ -z "${ROUTEPROXY_ASSET_SUFFIX:-}" ]; then
        error "routeproxy: ROUTEPROXY_ASSET_SUFFIX 未设置"
        return 1
    fi
    printf 'routeproxy-%s-%s.tar.gz\n' "$version" "$ROUTEPROXY_ASSET_SUFFIX"
}

check_routeproxy_available() {
    local expected
    local installed

    [ -x "$ROUTEPROXY_BIN" ] || return 1

    expected="$(routeproxy_version)" || return 1
    installed="$("$ROUTEPROXY_BIN" version 2>/dev/null | awk '{print $2}')" || return 1
    [ "$installed" = "$expected" ]
}

# macOS 用 shasum，Termux 用 sha256sum；统一在这里判断
routeproxy_sha256() {
    local file="$1"

    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$file" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$file" | awk '{print $1}'
    else
        error "需要 sha256sum 或 shasum 校验 routeproxy 资产"
        return 1
    fi
}

# 安装到同目录临时文件，校验通过后再原子替换；失败保留旧二进制。
install_routeproxy_binary() {
    local source="$1"
    local version="$2"
    local tmp="$ROUTEPROXY_BIN.tmp.$$"
    local installed

    install -m 0755 "$source" "$tmp" || {
        error "安装 routeproxy 二进制失败"
        rm -f "$tmp"
        return 1
    }
    installed="$("$tmp" version 2>/dev/null | awk '{print $2}')" || installed=""
    if [ "$installed" != "$version" ]; then
        error "routeproxy 版本校验失败：期望 $version，实际 ${installed:-<unknown>}"
        rm -f "$tmp"
        return 1
    fi
    if ! mv -f "$tmp" "$ROUTEPROXY_BIN"; then
        error "替换 routeproxy 二进制失败"
        rm -f "$tmp"
        return 1
    fi
}

install_routeproxy() {
    local version
    local asset
    local base_url
    local tmp_dir
    local expected_sha
    local actual_sha
    local extracted

    version="$(routeproxy_version)" || return 1
    asset="$(routeproxy_asset_name "$version")" || return 1
    mkdir -p "$(dirname "$ROUTEPROXY_BIN")"

    base_url="https://github.com/${ROUTEPROXY_RELEASE_REPO}/releases/download/routeproxy-v${version}"
    tmp_dir="$(mktemp -d)" || {
        error "创建 routeproxy 临时目录失败"
        return 1
    }

    step "下载 routeproxy $version"
    if ! curl -fL --proto '=https' --max-time 300 --retry 3 --connect-timeout 10 "$base_url/$asset" -o "$tmp_dir/$asset"; then
        error "下载 $asset 失败（tag: routeproxy-v$version）"
        rm -rf "$tmp_dir"
        return 1
    fi
    if ! curl -fL --proto '=https' --max-time 60 --retry 3 --connect-timeout 10 "$base_url/SHA256SUMS" -o "$tmp_dir/SHA256SUMS"; then
        error "下载 routeproxy SHA256SUMS 失败"
        rm -rf "$tmp_dir"
        return 1
    fi

    expected_sha="$(awk -v name="$asset" '$2 == name || $2 == "*" name { print $1; exit }' "$tmp_dir/SHA256SUMS")"
    actual_sha="$(routeproxy_sha256 "$tmp_dir/$asset")" || {
        rm -rf "$tmp_dir"
        return 1
    }
    if [ -z "$expected_sha" ] || [ "$expected_sha" != "$actual_sha" ]; then
        error "routeproxy 校验失败：期望 ${expected_sha:-<missing>}，实际 $actual_sha"
        rm -rf "$tmp_dir"
        return 1
    fi

    tar -xzf "$tmp_dir/$asset" -C "$tmp_dir" || {
        error "解压 $asset 失败"
        rm -rf "$tmp_dir"
        return 1
    }
    extracted="$tmp_dir/routeproxy"
    if [ ! -x "$extracted" ]; then
        extracted="$(find "$tmp_dir" -type f -name routeproxy -print | sed -n '1p')"
    fi
    if [ -z "$extracted" ] || [ ! -x "$extracted" ]; then
        error "发布包中没有找到 routeproxy 二进制"
        rm -rf "$tmp_dir"
        return 1
    fi

    # Release 资产可能被错误重发；先在临时文件校验版本，再原子替换。
    install_routeproxy_binary "$extracted" "$version" || {
        rm -rf "$tmp_dir"
        return 1
    }

    rm -rf "$tmp_dir"
    success "已安装 routeproxy $version（$ROUTEPROXY_BIN）"
}

render_routeproxy_config() {
    local generated_dir

    git -C "$REPO_ROOT" submodule update --init routeproxy/upstream/gfw-pac || {
        error "routeproxy/gfw-pac 子模块初始化失败"
        return 1
    }

    generated_dir="$REPO_ROOT/generated/routeproxy"
    mkdir -p "$generated_dir"

    if ! sed "s|__HOME__|$HOME|g" "$REPO_ROOT/routeproxy/config/posix.toml" > "$generated_dir/config.toml"; then
        error "渲染 routeproxy 配置失败"
        return 1
    fi

    # overrides 只在生成时作为输入，不复制到 generated/；
    # config 不传 overrides，最终 rules.toml 是唯一运行时输入。
    render_routeproxy_rules \
        "$ROUTEPROXY_BIN" \
        "$REPO_ROOT/routeproxy/upstream/gfw-pac" \
        "$REPO_ROOT/routeproxy/rules/user-overrides" \
        "$generated_dir/rules.toml" || return 1
}

link_routeproxy_config() {
    link_item "$HOME/.config/routeproxy" "$REPO_ROOT/generated/routeproxy"
}

# 平台覆盖钩子：服务状态、自启注册、重启提示。
routeproxy_service_running() {
    return 1
}

routeproxy_register_autostart() {
    error "routeproxy: 当前平台未实现自启注册"
    return 1
}

routeproxy_print_restart_hint() {
    step "请重启 routeproxy 以加载新配置"
}

# 服务运行中跳过 doctor 的 listen 检查；未运行则先 doctor 再注册自启。
update_routeproxy_config() {
    if routeproxy_service_running; then
        step "routeproxy 已在运行，跳过 doctor 监听检查"
    else
        "$ROUTEPROXY_BIN" doctor --config "$HOME/.config/routeproxy/config.toml" || return $?
        routeproxy_register_autostart || return 1
    fi

    routeproxy_print_restart_hint
}
