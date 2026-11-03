# routeproxy Termux 平台差异
# 公共生命周期在 deploy/posix/packages/routeproxy.sh。

ROUTEPROXY_ASSET_SUFFIX="termux-aarch64"

routeproxy_service_running() {
    [ -n "${PREFIX:-}" ] || return 1
    command -v sv >/dev/null 2>&1 || return 1
    sv status "$PREFIX/var/service/routeproxy" 2>/dev/null | grep -q '^run:'
}

routeproxy_register_autostart() {
    register_autostart routeproxy \
        "s|__ROUTEPROXY__|$ROUTEPROXY_BIN|g"
}

routeproxy_print_restart_hint() {
    step "如需重启 routeproxy：sv restart routeproxy"
}
