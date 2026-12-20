#!/usr/bin/env bash
# 停发送端：按进程命令行精确匹配，不信任 pid 文件（setsid 后 $! 可能是 wrapper 的 pid）
set -u
cd "$(dirname "$0")"
PATS='publish-linux-(amd64|arm64) agent'
PIDS=$(pgrep -f "$PATS" 2>/dev/null | tr '\n' ' ')
if [ -z "${PIDS// /}" ]; then
  rm -f agent.pid
  echo "未运行"
  exit 0
fi
echo "停止 pid: $PIDS"
kill $PIDS 2>/dev/null
for _ in 1 2 3 4 5; do
  sleep 1
  STILL=$(pgrep -f "$PATS" 2>/dev/null | tr '\n' ' ')
  [ -z "${STILL// /}" ] && break
done
STILL=$(pgrep -f "$PATS" 2>/dev/null | tr '\n' ' ')
if [ -n "${STILL// /}" ]; then
  echo "强制结束 pid: $STILL"
  kill -9 $STILL 2>/dev/null
  sleep 1
fi
rm -f agent.pid
if pgrep -f "$PATS" >/dev/null 2>&1; then
  echo "还有进程仍在运行，请手动检查：pgrep -af '$PATS'"
  exit 1
fi
echo "已停止（进程与 pid 文件都已清理）"
