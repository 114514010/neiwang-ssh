#!/usr/bin/env bash
# 发布链路验收：需要本机 sshd 跑在 LOCAL 端口（默认 127.0.0.1:2222）
set -u
cd "$(dirname "$0")"
[ -f relay.conf ] && . ./relay.conf || . ./relay.conf.example
K=${KEY:-$HOME/.ssh/id_ed25519}
BIN=./dist/publish-linux-amd64
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "  [PASS] $1"; }
ng(){ FAIL=$((FAIL+1)); echo "  [FAIL] $1 -> $2"; }
chk(){ [ "$2" = "$3" ] && ok "$1" || ng "$1" "got=$2 want=$3"; }

EP=${LISTEN#:}
EP=${EP:-7000}

LSH=$(grep -m1 '^LOCAL=' publish.conf 2>/dev/null | cut -d= -f2 | cut -d'#' -f1 | tr -d ' ')
LSH=${LSH:-127.0.0.1:22}
UNAME=${USER:-user}

TOREMOTE(){ ssh -i "$K" -p "$1" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o ConnectTimeout=10 "$UNAME@127.0.0.1" "$2" 2>/dev/null; }
pport(){ python3 -c "import json;print(json.load(open('$1'))['public_port'])" 2>/dev/null || echo 0; }

[ -x "$BIN" ] || { echo "$BIN 不可执行，先 make"; exit 1; }
[ -e "$K" ] || { echo "缺私钥: $K"; exit 1; }

echo "== 1 接收端控制端口 =="
ss -lnt 2>/dev/null | grep -q ":$EP" && ok "$EP 在听" || ng "控制端口" "未监听"

echo "== 2 发送端注册 =="
[ -f state.json ] && ok "state.json 存在" || ng "state.json" "缺失"
PP=$(pport state.json)
echo "       公网端口 $PP"

echo "== 3 经 TLS 中继登录 =="
chk "登录" "$(TOREMOTE "$PP" 'echo R_OK')" "R_OK"

echo "== 4 5MB 传输 =="
head -c 5000000 /dev/urandom > /tmp/gp.bin
scp -i "$K" -P "$PP" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -q /tmp/gp.bin "$UNAME@127.0.0.1:/tmp/gp.recv" 2>/dev/null
chk "md5" "$(md5sum /tmp/gp.bin|cut -d' ' -f1)" "$(md5sum /tmp/gp.recv 2>/dev/null|cut -d' ' -f1)"

echo "== 5 10 并发 =="
rm -f /tmp/gp_cc
for i in $(seq 1 10); do (TOREMOTE "$PP" true && echo y >> /tmp/gp_cc) & done
wait
chk "成功数" "$(wc -l < /tmp/gp_cc 2>/dev/null || echo 0)" "10"

echo "== 6 错误 token 必须被拒 =="
R=$(timeout 8 "$BIN" agent --relay 127.0.0.1:"$EP" --token WRONG --local "$LSH" --pin - --once 2>&1 | tail -1)
case "$R" in *"注册被拒"*) ok "错误 token 被拒";; *) ng "token 校验" "$R";; esac

echo "== 7 错误证书指纹必须被拒 =="
WRONGPIN=$(printf "0%.0s" $(seq 1 64))   # 全 0 的假指纹，只用于验证校验逻辑会拒绝
R=$(timeout 8 "$BIN" agent --relay 127.0.0.1:"$EP" --token "$TOKEN" --local "$LSH" --pin "$WRONGPIN" --once 2>&1 | tail -3 | tr '\n' ' ')
case "$R" in *"指纹不匹配"*) ok "错误指纹被拒";; *) ng "证书固定" "$R";; esac

echo "== 8 第二实例拿不同端口 =="
PINV=$(grep '^PIN=' publish.conf 2>/dev/null | cut -d= -f2)
("$BIN" agent --relay 127.0.0.1:"$EP" --token "$TOKEN" --local "$LSH" --pin "${PINV:--}" --state /tmp/gp_s2.json >/tmp/gp_s2.log 2>&1 &)
sleep 3
P2=$(pport /tmp/gp_s2.json)
[ "$P2" != "0" ] && [ "$P2" != "$PP" ] && ok "第二实例 $P2（主 $PP）" || ng "多实例" "P2=$P2"
P2PID=$(python3 -c "import json;print(json.load(open('/tmp/gp_s2.json'))['pid'])" 2>/dev/null || echo 0)
[ "$P2PID" != "0" ] && kill "$P2PID" 2>/dev/null
sleep 2
echo "   （杀掉后该端口监听数: $(ss -lnt | grep -c ":$P2"))"

echo "== 9 审计日志完整性 =="
R=$(python3 - <<'PY'
import json
try:
    for l in open('audit.jsonl'):
        d=json.loads(l)
        if d.get('ev')=='close' and 'up' in d and 'down' in d and 'ms' in d:
            print("OK"); break
    else: print("NO")
except FileNotFoundError: print("NOFILE")
PY
)
chk "close 含 up/down/ms" "$R" "OK"
python3 - <<'PY'
import json,collections
c=collections.Counter()
try:
    for l in open('audit.jsonl'): c[json.loads(l)['ev']]+=1
except FileNotFoundError: pass
print("       事件数 register/open/close = %d/%d/%d"%(c['register'],c['open'],c['close']))
PY

echo "== 10 静态二进制 =="
ldd "$BIN" 2>&1 | grep -q "not a dynamic executable" && ok "amd64 静态链接" || ng "静态链接" "$(ldd "$BIN" 2>&1|head -1)"
if [ -f ./dist/publish-linux-arm64 ]; then
  file ./dist/publish-linux-arm64 | grep -q "ARM aarch64" && ok "arm64 产物存在" || ng "arm64" "缺"
fi

echo "== 11 停发送端后端口释放 =="
./stop.sh >/dev/null 2>&1; sleep 2
chk "监听数归零" "$(ss -lnt | grep -c ":$PP")" "0"
./start.sh >/dev/null 2>&1; sleep 3
NEW=$(pport state.json)
chk "重启后可用" "$(TOREMOTE "$NEW" 'echo AGAIN')" "AGAIN"

echo
echo "==== 汇总 PASS=$PASS FAIL=$FAIL ===="
[ "$FAIL" = "0" ]
