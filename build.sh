#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# getopt runs later; must pre-parse --product-name here or REL_PROJECT_DIR/CONFIG_* will point to the wrong project.
PRODUCT_NAME=""
# Pre-parse --product-name / --product_name (and = forms) from CLI; getopt validates later.
# Also detect --help so the interactive product prompt can be skipped for help.
_prev=""; _want_help=""
for _a in "$@"; do
    if [ -n "$_prev" ]; then PRODUCT_NAME="$_a"; _prev=""; continue; fi
    case "$_a" in
        --product-name|--product_name) _prev=1 ;;
        --product-name=*|--product_name=*) PRODUCT_NAME="${_a#*=}" ;;
        --help) _want_help=1 ;;
    esac
done
PROJECT_DIR_NAME="$PRODUCT_NAME"
# Only an explicit --product-name counts. A cached product is not enough for -d.
EXPLICIT_PRODUCT="$PRODUCT_NAME"

# Ensure cross toolchains are on PATH (ARM for Luna/AV100_V2, RISC-V for Nova/AV200).
# Both live under /opt; append bin/ to PATH and lib/ to LD_LIBRARY_PATH (toolchain-bundled
# libmpfr etc.). Idempotent. (Was scripts/env/arm-anycloud-toolchain.sh; now inlined here.)
for _tc in /opt/arm-anycloud-linux-uclibcgnueabi /opt/riscv64-anyka-linux-musl; do
    [ -d "$_tc/bin" ] && case ":$PATH:" in *":$_tc/bin:"*) ;; *) PATH="$PATH:$_tc/bin" ;; esac
    [ -d "$_tc/lib" ] && case ":$LD_LIBRARY_PATH:" in *":$_tc/lib:"*) ;; *) LD_LIBRARY_PATH="${LD_LIBRARY_PATH:+$LD_LIBRARY_PATH:}$_tc/lib" ;; esac
done
export PATH LD_LIBRARY_PATH

# Script may be at repo root (build.sh) or in scripts/ (scripts/build.sh). SRC_DIR = repo root.
SCRIPT_DIR=$(readlink -f "$(dirname $0)")
if [ -f "$SCRIPT_DIR/../project/$PROJECT_DIR_NAME/config.mk" ]; then
    SRC_DIR=$(readlink -f "$SCRIPT_DIR/..")
else
    case "$SCRIPT_DIR" in
    */scripts)
        if [ -f "$SCRIPT_DIR/../third_party/Makefile" ]; then
            SRC_DIR=$(readlink -f "$SCRIPT_DIR/..")
        else
            SRC_DIR=$SCRIPT_DIR
        fi
        ;;
    *)
        SRC_DIR=$SCRIPT_DIR
        ;;
    esac
fi
# Avoid SRC_DIR being / (e.g. when script is at /scripts); prefer PWD if it has project config
if [ -z "$SRC_DIR" ] || [ "$SRC_DIR" = "/" ]; then
    if [ -f "project/$PROJECT_DIR_NAME/config.mk" ]; then
        SRC_DIR=$(readlink -f .)
    else
        SRC_DIR=$SCRIPT_DIR
    fi
fi
ROOT=$SRC_DIR

##############################
# Resolve product (interactive if not specified)
#################################
# PRODUCT_NAME may already be set by the pre-parse above (--product-name) or be empty.
# Order: --product-name → cached choice (.build_product_name) → interactive prompt.
# Selection is skipped for --help (let getopt handle it and exit before product-path use).
PRODUCT_CACHE="$ROOT/out/.build_product_name"
_valid_product() { [ -n "$1" ] && [ -f "$ROOT/project/$1/config.mk" ]; }
if [ -z "${_want_help:-}" ]; then
    if ! _valid_product "$PRODUCT_NAME"; then
        PRODUCT_NAME=""
        if [ -f "$PRODUCT_CACHE" ]; then
            _cached=$(tr -d '[:space:]' < "$PRODUCT_CACHE")
            _valid_product "$_cached" && PRODUCT_NAME="$_cached"
        fi
    fi
    if [ -z "$PRODUCT_NAME" ]; then
        # Q1: prefer anypi_nova as default when valid
        if _valid_product "anypi_nova"; then
            PRODUCT_NAME="anypi_nova"
            mkdir -p "$ROOT/out"
            echo "$PRODUCT_NAME" > "$PRODUCT_CACHE"
        elif [ ! -t 0 ]; then
            echo "[build.sh] No product specified and environment is not interactive; use --product-name <name>." >&2
            echo "[build.sh] Available products: $(ls -d "$ROOT"/project/*/ 2>/dev/null | sed 's#.*/project/##;s#/##' | grep -v '^$' | tr '\n' ' ')" >&2
            exit 1
        else
        mapfile -t _products < <(ls -d "$ROOT"/project/*/ 2>/dev/null | sed 's#.*/project/##;s#/##' | grep -v '^$')
        if [ "${#_products[@]}" -eq 0 ]; then
            echo "[build.sh] No products found under $ROOT/project/" >&2; exit 1
        fi
        echo "[build.sh] No product specified, please select:"
        for i in "${!_products[@]}"; do
            echo "  $((i+1))) ${_products[$i]}"
        done
        read -p "Select [1-${#_products[@]}]: " _choice
        if ! [[ "$_choice" =~ ^[0-9]+$ ]] || [ "$_choice" -lt 1 ] || [ "$_choice" -gt "${#_products[@]}" ]; then
            echo "[build.sh] Invalid choice: $_choice" >&2; exit 1
        fi
        PRODUCT_NAME="${_products[$((_choice-1))]}"
        mkdir -p "$ROOT/out"
        echo "$PRODUCT_NAME" > "$PRODUCT_CACHE"   # Persisted to out/ after selection; reused on next run
        fi
    fi
fi
PROJECT_DIR_NAME="$PRODUCT_NAME"

RELEASE_ENABLED=false            # whether to generate a release build
RELEASE_DIR=""                   # resolved after --product-name is parsed
RELEASE_DIR_ABS=""               # --release absolute path
RELEASE_SUBPATH=""               # --release relative path (relative to out/<product>)

##############################
#build
#################################
cfg_mk_value()
{
    grep -E "^${1}[[:space:]]*(\?)?=" "$PROJECT_CONFIG_FILE" 2>/dev/null | tail -1 | cut -d '=' -f2- | tr -d ' \r\n'
}

cfg_master_off_skip()
{
    local varname="$1"
    local master=""
    case "$varname" in
        CONFIG_FW_MULTIMEDIA_*)
            master="CONFIG_FW_MULTIMEDIA" ;;
        CONFIG_FW_NETWORK_*)
            master="CONFIG_FW_NETWORK" ;;
        CONFIG_FW_DEVICE_*)
            master="CONFIG_FW_DRIVER" ;;
        CONFIG_FW_NOTIFICATION_*)
            master="CONFIG_FW_NOTIFICATION" ;;
        CONFIG_FW_STORAGE_*)
            master="CONFIG_FW_STORAGE" ;;
        CONFIG_APP_WEARABLE_DASHCAM_*)
            master="CONFIG_APP_WEARABLE_DASHCAM" ;;
        CONFIG_APP_WEARABLE_*)
            master="CONFIG_APP_PACKAGES_WEARABLE" ;;
        CONFIG_APP_TABLET_*)
            master="CONFIG_APP_PACKAGES_TABLET" ;;
        # Legacy aliases (pre-packages layout); keep until product configs are fully migrated
        CONFIG_APP_LUNA_DASHCAM_*)
            master="CONFIG_APP_LUNA_DASHCAM" ;;
        CONFIG_APP_LUNA_*)
            master="CONFIG_APP_GUI_LUNA" ;;
        CONFIG_APP_NOVA_*)
            master="CONFIG_APP_GUI_NOVA" ;;
        CONFIG_APP_IPCAMERA_*)
            master="CONFIG_APP_PACKAGES_IPCAMERA" ;;
    esac
    if [ -n "$master" ]; then
        local mv
        mv=$(cfg_mk_value "$master")
        if [ "$mv" != "y" ]; then
            return 0
        fi
    fi
    return 1
}

prepare_config()
{
    # Generate config.h into out build include (PROJECT_GEN_INCLUDE_DIR); copy legit
    # hand-written headers (app_globle_config.h, lv_conf.h, ...) from source project/include first.
    # #include "config.h" = project CONFIG_* macros (this generated file).
    # #include "system_config.h" = system/core iniparser/cJSON API.
    if test -d $SRC_DIR/$REL_PROJECT_DIR ; then
        mkdir -p "$PROJECT_GEN_INCLUDE_DIR"
        cp -f $SRC_DIR/$REL_PROJECT_DIR/include/*.h "$PROJECT_GEN_INCLUDE_DIR"/ 2>/dev/null || true
        local cfg_h="$PROJECT_GEN_INCLUDE_DIR/config.h"
        {
            echo "// auto generated config.h from config.mk"
            echo "#ifndef CELESTIA_PROJECT_CONFIG_H"
            echo "#define CELESTIA_PROJECT_CONFIG_H"
        } > "$cfg_h"
        while IFS= read -r line; do
            clean_line=$(echo "$line" | sed 's/#.*//' | tr -d '[:space:]')
            [ -z "$clean_line" ] && continue
            varname=$(echo "$clean_line" | cut -d= -f1)
            value=$(echo "$clean_line" | cut -d= -f2-)
            if cfg_master_off_skip "$varname"; then
                if [ "$value" = "y" ]; then
                    echo "[config] WARN: master off, ignoring ${varname}=y"
                fi
                continue
            fi
            case "$varname" in
                CONFIG_LCD_HOR_RES|CONFIG_LCD_VER_RES|CONFIG_HW_DISPLAY_COLOR_SWIZZLE)
                    if [ -n "$value" ] && [ "$value" != "y" ] && [ "$value" != "n" ]; then
                        echo "#ifndef $varname" >> "$cfg_h"
                        echo "#define $varname $value" >> "$cfg_h"
                        echo "#endif" >> "$cfg_h"
                    fi
                    ;;
                CONFIG_APP_MAIN_TARGET)
                    if [ -n "$value" ] && [ "$value" != "y" ] && [ "$value" != "n" ]; then
                        echo "#ifndef CONFIG_APP_MAIN_TARGET" >> "$cfg_h"
                        echo "#define CONFIG_APP_MAIN_TARGET \"$value\"" >> "$cfg_h"
                        echo "#endif" >> "$cfg_h"
                    fi
                    ;;
                *)
                    if [ "$value" = "y" ]; then
                        echo "#ifndef $varname" >> "$cfg_h"
                        echo "#define $varname 1" >> "$cfg_h"
                        echo "#endif" >> "$cfg_h"
                    fi
                    ;;
            esac
        done < <(grep '^CONFIG_' "$PROJECT_CONFIG_FILE")
        echo "#endif /* CELESTIA_PROJECT_CONFIG_H */" >> "$cfg_h"
    fi

    PROJECT_DIR=$SRC_DIR/$REL_PROJECT_DIR
    export PROJECT_DIR
}

pre_build()
{
    # out/config is no longer used; remove if it exists (legacy logic that copied project there is deprecated)
    rm -rf $CONFIG_DIR

    # check install path
    if test ! -d $INSTALL_DIR ; then
        mkdir -p $INSTALL_DIR
    fi

    # check build path
    if test ! -d $BUILD_DIR ; then
        mkdir -p $BUILD_DIR
    fi

    # Prepare config (generate config.h into out build include, do not create out/config)
    prepare_config
}

build_system_core()
{
    if [ ! -d ${SYSTEM_CORE_INSTALL_DIR} ] ; then
        mkdir -p ${SYSTEM_CORE_INSTALL_DIR}
    fi

    # Check if CONFIG_THIRD_PARTY_CJSON is enabled
    CONFIG_THIRD_PARTY_CJSON=`grep "^CONFIG_THIRD_PARTY_CJSON\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \n' | tail -1`
    
    # If cJSON is enabled, ensure third_party is built first
    if [ "$CONFIG_THIRD_PARTY_CJSON" == "y" ]; then
        CJSON_HEADER="$THIRD_PARTY_INSTALL_DIR/cjson/include/cJSON.h"
        if [ ! -f "$CJSON_HEADER" ]; then
            echo "cJSON is enabled but cJSON.h not found at $CJSON_HEADER"
            echo "Building third_party first..."
            build_third_party
        fi
    fi

    # Note: THIRD_PARTY_INSTALL_DIR is required for third-party library headers (iniparser, cjson)
    # Note: SOC_PLATFORM_INSTALL_DIR is required for platform SDK headers (ak_mem.h, etc.)
    make -C $SRC_DIR/$REL_SYSTEM_CORE_DIR \
        SYSTEM_CORE_INSTALL_DIR=$SYSTEM_CORE_INSTALL_DIR \
        BUILD_DIR=$BUILD_DIR/$REL_SYSTEM_CORE_DIR \
        THIRD_PARTY_INSTALL_DIR=$THIRD_PARTY_INSTALL_DIR \
        SOC_PLATFORM_INSTALL_DIR=$SOC_PLATFORM_INSTALL_DIR \
        SOC_PLATFORM_DIR=$SOC_PLATFORM_DIR \
        COMPILATION_RULES=$COMPILATION_RULES \
        PROJECT_CONFIG_FILE=$PROJECT_CONFIG_FILE \
        install

    if test $? -ne 0 ; then
        echo "system/core build failed!"
        exit 1
    fi
}

build_hardware()
{
    if [ ! -d ${HARDWARE_INSTALL_DIR} ] ; then
        mkdir -p ${HARDWARE_INSTALL_DIR}
    fi

    CONFIG_THIRD_PARTY_ICONV=`grep "^CONFIG_THIRD_PARTY_ICONV\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \n' | tail -1`
    CONFIG_HW_OSD=`grep "^CONFIG_HW_OSD\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \n' | tail -1`
    if [ "$CONFIG_THIRD_PARTY_ICONV" == "y" ] && [ "$CONFIG_HW_OSD" == "y" ]; then
        ICONV_LIBDIR="$THIRD_PARTY_INSTALL_DIR/iconv/lib"
        if [ ! -d "$ICONV_LIBDIR" ] || { [ ! -f "$ICONV_LIBDIR/libiconv.a" ] && ! ls "$ICONV_LIBDIR"/libiconv.so* 1>/dev/null 2>&1; }; then
            echo "OSD needs libiconv but not found under $ICONV_LIBDIR"
            echo "Building third_party first..."
            build_third_party
        fi
    fi

    # Pass REL_SOC_PLATFORM_DIR/SOC_PLATFORM_DIR so hardware can find platform includes
    make -C $SRC_DIR/$REL_HARDWARE_DIR \
        HARDWARE_INSTALL_DIR=$HARDWARE_INSTALL_DIR \
        BUILD_DIR=$BUILD_DIR/hardware \
        BUILD_HARDWARE_DIR=$BUILD_DIR/hardware \
        SRC_HARDWARE_DIR=$SRC_DIR/$REL_HARDWARE_DIR \
        SYSTEM_CORE_INSTALL_DIR=$SYSTEM_CORE_INSTALL_DIR \
        SYSTEM_CORE_BUILD_DIR=$BUILD_DIR/$REL_SYSTEM_CORE_DIR \
        SOC_PLATFORM_INSTALL_DIR=$SOC_PLATFORM_INSTALL_DIR \
        SOC_PLATFORM_DIR=$SOC_PLATFORM_DIR \
        SOC_PLATFORM_BUILD_DIR=$SOC_PLATFORM_BUILD_DIR \
        ROOTFS_DIR=$ROOTFS_DIR \
        REL_SOC_PLATFORM_DIR=$REL_SOC_PLATFORM_DIR \
        COMPILATION_RULES=$COMPILATION_RULES \
        PROJECT_CONFIG_FILE=$PROJECT_CONFIG_FILE \
        PROJECT_DIR=$PROJECT_DIR \
        THIRD_PARTY_INSTALL_DIR=$THIRD_PARTY_INSTALL_DIR \
        all

    if test $? -ne 0 ; then
        echo "hardware build failed!"
        exit 1
    fi
}

build_third_party()
{
    # If a module name is specified, build only that module
    if [ -n "$THIRD_PARTY_MODULE" ]; then
        module_dir="$THIRD_PARTY_MODULE"
        # Ensure module name ends with /
        if [[ ! "$module_dir" =~ /$ ]]; then
            module_dir="$module_dir/"
        fi
        
        echo "Building third_party module: $module_dir"
        
        # Check if the module exists
        if [ ! -d "$SRC_DIR/$REL_THIRD_PARTY_DIR/$module_dir" ]; then
            echo "Error: third_party module '$module_dir' not found at $SRC_DIR/$REL_THIRD_PARTY_DIR/$module_dir"
            exit 1
        fi
        
        # Build the specified module (using 'all' target, which builds and installs)
        if [ -f "$SRC_DIR/$REL_THIRD_PARTY_DIR/$module_dir/Makefile" ]; then
            make -C $SRC_DIR/$REL_THIRD_PARTY_DIR/$module_dir \
                -f Makefile \
                -f ../vendor_rules.mk \
                all \
                BUILD_DIR=$BUILD_DIR/third_party/$module_dir \
                THIRD_PARTY_INSTALL_DIR="$INSTALL_DIR/$REL_THIRD_PARTY_DIR" \
                PROJECT_DIR=$PROJECT_DIR \
                COMPILATION_RULES=$COMPILATION_RULES \
                PROJECT_CONFIG_FILE=$PROJECT_CONFIG_FILE
        else
            echo "Error: Makefile not found for module $module_dir"
            exit 1
        fi
        
        if test $? -ne 0 ; then
            echo "third_party module '$module_dir' build failed!"
            exit 1
        fi
        return
    fi
    
    # All intermediate files go to out/build/third_party
    make -C $SRC_DIR/$REL_THIRD_PARTY_DIR \
        BUILD_DIR=$BUILD_DIR/third_party \
        BUILD_THIRD_PARTY_DIR=$BUILD_DIR/third_party \
        SRC_THIRD_PARTY_DIR=$SRC_DIR/$REL_THIRD_PARTY_DIR \
        THIRD_PARTY_INSTALL_DIR="$INSTALL_DIR/$REL_THIRD_PARTY_DIR" \
        PROJECT_DIR=$PROJECT_DIR \
        COMPILATION_RULES=$COMPILATION_RULES \
        PROJECT_CONFIG_FILE=$PROJECT_CONFIG_FILE \
        all

    if test $? -ne 0 ; then
        echo "third_party build failed!"
        exit 1
    fi
}

build_framework()
{
    # Check if CONFIG_FW_GUI_LVGL is enabled
    CONFIG_FW_GUI_LVGL=`grep "^CONFIG_FW_GUI_LVGL\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \n' | tail -1`
    
    # If LVGL is enabled, ensure third_party (LVGL) is built first
    if [ "$CONFIG_FW_GUI_LVGL" == "y" ]; then
        LVGL_LIB="$THIRD_PARTY_INSTALL_DIR/lvgl/lib/liblvgl.a"
        if [ ! -f "$LVGL_LIB" ]; then
            echo "LVGL is enabled but liblvgl.a not found at $LVGL_LIB"
            echo "Building third_party first..."
            build_third_party
        fi
    fi

    # Check if CONFIG_THIRD_PARTY_CJSON is enabled (for app_main module)
    CONFIG_THIRD_PARTY_CJSON=`grep "^CONFIG_THIRD_PARTY_CJSON\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \n' | tail -1`
    
    # If cJSON is enabled, ensure third_party is built first
    if [ "$CONFIG_THIRD_PARTY_CJSON" == "y" ]; then
        CJSON_HEADER="$THIRD_PARTY_INSTALL_DIR/cjson/include/cJSON.h"
        if [ ! -f "$CJSON_HEADER" ]; then
            echo "cJSON is enabled but cJSON.h not found at $CJSON_HEADER"
            echo "Building third_party first..."
            build_third_party
        fi
    fi

    CONFIG_THIRD_PARTY_ICONV=`grep "^CONFIG_THIRD_PARTY_ICONV\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \n' | tail -1`
    if [ "$CONFIG_THIRD_PARTY_ICONV" == "y" ]; then
        ICONV_LIBDIR="$THIRD_PARTY_INSTALL_DIR/iconv/lib"
        if [ ! -d "$ICONV_LIBDIR" ] || { [ ! -f "$ICONV_LIBDIR/libiconv.a" ] && ! ls "$ICONV_LIBDIR"/libiconv.so* 1>/dev/null 2>&1; }; then
            echo "CONFIG_THIRD_PARTY_ICONV=y but libiconv not found under $ICONV_LIBDIR"
            echo "Building third_party first..."
            build_third_party
        fi
    fi

    # Hint: if libsystem_core.so arch mismatches the cross-compiler, linker will report "file in wrong format"
    if [ -f "${SYSTEM_CORE_INSTALL_DIR}/lib/libsystem_core.so" ] && command -v file >/dev/null 2>&1; then
        echo "[build_framework] hint: libsystem_core.so -> $(file -b "${SYSTEM_CORE_INSTALL_DIR}/lib/libsystem_core.so")"
    fi

    make -C $SRC_DIR/$REL_FRAMEWORK_DIR \
        BUILD_DIR=$BUILD_DIR/framework \
        BUILD_FRAWEWORK_DIR=$BUILD_DIR/framework \
        SRC_FRAMEWORK_DIR=$SRC_DIR/$REL_FRAMEWORK_DIR \
        FRAMEWORK_DIR=$SRC_DIR/$REL_FRAMEWORK_DIR \
        FRAMEWORK_INSTALL_DIR=$FRAMEWORK_INSTALL_DIR \
        SYSTEM_CORE_INSTALL_DIR=$SYSTEM_CORE_INSTALL_DIR \
        SYSTEM_CORE_BUILD_DIR=$BUILD_DIR/$REL_SYSTEM_CORE_DIR \
        HARDWARE_INSTALL_DIR=$HARDWARE_INSTALL_DIR \
        SOC_PLATFORM_INSTALL_DIR=$SOC_PLATFORM_INSTALL_DIR \
        SOC_PLATFORM_DIR=$SOC_PLATFORM_DIR \
        THIRD_PARTY_INSTALL_DIR=$THIRD_PARTY_INSTALL_DIR \
        THIRD_PARTY_DIR=$SRC_DIR/$REL_THIRD_PARTY_DIR \
        PROJECT_DIR=$PROJECT_DIR \
        COMPILATION_RULES=$COMPILATION_RULES \
        PROJECT_CONFIG_FILE=$PROJECT_CONFIG_FILE

    if test $? -ne 0 ; then
        echo "framework build failed!"
        exit 1
    fi
}

build_application()
{
    # Install resources (fonts, images, etc.) and app_main into board rootfs (pre-packaging directory),
    # so the subsequent package step can include them when applying SOC_PATCH_DIR overlay.
    # SOC_PLATFORM_DIR=SOC_BOARD_DIR causes nova/app_main install to write into board/rootfs/utils/usr and board/rootfs/
    make -C $SRC_DIR/$REL_APPLICATION_DIR \
        BUILD_DIR=$BUILD_DIR/application \
        BUILD_APPLICATION_DIR=$BUILD_DIR/application \
        SRC_APPLICATION_DIR=$SRC_DIR/$REL_APPLICATION_DIR \
        BUILD_FRAMEWORK_DIR=$BUILD_DIR/framework \
        SRC_FRAMEWORK_DIR=$SRC_DIR/$REL_FRAMEWORK_DIR \
        BUILD_SYSTEM_CORE_DIR=$BUILD_DIR/$REL_SYSTEM_CORE_DIR \
        SRC_SYSTEM_CORE_DIR=$SRC_DIR/$REL_SYSTEM_CORE_DIR \
        SYSTEM_CORE_INSTALL_DIR=$SYSTEM_CORE_INSTALL_DIR \
        FRAMEWORK_INSTALL_DIR=$FRAMEWORK_INSTALL_DIR \
        SOC_PLATFORM_DIR=$SOC_PLATFORM_DIR \
        SOC_PLATFORM_BUILD_DIR=$SOC_PLATFORM_BUILD_DIR \
        PROJECT_DIR=$PROJECT_DIR \
        ROOTFS_DIR=$ROOTFS_DIR

    if test $? -ne 0 ; then
        echo "application build failed!"
        exit 1
    fi
}

build_kernel()
{
    # Use BUILD_DIR as the platform build temp directory; build_soc_system.sh copies platform sources there
    bash "$PROJECT_DIR/build_soc_system.sh" "$SRC_DIR" "$BUILD_DIR" "$REL_SOC_PLATFORM_DIR" "$REL_PROJECT_DIR" "$CONFIG_BOARD" "$SOC_PLATFORM_INSTALL_DIR"

    if test $? -ne 0 ; then
        echo "kernel build failed!"
        exit 1
    fi
}

package()
{
    # rootfs/utils overlay comes from the board directory in source (etc/config, usr/gui/font, etc.),
    # used by extract_fs in build_rootfs.sh: cp $SOC_PATCH_DIR/rootfs/utils/* $rootfs_dir/utils/
    if test -d "$SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/board/$CONFIG_BOARD" ; then
        export SOC_PATCH_DIR=$SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/board/$CONFIG_BOARD
    elif test -d "$SRC_DIR/$REL_SOC_PLATFORM_DIR/board/$CONFIG_BOARD" ; then
        export SOC_PATCH_DIR=$SRC_DIR/$REL_SOC_PLATFORM_DIR/board/$CONFIG_BOARD
    else
        export SOC_PATCH_DIR=
        echo "Warning: no board overlay directory for package (project nor SDK board/$CONFIG_BOARD)"
    fi
    # project patch/rootfs/utils is overlaid again in build_rootfs to avoid being overwritten by board
    export PROJECT_PATCH_UTILS=$SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/patch/rootfs/utils
    # When CONFIG_CELESTIA_FASTSYS=y, also overlay patch_fastsys/rootfs/utils (same order as build_soc_system.sh)
    if [ "$CONFIG_CELESTIA_FASTSYS" = "y" ]; then
        export PROJECT_PATCH_FASTSYS_UTILS=$SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/patch_fastsys/rootfs/utils
    else
        export PROJECT_PATCH_FASTSYS_UTILS=
    fi
    # Use BUILD_DIR as platform build directory; package.sh reads compiled image files from BUILD_DIR
    bash "$PROJECT_DIR/package.sh" "$BUILD_DIR" "$REL_SOC_PLATFORM_DIR" "$RESOURCE_INSTALL_DIR" "$SOC_PLATFORM_INSTALL_DIR"

    if test $? -ne 0 ; then
        echo "package failed!"
        exit 1
    fi
}

install()
{
    echo "install"
}


# Default values
FRAMEWORK_BUILD_FLAG=false
HARDWARE_BUILD_FLAG=false
KERNEL_BUILD_FLAG=false
THIRD_PARTY_BUILD_FLAG=false
APPLICATION_BUILD_FLAG=false
SYSTEM_CORE_BUILD_FLAG=false
PACKAGE_FLAG=false
BUILD_MODULE=""
THIRD_PARTY_MODULE=""
JOBS=1
LOG_LEVEL="INFO"
BUILD_LEVEL="DEBUG"
COPY_BUILD_SRC=false
CLEAN=false
DEVSTUDIO_FORCE=false

show_build_help() {
    echo "Usage: $0 [options]"
    echo ""
    echo "Options:"
    echo "      --help                   Show this help message and exit"
    echo "  -f, --framework              Build framework layer"
    echo "  -h, --hardware               Build hardware layer"
    echo "  -k, --kernel                 Build kernel layer"
    echo "  -t, --third-party [module]   Build third-party layer (optional module name)"
    echo "  -a, --application            Build application layer"
    echo "  -s, --system-core            Build system/core layer only (or with other flags)"
    echo "  -p, --package                Package firmware/image"
    echo "  --product-name <name>        Product under project/ (e.g., anypi_nova, anypi_nova_dev, anypi_luna)"
    echo "  --product_name <name>        Alias of --product-name"
    echo "  --build-module <name>        Build module from config.mk without CONFIG_ prefix (e.g., FW_MULTIMEDIA)"
    echo "  --jobs <N>                   Parallel build jobs (default: 1)"
    echo "  --log-level <LEVEL>          Log level: DEBUG, INFO, ERROR (default: INFO)"
    echo "  --build-level <LEVEL>        Build level: DEBUG or RELEASE (default: DEBUG)"
    echo "  --copy-build-src             Copy source only, do not build"
    echo "  --release [path]             Copy install output to release dir (default: out/<product>/release)"
    echo "  -c, --clean                  Remove out/<product> entirely, or selected layer dirs under it"
    echo "  -d, --devstudio              With --product-name, force rewrite AGENTS.md only (no build)"
    echo ""
    echo "If no layer option is given, a full build (all layers + package) is performed."
    echo "Default product when unset (non-interactive / preferred): anypi_nova"
    echo "Examples:"
    echo "  $0 --product-name anypi_nova -c          # rm -rf out/anypi_nova"
    echo "  $0 --product-name anypi_nova -c -f -a    # clean framework + application under out/"
    echo "  $0 -f -a --product-name anypi_nova_dev --jobs 8"
    echo "  $0 -d --product-name anypi_nova       # force rewrite AGENTS.md only, no build"
}

# Parse command line arguments
TEMP=$(getopt -o 'h,c,f,k,t,a,p,s,d' --long 'hardware,clean,framework,kernel,third-party,application,package,system-core,devstudio,help,product-name:,product_name:,build-module:,jobs:,log-level:,build-level:,copy-build-src,release::' -- "$@")
GETOPT_RET=$?
if [ $GETOPT_RET -ne 0 ] || [ -z "$TEMP" ]; then
    echo "Error: invalid or unknown command-line option(s)." >&2
    echo "" >&2
    show_build_help
    exit 1
fi
eval set -- "$TEMP"

while true; do
    case $1 in
        --help)
            show_build_help
            exit 0
            ;;
        -f | --framework)
            FRAMEWORK_BUILD_FLAG="true"
            shift
            ;;
        -h | --hardware)
            HARDWARE_BUILD_FLAG="true"
            shift
            ;;
        -k | --kernel)
            KERNEL_BUILD_FLAG="true"
            shift
            ;;
        -t | --third-party)
            THIRD_PARTY_BUILD_FLAG="true"
            # Check if next argument is a module name (not an option starting with -)
            if [ -n "$2" ] && [[ ! "$2" =~ ^- ]]; then
                THIRD_PARTY_MODULE="$2"
                shift 2
            else
                shift
            fi
            ;;
        -a | --application)
            APPLICATION_BUILD_FLAG="true"
            shift
            ;;
        -s | --system-core)
            SYSTEM_CORE_BUILD_FLAG="true"
            shift
            ;;
        -p | --package)
            PACKAGE_FLAG="true"
            shift
            ;;
        -d | --devstudio)
            DEVSTUDIO_FORCE=true
            shift
            ;;
        --product-name|--product_name)
            PRODUCT_NAME="$2"
            shift 2
            ;;
        --build-module)
            BUILD_MODULE="$2"
            shift 2
            ;;
        --jobs)
            JOBS="$2"
            shift 2
            ;;
        --log-level)
            LOG_LEVEL="$2"
            shift 2
            ;;
        --build-level)
            BUILD_LEVEL="$2"
            shift 2
            ;;
        --copy-build-src)
            COPY_BUILD_SRC="true"
            shift
            ;;
        --release)
            RELEASE_ENABLED="true"
            if [ "$2" = "" ]; then
                RELEASE_SUBPATH="release"
                shift 2
            elif [ -n "$2" ] && [[ ! "$2" =~ ^- ]]; then
                # If a path is provided, use it (can be absolute or relative to out/)
                if [[ "$2" =~ ^/ ]]; then
                    RELEASE_DIR_ABS="$2"  # absolute path
                else
                    RELEASE_SUBPATH="$2"  # relative to out/<product-name> (resolved later)
                fi
                shift 2
            else
                # Default to out/release
                RELEASE_SUBPATH="release"
                shift
            fi
            ;;
        -c | --clean)
            CLEAN="true"
            shift
            ;;
        --)
            shift
            break
            ;;
        *)
            echo "Error: unknown option: $1" >&2
            echo "" >&2
            show_build_help
            exit 1
            ;;
    esac
done

# Reject unrecognized tokens left after option parsing (e.g. typos not caught by getopt)
for _arg in "$@"; do
    case "$_arg" in
        -?*|--*)
            echo "Error: unknown option: $_arg" >&2
            echo "" >&2
            show_build_help
            exit 1
            ;;
    esac
done

# ============================================================
# Resolve product paths AFTER parsing --product-name
# (prevents creating out/anypi_nova_dev when building other products)
# ============================================================
PROJECT_DIR_NAME="$PRODUCT_NAME"
REL_PROJECT_DIR="project/$PROJECT_DIR_NAME"

# Determine PROJECT_CONFIG_FILE path (only use source project config.mk, out/config is no longer used)
PROJECT_CONFIG_FILE="$SRC_DIR/$REL_PROJECT_DIR/config.mk"
if test ! -f "$PROJECT_CONFIG_FILE" ; then
    echo "Error: config.mk not found. Expected: $PROJECT_CONFIG_FILE"
    echo "  Please ensure project config exists under repo: $REL_PROJECT_DIR/config.mk"
    exit 1
fi

# Output root: out/<product-name>/...
OUT_ROOT=$ROOT/out/$PRODUCT_NAME
BUILD_DIR=$OUT_ROOT/build        # intermediate files directory
INSTALL_DIR=$OUT_ROOT/install    # unified install directory
# Generated config.h + legit project headers live under out (not source project/include).
# The layer Makefiles read this via `PROJECT_GEN_INCLUDE_DIR ?= ...` (export wins).
export PROJECT_GEN_INCLUDE_DIR="$OUT_ROOT/build/project/include"
CONFIG_DIR=$OUT_ROOT/config      # deprecated: no longer copied here, kept only for compat cleanup

if [ -n "${RELEASE_DIR_ABS}" ]; then
    RELEASE_DIR="${RELEASE_DIR_ABS}"
else
    if [ -z "${RELEASE_SUBPATH}" ]; then
        RELEASE_SUBPATH="release"
    fi
    RELEASE_DIR="${OUT_ROOT}/${RELEASE_SUBPATH}"
fi

echo "[build.sh] product=${PRODUCT_NAME} out_root=${OUT_ROOT}"

# First resolve writes devstudio.yaml and AGENTS.md.
# Later builds rewrite AGENTS.md only when the product name changes.
# -d with --product-name always rewrites AGENTS.md, then exits without building.
sync_devstudio_agents() {
    local tool_root="" py="python3" force_arg=""
    if [ "${DEVSTUDIO_FORCE:-false}" = true ]; then
        if [ -z "${EXPLICIT_PRODUCT:-}" ]; then
            echo "[build.sh] -d also requires --product-name <product>" >&2
            exit 1
        fi
        force_arg="--force"
        echo "[build.sh] Force-rewriting AGENTS.md (product ${PRODUCT_NAME}), no build"
    fi
    if [ -f "$ROOT/devstudio/src/devstudio/cli/main.py" ]; then
        tool_root="$ROOT/devstudio"
    else
        echo "[build.sh] devstudio not found, skipping AGENTS.md" >&2
        return 0
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        py="python"
    fi
    if ! command -v "$py" >/dev/null 2>&1; then
        echo "[build.sh] Python not found, skipping AGENTS.md" >&2
        return 0
    fi
    if [ "${DEVSTUDIO_FORCE:-false}" != true ]; then
        echo "[build.sh] Syncing devstudio (product ${PRODUCT_NAME})"
    fi
    if ! (cd "$ROOT" && PYTHONPATH="$tool_root/src${PYTHONPATH:+:$PYTHONPATH}" "$py" -m devstudio init --sync-product "$PRODUCT_NAME" $force_arg); then
        if [ "${DEVSTUDIO_FORCE:-false}" = true ]; then
            echo "[build.sh] AGENTS.md was not generated" >&2
            exit 1
        fi
        echo "[build.sh] devstudio sync incomplete, continuing build" >&2
        return 0
    fi
    if [ "${DEVSTUDIO_FORCE:-false}" = true ]; then
        echo "[build.sh] AGENTS.md updated, exiting (no build)"
        exit 0
    fi
}
sync_devstudio_agents

export SRC_DIR
export ROOT
export OUT_ROOT
export BUILD_DIR
export INSTALL_DIR
# Do not export CONFIG_DIR to prevent sub-Make/scripts from creating out/config; config is read only from source project

############################
# get config from project config.mk (must be after PROJECT_CONFIG_FILE is resolved)
#############################
CONFIG_SOC_PLATFORM=`grep "^CONFIG_SOC_PLATFORM\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \r\n' | tail -1`
CONFIG_SOC_SDK_VERSION=`grep "^CONFIG_SOC_SDK_VERSION\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \r\n' | tail -1`
CONFIG_SOC_OS_NAME=`grep "^CONFIG_SOC_OS_NAME\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \r\n' | tail -1`
CONFIG_BOARD=`grep "^CONFIG_BOARD\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \r\n' | tail -1`
CONFIG_OS_NAME=`grep "^CONFIG_OS_NAME\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \r\n' | tail -1`
REL_APPLICATION_DIR="application"
REL_FRAMEWORK_DIR="framework"
REL_THIRD_PARTY_DIR="third_party"
REL_HARDWARE_DIR="hardware"
REL_SYSTEM_CORE_DIR="system/core"
REL_SOC_PLATFORM_DIR="system/$CONFIG_SOC_PLATFORM/$CONFIG_SOC_SDK_VERSION"
CONFIG_CELESTIA_FASTSYS=`grep "^CONFIG_CELESTIA_FASTSYS\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \r\n' | tail -1`
# Used by create_squashfs.sh / build_rootfs.sh when packing usr.sqsh4 & root.sqsh4.
CONFIG_APP_MAIN_TARGET=`grep "^CONFIG_APP_MAIN_TARGET\ *[?:]\{0,1\}=\ *" $PROJECT_CONFIG_FILE | cut -d '=' -f2 | tr -d ' \r\n' | tail -1`
CONFIG_APP_MAIN_TARGET=${CONFIG_APP_MAIN_TARGET:-ipc_main}

PROJ_RULES="$SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/rules.mk"
if test -f "$PROJ_RULES" ; then
    COMPILATION_RULES="$PROJ_RULES"
elif test -d $SRC_DIR/$REL_SOC_PLATFORM_DIR ; then
    COMPILATION_RULES="$SRC_DIR/$REL_SOC_PLATFORM_DIR/rules.mk"
else
    COMPILATION_RULES="$CONFIG_DIR/$REL_SOC_PLATFORM_DIR/rules.mk"
fi

export COMPILATION_RULES
export CONFIG_OS_NAME
export CONFIG_SOC_PLATFORM
export PROJECT_CONFIG_FILE

SOC_PLATFORM_DIR=$SRC_DIR/$REL_SOC_PLATFORM_DIR
PROJECT_DIR=$SRC_DIR/$REL_PROJECT_DIR
FRAMEWORK_DIR=$SRC_DIR/$REL_FRAMEWORK_DIR
HARDWARE_DIR=$SRC_DIR/$REL_HARDWARE_DIR

THIRD_PARTY_INSTALL_DIR=$INSTALL_DIR/$REL_THIRD_PARTY_DIR
APPLICATION_INSTALL_DIR=$INSTALL_DIR/$REL_APPLICATION_DIR
FRAMEWORK_INSTALL_DIR=$INSTALL_DIR/$REL_FRAMEWORK_DIR
HARDWARE_INSTALL_DIR=$INSTALL_DIR/$REL_HARDWARE_DIR
SYSTEM_CORE_INSTALL_DIR=$INSTALL_DIR/$REL_SYSTEM_CORE_DIR
SOC_PLATFORM_INSTALL_DIR=$INSTALL_DIR/$REL_SOC_PLATFORM_DIR

SOC_BOARD_DIR=$SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/board/$CONFIG_BOARD
if test ! -d "$SOC_BOARD_DIR" && test -d "$SRC_DIR/$REL_SOC_PLATFORM_DIR/board/$CONFIG_BOARD" ; then
    SOC_BOARD_DIR=$SRC_DIR/$REL_SOC_PLATFORM_DIR/board/$CONFIG_BOARD
fi
SOC_PATCH_DIR=$SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/patch

SOC_PLATFORM_BUILD_DIR=$BUILD_DIR/$REL_SOC_PLATFORM_DIR
ROOTFS_DIR=$SOC_PLATFORM_BUILD_DIR/rootfs
RESOURCE_INSTALL_DIR=$ROOTFS_DIR/utils/us

SRC_APPLICATION_DIR=$SRC_DIR/$REL_APPLICATION_DIR

export SOC_PLATFORM_DIR
export SOC_PLATFORM_BUILD_DIR
export ROOTFS_DIR
export PROJECT_DIR
export HARDWARE_DIR
export FRAMEWORK_DIR
export SRC_APPLICATION_DIR

export SOC_PLATFORM_INSTALL_DIR
export HARDWARE_INSTALL_DIR
export SYSTEM_CORE_INSTALL_DIR
export THIRD_PARTY_INSTALL_DIR
export FRAMEWORK_INSTALL_DIR
export APPLICATION_INSTALL_DIR
export RESOURCE_INSTALL_DIR

export CONFIG_SOC_SDK_VERSION
export CONFIG_CELESTIA_FASTSYS
export CONFIG_APP_MAIN_TARGET
export SOC_BOARD_DIR
export SOC_PATCH_DIR

# Aos products (CONFIG_OS_NAME=aos): use project setup_toolchain.sh only; other products unchanged.
if [ "$CONFIG_OS_NAME" = "aos" ] && [ -f "$PROJECT_DIR/setup_toolchain.sh" ]; then
    # shellcheck source=/dev/null
    . "$PROJECT_DIR/setup_toolchain.sh"
    mira_setup_toolchain "$SRC_DIR" || exit 1
    export CROSS_PATH="$MIRA_TOOLCHAIN_ROOT"
    export ANYKA_TOOLCHAIN_PATH="$MIRA_TOOLCHAIN_ROOT"
fi

CONFIG_LCD_HOR_RES=`grep "^CONFIG_LCD_HOR_RES" $PROJECT_CONFIG_FILE | tail -1 | cut -d '=' -f2 | tr -d ' \r\n'`
CONFIG_LCD_VER_RES=`grep "^CONFIG_LCD_VER_RES" $PROJECT_CONFIG_FILE | tail -1 | cut -d '=' -f2 | tr -d ' \r\n'`
LCD_HOR_RES_MAX="${CONFIG_LCD_HOR_RES:-240}"
LCD_VER_RES_MAX="${CONFIG_LCD_VER_RES:-240}"
export CONFIG_LCD_HOR_RES CONFIG_LCD_VER_RES LCD_HOR_RES_MAX LCD_VER_RES_MAX

# Whether any layer was explicitly selected on the CLI (before default-all expansion).
_ANY_LAYER=false
if [[ $FRAMEWORK_BUILD_FLAG == true || $HARDWARE_BUILD_FLAG == true || $KERNEL_BUILD_FLAG == true || $THIRD_PARTY_BUILD_FLAG == true || $APPLICATION_BUILD_FLAG == true || $SYSTEM_CORE_BUILD_FLAG == true ]]; then
    _ANY_LAYER=true
fi

# --build-module <NAME>: map config.mk symbol (without CONFIG_) to its layer.
# sync_tool passes e.g. APP_TABLET_CALCULATOR; without this, an empty layer set
# expands to a full build and rebuilds opensbi/uboot.
if [ -n "$BUILD_MODULE" ] && [ "$_ANY_LAYER" = "false" ]; then
    _bm="${BUILD_MODULE#CONFIG_}"
    case "$_bm" in
        APP_*)
            APPLICATION_BUILD_FLAG="true"
            ;;
        FW_*)
            FRAMEWORK_BUILD_FLAG="true"
            ;;
        HW_*)
            HARDWARE_BUILD_FLAG="true"
            ;;
        THIRD_PARTY_*)
            THIRD_PARTY_BUILD_FLAG="true"
            THIRD_PARTY_MODULE="${_bm#THIRD_PARTY_}"
            # config.mk uses UPPER; third_party dirs are lower-case (lvgl, cjson, ...)
            THIRD_PARTY_MODULE=$(echo "$THIRD_PARTY_MODULE" | tr 'A-Z' 'a-z')
            ;;
        SYSTEM_CORE*|SYS_CORE*)
            SYSTEM_CORE_BUILD_FLAG="true"
            ;;
        KERNEL*|SOC_*)
            KERNEL_BUILD_FLAG="true"
            ;;
        *)
            echo "Error: unknown --build-module '$_bm' (expected APP_/FW_/HW_/THIRD_PARTY_/SYSTEM_CORE_/KERNEL_*)" >&2
            exit 1
            ;;
    esac
    _ANY_LAYER=true
fi

# build all (if no layer is specified, default to full build; if only system/core is specified, build only system/core)
# Skip expansion when -c/--clean: bare -c must wipe the whole product out dir, not per-layer clean.
if [[ "$CLEAN" != "true" ]]; then
    if [[ $PACKAGE_FLAG == false ]]; then
        if [[ $_ANY_LAYER == false ]]; then
            FRAMEWORK_BUILD_FLAG="true"
            HARDWARE_BUILD_FLAG="true"
            KERNEL_BUILD_FLAG="true"
            THIRD_PARTY_BUILD_FLAG="true"
            APPLICATION_BUILD_FLAG="true"
            PACKAGE_FLAG="true"
        fi
    fi
fi

clean_layer()
{
    rel_lay_dir=$1
    module_name=$2  # optional module name
    # Use the full relative path as build dir name, matching source directory structure
    # e.g. system/core -> out/<product>/build/system/core
    build_module_dir=$BUILD_DIR/$rel_lay_dir

    # If a module name is specified, only clean that module under out/
    if [ -n "$module_name" ]; then
        # Ensure module name ends with /
        if [[ ! "$module_name" =~ /$ ]]; then
            module_name="$module_name/"
        fi

        echo "Cleaning $rel_lay_dir module: $module_name"
        rm -rf "$build_module_dir/$module_name"
        rm -rf "$INSTALL_DIR/$rel_lay_dir/$module_name"
        return
    fi

    echo "Cleaning $rel_lay_dir under $OUT_ROOT ..."
    rm -rf "$build_module_dir"
    rm -rf "$INSTALL_DIR/$rel_lay_dir"
}

# clean: delete under out/<product>/ only (never touch source trees)
if [[ "$CLEAN" == "true" ]]; then
    if [[ "$_ANY_LAYER" == "false" ]]; then
        # Bare -c: remove the entire product output tree
        echo "Cleaning entire product out directory: $OUT_ROOT"
        rm -rf "$OUT_ROOT"
    else
        echo "Cleaning selected layers under $OUT_ROOT ..."
        if [[ "$SYSTEM_CORE_BUILD_FLAG" == "true" ]]; then
            clean_layer $REL_SYSTEM_CORE_DIR
        fi
        if [[ "$FRAMEWORK_BUILD_FLAG" == "true" ]]; then
            clean_layer $REL_FRAMEWORK_DIR
        fi
        if [[ "$HARDWARE_BUILD_FLAG" == "true" ]]; then
            clean_layer $REL_HARDWARE_DIR
        fi
        if [[ "$KERNEL_BUILD_FLAG" == "true" ]]; then
            clean_layer $REL_SOC_PLATFORM_DIR
        fi
        if [[ "$THIRD_PARTY_BUILD_FLAG" == "true" ]]; then
            clean_layer $REL_THIRD_PARTY_DIR "$THIRD_PARTY_MODULE"
        fi
        if [[ "$APPLICATION_BUILD_FLAG" == "true" ]]; then
            clean_layer $REL_APPLICATION_DIR
        fi
    fi
    exit 0
fi



echo "Building with the following parameters:"
echo "Product Name: $PRODUCT_NAME"
echo "Project Dir: $PROJECT_DIR_NAME"
echo "Build Module: $BUILD_MODULE"
if [[ "$THIRD_PARTY_BUILD_FLAG" == "true" && -n "$THIRD_PARTY_MODULE" ]]; then
    echo "Third Party Module: $THIRD_PARTY_MODULE"
fi
echo "Jobs: $JOBS"
echo "Log Level: $LOG_LEVEL"
echo "Build Level: $BUILD_LEVEL"
echo "Copy Build Src: $COPY_BUILD_SRC"
echo "Clean: $CLEAN"

# --copy-build-src: copy only the minimal source set to out/<product>/release-src/, no build.
if [[ "$COPY_BUILD_SRC" == "true" ]]; then
    echo "Copy-only mode (--copy-build-src): skip build, export minimal source set."
    bash "$ROOT/scripts/release_src.sh" --product-name "$PRODUCT_NAME"
    echo "Build completed successfully!"
    rm -rf "$CONFIG_DIR"
    exit 0
fi

pre_build

if [[ "$SYSTEM_CORE_BUILD_FLAG" == "true" ]]; then
    echo "Building system/core layer..."
    build_system_core
fi

if [[ "$KERNEL_BUILD_FLAG" == "true" ]]; then
    echo "Building kernel layer..."
    build_kernel
#    package
fi


if [[ "$THIRD_PARTY_BUILD_FLAG" == "true" ]]; then
    echo "Building third-party layer..."
    build_third_party
fi

# system/core must be built before hardware;
# if already built via --system-core, skip rebuilding here
if [[ "$HARDWARE_BUILD_FLAG" == "true" ]]; then
    if [[ "$SYSTEM_CORE_BUILD_FLAG" != "true" ]]; then
        echo "Building system/core layer..."
        build_system_core
    fi
    echo "Building hardware layer..."
    build_hardware
fi

if [[ "$FRAMEWORK_BUILD_FLAG" == "true" ]]; then
    echo "Building framework layer..."
    build_framework
fi

if [[ "$APPLICATION_BUILD_FLAG" == "true" ]]; then
    echo "Building application layer..."
    build_application
fi

if [[ "$PACKAGE_FLAG" == "true" ]]; then
    echo "package..."
    package
fi

# (--copy-build-src is handled above in copy-only mode; no build steps run here.)

# Release package
if [[ "$RELEASE_ENABLED" == "true" ]]; then
    echo "Copying build results to release directory: $RELEASE_DIR"
    mkdir -p $RELEASE_DIR
    cp -rf $INSTALL_DIR/* $RELEASE_DIR/
    echo "Release package created at: $RELEASE_DIR"
fi

echo "Build completed successfully!"

# Remove out/config again to ensure config directory is not left under out/ after build
rm -rf $CONFIG_DIR
