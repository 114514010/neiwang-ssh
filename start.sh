#!/usr/bin/env bash
# 发送端一键启动（Go 版）：单实例 + 内建自动重连
set -u
cd "$(dirname "$0")"
[ -f publish.conf ] || { echo "没有 publish.conf：cp publish.conf.example publish.conf，填好再跑"; exit 1; }
CONF=publish.conf
[ -f "$CONF" ] || CONF=publish.conf.example
. ./$CONF

BIN=${BIN:-}
if [ -z "$BIN" ]; then
  case "$(uname -m)" in
    x86_64|amd64) BIN=./dist/publish-linux-amd64 ;;
    aarch64|arm64) BIN=./dist/publish-linux-arm64 ;;
    *) echo "不支持的架构 $(uname -m)"; exit 1 ;;
  esac
fi
[ -x "$BIN" ] || { echo "找不到可执行文件 $BIN"; exit 1; }

PIDF=agent.pid
if [ -f "$PIDF" ] && kill -0 "$(cat $PIDF)" 2>/dev/null; then
  echo "已在运行 pid=$(cat $PIDF)，先 ./stop.sh"; exit 0
fi
rm -f "$PIDF"

PINARG="--pin -"
[ -n "${PIN:-}" ] && PINARG="--pin $PIN"

CERTARG=""
[ -n "${AGENT_CERT:-}" ] && CERTARG="--cert $AGENT_CERT --key ${AGENT_KEY:-agent.key}"

setsid nohup "$BIN" agent --relay "$RELAY" --token "$TOKEN" --local "$LOCAL" \
  --port "$WANT_PORT" --state "$STATE" --audit agent-audit.jsonl $PINARG $CERTARG >> "$LOG" 2>&1 &
echo $! > "$PIDF"
sleep 3
if kill -0 "$(cat $PIDF)" 2>/dev/null; then
  echo "已启动 pid=$(cat $PIDF)"
  "$BIN" status "$STATE" 2>/dev/null
  echo "日志: $(pwd)/$LOG"
else
  echo "启动失败，看 $LOG"; tail -5 "$LOG"; exit 1
fi
