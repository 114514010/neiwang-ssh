#!/usr/bin/env bash
# 双侧都在 NAT 后时的免费入口：借 bore.pub 中转（无需公网 IP、无需账号、无需自己买服务器）
# 安全说明：bore 帧协议本身不带 TLS，但隧道里跑的是 ssh 流量，端到端已经是 ssh 的加密；
#           中继方只能看到"谁连了哪个端口、传了多少字节"，看不到内容。所以关键是把 sshd 设成只认密钥。
set -u
cd "$(dirname "$0")"
[ -f publish.conf ] || { echo "没有 publish.conf：cp publish.conf.example publish.conf，填好再跑"; exit 1; }
CONF=publish.conf
[ -f "$CONF" ] || CONF=publish.conf.example
. ./conf.sh
conf_load "$CONF" LOCAL WANT_PORT BIN
BIN=${BIN:-}
[ -z "$BIN" ] && case "$(uname -m)" in
  x86_64|amd64) BIN=./dist/publish-linux-amd64 ;;
  aarch64|arm64) BIN=./dist/publish-linux-arm64 ;;
esac
[ -x "$BIN" ] || { echo "找不到可执行文件 $BIN，先 make"; exit 1; }
# pid / 状态文件按本地端口区分，多实例不会互相覆盖
TAG=$(echo "$LOCAL" | tr ':/' '__')
PIDF="bore-$TAG.pid"
STATE="bore-state-$TAG.json"
LOG="bore-$TAG.log"
BORE_HOST=${BORE_HOST:-bore.pub}
if pgrep -f "publish-linux-(amd64|arm64) bore --to" >/dev/null 2>&1; then
  echo "bore 已在运行：pgrep -af 'publish-linux.*bore'"; exit 0
fi
echo "提醒：连的是公共中继 $BORE_HOST，端口随机、谁扫到谁能连，ssh 请务必只开密钥登录"
setsid nohup "$BIN" bore --to "$BORE_HOST" --local "$LOCAL" --port "${WANT_PORT:-0}" --state "$STATE" >> "$LOG" 2>&1 &
sleep 3
PIDS=$(pgrep -f "publish-linux-(amd64|arm64) bore --to" 2>/dev/null | tr '\n' ' ')
if [ -n "${PIDS// /}" ]; then
  echo "$(echo $PIDS | awk '{print $1}')" > "$PIDF"
  echo "已启动 pid=$(echo $PIDS)（配置 $TAG，日志 $LOG）"
  "$BIN" status "$STATE" 2>/dev/null || true
else
  rm -f "$PIDF"; echo "失败，看 $LOG"; tail -5 "$LOG"; exit 1
fi
echo
echo "连入：ssh -p <上面的端口> ${USER:-user}@$BORE_HOST"
