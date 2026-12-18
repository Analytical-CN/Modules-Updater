#!/system/bin/sh
# 只检测，不下载、不安装。由 WebUI 手动点「检查更新」或管理器模块页 Action 触发。
# 检测过程中把"当前至少有多少个模块待更新"写进模块描述（优先官方 override.description），
# 完成后写最终结论并缓存清单，管理器模块页与 WebUI 都能看到结果。
MODDIR=${0%/*}
. "$MODDIR/core.sh"
mu_options_load

if ! mu_scan_live; then
    printf 'LOG\t扫描初始化失败\n'
    exit 1
fi

total=$MU_T_DONE; upd=$MU_T_UPD; err=$MU_T_ERR
mu_result_cache
mu_desc_scan_result "$total" "$upd" "$err" "$MU_T_STG"
# 启用「发现更新弹窗询问」时，Action 无法弹窗，把描述改成提示打开 WebUI 确认
if [ "$MU_OPT_PROMPT" = 1 ] && [ "$MU_OPT_AUTO" != 1 ] && [ "$upd" -gt 0 ]; then
    d="${upd} 个模块可更新 · 打开 WebUI 确认是否更新"
    [ "$err" -gt 0 ] && d="$d · ${err} 个无法确认"
    [ "$MU_T_STG" -gt 0 ] && d="$d · ${MU_T_STG} 个待重启生效"
    mu_desc_set "$d"
fi
mu_state_write done "$total" "$MU_MOD_TOTAL" "$upd" "$err" 0 0 "$MU_T_STG"

if [ "${MU_HUMAN:-0}" = 1 ]; then
    printf 'Modules Updater：已检测 %s 个模块，%s 个可更新，%s 个无法确认。\n' \
        "$total" "$upd" "$err"
    if [ "$upd" -gt 0 ]; then
        if [ "$MU_OPT_PROMPT" = 1 ] && [ "$MU_OPT_AUTO" != 1 ]; then
            printf '发现 %s 个可更新模块；打开 WebUI 会弹窗询问是否更新。\n' "$upd"
        else
            printf '请打开 Modules Updater 的 WebUI 点「更新全部」执行更新。\n'
        fi
    else
        printf '没有需要更新的模块。\n'
    fi
    mu_cleanup
    exit 0
fi

printf 'BADGE\t%s\n' "$upd"
printf 'BEGIN\t%s\t%s\t%s\t%s\t%s\n' "$total" "$upd" "$err" "$MU_T_STG" "$MU_MOD_TOTAL"
while IFS="$TAB" read -r id name lver lcode rver rcode mirror status zipurl; do
    [ -n "$id" ] || continue
    printf 'MOD\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$id" "$name" "$lver" "$lcode" "$rver" "$rcode" "$mirror" "$status"
done < "$MU_TMP/result.tsv"
printf 'END\n'
mu_cleanup
