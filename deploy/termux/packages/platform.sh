# 执行 Termux 平台扩展配置
run_platform_deploy_units() {
    deploy_unit_tags="dev"
    run_deploy_unit "routeproxy" check_routeproxy_available "" install_routeproxy render_routeproxy_config link_routeproxy_config update_routeproxy_config
}
