#!/usr/bin/env bash
# 接收端一键启动（有公网 IP 的机器上用）
set -u
cd "$(dirname "$0")"
[ -f relay.conf ] || { echo "没有 relay.conf：cp relay.conf.example relay.conf，填好再跑"; exit 1; }
CONF=relay.conf
[ -f "$CONF" ] || CONF=relay.conf.example
. ./$CONF
BIN=${BIN:-}
[ -z "$BIN" ] && case "$(uname -m)" in
  x86_64|amd64) BIN=./dist/publish-linux-amd64 ;;
  aarch64|arm64) BIN=./dist/publish-linux-arm64 ;;
esac
# 证书没有就用 openssl 现生成一份，这样重启后指纹不变
if [ -n "${CERT:-}" ] && [ -n "${KEY:-}" ] && [ ! -f "$CERT" ]; then
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$KEY" -out "$CERT" -days 3650 -subj "/CN=publish-relay" >/dev/null 2>&1 \
    && chmod 600 "$KEY" && echo "已生成长期证书 $CERT"
fi
PIDF=relayd.pid
if [ -f "$PIDF" ] && kill -0 "$(cat $PIDF)" 2>/dev/null; then echo "已在运行 pid=$(cat $PIDF)"; exit 0; fi

# 接收端必须能确认 agent 身份，否则拒绝启动
if [ -z "${ALLOW_FP:-}" ] && [ -z "${CLIENT_CA:-}" ] && [ "${INSECURE:-0}" != "1" ]; then
  echo "拒绝启动：relay.conf 里 ALLOW_FP / CLIENT_CA 都为空，无法确认 agent 身份"
  echo "先把 agent 日志里打印的证书指纹填进 ALLOW_FP，或设 INSECURE=1 承担风险"
  exit 1
fi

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

setsid nohup "$BIN" server --listen "${LISTEN:-:7000}" \
  --port-min "${PORT_MIN:-7100}" --port-max "${PORT_MAX:-7199}" \
  $TOKENARG --audit "${AUDIT:-audit.jsonl}" \
  ${CERT:+--cert "$CERT"} ${KEY:+--key "$KEY"} \
  ${ALLOW_FP:+--allow-agent-fp "$ALLOW_FP"} ${CLIENT_CA:+--client-ca "$CLIENT_CA"} \
  $INSARG >> relayd.log 2>&1 &
echo $! > "$PIDF"
sleep 2
if kill -0 "$(cat $PIDF)" 2>/dev/null; then
  echo "已启动 pid=$(cat $PIDF)"
  grep -m1 "指纹" relayd.log || true
else
  echo "启动失败:"; tail -5 relayd.log; exit 1
fi
