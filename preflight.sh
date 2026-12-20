#!/usr/bin/env bash
# systemd ExecStartPre 用：在真正启动前把"变量为空 / 令牌文件权限不对"这类坑挡住
# 用法：preflight.sh agent | relay
set -u
role=${1:-}
fail() { echo "preflight($role): $*" >&2; exit 1; }

need() { # need VARNAME 说明
  local v
  v=$(eval "printf '%s' \"\${$1:-}\"")
  [ -n "$v" ] || fail "$1 未设置或为空：$2"
}

chk_token_file() {
  need TOKEN_FILE "指向内容为令牌的 0600 文件"
  [ -f "$TOKEN_FILE" ] || fail "TOKEN_FILE 不存在: $TOKEN_FILE"
  local m
  m=$(stat -c %a "$TOKEN_FILE" 2>/dev/null || echo "?")
  [ "$m" = "600" ] || fail "TOKEN_FILE 权限是 $m，必须是 600（chmod 600 $TOKEN_FILE）"
  [ -s "$TOKEN_FILE" ] || fail "TOKEN_FILE 是空文件"
}

case "$role" in
  agent)
    need RELAY "接收端地址 host:port"
    need LOCAL "要发布的本地地址，如 127.0.0.1:22"
    # 空 PIN 等于不校验服务端证书，中间人能完整解密并拿走令牌，这里直接拦
    need PIN "服务端证书指纹；确实要跳过请把 PIN 写成 - 并加 INSECURE=1"
    chk_token_file
    [ "${PIN}" = "-" ] && [ "${INSECURE:-0}" != "1" ] && fail "PIN=- 必须同时设 INSECURE=1，明确表示你知道风险"
    [ "${INSECURE:-0}" != "1" ] && { need AGENT_CERT "客户端证书路径"; need AGENT_KEY "客户端私钥路径"; }
    ;;
  relay)
    need LISTEN "控制端口，如 :7000"
    chk_token_file
    if [ -z "${ALLOW_AGENT_FP:-}" ] && [ -z "${CLIENT_CA:-}" ] && [ "${INSECURE:-0}" != "1" ]; then
      fail "ALLOW_AGENT_FP 与 CLIENT_CA 都为空：接收端无法确认 agent 身份"
    fi
    ;;
  *)
    fail "用法: preflight.sh agent|relay"
    ;;
esac
echo "preflight($role): OK"
