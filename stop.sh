#!/usr/bin/env bash
# 停发送端：只动 pid 文件里的进程
set -u
cd "$(dirname "$0")"
PIDF=agent.pid
[ -f "$PIDF" ] || { echo "未运行"; exit 0; }
PID=$(cat "$PIDF" 2>/dev/null)
if [ -z "${PID:-}" ] || ! kill -0 "$PID" 2>/dev/null; then
  echo "未运行（清掉残留 pid 文件）"; rm -f "$PIDF"; exit 0
fi
kill "$PID" 2>/dev/null; sleep 1
kill -0 "$PID" 2>/dev/null && kill -9 "$PID" 2>/dev/null
rm -f "$PIDF"
echo "已停止"
