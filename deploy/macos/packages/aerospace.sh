# 检查 Aerospace 命令是否可用
check_aerospace_available() {
    check_software_available window.aerospace
}

# 安装 Aerospace 窗口管理栈
install_aerospace_window_stack() {
    if ! command -v brew >/dev/null 2>&1; then
        error "未找到 Homebrew，请先安装 Homebrew。"
        return 1
    fi

    if ! brew tap | grep -Fxq "FelixKratz/formulae"; then
        if prompt_install_confirm "是否添加 Aerospace 相关 Homebrew tap？"; then
            step "添加 Aerospace 相关 Homebrew tap"
            brew tap FelixKratz/formulae
        else
            skip_msg "跳过 Aerospace 相关 Homebrew tap 添加"
            return
        fi
    fi

    install_software_key window.aerospace
}

# 按刘海安全区归一化顶部外边距
# 6 = 刘海屏（safeAreaTop=32）下的值；非刘海屏得到 38。
adjust_aerospace_top_for_notch() {
    local generated="$REPO_ROOT/generated/aerospace/aerospace.toml"
    local safe_top outer_top

    safe_top="$(/usr/bin/osascript -l JavaScript \
        -e 'ObjC.import("AppKit"); $.NSScreen.mainScreen.safeAreaInsets.top' \
        2>/dev/null || true)"
    safe_top="${safe_top%%.*}"
    case "$safe_top" in
        ''|*[!0-9]*) safe_top=0 ;;
    esac

    outer_top=$((6 + 32 - safe_top))
    if [ "$outer_top" -lt 0 ]; then
        outer_top=0
    fi

    if [ -f "$generated" ]; then
        sed -i '' -E \
            "s/^([[:space:]]*outer\.top[[:space:]]*=[[:space:]]*)[0-9]+([[:space:]]*)$/\1${outer_top}\2/" \
            "$generated"
    fi

    info "AeroSpace outer.top = 6 + (32 - ${safe_top}) = ${outer_top}"
}

# 渲染 Aerospace 窗口管理栈配置
render_aerospace_window_stack_config() {
    step "渲染 Aerospace 配置"
    render_config_file "$REPO_ROOT/aerospace/aerospace.toml" \
                       "$REPO_ROOT/generated/aerospace/aerospace.toml"
    adjust_aerospace_top_for_notch
}

# 链接 Aerospace 窗口管理栈配置
link_aerospace_window_stack_config() {
    link_item "$HOME/.config/aerospace" "$REPO_ROOT/generated/aerospace"
    link_item "$HOME/.config/borders" "$REPO_ROOT/borders"
}
