#!/usr/bin/env bash
# 双侧都在 NAT 后时的免费入口：借 bore.pub 中转（无需公网 IP）
set -u
cd "$(dirname "$0")"
[ -f publish.conf ] || { echo "没有 publish.conf：cp publish.conf.example publish.conf，填好再跑"; exit 1; }
. ./publish.conf
BIN=${BIN:-}
[ -z "$BIN" ] && case "$(uname -m)" in
  x86_64|amd64) BIN=./dist/publish-linux-amd64 ;;
  aarch64|arm64) BIN=./dist/publish-linux-arm64 ;;
esac
PIDF=bore.pid
if [ -f "$PIDF" ] && kill -0 "$(cat $PIDF)" 2>/dev/null; then echo "bore 已在运行 pid=$(cat $PIDF)"; exit 0; fi
BORE_HOST=${BORE_HOST:-bore.pub}
setsid nohup "$BIN" bore --to "$BORE_HOST" --local "$LOCAL" --state bore-state.json >> bore.log 2>&1 &
echo $! > "$PIDF"; sleep 3
"$BIN" status bore-state.json 2>/dev/null || { echo "失败，看 bore.log"; tail -5 bore.log; }
echo
echo "连入：ssh -p <上面的端口> ${USER:-user}@$BORE_HOST"
