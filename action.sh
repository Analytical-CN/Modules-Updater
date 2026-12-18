#!/system/bin/sh
# KernelSU 管理器模块页的 Action 按钮。
# 默认只检测并回写描述，不改装任何模块。
# 若用户在 WebUI 开启了「检测到更新自动安装」，这里检测到更新后会直接下载并安装。
MODDIR=${0%/*}
. "$MODDIR/scripts/core.sh"
mu_options_load
if [ "$MU_OPT_AUTO" = 1 ]; then
    MU_HUMAN=1 exec sh "$MODDIR/scripts/update.sh"
fi
MU_HUMAN=1 exec sh "$MODDIR/scripts/check.sh"
