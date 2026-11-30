# 初始化部署上下文
init_deploy_context() {
    DEPLOY_AUTO_INSTALL=false
    DEPLOY_CONFIG_MODE="ask"
    DEPLOY_SERVICE_MODE="skip"
    DEPLOY_PRESET=""
    DEPLOY_ONLY_UNITS=""
    DEPLOY_SKIP_UNITS=""
}

# 读取自动安装开关
get_deploy_auto_install() {
    printf '%s\n' "${DEPLOY_AUTO_INSTALL:-false}"
}

# 读取配置冲突模式
get_deploy_config_mode() {
    printf '%s\n' "${DEPLOY_CONFIG_MODE:-ask}"
}

# 更新配置冲突模式
set_deploy_config_mode() {
    local config_mode="$1"
    DEPLOY_CONFIG_MODE="$config_mode"
}

# 读取服务管理策略
get_deploy_service_mode() {
    printf '%s\n' "${DEPLOY_SERVICE_MODE:-skip}"
}
