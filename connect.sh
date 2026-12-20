#!/usr/bin/env bash
# 从任意机器连进来：端口来自 status --json，不再用 grep 抓第一个数字
set -u
cd "$(dirname "$0")"
[ -f publish.conf ] || { echo "没有 publish.conf：cp publish.conf.example publish.conf，填好再跑"; exit 1; }
CONF=publish.conf
[ -f "$CONF" ] || CONF=publish.conf.example
. ./conf.sh
conf_load "$CONF" RELAY STATE
BIN=./dist/publish-linux-amd64
[ "$(uname -m)" = "aarch64" ] && BIN=./dist/publish-linux-arm64
PORT=$("$BIN" status "$STATE" --json 2>/dev/null | sed -n 's/.*"public_port":\([0-9][0-9]*\).*/\1/p')
USER_=${1:-user}
HOST_=${2:-$(echo "$RELAY" | cut -d: -f1)}
[ -z "${PORT:-}" ] || [ "$PORT" = "0" ] && { echo "发送端还没拿到端口，先 ./start.sh"; exit 1; }
exec ssh -p "$PORT" "$USER_@$HOST_"
