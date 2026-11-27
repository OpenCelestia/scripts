#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
#
# sync_from_develop.sh — 把 develop 工作树增量同步到 release_github（GitHub 开源树）。
#
# 与 develop/scripts/sync_to_release.sh 同思路，但目标是 OpenCelestia / main：
#   - 远端与分支保持本树（GitHub OpenCelestia + gitee.xml 镜像），不引入 celestia-anypi / develop
#   - 不同步 destudio；manifest 不加入 destudio，保留 docs→AGENTS.md linkfile
#   - application：仅同步本树已有的共用应用；develop 新增的包应用不拷入
#   - 保留本树开源规范文件（open-source.md、*.en.md、docs/skills、scripts/studio 等）不被删除
#   - system/core：若 develop 侧提交更旧则跳过
#   - 只改工作树，不 git commit
#
# 用法：
#   bash scripts/sync_from_develop.sh
#   bash scripts/sync_from_develop.sh --dry-run
#   bash scripts/sync_from_develop.sh --dev /s/develop --rel /s/release_github
set -euo pipefail

DEV=""
REL=""
DRY_RUN=false
NO_DELETE=false
PRUNE_TP=false
SKIP_DOCS=false
SKIP_THIRD_PARTY=false
SKIP_CORE=false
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
        --skip-third-party) SKIP_THIRD_PARTY=true ;;
        --skip-core) SKIP_CORE=true ;;
        --help|-h) sed -n '2,20p' "$0"; exit 0 ;;
        *)
            case "$_next" in
                1) DEV="$_a"; _next=0 ;;
                2) REL="$_a"; _next=0 ;;
            esac ;;
    esac
done
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
[ -n "$DEV" ] || DEV=$(cd "$SCRIPT_DIR/../../develop" 2>/dev/null && pwd || true)
[ -n "$DEV" ] || DEV="/s/develop"
[ -n "$REL" ] || REL=$(cd "$SCRIPT_DIR/.." && pwd)
[ -d "$DEV/framework" ] && [ -d "$REL/framework" ] || {
    echo "[sync] 用法: $0 [--dev <develop树>] [--rel <release_github树>] [--dry-run]" >&2
    exit 1
}

# develop 相对本树新增的应用包（不同步进开源树）
APP_SKIP_RE='(^|/)application/packages/tablet/(calculator|calendar|emu|gallery|music_player|recoder|snake)(/|$)'
APP_SKIP_RE="$APP_SKIP_RE"'|(^|/)application/packages/ipcamera/mike_cam(/|$)'
APP_SKIP_RE="$APP_SKIP_RE"'|(^|/)application/packages/vega(/|$)'
APP_SKIP_RE="$APP_SKIP_RE"'|(^|/)application/cloud/mike(/|$)'
APP_SKIP_RE="$APP_SKIP_RE"'|(^|/)application/MI_INTEGRATION\.md$'
APP_SKIP_RE="$APP_SKIP_RE"'|(^|/)project/anypi_luna_mi(/|$)'

# 本树开源规范 / 双语：develop 没有也不要删（skills/studio 已随 develop 删除，不再保护）
PROTECT_RE='(^|/)docs/open-source(\.en)?\.md$'
PROTECT_RE="$PROTECT_RE"'|\.en\.[A-Za-z0-9]+$'
PROTECT_RE="$PROTECT_RE"'|(^|/)manifest/(default|gitee)\.xml$'
PROTECT_RE="$PROTECT_RE"'|(^|/)manifest/(DOWNLOAD|README)\.en\.md$'
PROTECT_RE="$PROTECT_RE"'|(^|/)scripts/sync_from_develop\.sh$'
PROTECT_RE="$PROTECT_RE"'|(^|/)README\.zh-CN\.md$'
PROTECT_RE="$PROTECT_RE"'|(^|/)application/cloud/.*/lib/README\.md$'
PROTECT_RE="$PROTECT_RE"'|(^|/)project/PROPRIETARY\.md$'

# repo 工具下 .git 可能是目录或 gitfile；两者都算仓库。强制跳过 destudio。
is_git_repo() { [ -d "$1/.git" ] || [ -f "$1/.git" ]; }

DIRS=""
for _d in "$DEV"/*/; do
    is_git_repo "$_d" || continue
    _b=$(basename "$_d")
    # destudio 已纳入开源树；随其它仓一并比较
    DIRS="$DIRS $_b"
done
for _d in "$DEV"/*/*/; do
    case "$_d" in */out/*|*/.git/*) continue ;; esac
    if is_git_repo "$_d"; then
        _rel="${_d%/}"; _rel="${_rel#"$DEV"/}"
        DIRS="$DIRS $_rel"
    fi
done
DIRS="${DIRS# }"
if [ "$SKIP_DOCS" = true ]; then
    DIRS=$(printf '%s\n' $DIRS | grep -vx docs | xargs || true)
fi
if [ "$SKIP_THIRD_PARTY" = true ]; then
    DIRS=$(printf '%s\n' $DIRS | grep -vx third_party | xargs || true)
fi
if [ "$SKIP_CORE" = true ]; then
    DIRS=$(printf '%s\n' $DIRS | grep -vx 'system/core' | xargs || true)
fi
# core：develop 提交更旧则跳过，避免回退
if printf '%s\n' $DIRS | grep -qx 'system/core'; then
    if is_git_repo "$DEV/system/core" && is_git_repo "$REL/system/core"; then
        _d_ts=$(git -C "$DEV/system/core" log -1 --format=%ct 2>/dev/null || echo 0)
        _r_ts=$(git -C "$REL/system/core" log -1 --format=%ct 2>/dev/null || echo 0)
        if [ "$_d_ts" -gt 0 ] && [ "$_r_ts" -gt 0 ] && [ "$_d_ts" -lt "$_r_ts" ]; then
            echo "[sync] skip system/core (develop older than release_github)"
            DIRS=$(printf '%s\n' $DIRS | grep -vx 'system/core' | xargs || true)
        fi
    fi
fi
# manifest：远端与公开说明已是 OpenCelestia 定制，不从 develop 覆盖 xml/双语；其余 md 也不拷，避免写回内部组织名
DIRS=$(printf '%s\n' $DIRS | grep -vx manifest | xargs || true)

[ -n "$DIRS" ] || { echo "[sync] 无待同步仓库目录" >&2; exit 1; }
echo "[sync] 比较仓库目录: $(echo "$DIRS" | tr '\n' ' ')"

# 含 repo 的 .git 文件指针、闭源库、备份与设计稿（开源树不收 docs/design）
SKIP_RE='((^|/)\.git(/|$)|/out/|__pycache__|\.o$|\.a$|\.so$|\.o\.d$|\.cmd$|\.mod$|\.bak$|~$)'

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

    # enc:v1: 密文：清空 settings / wlan 配置里的值
    while IFS= read -r -d '' f; do
        if grep -qE 'enc:v1:[A-Za-z0-9]' "$f" 2>/dev/null; then
            echo "[sync] scrub enc:v1 in $f"
            sed -i -E 's/(enc:v1:)[A-Za-z0-9+/=]+/\1/g' "$f"
        fi
    done < <(find "$root" -type f \( -name 'settings.json' -o -name '*wlan_config.ini' -o -name '*.json' -o -name '*.ini' \) -print0 2>/dev/null || true)
}

# 把误带入的内部组织名改写成 OpenCelestia 公开面（不改 default.xml / gitee.xml 结构）
rewrite_github_public_refs() {
    local rel="$1"
    local f
    while IFS= read -r -d '' f; do
        case "$f" in
            */manifest/default.xml|*/manifest/gitee.xml) continue ;;
        esac
        grep -qE 'celestia-anypi|celestia-release' "$f" 2>/dev/null || continue
        echo "[sync] rewrite org → OpenCelestia: ${f#"$rel"/}"
        sed -i \
            -e 's#https://gitee.com/celestia-anypi#https://github.com/OpenCelestia#g' \
            -e 's#https://gitee.com/celestia-release#https://gitee.com/OpenCelestia#g' \
            -e 's/celestia-anypi/OpenCelestia/g' \
            -e 's/celestia-release/OpenCelestia/g' \
            "$f"
    done < <(find "$rel/docs" "$rel/project" "$rel/framework" \
        "$rel/application" "$rel/hardware" "$rel/system/core" "$rel/third_party" "$rel/scripts" \
        -type f \( -name '*.md' -o -name '*.xml' -o -name '*.yaml' -o -name '*.yml' \) -print0 2>/dev/null || true)

    # 文档里若写 develop 分支下载，改成 main（不动已经正确的 OpenCelestia 文案过多也无妨）
    for md in "$rel/docs/README.md" "$rel/docs/quick-start/download.md"; do
        [ -f "$md" ] || continue
        sed -i \
            -e 's/-b develop/-b main/g' \
            -e 's/checkout develop/checkout main/g' \
            -e 's/revision="develop"/revision="main"/g' \
            -e 's/develop 分支/main 分支/g' \
            "$md" 2>/dev/null || true
    done
}

github_open_source_cleanup() {
    local rel="$1"
    rm -rf "$rel/docs/design" 2>/dev/null || true
    find "$rel/docs" -maxdepth 1 -type f -name 'mi_*.md' -delete 2>/dev/null || true
    rm -f "$rel/application/MI_INTEGRATION.md" 2>/dev/null || true
    rm -rf "$rel/project/anypi_luna_mi" 2>/dev/null || true
    rm -rf "$rel/application/packages/ipcamera/mike_cam" 2>/dev/null || true
    rm -rf "$rel/application/packages/vega" 2>/dev/null || true
    for app in calculator calendar emu gallery music_player recoder snake; do
        rm -rf "$rel/application/packages/tablet/$app" 2>/dev/null || true
    done
    # D 级：application/cloud 下闭源库
    find "$rel/application/cloud" -type f \( -name '*.a' -o -name '*.so' \) -delete 2>/dev/null || true
    # 确保 mike 仅保留桩（若误同步了版本目录则删掉）
    if [ -d "$rel/application/cloud/mike" ]; then
        find "$rel/application/cloud/mike" -mindepth 1 -maxdepth 1 -type d -exec rm -rf {} + 2>/dev/null || true
    fi
    scrub_secrets_in "$rel"
    scrub_secrets_in "$rel/framework"
    scrub_secrets_in "$rel/application"
    scrub_secrets_in "$rel/project"
    rewrite_github_public_refs "$rel"
}

normalize_tree_modes_from_git() {
    local dev="$1"
    local rel="$2"
    is_git_repo "$dev" || return 0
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
    is_git_repo "$dev" && is_git_repo "$rel_repo" || return 0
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

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

gen_hashes() {  # $1=base_dir
    cd "$1" || exit 1
    for d in $DIRS; do
        [ -d "$d" ] || continue
        find "$d" -type f 2>/dev/null
    done | grep -Ev "$SKIP_RE" \
        | grep -Ev "$APP_SKIP_RE" \
        | grep -Ev '(^|/)docs/design(/|$)' \
        | grep -Ev '(^|/)docs/mi_[^./]*\.md$' \
        | grep -Ev '(^|/)docs/guide/devstudio\.md$' \
        | grep -v -e '^manifest/' \
        > "$TMP/files.txt"
    git hash-object --stdin-paths < "$TMP/files.txt" > "$TMP/h.txt"
    local n1 n2
    n1=$(wc -l < "$TMP/h.txt"); n2=$(wc -l < "$TMP/files.txt")
    [ "$n1" = "$n2" ] || { echo "[sync] hash 数与文件数不一致 ($1): $n1 vs $n2" >&2; exit 1; }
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
    # 用 ENVIRON 传正则，避免 awk -v 吃掉反斜杠
    PROTECT_RE="$PROTECT_RE" awk -F'\t' '
        BEGIN { pre=ENVIRON["PROTECT_RE"] }
        $1=="D" {
            if ($2 ~ /^third_party\//) next
            if (pre != "" && $2 ~ pre) next
            print
        }
    ' "$TMP/diff.txt" > "$TMP/del.txt"
    if [ "$PRUNE_TP" = true ]; then
        awk -F'\t' '$1=="D" && $2 ~ /^third_party\//' "$TMP/diff.txt" >> "$TMP/del.txt"
    fi
fi

echo "[sync] 拷贝/更新 $(wc -l < "$TMP/copy.txt") 个文件, 删除 $(wc -l < "$TMP/del.txt") 个多余文件"
awk -F'\t' '{ n=substr($2,1,index($2,"/")-1); if (n=="system") n="system/" substr($2,8,index(substr($2,8),"/")-1); cnt[n]++ } END { for (k in cnt) printf "  %-16s %d\n", k, cnt[k] }' "$TMP/copy.txt" | sort
awk -F'\t' '{ n=substr($2,1,index($2,"/")-1); cnt[n]++ } END { for (k in cnt) printf "  %-16s %d (删)\n", k, cnt[k] }' "$TMP/del.txt" | sort

# 保存差异清单到 rel 临时文件便于复查（不入库）
mkdir -p "$REL/out"
cp "$TMP/copy.txt" "$REL/out/sync_from_develop_copy.txt"
cp "$TMP/del.txt" "$REL/out/sync_from_develop_del.txt"

if [ "$DRY_RUN" = true ]; then
    echo "[sync] dry-run: 清单 → $REL/out/sync_from_develop_{copy,del}.txt"
    exit 0
fi

while IFS=$'\t' read -r st f; do
    [ -n "${f:-}" ] || continue
    mkdir -p "$REL/$(dirname "$f")"
    cp -f "$DEV/$f" "$REL/$f" || echo "[sync] 拷贝失败: $f" >&2
done < "$TMP/copy.txt"

while IFS=$'\t' read -r st f; do
    [ -n "${f:-}" ] || continue
    rm -f "$REL/$f" || echo "[sync] 删除失败: $f" >&2
done < "$TMP/del.txt"

# 模式对齐在 SMB/慢盘上极慢；无 commit 需求时跳过（可用 SYNC_MODES=1 打开）
if [ "${SYNC_MODES:-0}" = "1" ]; then
    for d in $DIRS; do
        sync_repo_modes_from_dev "$d"
    done
else
    echo "[sync] skip mode normalize (set SYNC_MODES=1 to enable)"
fi

github_open_source_cleanup "$REL"

echo "[sync] done (no commit)"
echo "[sync] manifest 保持本树 default.xml / gitee.xml（OpenCelestia / main）"
echo "[sync] 复查: $REL/out/sync_from_develop_copy.txt / sync_from_develop_del.txt"
