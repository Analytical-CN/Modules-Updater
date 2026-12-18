#!/system/bin/sh
# WebUI 读写镜像模式；白名单，不接受任意命令或任意 URL。
MODDIR=${0%/*}
ROOT=${MODDIR%/*}
F="$ROOT/mirror.mode"

case "$1" in
    get)
        if [ -f "$F" ]; then cat "$F"; else printf 'auto\n'; fi
        ;;
    set)
        case "$2" in
            auto|direct|gh-proxy|ghfast|moeyy|gitmirror)
                printf '%s\n' "$2" > "$F"
                ;;
            *)
                printf '不支持的镜像模式\n' >&2
                exit 1
                ;;
        esac
        ;;
    *)
        printf '用法: mirrors.sh get | set <auto|direct|镜像名>\n' >&2
        exit 1
        ;;
esac
