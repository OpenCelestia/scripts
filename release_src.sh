#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
#
# release_src.sh — minimal source export for one or more products.
#
# Reads project/<product>/config.mk and copies only enabled modules to the
# destination (default out/<product>/release-src/; multiple products are
# merged into one union tree).
#
# Exports: build.sh, scripts/ (build tooling), docs/ (excluding design/ and mi_* protocol
# docs), manifest/, root LICENSE/NOTICE/README/CONTRIBUTING, system/core, per-product
# project/<product>/ (all top-level files incl. setup_toolchain.sh etc.), third_party
# (+ vendor_rules.mk + THIRD_PARTY_NOTICES.md), hardware/, framework/, application/.
#
# Skips: repo out/ and build artifacts (*.o/*.a/*.so etc.), other products under project/,
# other SoC HAL, disabled application packages, vendor cloud SDKs
# under application/cloud (proprietary third-party SDKs — opt in via --with-cloud),
# docs/design, docs/mi_*.md, application/MI_INTEGRATION.md.
# NOTE: project/ overlay .ko/.so/.a/.img/.bin stay (open-source tier C, not Apache-2.0).
# application/cloud prebuilt libraries are still omitted unless --with-cloud.
# Vendor BSP (system/<SoC>/<SDK>/) is omitted unless --with-vendor-bsp.
#
# 用法：
#   bash scripts/release_src.sh --product-name anypi_luna
#   bash scripts/release_src.sh --product-name anypi_nova_dev [--with-vendor-bsp]
#   bash scripts/release_src.sh --product-name anypi_luna,anypi_nova,anypi_mira_dev --dest out/release-open
#   bash scripts/release_src.sh --product-name anypi_nova --with-cloud   # 含 application/cloud 厂商 SDK
#
# 也可由 build.sh --copy-build-src 调用（此时 build.sh 不编译，只拷源码）。
set -euo pipefail

PRODUCTS_ARG=""
WITH_VENDOR_BSP=false
WITH_CLOUD=false
DEST_OVERRIDE=""
_next_prod=0
_next_dest=0
for _a in "$@"; do
    case "$_a" in
        --product-name|--product_name) _next_prod=1 ;;
        --product-name=*|--product_name=*) PRODUCTS_ARG="${_a#*=}" ;;
        --dest) _next_dest=1 ;;
        --dest=*) DEST_OVERRIDE="${_a#*=}" ;;
        --with-vendor-bsp) WITH_VENDOR_BSP=true ;;
        --with-cloud) WITH_CLOUD=true ;;
        --help|-h) sed -n '2,24p' "$0"; exit 0 ;;
        *)
            if [ "${_next_prod:-0}" = "1" ]; then PRODUCTS_ARG="$_a"; _next_prod=0
            elif [ "${_next_dest:-0}" = "1" ]; then DEST_OVERRIDE="$_a"; _next_dest=0
            fi ;;
    esac
done

SCRIPT_DIR=$(readlink -f "$(dirname "$0")")
SRC=$(readlink -f "$SCRIPT_DIR/..")        # 仓库根
# 兼容单独放置的 scripts/ 目录：仅当上级有 project/<首个产品>/config.mk 时才认上级为根
_first_prod_arg="${PRODUCTS_ARG%%,*}"
[ -f "$SCRIPT_DIR/../project/$_first_prod_arg/config.mk" ] || SRC="$SCRIPT_DIR"
ROOT="$SRC"

# 解析产品列表（逗号分隔）→ 校验每个产品；未指定时退回缓存/交互（与 build.sh 共用缓存）。
PRODUCT_CACHE="$ROOT/out/.build_product_name"
PRODUCTS=()
if [ -n "$PRODUCTS_ARG" ]; then
    IFS=',' read -r -a PRODUCTS <<< "$PRODUCTS_ARG"
fi
_valid_product() { [ -n "$1" ] && [ -f "$ROOT/project/$1/config.mk" ]; }
# 去空白 + 去重
if [ "${#PRODUCTS[@]}" -gt 0 ]; then
    _seen=" "
    _uniq=()
    for _p in "${PRODUCTS[@]}"; do
        _p="$(echo "$_p" | tr -d '[:space:]')"
        [ -z "$_p" ] && continue
        case "$_seen" in *" $_p "*) continue ;; esac
        _valid_product "$_p" || { echo "[release_src] 未知产品: $_p（$ROOT/project/$_p/config.mk 不存在）" >&2; exit 1; }
        _seen="$_seen$_p "
        _uniq+=("$_p")
    done
    PRODUCTS=("${_uniq[@]}")
fi
if [ "${#PRODUCTS[@]}" -eq 0 ]; then
    if [ -f "$PRODUCT_CACHE" ]; then
        _cached=$(tr -d '[:space:]' < "$PRODUCT_CACHE")
        _valid_product "$_cached" && PRODUCTS=("$_cached")
    fi
fi
if [ "${#PRODUCTS[@]}" -eq 0 ]; then
    if [ ! -t 0 ]; then
        echo "[release_src] 未指定产品且非交互环境；请用 --product-name <name[,name2,...]> 指定。" >&2
        echo "[release_src] 可选产品：$(ls -d "$ROOT"/project/*/ 2>/dev/null | sed 's#.*/project/##;s#/##' | grep -v '^$' | tr '\n' ' ')" >&2
        exit 1
    fi
    mapfile -t _products < <(ls -d "$ROOT"/project/*/ 2>/dev/null | sed 's#.*/project/##;s#/##' | grep -v '^$')
    if [ "${#_products[@]}" -eq 0 ]; then
        echo "[release_src] 在 $ROOT/project/ 下未找到任何产品" >&2; exit 1
    fi
    echo "[release_src] 未指定产品，请选择（多个用空格分隔，如 1 3）："
    for i in "${!_products[@]}"; do
        echo "  $((i+1))) ${_products[$i]}"
    done
    read -p "选择 [1-${#_products[@]}]: " _choice
    PRODUCTS=()
    for _c in $_choice; do
        if ! [[ "$_c" =~ ^[0-9]+$ ]] || [ "$_c" -lt 1 ] || [ "$_c" -gt "${#_products[@]}" ]; then
            echo "[release_src] 无效选择: $_c" >&2; exit 1
        fi
        PRODUCTS+=("${_products[$((_c-1))]}")
    done
    mkdir -p "$ROOT/out"
    echo "${PRODUCTS[0]}" > "$PRODUCT_CACHE"   # 选择后持久化，下次直接运行
fi

PRODUCT_NAME="${PRODUCTS[0]}"   # 兼容后续提示信息
if [ -n "$DEST_OVERRIDE" ]; then
    DEST="$DEST_OVERRIDE"
elif [ "${#PRODUCTS[@]}" -eq 1 ]; then
    DEST="$ROOT/out/$PRODUCT_NAME/release-src"
else
    DEST="$ROOT/out/release-src-union"
fi

# 多产品并集：收集全部 SoC platform（copy_hal_module 只删不在集合内的 hal/<SoC>）
declare -A PLATFORM_SET=()

##############################
# 解析 config.mk → CONFIG_<X>=<val> 关联数组（每次 load_cfg 覆盖）
#################################
declare -A CFG_VAL=()
load_cfg() {
    CFG_VAL=()
    local cfg_file="$ROOT/project/$1/config.mk"
    while IFS='=' read -r _k _v; do
        _k="${_k%%#*}"            # 去行内注释
        _k="${_k#export }"; _k="${_k#export}"   # 去行首 export
        _k="$(echo "$_k" | tr -d '[:space:]')"
        _v="${_v%%#*}"
        _v="$(echo "$_v" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//')"
        [ -n "$_k" ] && CFG_VAL["$_k"]="$_v"
    done < "$cfg_file"
}
cfg() { echo "${CFG_VAL[$1]:-}"; }          # cfg CONFIG_X → 值
enabled() { [ "$(cfg "$1")" = "y" ]; }      # enabled CONFIG_X → 0/1

echo "[release_src] products=${PRODUCTS[*]} → $DEST"
rm -rf "$DEST"
mkdir -p "$DEST"

# Strip build junk under a path already under $DEST (relative to $DEST).
# Removes nested out/ trees only — not board SDK paths like project/.../board/.../scripts/.
prune_copied_tree() {
    local rel="$1"
    [ -d "$DEST/$rel" ] || return 0
    find "$DEST/$rel" -type d \( -name .git -o -name out -o -name build -o -name __pycache__ -o -name .cursor \) \
        -prune -exec rm -rf {} + 2>/dev/null || true
    find "$DEST/$rel" -type f \( \
        -name '*.o' -o -name '*.o.d' -o -name '*.bak' -o -name '.gitignore' -o -name '*.ps1' \
        -o -name tmp.cache -o -name config.status -o -name config.log -o -name libtool \) \
        -delete 2>/dev/null || true
    # project/ overlay blobs are tier C and stay. Elsewhere they are build output or cloud SDK.
    case "$rel" in
        project|project/*) ;;
        *)
            find "$DEST/$rel" -type f \( \
                -name '*.a' -o -name '*.so' -o -name '*.so.*' \
                -o -name '*.ko' -o -name '*.img' -o -name '*.bin' \) \
                -delete 2>/dev/null || true
            ;;
    esac
}

# Copy a directory tree (path relative to $ROOT), then prune_copied_tree.
# Merge-safe: 用 cp -r "<src>/." 合并进已存在的目标目录（多产品并集时目标可能已存在）。
copy_dir() {
    local rel="$1"
    [ -d "$ROOT/$rel" ] || return 0
    mkdir -p "$DEST/$rel"
    if command -v rsync >/dev/null 2>&1; then
        rsync -a --exclude='out/' "$ROOT/$rel/" "$DEST/$rel/"
    else
        cp -r "$ROOT/$rel/." "$DEST/$rel/"
    fi
    prune_copied_tree "$rel"
}
# 拷单文件（源不存在时静默跳过，不触发 set -e）
copy_file() {
    if [ -f "$ROOT/$1" ]; then
        mkdir -p "$DEST/$(dirname "$1")"
        cp "$ROOT/$1" "$DEST/$1"
    fi
}
# 拷某模块目录，仅保留 PLATFORM_SET 内 SoC 的 hal/ 子目录
copy_hal_module() {
    local mod="$1"
    [ -d "$ROOT/hardware/$mod" ] || return 0
    copy_dir "hardware/$mod"
    # 删除不在任何已选产品 platform 集合内的 hal/<SoC>/
    [ "${#PLATFORM_SET[@]}" -gt 0 ] || return 0
    local d
    for d in "$DEST/hardware/$mod"/hal/*/ ; do
        [ -d "$d" ] || continue
        local bn=$(basename "$d")
        [ -n "${PLATFORM_SET[$bn]:-}" ] || rm -rf "$d"
    done
}

##############################
# build.sh + scripts/（仓库构建工具；不含内部调试脚本）
#################################
copy_file build.sh
for _f in build.sh release_src.sh sync_to_release.sh README.md LICENSE NOTICE CONTRIBUTING.md; do
    copy_file "scripts/$_f"
done

##############################
# docs/（不含 design/ 与 mi_* 通信协议文档）与 manifest/
#################################
copy_dir docs
rm -rf "$DEST/docs/design" 2>/dev/null || true
find "$DEST/docs" -maxdepth 1 -type f -name 'mi_*.md' -delete 2>/dev/null || true
copy_dir manifest

##############################
# 仓库根 meta 文件
#################################
for _f in README.md LICENSE NOTICE CONTRIBUTING.md; do
    copy_file "$_f"
done

##############################
# system/core（横向基础库，始终）
#################################
copy_dir system/core

##############################
# system/<SoC>/<SDK>/（厂商 BSP；默认不含，--with-vendor-bsp 含）
#################################
if $WITH_VENDOR_BSP; then
    for _p in "${PRODUCTS[@]}"; do
        load_cfg "$_p"
        _plat="$(cfg CONFIG_SOC_PLATFORM)"; _sdk="$(cfg CONFIG_SOC_SDK_VERSION)"
        if [ -n "$_plat" ] && [ -n "$_sdk" ] && [ -d "$ROOT/system/$_plat/$_sdk" ]; then
            copy_dir "system/$_plat/$_sdk"
        fi
    done
fi

##############################
# third_party/<lib>（按 CONFIG_THIRD_PARTY_<LIB>=y；多版本并存时只拷 config.mk 指定版本）
#################################
declare -A TP_MAP=(
    [LVGL]=lvgl [FFMPEG]=ffmpeg [MBEDTLS]=mbedtls [OPENSSL]=openssl [CURL]=curl
    [WSS]=libwebsockets [CJSON]=cjson [INIPARSER]=iniparser [JPEG]=jpeg [JPEGDEC]=jpegdec
    [LIBPNG]=libpng [FREETYPE]=freetype [ZLIB]=zlib [TSLIB]=tslib [ICONV]=iconv
    [ZXING]=zxing [AWTK]=awtk [JERRYSCRIPT]=jerryscript [ASRIB]=asr
)
# 拷一个 third_party 库：有 <lib>-<version> 版本子目录时只拷该版本 + 顶层 Makefile/CMakeLists；否则整目录（扁平单版本库）。
copy_tp_lib() {
    local key="$1" lib="$2"
    [ -d "$ROOT/third_party/$lib" ] || return 0
    local ver; ver="$(cfg "CONFIG_THIRD_PARTY_${key}_VERSION")"
    if [ -n "$ver" ] && [ -d "$ROOT/third_party/$lib/$lib-$ver" ]; then
        mkdir -p "$DEST/third_party/$lib"
        if [ -f "$ROOT/third_party/$lib/Makefile" ]; then
            cp "$ROOT/third_party/$lib/Makefile" "$DEST/third_party/$lib/"
        fi
        if [ -f "$ROOT/third_party/$lib/CMakeLists.txt" ]; then
            cp "$ROOT/third_party/$lib/CMakeLists.txt" "$DEST/third_party/$lib/"
        fi
        copy_dir "third_party/$lib/$lib-$ver"
    else
        copy_dir "third_party/$lib"
    fi
}
copy_file third_party/Makefile
copy_file third_party/vendor_rules.mk          # build.sh -t <module> 时 -f ../vendor_rules.mk
copy_file third_party/THIRD_PARTY_NOTICES.md   # 开源许可清单

##############################
# hardware/（include 始终 + 按 CONFIG_HW_* 启用模块 + 仅已选 SoC hal）
#################################
copy_dir hardware/include
copy_file hardware/hardware.c
copy_file hardware/Makefile
for _f in README.md LICENSE NOTICE CONTRIBUTING.md; do copy_file "hardware/$_f"; done

##############################
# framework/ 顶层（services 按 CONFIG_FW_*；runtime/gui/gateway 按开关）
#################################
copy_file framework/Makefile
for _f in README.md LICENSE NOTICE CONTRIBUTING.md; do copy_file "framework/$_f"; done
copy_file application/Makefile
for _f in README.md LICENSE NOTICE CONTRIBUTING.md; do copy_file "application/$_f"; done
rm -f "$DEST/application/MI_INTEGRATION.md" 2>/dev/null || true   # 小米对接文档，不开源

##############################
# 逐产品导出（project/ + 按该产品 config 启用的模块）
#################################
for PRODUCT_NAME in "${PRODUCTS[@]}"; do
    load_cfg "$PRODUCT_NAME"
    SOC_PLATFORM="$(cfg CONFIG_SOC_PLATFORM)"
    [ -n "$SOC_PLATFORM" ] && PLATFORM_SET["$SOC_PLATFORM"]=1

    ##############################
    # project/<product>/（顶层全部文件 + include + 本 SoC/SDK 板级 overlay）
    #################################
    local_prod="project/$PRODUCT_NAME"
    base="$ROOT/$local_prod"
    [ -d "$base" ] || { echo "[release_src] missing $local_prod" >&2; exit 1; }
    # 顶层散文件全拷（config.mk / package.sh / build_soc_system.sh / setup_toolchain.sh / *.sh / Makefile / README.md …）
    for _f in "$base"/*; do
        [ -f "$_f" ] && copy_file "$local_prod/$(basename "$_f")"
    done
    [ -d "$base/include" ] && copy_dir "$local_prod/include"
    _sdk="$(cfg CONFIG_SOC_SDK_VERSION)"
    if [ -n "$SOC_PLATFORM" ] && [ -n "$_sdk" ] && [ -d "$base/system/$SOC_PLATFORM/$_sdk" ]; then
        copy_dir "$local_prod/system/$SOC_PLATFORM/$_sdk"
        [ -f "$base/system/README.md" ] && copy_file "$local_prod/system/README.md"
    elif [ -d "$base/system" ]; then
        echo "[release_src] WARN: $local_prod/system/$SOC_PLATFORM/$_sdk missing; copying all of $local_prod/system" >&2
        copy_dir "$local_prod/system"
    fi
    prune_copied_tree "$local_prod"

    ##############################
    # third_party/<lib>（本产品启用的库）
    #################################
    for _lib in "${!TP_MAP[@]}"; do
        enabled "CONFIG_THIRD_PARTY_$_lib" && copy_tp_lib "$_lib" "${TP_MAP[$_lib]}"
    done

    ##############################
    # hardware/（本产品启用的模块；hal/<SoC> 由 PLATFORM_SET 统一裁剪）
    #################################
    enabled CONFIG_HW_AUDIO       && copy_hal_module audio
    enabled CONFIG_HW_CAMERA      && copy_hal_module camera
    enabled CONFIG_HW_DISPLAY     && copy_hal_module display
    enabled CONFIG_HW_OSD         && copy_hal_module osd
    enabled CONFIG_HW_GPU         && copy_hal_module gpu
    enabled CONFIG_HW_VISION_ISP  && copy_hal_module vision/isp
    enabled CONFIG_HW_VISION_MOTION_DETECT && copy_hal_module vision/motion_detect
    enabled CONFIG_HW_WIFI        && copy_hal_module network/wifi
    enabled CONFIG_HW_ETHERNET    && copy_hal_module network/ethernet
    { enabled CONFIG_HW_WIFI || enabled CONFIG_HW_ETHERNET; } && copy_hal_module network/net
    { enabled CONFIG_HW_INPUT_KEYBOARD || enabled CONFIG_HW_INPUT_TOUCH; } && copy_hal_module input
    enabled CONFIG_HW_SOC_PLATFORM && copy_hal_module soc_platform
    # driver 子模块
    declare -A DRV_MAP=(
        [GPIO]=gpio [ADC]=adc [PWM]=pwm [MOTOR]=motor [LED]=led [IR]=ir
        [WDT]=wdt [EFUSE]=efuse [BLKDEV]=blkdev [MMC]=blkdev
    )
    for _d in "${!DRV_MAP[@]}"; do
        enabled "CONFIG_HW_DRIVER_$_d" && copy_hal_module "driver/${DRV_MAP[$_d]}"
    done
    [ -f "$ROOT/hardware/vision/Makefile" ] && enabled CONFIG_HW_VISION_ISP && copy_file hardware/vision/Makefile

    ##############################
    # framework/（services 按 CONFIG_FW_*；runtime/gui/gateway 按开关）
    #################################
    declare -A FW_SVC=([MULTIMEDIA]=multimedia [NETWORK]=network [NOTIFICATION]=notification [DRIVER]=device [STORAGE]=storage)
    for _s in "${!FW_SVC[@]}"; do
        enabled "CONFIG_FW_$_s" && copy_dir "framework/services/${FW_SVC[$_s]}"
    done
    [ -d "$ROOT/framework/services/include" ] && copy_dir framework/services/include
    [ -f "$ROOT/framework/services/Makefile" ] && copy_file framework/services/Makefile
    enabled CONFIG_FW_SYSTEM        && copy_dir framework/runtime
    { enabled CONFIG_FW_GUI_GRAPHICS || enabled CONFIG_FW_GUI_LVGL || enabled CONFIG_FW_GUI_AWTK; } && copy_dir framework/ui
    enabled CONFIG_APP_RTSP         && copy_dir framework/gateway/rtsp_protocol
    enabled CONFIG_APP_NEBULA       && copy_dir framework/gateway/nebula_protocol
    [ -f "$ROOT/framework/gateway/Makefile" ] && { enabled CONFIG_APP_RTSP || enabled CONFIG_APP_NEBULA; } && copy_file framework/gateway/Makefile

    ##############################
    # application/
    #################################
    enabled CONFIG_APP_MAIN_ENTRY && copy_dir application/app_main
    # services（weather 随 CONFIG_APP_WEATHER；uvc 随 CONFIG_APP_UVC）—— luna clock 等引用 weather_service.h
    enabled CONFIG_APP_WEATHER && copy_dir application/services/weather
    enabled CONFIG_APP_UVC && copy_dir application/services/uvc
    copy_dir application/packages/common
    if enabled CONFIG_APP_PACKAGES_TABLET; then
        copy_dir application/packages/tablet/launcher
        for _d in "$ROOT"/application/packages/tablet/*/ ; do
            _bn=$(basename "$_d"); [ "$_bn" = launcher ] && continue
            enabled "CONFIG_APP_TABLET_${_bn^^}" && copy_dir "application/packages/tablet/$_bn"
        done
        [ -f "$ROOT/application/packages/tablet/Makefile" ] && copy_file application/packages/tablet/Makefile
    fi
    if enabled CONFIG_APP_PACKAGES_WEARABLE; then
        copy_dir application/packages/wearable/launcher
        for _d in "$ROOT"/application/packages/wearable/*/ ; do
            _bn=$(basename "$_d"); [ "$_bn" = launcher ] && continue
            enabled "CONFIG_APP_WEARABLE_${_bn^^}" && copy_dir "application/packages/wearable/$_bn"
        done
        [ -f "$ROOT/application/packages/wearable/Makefile" ] && copy_file application/packages/wearable/Makefile
    fi
    if enabled CONFIG_APP_PACKAGES_IPCAMERA; then
        copy_dir application/packages/ipcamera
    fi
    if enabled CONFIG_APP_PACKAGES_VEGA; then
        copy_dir application/packages/vega/launcher
        enabled CONFIG_APP_VEGA_CAMERA && copy_dir application/packages/vega/camera
        enabled CONFIG_APP_VEGA_HW_TEST && copy_dir application/packages/vega/vega_hw_test
        enabled CONFIG_APP_VEGA_SETTING && [ -d "$ROOT/application/packages/vega/setting" ] && \
            copy_dir application/packages/vega/setting
        [ -f "$ROOT/application/packages/vega/Makefile" ] && copy_file application/packages/vega/Makefile
    fi
    # Legacy aliases (pre-packages layout)
    if enabled CONFIG_APP_GUI_NOVA; then
        copy_dir application/gui/nova/launcher
        for _d in "$ROOT"/application/gui/nova/*/ ; do
            _bn=$(basename "$_d"); [ "$_bn" = launcher ] && continue
            enabled "CONFIG_APP_NOVA_${_bn^^}" && copy_dir "application/gui/nova/$_bn"
        done
        [ -f "$ROOT/application/gui/nova/Makefile" ] && copy_file application/gui/nova/Makefile
    fi
    if enabled CONFIG_APP_GUI_LUNA; then
        copy_dir application/gui/luna/launcher
        for _d in "$ROOT"/application/gui/luna/*/ ; do
            _bn=$(basename "$_d"); [ "$_bn" = launcher ] && continue
            enabled "CONFIG_APP_LUNA_${_bn^^}" && copy_dir "application/gui/luna/$_bn"
        done
        [ -f "$ROOT/application/gui/luna/Makefile" ] && copy_file application/gui/luna/Makefile
    fi
    # cloud 适配（按 CONFIG_APP_CLOUD_<ID>=y；默认不含——厂商 SDK 专有，--with-cloud 显式开启）
    declare -A CLOUD_MAP=([TUYA]=tuya [VOLC]=volc_engine [ALIYUN]=aliyun [MIKE]=mike)
    _has_cloud=0
    for _c in "${!CLOUD_MAP[@]}"; do
        if enabled "CONFIG_APP_CLOUD_$_c"; then
            _has_cloud=1
            if $WITH_CLOUD; then
                copy_dir "application/cloud/${CLOUD_MAP[$_c]}"
            fi
        fi
    done
    if [ "$_has_cloud" = 1 ] && ! $WITH_CLOUD; then
        echo "[release_src] WARN: $PRODUCT_NAME 启用了 CONFIG_APP_CLOUD_*，但未加 --with-cloud；application/cloud 未导出（厂商 SDK 专有）。" >&2
    fi
    if $WITH_CLOUD && [ "$_has_cloud" = 1 ] && [ -f "$ROOT/application/cloud/Makefile" ]; then
        copy_file application/cloud/Makefile
    fi
done

##############################
# Final prune (tests, stray project dirs, board prebuilt modules)
#################################
if ! enabled CONFIG_FW_TESTS; then
    rm -rf "$DEST/framework/tests" "$DEST/hardware/tests" 2>/dev/null || true
fi
rm -rf "$DEST/application/tests" 2>/dev/null || true
# Safety: release must not contain other products under project/.
if [ -d "$DEST/project" ]; then
    for _pd in "$DEST/project"/*/; do
        [ -d "$_pd" ] || continue
        _keep=0
        for _p in "${PRODUCTS[@]}"; do [ "$(basename "$_pd")" = "$_p" ] && _keep=1; done
        [ "$_keep" = 1 ] || rm -rf "$_pd"
    done
fi
# project/ overlay binaries are tier C and are kept.
# Release tree must not contain repo-root out/ (build output stays outside export).
rm -rf "$DEST/out" 2>/dev/null || true
# 安全兜底：开源导出不应包含的敏感文件（即使上面逻辑变化）
rm -rf "$DEST/docs/design" "$DEST/scripts/out" 2>/dev/null || true
find "$DEST/docs" -maxdepth 1 -type f -name 'mi_*.md' -delete 2>/dev/null || true
rm -f "$DEST/application/MI_INTEGRATION.md" 2>/dev/null || true

_bad=0
if ! $WITH_CLOUD; then
    if find "$DEST/application" -type f \( -name '*.so' -o -name '*.so.*' -o -name '*.a' \) 2>/dev/null | grep -q .; then
        echo "[release_src] ERROR: application/ still contains SDK binaries" >&2
        _bad=1
    fi
fi
if grep -R -l -E 'enc:v1:[A-Za-z0-9]|AKLT[A-Za-z0-9]' "$DEST/project" "$DEST/application" >/dev/null 2>&1; then
    echo "[release_src] ERROR: credential material remains under project/ or application/" >&2
    _bad=1
fi
[ "$_bad" = 0 ] || exit 1

echo "[release_src] done → $DEST"
echo "[release_src] products: ${PRODUCTS[*]}"
$WITH_VENDOR_BSP || echo "[release_src] Vendor BSP system/<SoC>/<SDK>/ omitted unless --with-vendor-bsp."
$WITH_CLOUD       || echo "[release_src] application/cloud (vendor SDKs) omitted unless --with-cloud."
echo "[release_src] Tips: use CONFIG_*=n in config.mk to drop modules; release excludes other project/* trees."
