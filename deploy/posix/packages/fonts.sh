# 合并字体（JetBrains Mono NFM + LXGW WenKai Mono，仅 WezTerm 使用）
# 发布在 milk2715093695/font-merge，每次部署读取 latest 的 SHA256SUMS 判断是否需要更新
WEZTERM_MERGED_FONT_ASSET="JBWenKaiMonoNFM-Medium.ttf"
WEZTERM_MERGED_FONT_LICENSES="JetBrainsMono-OFL.txt LXGWWenKai-OFL.txt"
WEZTERM_MERGED_FONT_URL="https://github.com/milk2715093695/font-merge/releases/latest/download"

# 合并字体安装目录；Termux 不部署 WezTerm，返回失败表示不需要安装
get_wezterm_merged_font_dir() {
    case "${DEPLOY_PLATFORM:-}" in
        macos) printf '%s\n' "$HOME/Library/Fonts" ;;
        termux) return 1 ;;
        *) printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/fonts" ;;
    esac
}

# 计算文件 sha256；macOS 用 shasum，Linux/Termux 用 sha256sum
merged_font_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        error "需要 sha256sum 或 shasum 校验合并字体"
        return 1
    fi
}

# 检查合并字体是否已安装
check_wezterm_merged_font_available() {
    local font_dir

    font_dir="$(get_wezterm_merged_font_dir)" || return 0
    [ -f "$font_dir/$WEZTERM_MERGED_FONT_ASSET" ]
}

# 安装或更新合并字体：与 release 最新 SHA256SUMS 比对，一致则跳过
install_wezterm_merged_font() {
    local font_dir sums expected_sha actual_sha target tmp_dir license

    font_dir="$(get_wezterm_merged_font_dir)" || {
        skip_msg "Termux 不部署 WezTerm，跳过合并字体"
        return 0
    }

    if ! sums="$(curl -fsSL "$WEZTERM_MERGED_FONT_URL/SHA256SUMS" 2>/dev/null)"; then
        warn "无法获取合并字体校验和，保留现有字体"
        return 0
    fi

    expected_sha="$(printf '%s\n' "$sums" | awk -v name="$WEZTERM_MERGED_FONT_ASSET" '$2 == name { print $1; exit }')"
    if [ -z "$expected_sha" ]; then
        warn "校验和列表中没有 $WEZTERM_MERGED_FONT_ASSET，保留现有字体"
        return 0
    fi

    target="$font_dir/$WEZTERM_MERGED_FONT_ASSET"
    if [ -f "$target" ] && [ "$(merged_font_sha256 "$target")" = "$expected_sha" ]; then
        skip_msg "合并字体已是最新"
        return 0
    fi

    tmp_dir="$(mktemp -d)" || return 1

    if ! curl -fsSL "$WEZTERM_MERGED_FONT_URL/$WEZTERM_MERGED_FONT_ASSET" -o "$tmp_dir/$WEZTERM_MERGED_FONT_ASSET"; then
        warn "下载合并字体失败，保留现有字体"
        rm -rf "$tmp_dir"
        return 0
    fi

    actual_sha="$(merged_font_sha256 "$tmp_dir/$WEZTERM_MERGED_FONT_ASSET")" || {
        rm -rf "$tmp_dir"
        return 1
    }
    if [ "$actual_sha" != "$expected_sha" ]; then
        error "合并字体校验失败：期望 $expected_sha，实际 $actual_sha"
        rm -rf "$tmp_dir"
        return 1
    fi

    if ! mkdir -p "$font_dir"; then
        rm -rf "$tmp_dir"
        return 1
    fi

    # 字体只内嵌 OFL 声明，需随字体一起安装许可全文
    for license in $WEZTERM_MERGED_FONT_LICENSES; do
        curl -fsSL "$WEZTERM_MERGED_FONT_URL/$license" -o "$tmp_dir/$license" 2>/dev/null ||
            warn "下载 $license 失败，请自行保留许可文件"
    done

    mv -f "$tmp_dir/$WEZTERM_MERGED_FONT_ASSET" "$target"
    chmod 644 "$target"
    for license in $WEZTERM_MERGED_FONT_LICENSES; do
        if [ -f "$tmp_dir/$license" ]; then
            mv -f "$tmp_dir/$license" "$font_dir/$license"
            chmod 644 "$font_dir/$license"
        fi
    done
    rm -rf "$tmp_dir"

    if command -v fc-cache >/dev/null 2>&1; then
        fc-cache -f >/dev/null 2>&1 || warn "fc-cache 执行失败，字体可能尚未生效"
    fi

    success "合并字体已更新：$target"
}

# 每次部署检查合并字体是否有新版本
update_wezterm_merged_font() {
    install_wezterm_merged_font
}

# 检查常用字体配置单元是否可用
check_fonts_available() {
    check_software_keys_available font.jetbrains-mono font.monaspace-nerd font.noto-sans-symbols-2 &&
        check_wezterm_merged_font_available
}

# 安装 JetBrains Mono 字体
install_jetbrains_mono() {
    if check_software_available font.jetbrains-mono; then
        skip_msg "JetBrains Mono 已安装"
        return
    fi

    install_software_key font.jetbrains-mono
}

# 安装 Monaspace Nerd Font 字体
install_monaspace_nerd_font() {
    if check_software_available font.monaspace-nerd; then
        skip_msg "Monaspace Nerd Font 已安装"
        return
    fi

    install_software_key font.monaspace-nerd
}

# 安装 Noto Sans Symbols 2 字体
install_noto_sans_symbols_2() {
    if check_software_available font.noto-sans-symbols-2; then
        skip_msg "Noto Sans Symbols 2 已安装"
        return
    fi

    install_software_key font.noto-sans-symbols-2
}

# 安装全部常用字体
install_fonts() {
    install_jetbrains_mono
    install_monaspace_nerd_font
    install_noto_sans_symbols_2
    install_wezterm_merged_font
}
