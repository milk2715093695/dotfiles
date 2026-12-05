# 合并字体：WezTerm 用 NF Medium，Rime 用 NF SemiBold
MERGED_FONT_ASSETS="JBWenKaiNF-Medium.ttf JBWenKaiNF-SemiBold.ttf"
MERGED_FONT_LICENSES="JetBrainsMono-OFL.txt LXGWWenKai-OFL.txt"
MERGED_FONT_URL="https://github.com/milk2715093695/font-merge/releases/latest/download"

get_merged_font_dir() {
    case "${DEPLOY_PLATFORM:-}" in
        macos) printf '%s\n' "$HOME/Library/Fonts" ;;
        termux) return 1 ;;
        *) printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/fonts" ;;
    esac
}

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

check_merged_fonts_available() {
    local font_dir asset

    font_dir="$(get_merged_font_dir)" || return 0
    for asset in $MERGED_FONT_ASSETS; do
        [ -f "$font_dir/$asset" ] || return 1
    done
}

install_merged_fonts() {
    local font_dir sums asset expected_sha actual_sha target tmp_dir license updated=0

    font_dir="$(get_merged_font_dir)" || {
        skip_msg "Termux 跳过合并字体"
        return 0
    }

    if ! sums="$(curl -fsSL "$MERGED_FONT_URL/SHA256SUMS" 2>/dev/null)"; then
        warn "无法获取合并字体校验和，保留现有字体"
        return 0
    fi

    if ! mkdir -p "$font_dir"; then
        return 1
    fi

    for asset in $MERGED_FONT_ASSETS; do
        expected_sha="$(printf '%s\n' "$sums" | awk -v name="$asset" '$2 == name { print $1; exit }')"
        if [ -z "$expected_sha" ]; then
            error "校验和列表中没有 $asset"
            return 1
        fi

        target="$font_dir/$asset"
        if [ -f "$target" ] && [ "$(merged_font_sha256 "$target")" = "$expected_sha" ]; then
            continue
        fi

        tmp_dir="$(mktemp -d)" || return 1

        if ! curl -fsSL "$MERGED_FONT_URL/$asset" -o "$tmp_dir/$asset"; then
            warn "下载 $asset 失败，保留现有字体"
            rm -rf "$tmp_dir"
            continue
        fi

        actual_sha="$(merged_font_sha256 "$tmp_dir/$asset")" || {
            rm -rf "$tmp_dir"
            return 1
        }
        if [ "$actual_sha" != "$expected_sha" ]; then
            error "字体校验失败：$asset 期望 $expected_sha，实际 $actual_sha"
            rm -rf "$tmp_dir"
            return 1
        fi

        mv -f "$tmp_dir/$asset" "$target"
        chmod 644 "$target"
        rm -rf "$tmp_dir"
        updated=1
        success "字体已更新：$target"
    done

    if [ "$updated" -eq 0 ]; then
        skip_msg "合并字体已是最新"
        return 0
    fi

    tmp_dir="$(mktemp -d)" || return 1
    for license in $MERGED_FONT_LICENSES; do
        if curl -fsSL "$MERGED_FONT_URL/$license" -o "$tmp_dir/$license" 2>/dev/null; then
            mv -f "$tmp_dir/$license" "$font_dir/$license"
            chmod 644 "$font_dir/$license"
        else
            warn "下载 $license 失败，请自行保留许可文件"
        fi
    done
    rm -rf "$tmp_dir"

    if command -v fc-cache >/dev/null 2>&1; then
        fc-cache -f >/dev/null 2>&1 || warn "fc-cache 执行失败，字体可能尚未生效"
    fi
}

update_merged_fonts() {
    install_merged_fonts
}

# 检查常用字体配置单元是否可用
check_fonts_available() {
    check_software_keys_available font.monaspace-nerd font.noto-sans-symbols-2 &&
        check_merged_fonts_available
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
    install_monaspace_nerd_font
    install_noto_sans_symbols_2
    install_merged_fonts
}
