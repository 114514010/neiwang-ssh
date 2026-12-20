#!/usr/bin/env bash
# 状态：进程是否真在跑 + 当前公网端口
set -u
cd "$(dirname "$0")"
[ -f publish.conf ] || { echo "没有 publish.conf：cp publish.conf.example publish.conf，填好再跑"; exit 1; }
CONF=publish.conf
[ -f "$CONF" ] || CONF=publish.conf.example
. ./conf.sh
conf_load "$CONF" STATE LOG BIN
BIN=${BIN:-}
[ -z "$BIN" ] && case "$(uname -m)" in
  x86_64|amd64) BIN=./dist/publish-linux-amd64 ;;
  aarch64|arm64) BIN=./dist/publish-linux-arm64 ;;
esac
# 以进程为准，不看 pid 文件：setsid 的 $! 可能只是 wrapper
PIDS=$(pgrep -f 'publish-linux-(amd64|arm64) agent' 2>/dev/null | tr '\n' ' ')
if [ -n "${PIDS// /}" ]; then
  echo "运行中 pid=$(echo $PIDS)"
else
  echo "未运行（注意：端口可能仍被残留进程占用，用 pgrep -af 'publish-linux' 核对）"
fi
"$BIN" status "$STATE" 2>/dev/null || echo "还没有拿到公网端口"
echo "--- 最近 6 行日志 ---"; tail -6 "$LOG" 2>/dev/null || echo "(无日志)"
