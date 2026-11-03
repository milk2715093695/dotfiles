# 共享渲染逻辑：用 release 的 rules build/check 生成最终 routeproxy 规则快照。

routeproxy_rules_fail() {
    printf '错误: %s\n' "$*" >&2
    return 1
}

# 参数：
#   $1 binary     routeproxy 可执行文件
#   $2 upstream   gfw-pac 检出目录
#   $3 overrides  个人规则覆盖目录
#   $4 output     最终 rules.toml
render_routeproxy_rules() {
    local binary="$1"
    local upstream="$2"
    local overrides="$3"
    local output="$4"
    local name
    local sha
    local updated_at
    local max_bytes="${ROUTEPROXY_RULES_MAX_BYTES:-4194304}"
    local output_dir
    local tmp
    local summary
    local direct
    local proxy
    local local_tlds
    local cidrs
    local size
    local entry

    [ -n "$binary" ] && [ -n "$upstream" ] && [ -n "$overrides" ] && [ -n "$output" ] ||
        routeproxy_rules_fail "render_routeproxy_rules 参数不完整" || return 1
    [ -x "$binary" ] || routeproxy_rules_fail "routeproxy 不可执行：$binary" || return 1
    [ -d "$upstream" ] || routeproxy_rules_fail "缺少 gfw-pac 目录：$upstream" || return 1
    [ -d "$overrides" ] || routeproxy_rules_fail "缺少 overrides 目录：$overrides" || return 1
    command -v git >/dev/null 2>&1 || routeproxy_rules_fail "需要 git 解析上游提交" || return 1

    for name in direct-domains.txt proxy-domains.txt local-tlds.txt cidrs-cn.txt; do
        [ -f "$upstream/$name" ] || routeproxy_rules_fail "缺少上游文件：$upstream/$name" || return 1
    done

    sha="$(git -C "$upstream" rev-parse HEAD 2>/dev/null)" ||
        routeproxy_rules_fail "无法解析上游提交" || return 1
    case "$sha" in
        ''|*[!0-9a-fA-F]*) routeproxy_rules_fail "上游提交不是 40 位 SHA：$sha" || return 1 ;;
    esac
    [ "${#sha}" -eq 40 ] || routeproxy_rules_fail "上游提交不是 40 位 SHA：$sha" || return 1

    updated_at="$(git -C "$upstream" log -1 --format=%cI 2>/dev/null)" ||
        routeproxy_rules_fail "无法读取上游提交时间" || return 1
    [ -n "$updated_at" ] || routeproxy_rules_fail "上游提交时间为空" || return 1

    case "$max_bytes" in
        ''|*[!0-9]*) routeproxy_rules_fail "ROUTEPROXY_RULES_MAX_BYTES 必须是正整数" || return 1 ;;
    esac
    [ "$max_bytes" -gt 0 ] || routeproxy_rules_fail "ROUTEPROXY_RULES_MAX_BYTES 必须大于 0" || return 1

    [ -L "$output" ] && { routeproxy_rules_fail "规则输出不能是符号链接：$output"; return 1; }
    output_dir="$(dirname "$output")"
    mkdir -p "$output_dir" || routeproxy_rules_fail "创建规则输出目录失败：$output_dir" || return 1

    tmp="$output.tmp.$$"

    # 四类文件都可重复；上游在前，个人覆盖可选。
    # build 负责归一化、去重、direct 精确胜出和原子序列化。
    set -- rules build
    set -- "$@" --direct "$upstream/direct-domains.txt"
    if [ -f "$overrides/direct-domains.txt" ]; then
        set -- "$@" --direct "$overrides/direct-domains.txt"
    fi
    set -- "$@" --proxy "$upstream/proxy-domains.txt"
    if [ -f "$overrides/proxy-domains.txt" ]; then
        set -- "$@" --proxy "$overrides/proxy-domains.txt"
    fi
    set -- "$@" --local-tlds "$upstream/local-tlds.txt"
    if [ -f "$overrides/local-tlds.txt" ]; then
        set -- "$@" --local-tlds "$overrides/local-tlds.txt"
    fi
    set -- "$@" --cidrs "$upstream/cidrs-cn.txt"
    if [ -f "$overrides/cidrs-cn.txt" ]; then
        set -- "$@" --cidrs "$overrides/cidrs-cn.txt"
    fi

    if ! "$binary" "$@" \
        --upstream-sha "$sha" \
        --updated-at "$updated_at" \
        --output "$tmp"; then
        rm -f "$tmp"
        routeproxy_rules_fail "rules build 失败"
        return 1
    fi

    if ! summary="$("$binary" rules check --file "$tmp")"; then
        rm -f "$tmp"
        routeproxy_rules_fail "rules check 失败"
        return 1
    fi

    direct="$(printf '%s\n' "$summary" | sed -n 's/.*direct=\([0-9][0-9]*\).*/\1/p' | head -n 1)"
    proxy="$(printf '%s\n' "$summary" | sed -n 's/.*proxy=\([0-9][0-9]*\).*/\1/p' | head -n 1)"
    local_tlds="$(printf '%s\n' "$summary" | sed -n 's/.*local_tlds=\([0-9][0-9]*\).*/\1/p' | head -n 1)"
    cidrs="$(printf '%s\n' "$summary" | sed -n 's/.*cidrs=\([0-9][0-9]*\).*/\1/p' | head -n 1)"

    for entry in "$direct" "$proxy" "$local_tlds" "$cidrs"; do
        case "$entry" in
            ''|*[!0-9]*) rm -f "$tmp"; routeproxy_rules_fail "无法解析 rules check 计数：$summary"; return 1 ;;
        esac
    done

    [ "$direct" -ge 100 ] || { rm -f "$tmp"; routeproxy_rules_fail "direct 数量下限失败：$direct < 100"; return 1; }
    [ "$proxy" -ge 20 ] || { rm -f "$tmp"; routeproxy_rules_fail "proxy 数量下限失败：$proxy < 20"; return 1; }
    [ "$local_tlds" -ge 1 ] || { rm -f "$tmp"; routeproxy_rules_fail "local TLD 数量下限失败：$local_tlds < 1"; return 1; }
    [ "$cidrs" -ge 5000 ] || { rm -f "$tmp"; routeproxy_rules_fail "CIDR 数量下限失败：$cidrs < 5000"; return 1; }

    routeproxy_rules_require_direct() {
        grep -Fq "\"$1\"" "$tmp" ||
            { rm -f "$tmp"; routeproxy_rules_fail "缺少 direct 哨兵：$1"; return 1; }
    }

    routeproxy_rules_require_direct baidu.com
    routeproxy_rules_require_direct bilibili.com
    routeproxy_rules_require_direct qq.com
    for entry in ${ROUTEPROXY_REQUIRED_DIRECT:-}; do
        routeproxy_rules_require_direct "$entry" || return 1
    done

    routeproxy_rules_require_proxy() {
        grep -Fq "\"$1\"" "$tmp" ||
            { rm -f "$tmp"; routeproxy_rules_fail "缺少 proxy 哨兵：$1"; return 1; }
    }

    routeproxy_rules_require_proxy youtube.com
    routeproxy_rules_require_proxy github.com
    routeproxy_rules_require_proxy x.com

    size="$(wc -c < "$tmp" | tr -d '[:space:]')"
    [ "$size" -le "$max_bytes" ] ||
        { rm -f "$tmp"; routeproxy_rules_fail "规则快照过大：$size > $max_bytes 字节"; return 1; }

    chmod 0644 "$tmp" || { rm -f "$tmp"; routeproxy_rules_fail "设置规则权限失败"; return 1; }
    if ! mv -f "$tmp" "$output"; then
        rm -f "$tmp"
        routeproxy_rules_fail "替换规则文件失败：$output"
        return 1
    fi

    printf '规则快照: %s (direct=%s, proxy=%s, local_tlds=%s, cidrs=%s, bytes=%s)\n' \
        "$output" "$direct" "$proxy" "$local_tlds" "$cidrs" "$size"
}
