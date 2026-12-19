#!/usr/bin/env bash
# 接收端一键启动（有公网 IP 的机器上用）
set -u
cd "$(dirname "$0")"
[ -f relay.conf ] || { echo "没有 relay.conf：cp relay.conf.example relay.conf，填好再跑"; exit 1; }
. ./relay.conf
BIN=${BIN:-}
[ -z "$BIN" ] && case "$(uname -m)" in
  x86_64|amd64) BIN=./dist/publish-linux-amd64 ;;
  aarch64|arm64) BIN=./dist/publish-linux-arm64 ;;
esac
PIDF=relayd.pid
if [ -f "$PIDF" ] && kill -0 "$(cat $PIDF)" 2>/dev/null; then echo "已在运行 pid=$(cat $PIDF)"; exit 0; fi
setsid nohup "$BIN" server --listen "${LISTEN:-:7000}" \
  --port-min "${PORT_MIN:-7100}" --port-max "${PORT_MAX:-7199}" \
  --token "${TOKEN:-}" --audit "${AUDIT:-audit.jsonl}" >> relayd.log 2>&1 &
echo $! > "$PIDF"
sleep 2
if kill -0 "$(cat $PIDF)" 2>/dev/null; then
  echo "已启动 pid=$(cat $PIDF)"
  grep -m1 "指纹" relayd.log || true
else
  echo "启动失败:"; tail -5 relayd.log; exit 1
fi
