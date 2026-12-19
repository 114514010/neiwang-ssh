#!/usr/bin/env bash
# 从任意机器连进来：读 state.json 里的端口直接 ssh
set -u
cd "$(dirname "$0")"
[ -f publish.conf ] || { echo "没有 publish.conf：cp publish.conf.example publish.conf，填好再跑"; exit 1; }
. ./publish.conf
BIN=./dist/publish-linux-amd64
[ "$(uname -m)" = "aarch64" ] && BIN=./dist/publish-linux-arm64
PORT=$("$BIN" status "$STATE" 2>/dev/null | grep -o '[0-9]\+' | head -1)
USER_=${1:-user}
HOST_=${2:-$(echo "$RELAY" | cut -d: -f1)}
[ -z "${PORT:-}" ] && { echo "发送端还没拿到端口，先 ./start.sh"; exit 1; }
exec ssh -p "$PORT" "$USER_@$HOST_"
