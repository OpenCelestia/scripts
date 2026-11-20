#!/bin/sh
# Linux 启动。界面 http://localhost:8081 ，启动后打开浏览器。
# 设备 IP 在页面上填写并连接。
# 用法: sh start-linux.sh
#       sh start-linux.sh --port 8081
#       sh start-linux.sh -Llm openai -Model gpt-4o-mini -ApiKey <key> -BaseUrl https://api.openai.com/v1

PORT=8081
LLM=
MODEL=
APIKEY=
BASEURL=

while [ $# -gt 0 ]; do
    case "$1" in
        -Port|--port) PORT=$2; shift 2 ;;
        -Llm|--llm) LLM=$2; shift 2 ;;
        -Model|--model) MODEL=$2; shift 2 ;;
        -ApiKey|--api-key) APIKEY=$2; shift 2 ;;
        -BaseUrl|--base-url) BASEURL=$2; shift 2 ;;
        *) echo "未知参数: $1"; exit 1 ;;
    esac
done

ROOT=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
SERVER=$ROOT/server.mjs
REPO=$(CDPATH= cd -- "$ROOT/../.." && pwd)
RUNDIR=${HOME:-/tmp}
URL=http://localhost:$PORT

if ! command -v node >/dev/null 2>&1; then
    echo "未找到 node。请安装 Node.js 18 或更新版本：https://nodejs.org/"
    echo "安装后重新打开终端，再运行 sh start-linux.sh"
    exit 1
fi
major=$(node -p "parseInt(process.versions.node,10)" 2>/dev/null || echo 0)
if [ "$major" -lt 18 ]; then
    echo "当前 Node.js 主版本是 $major，需要 18 或更新。请到 https://nodejs.org/ 安装后重新打开终端。"
    exit 1
fi
if ! command -v bash >/dev/null 2>&1; then
    echo "未找到 bash。请安装 bash 后再运行 sh start-linux.sh"
    exit 1
fi
if [ ! -f "$SERVER" ]; then
    echo "找不到 $SERVER"
    exit 1
fi
if [ ! -f "$REPO/build.sh" ] || [ ! -f "$REPO/scripts/studio/wsl_build.sh" ]; then
    echo "找不到构建树：$REPO"
    echo "请在仓库根目录的 scripts/studio 下运行本脚本。"
    exit 1
fi
if [ -z "$HOME" ] || [ ! -d "$HOME" ]; then
    echo "找不到当前用户目录。请在已登录的用户下运行。"
    exit 1
fi
if [ -n "$LLM$MODEL$APIKEY$BASEURL" ]; then
    NOVA_LLM_PROVIDER=$LLM NOVA_LLM_MODEL=$MODEL NOVA_LLM_KEY=$APIKEY NOVA_LLM_BASE=$BASEURL \
        node "$ROOT/llm-config.mjs" || exit 1
fi

listening() {
    if command -v ss >/dev/null 2>&1; then
        ss -ltn | grep -E ":$1([^0-9]|$)" >/dev/null 2>&1
        return $?
    fi
    if command -v netstat >/dev/null 2>&1; then
        netstat -ltn | grep -E ":$1([^0-9]|$)" >/dev/null 2>&1
        return $?
    fi
    return 1
}

open_url() {
    if command -v xdg-open >/dev/null 2>&1; then
        xdg-open "$1" >/dev/null 2>&1 &
    elif command -v gio >/dev/null 2>&1; then
        gio open "$1" >/dev/null 2>&1 &
    else
        echo "请打开 $1"
    fi
}

if listening "$PORT"; then
    echo "端口 $PORT 已在监听。打开 $URL"
    open_url "$URL"
    exit 0
fi

echo "[studio] UI $URL"
echo "[studio] 源码树 $REPO"
if command -v hostname >/dev/null 2>&1; then
    hostname -I 2>/dev/null | tr ' ' '\n' | while read -r ip; do
        [ -n "$ip" ] || continue
        case "$ip" in 127.*|169.254.*) continue ;; esac
        echo "[studio] LAN -> http://$ip:$PORT"
    done
fi
echo "[studio] 设备 IP 在页面上填写后连接"
cd "$RUNDIR" || exit 1
node "$SERVER" --port "$PORT" --tree "$REPO" &
pid=$!
trap 'kill "$pid" 2>/dev/null; exit 130' INT TERM
n=0
while [ "$n" -lt 50 ]; do
    if listening "$PORT"; then
        break
    fi
    if ! kill -0 "$pid" 2>/dev/null; then
        wait "$pid"
        echo "页面没有起来，Node 已退出。请看上方输出。"
        exit 1
    fi
    n=$((n + 1))
    sleep 0.1
done
if ! listening "$PORT"; then
    kill "$pid" 2>/dev/null
    echo "5 秒内没有监听到端口 $PORT，页面未打开。"
    exit 1
fi
open_url "$URL"
wait "$pid"
