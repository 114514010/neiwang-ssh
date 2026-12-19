#!/usr/bin/env bash
# 看当前状态
set -u
cd "$(dirname "$0")"
[ -f publish.conf ] || { echo "没有 publish.conf：cp publish.conf.example publish.conf，填好再跑"; exit 1; }
. ./publish.conf
BIN=${BIN:-}
[ -z "$BIN" ] && case "$(uname -m)" in
  x86_64|amd64) BIN=./dist/publish-linux-amd64 ;;
  aarch64|arm64) BIN=./dist/publish-linux-arm64 ;;
esac
if [ -f agent.pid ] && kill -0 "$(cat agent.pid)" 2>/dev/null; then echo "运行中 pid=$(cat agent.pid)"; else echo "未运行"; fi
"$BIN" status "$STATE" 2>/dev/null || echo "还没有拿到公网端口"
echo "--- 最近 6 行日志 ---"; tail -6 "$LOG" 2>/dev/null || echo "(无日志)"
