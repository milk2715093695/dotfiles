# routeproxy macOS 平台差异
# 公共生命周期在 deploy/posix/packages/routeproxy.sh。

ROUTEPROXY_ASSET_SUFFIX="macos-universal"

routeproxy_service_running() {
    launchctl print "gui/$(id -u)/com.mac.routeproxy" >/dev/null 2>&1
}

routeproxy_register_autostart() {
    register_autostart routeproxy \
        "s|__ROUTEPROXY__|$ROUTEPROXY_BIN|g" \
        "s|__CONFIG__|$HOME/.config/routeproxy/config.toml|g" \
        "s|__LOGDIR__|$HOME/Library/Logs|g"
}

routeproxy_print_restart_hint() {
    step "如需重启 routeproxy：launchctl kickstart -k gui/$(id -u)/com.mac.routeproxy"
}
