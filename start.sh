#!/usr/bin/env bash
# 发送端一键启动（Go 版）：单实例 + 内建自动重连
set -u
cd "$(dirname "$0")"
[ -f publish.conf ] || { echo "没有 publish.conf：cp publish.conf.example publish.conf，填好再跑"; exit 1; }
CONF=publish.conf
[ -f "$CONF" ] || CONF=publish.conf.example
# 不 source 配置：只按 KEY=VALUE 读，配置写坏也执行不了命令（N-14）
. ./conf.sh
conf_load "$CONF" RELAY TOKEN TOKEN_FILE LOCAL WANT_PORT STATE LOG PIN AGENT_CERT AGENT_KEY INSECURE BIN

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

# 指纹必填：空着就等于不校验，中间人可完整解密并拿走 token
if [ -z "${PIN:-}" ]; then
  echo "拒绝启动：publish.conf 里 PIN 为空。指纹在接收端日志里（grep 指纹 relayd.log）"
  echo "确实要跳过校验，请把 PIN 写成 - 并加 INSECURE=1"
  exit 1
fi
PINARG="--pin $PIN"

CERTARG=""
[ -n "${AGENT_CERT:-}" ] && CERTARG="--cert $AGENT_CERT --key ${AGENT_KEY:-agent.key}"

# 令牌落 0600 文件再传路径，避免出现在 ps / /proc/<pid>/cmdline
TOKENARG=""
if [ -n "${TOKEN:-}" ]; then
  printf '%s' "$TOKEN" > .token
  chmod 600 .token
  TOKENARG="--token-file .token"
elif [ -n "${TOKEN_FILE:-}" ]; then
  TOKENARG="--token-file $TOKEN_FILE"
fi

INSARG=""
[ "${INSECURE:-0}" = "1" ] && INSARG="--insecure"

setsid nohup "$BIN" agent --relay "$RELAY" $TOKENARG --local "$LOCAL" \
  --port "$WANT_PORT" --state "$STATE" --audit agent-audit.jsonl $PINARG $CERTARG $INSARG >> "$LOG" 2>&1 &
sleep 3
# setsid 后 $! 可能是很快就退出的 wrapper，pid 以 pgrep 的实测结果为准
PIDS=$(pgrep -f 'publish-linux-(amd64|arm64) agent' 2>/dev/null | tr '\n' ' ')
if [ -n "${PIDS// /}" ]; then
  echo "$(echo $PIDS | awk '{print $1}')" > "$PIDF"
  echo "已启动 pid=$(echo $PIDS)"
  "$BIN" status "$STATE" 2>/dev/null
  echo "日志: $(pwd)/$LOG"
else
  rm -f "$PIDF"
  echo "启动失败，看 $LOG"; tail -5 "$LOG"; exit 1
fi
