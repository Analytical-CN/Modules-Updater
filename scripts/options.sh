#!/system/bin/sh
# 读写 WebUI 自动处理选项：prompt_update=发现更新弹窗询问，auto_update=发现更新自动安装。
# 只接受白名单取值（0/1），不执行任意命令。文件位于模块目录 options.conf。
MODDIR=${0%/*}
ROOT=${MODDIR%/*}
F="$ROOT/options.conf"
CR=$(printf '\r')

load_opts() {
    PROMPT=0
    AUTO=0
    if [ -f "$F" ]; then
        while IFS='=' read -r k v || [ -n "$k" ]; do
            v=${v%"$CR"}
            case "$k" in
                prompt) [ "$v" = 1 ] && PROMPT=1 ;;
                auto) [ "$v" = 1 ] && AUTO=1 ;;
            esac
        done < "$F"
    fi
}

case "$1" in
    get)
        load_opts
        printf 'PROMPT=%s\nAUTO=%s\n' "$PROMPT" "$AUTO"
        ;;
    set)
        P=${2:-0}
        A=${3:-0}
        case "$P" in 0|1) ;; *) printf '参数错误：prompt 只能是 0 或 1\n' >&2; exit 1 ;; esac
        case "$A" in 0|1) ;; *) printf '参数错误：auto 只能是 0 或 1\n' >&2; exit 1 ;; esac
        printf 'prompt=%s\nauto=%s\n' "$P" "$A" > "$F" || exit 1
        printf 'PROMPT=%s\nAUTO=%s\n' "$P" "$A"
        ;;
    *)
        printf '用法: options.sh get | set <prompt 0/1> <auto 0/1>\n' >&2
        exit 1
        ;;
esac
