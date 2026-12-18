#!/system/bin/sh
# Modules Updater 核心库。
# 只在用户手动触发的那个进程里被 source：模块不含 service.sh / post-fs-data.sh /
# boot-completed.sh，不注册定时、不开守护。命令跑完进程退出，空闲时零占用。
# 性能注意：Android 上 fork 很贵，元数据/镜像表/JSON 解析/计数尽量用 shell 内建，
# 只有并发探测与读取更新的网络请求才起外部进程。

MU_ROOT=${MU_ROOT:-/data/adb/modules/modules_updater}
MODULES_DIR=${MODULES_DIR:-/data/adb/modules}
KSUD=${KSUD:-/data/adb/ksu/bin/ksud}
CURL=${CURL:-/system/bin/curl}
MU_CONF="$MU_ROOT/mirrors.conf"
MU_MODE_FILE="$MU_ROOT/mirror.mode"
MU_OPT_FILE="$MU_ROOT/options.conf"
MU_TMP_BASE=${MU_TMP_BASE:-/data/local/tmp/mu}
MU_STATE=${MU_STATE:-/data/local/tmp/modules-updater.state}
MU_RESULT=${MU_RESULT:-/data/local/tmp/modules-updater.result}
TAB=$(printf '\t')
CR=$(printf '\r')

mu_init() {
    MU_TMP="$MU_TMP_BASE.$$"
    mkdir -p "$MU_TMP" || return 1
    [ "${MU_MIRRORS_LOADED:-0}" = 1 ] || mu_mirrors_load
    return 0
}

mu_cleanup() {
    [ -n "${MU_TMP:-}" ] && rm -rf "$MU_TMP"
    return 0
}

# 读 module.prop 的单个 key=value（单行、去 CR）；保留给外部查询用
mu_prop() {
    sed -n 's/^[[:space:]]*'"$2"'[[:space:]]*=[[:space:]]*//p' "$1" 2>/dev/null \
        | head -n 1 | tr -d '\r\n'
}

# 一次读完 module.prop 的五个字段（纯 shell 内建，无 fork）
# 结果放 MU_P_ID / MU_P_NAME / MU_P_VER / MU_P_CODE / MU_P_UJ
mu_parse_prop() {
    MU_P_ID=''; MU_P_NAME=''; MU_P_VER=''; MU_P_CODE=''; MU_P_UJ=''
    local line k v
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        k=${line%%=*}
        [ "$k" = "$line" ] && continue
        v=${line#*=}
        v=${v%"$CR"}
        case "$k" in
            id) MU_P_ID=$v ;;
            name) MU_P_NAME=$v ;;
            version) MU_P_VER=$v ;;
            versionCode) MU_P_CODE=$v ;;
            updateJson) MU_P_UJ=$v ;;
        esac
    done < "$1"
}

# ---- 自动处理选项（options.conf，纯 shell 解析） -------------------
# prompt：检查发现可更新时弹窗询问；auto：检测到更新直接安装（优先于询问）。
MU_OPT_PROMPT=0
MU_OPT_AUTO=0
mu_options_load() {
    local k v
    MU_OPT_PROMPT=0
    MU_OPT_AUTO=0
    [ -f "$MU_OPT_FILE" ] || return 0
    while IFS='=' read -r k v || [ -n "$k" ]; do
        v=${v%"$CR"}
        case "$k" in
            prompt) [ "$v" = 1 ] && MU_OPT_PROMPT=1 ;;
            auto) [ "$v" = 1 ] && MU_OPT_AUTO=1 ;;
        esac
    done < "$MU_OPT_FILE"
    return 0
}

# ---- 镜像表（启动时读一次，纯 shell 解析） -------------------------
MU_MIRROR_ENTRIES=''
MU_MIRRORS_LOADED=0
MU_MODE_VAL=auto
MU_DEFAULT_MIRRORS='direct|{URL}|3 gh-proxy|https://gh-proxy.com/{URL}|3 ghfast|https://ghfast.top/{URL}|3 moeyy|https://github.moeyy.xyz/{URL}|3 gitmirror|https://hub.gitmirror.com/{URL}|3'

mu_mirrors_load() {
    local mode='' line m out=''
    if [ -f "$MU_MODE_FILE" ]; then
        IFS= read -r mode < "$MU_MODE_FILE" 2>/dev/null || mode=''
        mode=${mode%"$CR"}
    fi
    [ -n "$mode" ] || mode=auto
    MU_MODE_VAL=$mode
    if [ -f "$MU_CONF" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line=${line%"$CR"}
            case "$line" in ''|'#'*) continue ;; esac
            m=${line%%'|'*}
            [ -n "$m" ] || continue
            case "$mode" in
                auto) ;;
                *) [ "$m" = "$mode" ] || continue ;;
            esac
            out="$out $line"
        done < "$MU_CONF"
    else
        for line in $MU_DEFAULT_MIRRORS; do
            m=${line%%'|'*}
            case "$mode" in
                auto) ;;
                *) [ "$m" = "$mode" ] || continue ;;
            esac
            out="$out $line"
        done
    fi
    MU_MIRROR_ENTRIES=${out# }
    MU_MIRRORS_LOADED=1
}

# 取镜像的 URL 模板；找不到返回失败（调用方回退 {URL}）
mu_mirror_tpl_set() {
    local ent m rest
    MU_TPL=''
    for ent in $MU_MIRROR_ENTRIES; do
        m=${ent%%'|'*}
        [ "$m" = "$1" ] || continue
        rest=${ent#*'|'}
        MU_TPL=${rest%'|'*}
        return 0
    done
    return 1
}

# 纯 shell 替换 {URL}，避免 URL 里的 & 被 sed 误当整段匹配
mu_expand_set() {
    local t="$1" p='{URL}' pre post
    case "$t" in
        *"$p"*) pre=${t%%"$p"*}; post=${t#*"$p"}; MU_EXPANDED=$pre$2$post ;;
        *) MU_EXPANDED=$t ;;
    esac
}

# 代理镜像只对 GitHub 有意义，其他地址一律直连，不把别人的 API 发到第三方
mu_is_github() {
    case "$1" in
        *github.com*|*githubusercontent.com*) return 0 ;;
        *) return 1 ;;
    esac
}

# time_total（如 0.123456）→ 毫秒整数，纯 shell；结果 MU_MS
mu_to_ms() {
    local t="$1" i f d1 d2 d3
    case "$t" in
        *.*) i=${t%%.*}; f=${t#*.} ;;
        *) i=$t; f='' ;;
    esac
    case "$i" in ''|*[!0-9]*) i=999 ;; esac
    f="${f}000"
    d1=${f%"${f#?}"}; f=${f#?}
    d2=${f%"${f#?}"}; f=${f#?}
    d3=${f%"${f#?}"}
    case "$d1$d2$d3" in *[!0-9]*) MU_MS=999999; return 0 ;; esac
    MU_MS=$((i * 1000 + d1 * 100 + d2 * 10 + d3))
}

# 去掉字符串里的反斜杠（JSON 的 \/ 转义还原；URL/版本里反斜杠无意义）
mu_clean_bs() {
    local s="$1" ch out=''
    while [ -n "$s" ]; do
        ch=${s%"${s#?}"}
        s=${s#?}
        [ "$ch" = '\' ] || out="$out$ch"
    done
    MU_CLEAN=$out
}

# ---- JSON 解析（纯 shell，只支持更新清单用到的三个字段） ------------
# 结果放 MU_J_RCODE / MU_J_RVER / MU_J_ZIP
mu_json_parse() {
    MU_J_RCODE=''; MU_J_RVER=''; MU_J_ZIP=''
    local s='' line rest val pre
    while IFS= read -r line || [ -n "$line" ]; do s="$s$line"; done < "$1"

    case "$s" in
        *'"versionCode"'*)
            rest=${s#*'"versionCode"'}
            rest=${rest#*:}
            case "$rest" in
                *[0-9]*)
                    val=${rest#"${rest%%[0-9]*}"}
                    MU_J_RCODE=${val%%[!0-9]*}
                    ;;
            esac
            ;;
    esac
    case "$s" in
        *'"version"'*)
            rest=${s#*'"version"'}
            rest=${rest#*:}
            val=${rest#*'"'}
            if [ "$val" != "$rest" ]; then
                MU_J_RVER=${val%%'"'*}
                mu_clean_bs "$MU_J_RVER"
                MU_J_RVER=$MU_CLEAN
            fi
            ;;
    esac
    case "$s" in
        *'"zipUrl"'*)
            rest=${s#*'"zipUrl"'}
            rest=${rest#*:}
            val=${rest#*'"'}
            if [ "$val" != "$rest" ]; then
                MU_J_ZIP=${val%%'"'*}
                mu_clean_bs "$MU_J_ZIP"
                MU_J_ZIP=$MU_CLEAN
            fi
            ;;
    esac
}

# 并发探测并取回更新清单：每个镜像同时下载 update.json（小文件本身），
# 谁的响应最快且内容是有效 JSON 就采用谁，其余探测立即取消。
# 每个镜像只花一次网络往返，不用"先测首字节再抓清单"两次。
# 镜像的 curl 直接作为后台进程（不再套一层 sh 子壳），取消时杀到的就是
# curl 本身；以 p 文件写完作为完成标志，另按最大超时兜底，绝不无限等待。
# 结果写 $MU_TMP/pick.<id>：镜像名 / http_<code> / bad_json / 空（全部不可达）
# 成功时清单落在 $MU_TMP/j.<id>.<mirror>。
mu_json_valid() {
    local s='' l
    while IFS= read -r l || [ -n "$l" ]; do s="$s$l"; done < "$1"
    case "$s" in
        *'"versionCode"'*) return 0 ;;
    esac
    return 1
}

mu_pick_fetch() {
    local id="$1" url="$2" m tpl to u ent rest entries max_to=0 direct_m=''
    local ms='' pids='' n=0
    if mu_is_github "$url"; then
        entries=$MU_MIRROR_ENTRIES
    else
        entries='direct|{URL}|3'
    fi
    for ent in $entries; do
        m=${ent%%'|'*}
        rest=${ent#*'|'}
        tpl=${rest%'|'*}
        to=${rest##*'|'}
        [ -n "$m" ] || continue
        [ -n "$tpl" ] || tpl='{URL}'
        [ "$tpl" = '{URL}' ] && direct_m=$m
        case "$to" in ''|*[!0-9]*) to=3 ;; esac
        [ "$to" -gt "$max_to" ] && max_to=$to
        mu_expand_set "$tpl" "$url"
        u=$MU_EXPANDED
        "$CURL" -sS -L -m "$to" -o "$MU_TMP/j.$id.$m" \
            -w '%{http_code} %{time_total}\n' "$u" \
            > "$MU_TMP/p.$id.$m" 2>/dev/null &
        ms="$ms $m"
        pids="$pids $!"
        n=$((n + 1))
    done
    [ "$n" -gt 0 ] || return 0

    local code tm done_n best_any best_m best_ms f jf bad_json rounds limit early gone
    limit=$((max_to * 10 + 12))
    rounds=0
    early=''
    while :; do
        done_n=0; best_any=0; best_m=''; best_ms=999999999; bad_json=0; gone=''
        for m in $ms; do
            f="$MU_TMP/p.$id.$m"
            [ -s "$f" ] || continue
            code=''; tm=''
            read -r code tm < "$f" 2>/dev/null || true
            case "$code" in [0-9][0-9][0-9]) ;; *) code=000; tm=999 ;; esac
            done_n=$((done_n + 1))
            case "$code" in
                2*|3*)
                    jf="$MU_TMP/j.$id.$m"
                    if [ -s "$jf" ] && mu_json_valid "$jf"; then
                        mu_to_ms "$tm"
                        if [ "$MU_MS" -lt "$best_ms" ]; then
                            best_ms=$MU_MS
                            best_m=$m
                        fi
                        best_any=1
                    else
                        bad_json=1
                    fi
                    ;;
                *)
                    # 原始地址明确 404/410：清单已不存在，不必再等各代理镜像超时
                    if [ "$m" = "$direct_m" ] && { [ "$code" = 404 ] || [ "$code" = 410 ]; }; then
                        gone="http_$code"
                    fi
                    ;;
            esac
        done
        if [ -n "$gone" ]; then early=$gone; break; fi
        [ "$best_any" = 1 ] && break
        [ "$done_n" -ge "$n" ] && break
        rounds=$((rounds + 1))
        [ "$rounds" -ge "$limit" ] && break
        sleep 0.1
    done

    if [ "$best_any" = 1 ] || [ -n "$early" ]; then
        [ -n "$early" ] && best_m=$early
        set -- $pids
        for m in $ms; do
            kill "$1" 2>/dev/null
            shift
        done
    elif [ "$done_n" -ge "$n" ] || [ "$rounds" -ge "$limit" ]; then
        # 全部失败或兜底超时：优先保留明确的 HTTP 4xx/5xx，其次"200 但内容不是清单"
        for m in $ms; do
            f="$MU_TMP/p.$id.$m"
            [ -s "$f" ] || continue
            code=''
            read -r code tm < "$f" 2>/dev/null || true
            case "$code" in
                4??|5??) best_m="http_$code"; break ;;
            esac
        done
        [ -n "$best_m" ] || { [ "$bad_json" = 1 ] && best_m='bad_json'; }
    fi
    printf '%s' "$best_m"
}

# 单个模块的检测：写 $MU_TMP/res.<id>（先写 .tmp 再 mv，供进度统计安全读取）
# 字段：id 名称 本地版本 本地号 远端版本 远端号 镜像 状态 zipUrl
mu_check_one() {
    local id="$1" name="$2" lver="$3" lcode="$4" uj="$5"
    local mirror='' rver rcode zipurl status lc rc out
    out="$MU_TMP/res.$id"
    mirror=''
    IFS= read -r mirror < "$MU_TMP/pick.$id" 2>/dev/null || true
    mirror=${mirror%"$CR"}
    case "$mirror" in
        '')
            printf '%s\t%s\t%s\t%s\t-\t-\t-\tno_mirror\t-\n' \
                "$id" "$name" "$lver" "$lcode" > "$out.tmp"
            mv "$out.tmp" "$out"
            return
            ;;
        http_*|bad_json)
            [ "$mirror" = bad_json ] && mirror=fetch_fail
            printf '%s\t%s\t%s\t%s\t-\t-\t-\t%s\t-\n' \
                "$id" "$name" "$lver" "$lcode" "$mirror" > "$out.tmp"
            mv "$out.tmp" "$out"
            return
            ;;
    esac
    if [ ! -s "$MU_TMP/j.$id.$mirror" ]; then
        printf '%s\t%s\t%s\t%s\t-\t-\t%s\tfetch_fail\t-\n' \
            "$id" "$name" "$lver" "$lcode" "$mirror" > "$out.tmp"
        mv "$out.tmp" "$out"
        return
    fi
    mu_json_parse "$MU_TMP/j.$id.$mirror"
    rcode=$MU_J_RCODE
    rver=$MU_J_RVER
    zipurl=$MU_J_ZIP
    [ -n "$rver" ] || rver='-'
    [ -n "$zipurl" ] || zipurl='-'
    lc=$lcode; rc=$rcode
    case "$lc" in ''|*[!0-9]*) lc=0 ;; esac
    case "$rc" in ''|*[!0-9]*) rc=0 ;; esac
    status=latest
    if [ "$rc" -gt "$lc" ] 2>/dev/null; then
        if [ "$zipurl" = '-' ]; then status=no_zip; else status=update; fi
    fi
    # KernelSU 已暂存了新版本，重启才生效：不重复下载、不重复安装
    if [ -e "$MODULES_DIR/$id/update" ] || [ -d "/data/adb/modules_update/$id" ]; then
        status=staged
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$id" "$name" "$lver" "$lcode" "$rver" "$rcode" "$mirror" "$status" "$zipurl" \
        > "$out.tmp"
    mv "$out.tmp" "$out"
}

# ---- 待更新数量回写与状态文件 -------------------------------------
MU_DESC_MODE=''

# 优先走 KernelSU 官方模块配置 override.description：管理器列模块时覆盖
# module.prop 的描述，不改文件、不触发 inode 监控；旧版不支持时整行回退。
# 进程内缓存上次写入，去重；锁拿不到（另一条链路正在安装）就跳过，不阻塞。
mu_desc_set() {
    local desc="$1" p="$MU_ROOT/module.prop" tmp="$MU_TMP/mu.prop.new" id='' locked=0
    [ "$desc" = "${MU_LAST_DESC:-}" ] && return 0
    MU_LAST_DESC=$desc
    if [ "$MU_LOCK_HELD" != 1 ]; then
        mu_lock_acquire 1 || return 0
        locked=1
    fi
    if [ "$MU_DESC_MODE" != prop ] && [ -f "$p" ]; then
        mu_parse_prop "$p"
        id=$MU_P_ID
        if [ -n "$id" ] && [ -x "$KSUD" ] && \
            KSU_MODULE="$id" "$KSUD" module config set override.description "$desc" >/dev/null 2>&1; then
            MU_DESC_MODE=config
            [ "$locked" = 1 ] && mu_lock_release
            return 0
        fi
        MU_DESC_MODE=prop
    fi
    if [ -f "$p" ]; then
        awk -v d="$desc" '
            /^description[[:space:]]*=/ { $0 = "description=" d }
            { print }
        ' "$p" > "$tmp" 2>/dev/null \
            && cat "$tmp" > "$p" 2>/dev/null
        rm -f "$tmp"
    fi
    [ "$locked" = 1 ] && mu_lock_release
    return 0
}

mu_desc_scan_result() {
    local done="$1" upd="$2" err="$3" stg="${4:-0}" desc
    if [ "$done" -eq 0 ]; then
        desc='没有模块声明更新清单（updateJson），无需检测'
    elif [ "$upd" -gt 0 ]; then
        desc="${upd} 个模块待更新 · 打开 WebUI 更新"
        [ "$err" -gt 0 ] && desc="$desc · ${err} 个无法确认"
        [ "$stg" -gt 0 ] && desc="$desc · ${stg} 个待重启生效"
    else
        desc=''
        if [ "$err" -gt 0 ]; then
            desc="未发现更新 · ${err} 个无法确认（镜像或清单异常）"
        fi
        if [ "$stg" -gt 0 ]; then
            if [ -n "$desc" ]; then
                desc="$desc · ${stg} 个待重启生效"
            elif [ "$stg" -ge "$done" ]; then
                desc="${stg} 个模块已暂存待重启"
            else
                desc="${stg} 个待重启生效 · 其余 $((done - stg)) 个已是最新"
            fi
        fi
        [ -n "$desc" ] || desc="全部 ${done} 个已检测模块均是最新"
    fi
    mu_desc_set "$desc"
}

# WebUI 轮询用的进度快照，小文件原子替换
mu_state_write() {
    local tmp="${MU_STATE}.$$"
    printf 'phase=%s\ndone=%s\ntotal=%s\nupd=%s\nerr=%s\ninst=%s\nfail=%s\nstg=%s\nts=%s\n' \
        "$1" "${2:-0}" "${3:-0}" "${4:-0}" "${5:-0}" "${6:-0}" "${7:-0}" "${8:-0}" \
        "$(date +%s 2>/dev/null || echo 0)" > "$tmp" 2>/dev/null \
        && mv -f "$tmp" "$MU_STATE" 2>/dev/null
    rm -f "$tmp" 2>/dev/null
    return 0
}

# 只检测并统计完成数，供检查阶段渐进回报"至少有 N 个待更新"（纯 shell）
MU_T_DONE=0; MU_T_UPD=0; MU_T_ERR=0; MU_T_STG=0
mu_tally() {
    MU_T_DONE=0; MU_T_UPD=0; MU_T_ERR=0; MU_T_STG=0
    local f st
    local _id _name _lv _lc _rv _rc _mirror _zurl
    for f in "$MU_TMP"/res.*; do
        [ -f "$f" ] || continue
        MU_T_DONE=$((MU_T_DONE + 1))
        _id=''; _name=''; _lv=''; _lc=''; _rv=''; _rc=''; _mirror=''; st=''; _zurl=''
        IFS="$TAB" read -r _id _name _lv _lc _rv _rc _mirror st _zurl < "$f" 2>/dev/null || true
        case "$st" in
            update) MU_T_UPD=$((MU_T_UPD + 1)) ;;
            staged) MU_T_STG=$((MU_T_STG + 1)) ;;
            no_mirror|fetch_fail|no_zip|http_*) MU_T_ERR=$((MU_T_ERR + 1)) ;;
        esac
    done
}

# 收集声明了 updateJson 的模块到 $MU_TMP/mods.tsv
MU_MOD_TOTAL=0
mu_collect() {
    : > "$MU_TMP/mods.tsv"
    MU_MOD_TOTAL=0
    local d f id name lver lcode uj
    for d in "$MODULES_DIR"/*; do
        f="$d/module.prop"
        [ -f "$f" ] || continue
        [ -e "$d/remove" ] && continue
        mu_parse_prop "$f"
        uj=$MU_P_UJ
        [ -n "$uj" ] || continue
        id=${d##*/}
        name=${MU_P_NAME:-$id}
        lver=$MU_P_VER
        lcode=$MU_P_CODE
        printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$name" "$lver" "$lcode" "$uj" >> "$MU_TMP/mods.tsv"
        MU_MOD_TOTAL=$((MU_MOD_TOTAL + 1))
    done
}

# 每个模块一个独立子 shell：测速选镜像 → 抓更新清单 → 标记完成。
# 模块之间完全并发，快的模块先出结果，供检查阶段渐进显示。
mu_scan_run() {
    local id name lver lcode uj
    while IFS="$TAB" read -r id name lver lcode uj; do
        [ -n "$id" ] || continue
        (
            mu_pick_fetch "$id" "$uj" > "$MU_TMP/pick.$id"
            mu_check_one "$id" "$name" "$lver" "$lcode" "$uj"
            : > "$MU_TMP/done.$id"
        ) &
    done < "$MU_TMP/mods.tsv"
    wait
    : > "$MU_TMP/scan.done"
}

mu_aggregate() {
    local id name lver lcode uj l buf=''
    while IFS="$TAB" read -r id name lver lcode uj; do
        [ -n "$id" ] || continue
        [ -f "$MU_TMP/res.$id" ] || continue
        while IFS= read -r l || [ -n "$l" ]; do
            buf="$buf$l
"
        done < "$MU_TMP/res.$id"
    done < "$MU_TMP/mods.tsv"
    printf '%s' "$buf" > "$MU_TMP/result.tsv"
}

# 最近一次检测结果摘要（不含 zipUrl），供 WebUI 打开时秒显，不必重扫
mu_result_cache() {
    local tmp="$MU_RESULT.$$" id name lver lcode rver rcode mirror status zipurl buf=''
    while IFS="$TAB" read -r id name lver lcode rver rcode mirror status zipurl; do
        [ -n "$id" ] || continue
        buf="$buf$id	$name	$lver	$lcode	$rver	$rcode	$mirror	$status
"
    done < "$MU_TMP/result.tsv"
    printf '%s' "$buf" > "$tmp" 2>/dev/null || return 0
    mv -f "$tmp" "$MU_RESULT" 2>/dev/null
    return 0
}

# 带进度回调的全量检测：先写"检查中 至少 0"，并在新确认的待更新模块
# 出现时更新描述与状态文件，最后汇总出 result.tsv。
mu_scan_live() {
    mu_init || return 1
    mu_collect
    local total=$MU_MOD_TOTAL
    mu_desc_set '检查中……——当前至少有 0 个模块需要更新'
    mu_state_write checking 0 "$total" 0 0 0 0 0
    ( mu_scan_run ) &
    local bg=$!
    local last_upd=-1 last_done=-1 last_err=-1 last_stg=-1 guard=0
    while :; do
        mu_tally
        if [ "$MU_T_UPD" != "$last_upd" ] || [ "$MU_T_ERR" != "$last_err" ] \
            || [ "$MU_T_DONE" != "$last_done" ] || [ "$MU_T_STG" != "$last_stg" ]; then
            last_upd=$MU_T_UPD; last_err=$MU_T_ERR; last_done=$MU_T_DONE; last_stg=$MU_T_STG
            mu_state_write checking "$MU_T_DONE" "$total" "$MU_T_UPD" "$MU_T_ERR" 0 0 "$MU_T_STG"
            if [ "$MU_T_UPD" -gt 0 ] || [ "$MU_T_ERR" -gt 0 ]; then
                mu_desc_set "检查中……——当前至少有 ${MU_T_UPD} 个模块需要更新"
            fi
        fi
        [ -f "$MU_TMP/scan.done" ] && break
        guard=$((guard + 1))
        if [ "$guard" -ge 900 ]; then
            kill "$bg" 2>/dev/null
            break
        fi
        sleep 0.1
    done
    wait "$bg" 2>/dev/null
    mu_tally
    mu_aggregate
    return 0
}

# 用该模块选中的镜像下载 zip；校验 PK 头，避免把错误页当包装进去
mu_download() {
    local id="$1" url="$2" mirror="$3" tpl u
    mu_mirror_tpl_set "$mirror" || MU_TPL='{URL}'
    [ -n "${MU_TPL:-}" ] || MU_TPL='{URL}'
    mu_expand_set "$MU_TPL" "$url"
    u=$MU_EXPANDED
    if "$CURL" -fLsS -m 180 -o "$MU_TMP/z.$id" "$u" 2>"$MU_TMP/e.$id" \
        && [ "$(head -c 2 "$MU_TMP/z.$id" 2>/dev/null)" = 'PK' ]; then
        printf 'DL_OK\n' > "$MU_TMP/dl.$id"
    else
        rm -f "$MU_TMP/z.$id"
        printf 'DL_FAIL\n' > "$MU_TMP/dl.$id"
    fi
}

# ---- 跨进程互斥 --------------------------------------------------
# ksud 安装没有全局锁：同一瞬间两个 ksud module install 可能互相清理
# modules_update/<id>。安装阶段加跨进程锁，Action 只读不会进到这里。
# 用原子 mkdir 做锁；owner 记录 pid+启动秒，进程死了或超过 15 分钟视为陈旧锁。
MU_LOCK_DIR=${MU_LOCK_DIR:-/data/local/tmp/modules-updater.lock}
MU_LOCK_HELD=0

mu_lock_acquire() {
    local i=0 max=${1:-180} owner pid ts now
    [ "$MU_LOCK_HELD" = 1 ] && return 0
    while :; do
        if mkdir "$MU_LOCK_DIR" 2>/dev/null; then
            printf '%s %s\n' "$$" "$(date +%s 2>/dev/null || echo 0)" > "$MU_LOCK_DIR/owner" 2>/dev/null
            MU_LOCK_HELD=1
            return 0
        fi
        owner=$(cat "$MU_LOCK_DIR/owner" 2>/dev/null)
        pid=${owner%% *}; ts=${owner##* }
        case "$pid" in ''|*[!0-9]*) pid=0 ;; esac
        case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
        now=$(date +%s 2>/dev/null || echo 0)
        if ! kill -0 "$pid" 2>/dev/null \
            || { [ "$ts" -gt 0 ] && [ "$now" -gt 0 ] && [ "$((now - ts))" -gt 900 ]; }; then
            rm -rf "$MU_LOCK_DIR" 2>/dev/null
            continue
        fi
        i=$((i + 1))
        [ "$i" -ge "$max" ] && return 1
        sleep 1
    done
}

mu_lock_release() {
    [ "$MU_LOCK_HELD" = 1 ] || return 0
    rm -rf "$MU_LOCK_DIR" 2>/dev/null
    MU_LOCK_HELD=0
}
