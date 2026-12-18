#!/system/bin/sh
# WebUI 一次调用读取全部初始状态：镜像模式、最近检测摘要、模块清单缓存。
# 打开页面只需要一次 root 命令，不再自动触发检测。
MODDIR=${0%/*}
ROOT=${MODDIR%/*}

MODE=auto
if [ -f "$ROOT/mirror.mode" ]; then
    MODE=$(tr -d '\r\n' < "$ROOT/mirror.mode" 2>/dev/null)
    [ -n "$MODE" ] || MODE=auto
fi
printf 'MODE=%s\n' "$MODE"

# 自动处理选项（默认都关；实际值在 options.conf）
PROMPT=0
AUTO=0
if [ -f "$ROOT/options.conf" ]; then
    while IFS='=' read -r k v || [ -n "$k" ]; do
        case "$k" in
            prompt) [ "$v" = 1 ] && PROMPT=1 ;;
            auto) [ "$v" = 1 ] && AUTO=1 ;;
        esac
    done < "$ROOT/options.conf"
fi
printf 'PROMPT=%s\nAUTO=%s\n' "$PROMPT" "$AUTO"

STATE=${MU_STATE:-/data/local/tmp/modules-updater.state}
if [ -f "$STATE" ]; then
    cat "$STATE" 2>/dev/null
else
    printf 'phase=done\ndone=0\ntotal=0\nupd=0\nerr=0\ninst=0\nfail=0\nstg=0\nts=0\n'
fi

printf 'MODS\n'
RESULT=${MU_RESULT:-/data/local/tmp/modules-updater.result}
[ -f "$RESULT" ] && cat "$RESULT" 2>/dev/null
exit 0
