#!/system/bin/sh
# 真正的更新链路，只由 WebUI 手动点「更新全部」调用。
# 扫描 → 并发下载 → 逐个交给 KernelSU 安装器安装（串行 + 跨进程锁）。
# KernelSU 安装器按每个模块自己的 customize.sh 决定是否热安装；
# 本脚本不直接写 /data/adb/modules，不绕过权限、sepolicy 与模块安装流程。
MODDIR=${0%/*}
. "$MODDIR/core.sh"

# MU_HUMAN=1：由管理器 Action 触发时静默内部协议输出，仅通过 fd 3 回一条结论
if [ "${MU_HUMAN:-0}" = 1 ]; then
    exec 3>&1
    exec 1>/dev/null 2>&1
fi

if ! mu_scan_live; then
    printf 'LOG\t扫描初始化失败\n'
    [ "${MU_HUMAN:-0}" = 1 ] && printf 'Modules Updater：扫描初始化失败。\n' >&3
    exit 1
fi

total=$MU_T_DONE; upd=$MU_T_UPD; err=$MU_T_ERR
printf 'SCAN\t%s\t%s\t%s\t%s\n' "$total" "$upd" "$err" "$MU_T_STG"
while IFS="$TAB" read -r id name lver lcode rver rcode mirror status zipurl; do
    [ -n "$id" ] || continue
    printf 'MOD\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$id" "$name" "$lver" "$lcode" "$rver" "$rcode" "$mirror" "$status"
done < "$MU_TMP/result.tsv"

if [ "$upd" -eq 0 ]; then
    mu_result_cache
    mu_desc_scan_result "$total" 0 "$err" "$MU_T_STG"
    mu_state_write done "$total" "$MU_MOD_TOTAL" 0 "$err" 0 0 "$MU_T_STG"
    printf 'LOG\t没有需要更新的模块。\n'
    printf 'BADGE\t0\n'
    printf 'DONE\t0\t0\t0\t0\n'
    [ "${MU_HUMAN:-0}" = 1 ] && printf 'Modules Updater：已检测 %s 个模块，没有需要更新的模块。\n' "$total" >&3
    mu_cleanup
    exit 0
fi

# 所有待更新模块同时下载；每个模块用自己探测出来的最快镜像
while IFS="$TAB" read -r id name lver lcode rver rcode mirror status zipurl; do
    [ "$status" = update ] || continue
    [ "$zipurl" != '-' ] || continue
    mu_download "$id" "$zipurl" "$mirror" &
done < "$MU_TMP/result.tsv"
wait

ok=0; fail=0
while IFS="$TAB" read -r id name lver lcode rver rcode mirror status zipurl; do
    [ "$status" = update ] || continue
    if [ "$(cat "$MU_TMP/dl.$id" 2>/dev/null)" = 'DL_OK' ]; then
        printf 'DL\t%s\tOK\n' "$id"
        ok=$((ok + 1))
    else
        printf 'DL\t%s\tFAIL\n' "$id"
        fail=$((fail + 1))
    fi
done < "$MU_TMP/result.tsv"

# ksud 安装没有全局锁：同一瞬间两个安装进程可能互相清理 modules_update/<id>。
# 安装阶段拿跨进程互斥锁；Action 已改为只检查，不会进到这里。
if ! mu_lock_acquire; then
    printf 'LOG\t另一个更新链路正在安装，本次已取消，请稍后再试。\n'
    printf 'DONE\t0\t0\t0\t0\n'
    [ "${MU_HUMAN:-0}" = 1 ] && printf 'Modules Updater：另一个更新链路正在安装，本次已取消。\n' >&3
    mu_cleanup
    exit 1
fi

mu_desc_set "正在更新 ${upd} 个模块……已安装 0/${upd}"
mu_state_write updating "$total" "$MU_MOD_TOTAL" "$upd" "$err" 0 0 "$MU_T_STG"

installed=0; failed=0; new_stg=0
while IFS="$TAB" read -r id name lver lcode rver rcode mirror status zipurl; do
    [ "$status" = update ] || continue
    [ -f "$MU_TMP/z.$id" ] || continue
    printf 'INSTALL\t%s\tSTART\n' "$id"
    "$KSUD" module install "$MU_TMP/z.$id" > "$MU_TMP/out.$id" 2>&1
    rc=$?
    sed 's/^/LOG /' "$MU_TMP/out.$id" | head -n 40
    if [ "$rc" -eq 0 ]; then
        printf 'INSTALL\t%s\tOK\n' "$id"
        installed=$((installed + 1))
        # 非热安装会落到暂存目录：重启后才生效，描述里不能谎称"全部已是最新"
        if [ -e "$MODULES_DIR/$id/update" ] || [ -d "/data/adb/modules_update/$id" ]; then
            new_stg=$((new_stg + 1))
        fi
    else
        printf 'INSTALL\t%s\tFAIL\n' "$id"
        failed=$((failed + 1))
    fi
    mu_desc_set "正在更新 ${upd} 个模块……已安装 ${installed}/${upd}"
    mu_state_write updating "$total" "$MU_MOD_TOTAL" "$upd" "$err" "$installed" "$failed" "$MU_T_STG"
done < "$MU_TMP/result.tsv"

remain=$((upd - installed))
[ "$remain" -lt 0 ] && remain=0
stg_total=$((MU_T_STG + new_stg))
desc="已更新 ${installed} 个模块"
[ "$failed" -gt 0 ] && desc="$desc · ${failed} 个安装失败"
if [ "$remain" -gt 0 ]; then
    desc="$desc · 仍有 ${remain} 个待更新"
elif [ "$failed" -gt 0 ]; then
    desc="$desc · 其余已是最新"
elif [ "$new_stg" -gt 0 ]; then
    desc="$desc · ${new_stg} 个待重启生效"
else
    desc="$desc · 全部模块已是最新"
fi
mu_desc_set "$desc"
mu_state_write done "$total" "$MU_MOD_TOTAL" "$remain" "$err" "$installed" "$failed" "$stg_total"
# 安装后的状态（待重启/已最新）需要重新检测才有准确明细，旧缓存不再可信
rm -f "$MU_RESULT" 2>/dev/null
printf 'STG\t%s\n' "$stg_total"
printf 'BADGE\t%s\n' "$remain"
mu_lock_release
printf 'DONE\t%s\t%s\t%s\t%s\n' "$ok" "$fail" "$installed" "$failed"
[ "${MU_HUMAN:-0}" = 1 ] && printf 'Modules Updater：%s。\n' "$desc" >&3
mu_cleanup
