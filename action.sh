#!/system/bin/sh
# KernelSU 管理器模块页的 Action 按钮：只做检测并回写描述，不改装任何模块。
# 真正的模块更新只在 WebUI 里手动点「更新全部」触发。
MODDIR=${0%/*}
MU_HUMAN=1 exec sh "$MODDIR/scripts/check.sh"
