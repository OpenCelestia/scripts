#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
#
# sync_to_release.sh — 把 develop 工作树增量同步到开源 release 树。
#
# 与 release_src.sh（全量导出）互补：release_src.sh 从零重建导出树，
# 本脚本按 git blob 哈希比对两棵树的指定目录，只拷贝缺失/内容漂移的文件、
# 删除 release 侧多余文件，适合日常增量同步（保留 release 各仓 .git）。
#
# 用法：
#   bash scripts/sync_to_release.sh                      # /s/develop → /s/release
#   bash scripts/sync_to_release.sh --dry-run            # 只打印差异清单
#   bash scripts/sync_to_release.sh --dev /s/develop --rel /s/release
#   bash scripts/sync_to_release.sh --skip-docs          # 不同步 docs 仓库目录
#   bash scripts/sync_to_release.sh --rsync              # rsync 增量（不做 hash 比对，适合大仓）
#   bash scripts/sync_to_release.sh --rsync --skip-third-party
#
# 同步目录: 自动发现 —— 只比较 dev 根下含 .git 的仓库目录（含 system/core
#           这类嵌套仓）；无仓库的目录（如 system/<SoC> 厂商 BSP、out/）不比较。
# 排除:     .git/ out/ 构建残留(*.o *.a 等) docs/design docs/mi_*.md
#           application/cloud/mike（mike 产品未导出）
# 收尾:     把 develop 的组织名 OpenCelestia、公开分支 develop、云账号配置
#           改写成 release 公开面。这些改写只发生在 release 树，不回写 develop。
# third_party 默认只增不删（release 侧遗留旧库清理另行定夺，--prune-tp 强制删）
#
# Git 历史：仅对曾提交过密钥/内部集成等风险的子仓做单提交重置；无风险子仓正常增量 commit 即可，勿整仓 orphan。
set -euo pipefail

DEV=""
REL=""
DRY_RUN=false
NO_DELETE=false
PRUNE_TP=false
SKIP_DOCS=false
USE_RSYNC=false
SKIP_THIRD_PARTY=false
_next=0
for _a in "$@"; do
    case "$_a" in
        --dev) _next=1 ;;
        --dev=*) DEV="${_a#*=}" ;;
        --rel) _next=2 ;;
        --rel=*) REL="${_a#*=}" ;;
        --dry-run) DRY_RUN=true ;;
        --no-delete) NO_DELETE=true ;;
        --prune-tp) PRUNE_TP=true ;;
        --skip-docs) SKIP_DOCS=true ;;
        --rsync) USE_RSYNC=true ;;
        --skip-third-party) SKIP_THIRD_PARTY=true ;;
        --help|-h) sed -n '2,26p' "$0"; exit 0 ;;
        *)
            case "$_next" in
                1) DEV="$_a"; _next=0 ;;
                2) REL="$_a"; _next=0 ;;
            esac ;;
    esac
done
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
[ -n "$DEV" ] || DEV=$(readlink -f "$SCRIPT_DIR/..")
[ -n "$REL" ] || REL="/s/release"
[ -d "$DEV/framework" ] && [ -d "$REL/framework" ] || {
    echo "[sync] 用法: $0 [--dev <develop树>] [--rel <release树>] [--dry-run] [--no-delete] [--prune-tp]" >&2
    exit 1
}

# 自动发现 dev 根下的 git 仓库目录（顶层 + 二级嵌套，如 system/core）
DIRS=""
for _d in "$DEV"/*/; do
    [ -d "$_d/.git" ] && DIRS="$DIRS $(basename "$_d")"
done
for _d in "$DEV"/*/*/; do
    case "$_d" in */out/*|*/.git/*) continue ;; esac
    if [ -d "$_d/.git" ]; then
        _rel="${_d%/}"; _rel="${_rel#"$DEV"/}"
        DIRS="$DIRS $_rel"
    fi
done
DIRS="${DIRS# }"
if [ "$SKIP_DOCS" = true ]; then
    DIRS=$(printf '%s\n' $DIRS | grep -vx docs | xargs || true)
fi
[ -n "$DIRS" ] || { echo "[sync] $DEV 下未发现 git 仓库目录" >&2; exit 1; }
echo "[sync] 比较仓库目录: $(echo "$DIRS" | tr '\n' ' ')"
SKIP_RE='(/\.git/|/out/|__pycache__|\.o$|\.a$|\.o\.d$|\.cmd$|\.mod$|~$)'

scrub_secrets_in() {
    local root="$1"
    [ -d "$root" ] || return 0
    local f
    while IFS= read -r -d '' f; do
        echo "[sync] scrub bailian: $f"
        cat > "$f" <<'EOF'
[bailian]
app_id              = YOUR_APP_ID
app_secret          = YOUR_APP_SECRET
api_key             = YOUR_API_KEY
device_name         = YOUR_DEVICE_NAME
EOF
    done < <(find "$root" -type f -name 'app_bailian_config.ini' -print0 2>/dev/null || true)
    local rtsp_c="${root}/services/network/rtsp/rtsp_server/rtsp_replay.c"
    [ -f "$rtsp_c" ] || rtsp_c="${root}/framework/services/network/rtsp/rtsp_server/rtsp_replay.c"
    if [ -f "$rtsp_c" ] && grep -q 'strcpy(password, "anyka123")' "$rtsp_c"; then
        echo "[sync] scrub rtsp default password: $rtsp_c"
        sed -i 's/strcpy(password, "anyka123")/strcpy(password, "")/' "$rtsp_c"
    fi
    local weather_c="${root}/services/weather/src/weather_service.c"
    [ -f "$weather_c" ] || weather_c="${root}/application/services/weather/src/weather_service.c"
    if [ -f "$weather_c" ] && grep -q 'SzABRFg3R8b1qS3Q_' "$weather_c"; then
        echo "[sync] scrub weather default api key: $weather_c"
        sed -i 's/"SzABRFg3R8b1qS3Q_"/"YOUR_WEATHER_API_KEY"/' "$weather_c"
    fi
    while IFS= read -r -d '' f; do
        if grep -q 'YOUR_RTC_APP_ID' "$f" 2>/dev/null; then
            continue
        fi
        echo "[sync] scrub volc ini: $f"
        cat > "$f" <<'EOF'
[volc]
app_id = YOUR_RTC_APP_ID
room_id = YOUR_ROOM_ID
user_id = YOUR_USER_ID
token = ${VOLC_RTC_TOKEN}
end_point_id = YOUR_ENDPOINT_ID
task_id = YOUR_TASK_ID
sk = ${VOLC_SK}
ak = ${VOLC_AK}
rtc_app_id = YOUR_RTC_APP_ID
rtc_app_key = ${VOLC_RTC_APP_KEY}
default_end_point_id = YOUR_ENDPOINT_ID
default_voice_type = YOUR_VOICE_TYPE
asr_app_id = YOUR_ASR_APP_ID
asr_access_token = ${VOLC_ASR_TOKEN}
tts_app_id = YOUR_TTS_APP_ID
tts_access_token = ${VOLC_TTS_TOKEN}
account_id = YOUR_ACCOUNT_ID
duplex_mode = full
enable_vad_interrupt = 1
asr_silence_time_ms = 800
vision_enable = 1
EOF
    done < <(find "$root" -type f -name 'app_volc_config.ini' -print0 2>/dev/null || true)
    while IFS= read -r -d '' f; do
        if grep -q 'psk=' "$f" && grep -q 'YOUR_WIFI_PSK' "$f"; then
            continue
        fi
        if grep -q 'psk=' "$f"; then
            echo "[sync] scrub wpa psk: $f"
            sed -i -E 's/^([[:space:]]*psk[[:space:]]*=[[:space:]]*")[^"]*(")/\1YOUR_WIFI_PSK\2/' "$f"
        fi
    done < <(find "$root" -type f -name 'wpa_supplicant.conf' -print0 2>/dev/null || true)
}

# develop 文档和 manifest 仍写内部组织与 develop 分支。同步进 release 后改成公开面，
# 避免下次同步又把 OpenCelestia / develop 分支带回来。账号占位由 scrub_secrets_in 处理。
rewrite_release_public_refs() {
    local rel="$1"
    local f
    while IFS= read -r -d '' f; do
        grep -q 'OpenCelestia' "$f" || continue
        echo "[sync] rewrite org: ${f#"$rel"/}"
        sed -i 's/OpenCelestia/OpenCelestia/g' "$f"
    done < <(find "$rel/docs" "$rel/manifest" "$rel/project" "$rel/framework" \
        "$rel/application" "$rel/hardware" "$rel/system/core" "$rel/third_party" \
        -type f \( -name '*.md' -o -name '*.xml' \) -print0 2>/dev/null || true)

    local xml="$rel/manifest/default.xml"
    if [ -f "$xml" ]; then
        echo "[sync] rewrite manifest/default.xml"
        sed -i \
            -e 's#https://github.com/OpenCelestia#https://gitee.com/OpenCelestia#g' \
            -e 's/OpenCelestia/OpenCelestia/g' \
            -e 's/revision="develop"/revision="release"/' \
            -e 's/develop 分支/release 分支/g' \
            "$xml"
    fi

    local md
    for md in "$rel/manifest/README.md" "$rel/manifest/DOWNLOAD.md" \
        "$rel/docs/README.md" "$rel/docs/quick-start/download.md"; do
        [ -f "$md" ] || continue
        sed -i \
            -e 's/celestia-anypi/celestia-release/g' \
            -e 's/-b develop/-b release/g' \
            -e 's/checkout develop/checkout release/g' \
            -e 's/develop 分支/release 分支/g' \
            "$md"
    done

    local readme="$rel/project/README.md"
    if [ -f "$readme" ] && grep -q '不得随开源版本公开分发' "$readme"; then
        echo "[sync] rewrite project README open-source note"
        python3 - "$readme" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
old = """> ⚠️ **重要**：各产品 `system/AnyCloud39AV*` 目录为 **Anyka SoC BSP/SDK（厂商专有）**，以及 `patch/platform/lib/` 下的 `libak_nne`、`libak_nna`、`libmpi_svp` 等**厂商二进制**、模型/字库/烧录工具，均**不受 Apache-2.0 覆盖**，不得随开源版本公开分发，须经授权渠道单独获取。
>
> 板级配置（`wpa_supplicant.conf`、`*_wlan_config.ini` 等）**不得**包含真实 Wi-Fi 凭据，请使用占位符。"""
new = """> 各产品目录里，对应该 SoC 的 board / patch 会带上这块板要用的模块（`.ko`、板级 `.so`），随产品工程一起维护，不按 Apache-2.0 再许可。完整内核 SDK 仍解压到 `system/<SoC>/<SDK>/`，打包时与 board 上的同名模块一起使用。
>
> 板级配置里的账号和口令保持 `YOUR_*` 或 `${...}` 占位，按本机环境填写即可。"""
if old in text:
    p.write_text(text.replace(old, new, 1), encoding="utf-8")
PY
    fi
}

release_open_source_cleanup() {
    local rel="$1"
    rm -rf "$rel/docs/design" 2>/dev/null || true
    find "$rel/docs" -maxdepth 1 -type f -name 'mi_*.md' -delete 2>/dev/null || true
    rm -f "$rel/application/MI_INTEGRATION.md" 2>/dev/null || true
    rm -rf "$rel/project/anypi_luna_mi" 2>/dev/null || true
    rm -rf "$rel/application/packages/ipcamera/mike_cam" 2>/dev/null || true
    scrub_secrets_in "$rel"
    scrub_secrets_in "$rel/framework"
    scrub_secrets_in "$rel/application"
    scrub_secrets_in "$rel/project"
    rewrite_release_public_refs "$rel"
}

# 可执行位以 develop 仓 git 记录为准，避免 rsync/SMB 导致 .h/.c 仅 mode 变化
normalize_tree_modes_from_git() {
    local dev="$1"
    local rel="$2"
    [ -d "$dev/.git" ] || return 0
    while IFS= read -r line; do
        local mode path
        mode=$(awk '{print $1}' <<<"$line")
        path=$(awk '{print $4}' <<<"$line")
        [ -n "$path" ] || continue
        [ -f "$rel/$path" ] || continue
        if [ "$mode" = "100755" ]; then
            chmod 755 "$rel/$path" 2>/dev/null || true
        else
            chmod 644 "$rel/$path" 2>/dev/null || true
        fi
    done < <(git -C "$dev" ls-tree -r HEAD --full-tree 2>/dev/null || true)
}

apply_git_index_modes_from_dev() {
    local dev="$1"
    local rel_repo="$2"
    [ -d "$dev/.git" ] && [ -d "$rel_repo/.git" ] || return 0
    while IFS= read -r line; do
        local mode path
        mode=$(awk '{print $1}' <<<"$line")
        path=$(awk '{print $4}' <<<"$line")
        [ -n "$path" ] || continue
        git -C "$rel_repo" ls-files --error-unmatch "$path" &>/dev/null || continue
        if [ "$mode" = "100755" ]; then
            git -C "$rel_repo" update-index --chmod=+x -- "$path" 2>/dev/null || true
        else
            git -C "$rel_repo" update-index --chmod=-x -- "$path" 2>/dev/null || true
        fi
    done < <(git -C "$dev" ls-tree -r HEAD --full-tree 2>/dev/null || true)
}

sync_repo_modes_from_dev() {
    local d="$1"
    normalize_tree_modes_from_git "$DEV/$d" "$REL/$d"
    apply_git_index_modes_from_dev "$DEV/$d" "$REL/$d"
}

if [ "$USE_RSYNC" = true ]; then
    echo "[sync] dev=$DEV rel=$REL  (rsync, no hash)$([ "$SKIP_DOCS" = true ] && echo ' skip-docs')$([ "$SKIP_THIRD_PARTY" = true ] && echo ' skip-third-party')"
    RSYNC_EX=(--archive --delete --no-perms --exclude=.git/ --exclude=out/)
    for d in $DIRS; do
        case "$d" in docs) [ "$SKIP_DOCS" = true ] && continue ;; esac
        case "$d" in third_party) [ "$SKIP_THIRD_PARTY" = true ] && continue ;; esac
        [ -d "$DEV/$d" ] || continue
        mkdir -p "$REL/$(dirname "$d")"
        echo "[sync] rsync $d"
        rsync "${RSYNC_EX[@]}" "$DEV/$d/" "$REL/$d/"
        sync_repo_modes_from_dev "$d"
    done
    release_open_source_cleanup "$REL"
    echo "[sync] done (rsync)"
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

gen_hashes() {  # $1=base_dir
    cd "$1" || exit 1
    for d in $DIRS; do
        [ -d "$d" ] || continue
        find "$d" -type f 2>/dev/null
    done | grep -Ev "$SKIP_RE" \
        | grep -v -e '/docs/design/' -e '/docs/mi_[^.]*\.md$' -e 'application/cloud/mike/' \
        | grep -v '^manifest/default\.xml$' \
        > "$TMP/files.txt"
    git hash-object --stdin-paths < "$TMP/files.txt" > "$TMP/h.txt"
    local n1 n2
    n1=$(wc -l < "$TMP/h.txt"); n2=$(wc -l < "$TMP/files.txt")
    [ "$n1" = "$n2" ] || { echo "[sync] hash 数与文件数不一致 ($1): $n1 vs $n2" >&2; exit 1; }
    # tab 分列，正确支持含空格的路径
    paste "$TMP/h.txt" "$TMP/files.txt"
}

echo "[sync] dev=$DEV rel=$REL$([ "$DRY_RUN" = true ] && echo '  (dry-run)')"
gen_hashes "$DEV" > "$TMP/dev_hashes.txt"
gen_hashes "$REL" > "$TMP/rel_hashes.txt"

awk -F'\t' '
    NR==FNR { dev[$2]=$1; next }
    { relh[$2]=$1 }
    END {
        for (p in dev) { if (!(p in relh) || relh[p] != dev[p]) print "C\t" p }
        for (p in relh) { if (!(p in dev)) print "D\t" p }
    }
' "$TMP/dev_hashes.txt" "$TMP/rel_hashes.txt" > "$TMP/diff.txt"

awk -F'\t' '$1=="C"' "$TMP/diff.txt" | sort > "$TMP/copy.txt"
if [ "$NO_DELETE" = true ]; then
    : > "$TMP/del.txt"
else
    awk -F'\t' '$1=="D" && $2 !~ /^third_party\// && $2 !~ /^manifest\/default\.xml$/' "$TMP/diff.txt" > "$TMP/del.txt"
    if [ "$PRUNE_TP" = true ]; then
        awk -F'\t' '$1=="D" && $2 ~ /^third_party\//' "$TMP/diff.txt" >> "$TMP/del.txt"
    fi
fi

echo "[sync] 拷贝/更新 $(wc -l < "$TMP/copy.txt") 个文件, 删除 $(wc -l < "$TMP/del.txt") 个多余文件"
awk -F'\t' '{ n=substr($2,1,index($2,"/")-1); cnt[n]++ } END { for (k in cnt) printf "  %-12s %d\n", k, cnt[k] }' "$TMP/copy.txt"
awk -F'\t' '{ n=substr($2,1,index($2,"/")-1); cnt[n]++ } END { for (k in cnt) printf "  %-12s %d (删)\n", k, cnt[k] }' "$TMP/del.txt"

if [ "$DRY_RUN" = true ]; then
    echo "[sync] dry-run: 差异清单在 $TMP/copy.txt / $TMP/del.txt"
    exit 0
fi

while IFS=$'\t' read -r st f; do
    mkdir -p "$REL/$(dirname "$f")"
    cp -f "$DEV/$f" "$REL/$f" || echo "[sync] 拷贝失败: $f" >&2
done < "$TMP/copy.txt"

while IFS=$'\t' read -r st f; do
    rm -f "$REL/$f" || echo "[sync] 删除失败: $f" >&2
done < "$TMP/del.txt"

for d in $DIRS; do
    sync_repo_modes_from_dev "$d"
done

# 固定收尾：开源树不含的内容 + 脱敏
release_open_source_cleanup "$REL"

echo "[sync] done"
