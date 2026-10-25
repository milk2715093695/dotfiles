#!/system/bin/sh
# pacproxy-tp customize.sh — Magisk 安装回调
# Magisk 解压后强制全文件 0644 (set_default_perm), 此处恢复可执行位
MODPATH="${MODPATH:-${0%/*}}"

chmod 755 "$MODPATH"/service.sh \
    "$MODPATH"/watchdog.sh \
    "$MODPATH"/update.sh \
    "$MODPATH"/uninstall.sh \
    "$MODPATH"/pacproxy.py \
    "$MODPATH"/python/bin/python3.10 \
    "$MODPATH"/python/bin/python3 \
    "$MODPATH"/python/bin/python \
    "$MODPATH"/python/bin/ld-musl-aarch64.so.1 2>/dev/null

# 覆盖安装: Magisk 会清空 $MODPATH, 旧模块里的个人规则(user-overrides)回填
OLD_USER_OVERRIDES=/data/adb/modules/pacproxy-tp/user-overrides
for f in "$OLD_USER_OVERRIDES"/*.txt; do
    [ -f "$f" ] && cp -f "$f" "$MODPATH/user-overrides/" 2>/dev/null
done

ui_print "- 已恢复可执行位 (customize.sh)"