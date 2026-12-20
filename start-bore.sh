#!/usr/bin/env bash
# 双侧都在 NAT 后时的免费入口：借 bore.pub 中转（无需公网 IP）
# 注意：bore.pub 是第三方公共中继，流量经它转发；PIN 必须填，否则它天然就是中间人
set -u
cd "$(dirname "$0")"
[ -f publish.conf ] || { echo "没有 publish.conf：cp publish.conf.example publish.conf，填好再跑"; exit 1; }
CONF=publish.conf
[ -f "$CONF" ] || CONF=publish.conf.example
. ./conf.sh
conf_load "$CONF" LOCAL PIN BIN
if [ -z "${PIN:-}" ] || [ "$PIN" = "-" ]; then
  echo "拒绝启动：走 bore.pub 第三方中继时必须能校验服务端指纹（publish.conf 的 PIN 不能为空）"
  exit 1
fi
BIN=${BIN:-}
[ -z "$BIN" ] && case "$(uname -m)" in
  x86_64|amd64) BIN=./dist/publish-linux-amd64 ;;
  aarch64|arm64) BIN=./dist/publish-linux-arm64 ;;
esac
# pid / 状态文件按本地端口区分，多实例不会互相覆盖
TAG=$(echo "$LOCAL" | tr ':/' '__')
PIDF="bore-$TAG.pid"
STATE="bore-state-$TAG.json"
BORE_HOST=${BORE_HOST:-bore.pub}
if pgrep -f "publish-linux-(amd64|arm64) bore --to" >/dev/null 2>&1; then
  echo "bore 已在运行：pgrep -af 'publish-linux.*bore'"; exit 0
fi
setsid nohup "$BIN" bore --to "$BORE_HOST" --local "$LOCAL" --state "$STATE" >> "bore-$TAG.log" 2>&1 &
sleep 3
PIDS=$(pgrep -f "publish-linux-(amd64|arm64) bore --to" 2>/dev/null | tr '\n' ' ')
if [ -n "${PIDS// /}" ]; then
  echo "$(echo $PIDS | awk '{print $1}')" > "$PIDF"
  echo "已启动 pid=$(echo $PIDS)（配置 $TAG）"
  "$BIN" status "$STATE" 2>/dev/null || true
else
  rm -f "$PIDF"; echo "失败，看 bore-$TAG.log"; tail -5 "bore-$TAG.log"; exit 1
fi
echo
echo "连入：ssh -p <上面的端口> ${USER:-user}@$BORE_HOST"
