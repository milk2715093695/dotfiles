# 检查 smartdns 是否可用
check_smartdns_available() {
    check_software_available network.smartdns
}

# 安装 smartdns
install_smartdns() {
    install_software_key network.smartdns
}

# 渲染 smartdns 配置与 CN 域名列表
render_smartdns_config() {
    local submodule_dir="$REPO_ROOT/smartdns/dnsmasq-china-list"
    local upstream_file="$submodule_dir/accelerated-domains.china.conf"
    local extra_file="$REPO_ROOT/smartdns/rules/cn-extra-domains.txt"
    local source_config="$REPO_ROOT/smartdns/macos/smartdns.conf"
    local output_dir="$REPO_ROOT/generated/smartdns"
    local list_tmp=""
    local config_tmp=""

    step "渲染 smartdns 配置与 CN 域名列表"

    if [ ! -f "$upstream_file" ]; then
        step "初始化 smartdns 规则子模块"
        git -C "$REPO_ROOT" submodule update --init smartdns/dnsmasq-china-list || {
            error "dnsmasq-china-list 子模块初始化失败"
            return 1
        }
    fi

    if [ ! -f "$upstream_file" ]; then
        error "缺少上游规则文件：$upstream_file"
        return 1
    fi

    if [ ! -f "$source_config" ]; then
        error "缺少 smartdns 源配置：$source_config"
        return 1
    fi

    local brew_prefix
    if ! brew_prefix="$(brew --prefix 2>/dev/null)" || [ -z "$brew_prefix" ]; then
        error "无法读取 Homebrew 前缀"
        return 1
    fi

    mkdir -p "$output_dir" || return 1

    list_tmp="$(mktemp "$output_dir/china-domains.txt.XXXXXX")" || return 1
    config_tmp="$(mktemp "$output_dir/smartdns.conf.XXXXXX")" || {
        rm -f "$list_tmp"
        return 1
    }

    # 提取 server=/domain/... 中的域名，合并本地例外
    if ! {
        sed -n 's/^server=\/\([^\/]*\)\/.*/\1/p' "$upstream_file"
        if [ -f "$extra_file" ]; then
            sed -e 's/[[:space:]]*#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$extra_file"
        fi
    } | tr -d '\r' | tr '[:upper:]' '[:lower:]' | awk 'NF && !seen[$0]++' | LC_ALL=C sort >"$list_tmp"; then
        error "生成 CN 域名列表失败"
        rm -f "$list_tmp" "$config_tmp"
        return 1
    fi

    local count
    local upstream_count
    count="$(wc -l <"$list_tmp" | tr -d '[:space:]')"
    upstream_count="$(grep -c '^server=/' "$upstream_file" || true)"

    if [ "${count:-0}" -lt 50000 ]; then
        error "CN 域名列表过短：$count 条（预期 > 50000）"
        rm -f "$list_tmp" "$config_tmp"
        return 1
    fi

    local required_domain
    for required_domain in bilibili.com qq.com; do
        if ! grep -qx "$required_domain" "$list_tmp"; then
            error "CN 域名列表缺少关键域名：$required_domain"
            rm -f "$list_tmp" "$config_tmp"
            return 1
        fi
    done

    if ! sed "s|__HOMEBREW_PREFIX__|$brew_prefix|g" "$source_config" >"$config_tmp"; then
        error "展开 smartdns 配置失败"
        rm -f "$list_tmp" "$config_tmp"
        return 1
    fi

    if ! mv "$list_tmp" "$output_dir/china-domains.txt" ||
        ! mv "$config_tmp" "$output_dir/smartdns.conf"; then
        error "写入 smartdns 渲染产物失败"
        rm -f "$list_tmp" "$config_tmp"
        return 1
    fi

    chmod 644 "$output_dir/china-domains.txt" "$output_dir/smartdns.conf"

    success "CN 域名列表：$count 条（上游 $upstream_count 条）"
}

# 链接 smartdns 配置与规则列表
link_smartdns_config() {
    local brew_prefix
    if ! brew_prefix="$(brew --prefix 2>/dev/null)" || [ -z "$brew_prefix" ]; then
        error "无法读取 Homebrew 前缀"
        return 1
    fi

    local runtime_dir="$brew_prefix/etc/smartdns"
    local runtime_config="$runtime_dir/smartdns.conf"
    local runtime_list="$runtime_dir/china-domains.txt"
    local generated_config="$REPO_ROOT/generated/smartdns/smartdns.conf"
    local generated_list="$REPO_ROOT/generated/smartdns/china-domains.txt"

    step "链接 smartdns 配置"

    if [ ! -f "$generated_config" ] || [ ! -f "$generated_list" ]; then
        error "缺少 smartdns 渲染产物，请先执行 render 阶段"
        return 1
    fi

    mkdir -p "$runtime_dir" || return 1

    link_item "$runtime_config" "$generated_config" || return 1
    link_item "$runtime_list" "$generated_list" || return 1
}

# 校验配置，并按 --service 策略重启 smartdns 加载新配置
update_smartdns_config() {
    local generated_config="$REPO_ROOT/generated/smartdns/smartdns.conf"
    local service_mode

    step "校验 smartdns 配置"

    if ! smartdns test -c "$generated_config"; then
        error "smartdns 配置测试失败"
        return 1
    fi
    success "smartdns 配置测试通过"

    service_mode="$(get_deploy_service_mode)"

    if [ "$service_mode" = "skip" ]; then
        plain "重启服务以加载新配置：sudo launchctl kickstart -k system/sh.brew.smartdns"
        return 0
    fi

    if [ "$service_mode" = "ask" ] && ! prompt_install_confirm "重启 smartdns 使新配置生效？"; then
        plain "已跳过重启，手动重启：sudo launchctl kickstart -k system/sh.brew.smartdns"
        return 0
    fi

    step "重启 smartdns"

    if ! sudo launchctl kickstart -k system/sh.brew.smartdns; then
        error "smartdns 重启失败"
        plain "若服务未加载，先执行：sudo brew services start smartdns"
        return 1
    fi

    success "smartdns 配置已加载"
}
