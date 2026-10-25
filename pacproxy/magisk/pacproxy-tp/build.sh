#!/bin/sh
# pacproxy-tp Magisk zip 打包脚本
# 用法: PYTHON_TAR=/path/python-slim.tar.gz ./build.sh [版本]
# 产物: dist/pacproxy-tp-v<version>.zip
# 需要: 1) 已裁剪 python 运行时 tar.gz 2) python-slim 内有 bin/ lib/

set -e

MODDIR="$(cd "$(dirname "$0")" && pwd)"
VERSION="${1:-v0.1.0}"
PYTHON_TAR="${PYTHON_TAR:-$MODDIR/dist/python-slim.tar.gz}"
OUTDIR="$MODDIR/dist"
OUT="$OUTDIR/pacproxy-tp-$VERSION.zip"
WORK="$OUTDIR/work"

if [ ! -f "$PYTHON_TAR" ]; then
    echo "缺失 python runtime: $PYTHON_TAR (先 mk-python-slim.sh 生成或从 Release 下载)" >&2
    exit 1
fi

rm -rf "$WORK"
mkdir -p "$WORK" "$OUTDIR"

# pacproxy.py 单源取自主版仓库 (pacproxy/pacproxy.py)，模块目录不保存副本
MAIN_PY="$(cd "$MODDIR/../.." && pwd)/pacproxy.py"
if [ ! -f "$MAIN_PY" ]; then
    echo "缺失主版 pacproxy.py: $MAIN_PY" >&2
    exit 1
fi

# 1) 模块源码 (zip 内权限位会被 Magisk set_default_perm 覆盖为 0644, 可执行位由 customize.sh 恢复)
cp -R "$MODDIR/module.prop" "$MAIN_PY" "$MODDIR/service.sh" \
      "$MODDIR/watchdog.sh" "$MODDIR/update.sh" "$MODDIR/uninstall.sh" \
      "$MODDIR/customize.sh" "$MODDIR/NOTICE" "$MODDIR/LICENSES" "$WORK/"

# 2) python 运行时 (bin/lib) — tar 自带权限位(同样会被 set_default_perm 覆盖, 由 customize.sh 恢复)
"$(command -v tar)" -xzf "$PYTHON_TAR" -C "$WORK"

# 3) rules: 基础规则直接取上游子模块(纯官方数据, 仓库不追踪规则文件);
#    user-overrides: 恒占位(个人规则安装后写入设备, 不入包)
UPSTREAM="$(cd "$MODDIR/../.." && pwd)/gfw-pac"
mkdir -p "$WORK/rules" "$WORK/user-overrides"
for f in cidrs-cn.txt direct-domains.txt proxy-domains.txt local-tlds.txt; do
    if [ ! -f "$UPSTREAM/$f" ]; then
        echo "缺失上游规则 $UPSTREAM/$f (子模块未初始化? 先 git submodule update --init)" >&2
        exit 1
    fi
    cp -f "$UPSTREAM/$f" "$WORK/rules/$f"
done
touch "$WORK/user-overrides/.gitkeep"

# 4) 打包 (Magisk zip = 无 META-INF, 根为模块结构; 先删旧产物避免追加; 排除 macOS AppleDouble 只针对 ._ 前缀)
rm -f "$OUT"
(cd "$WORK" && zip -rq "$OUT" . -x "*._*")

echo "打包完成: $OUT ($(du -h "$OUT" | cut -f1))"
ls -la "$OUT"
