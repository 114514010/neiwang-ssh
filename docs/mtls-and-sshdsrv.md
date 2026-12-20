# 双向认证与无 root 服务端

## 1. 为什么要双向认证

单向 TLS 只解决「agent 认服务端」，防不住中间人冒充 agent 去接收端注册端口——只要它偷到了 token。
所以现在两端都要验对方：

| 方向 | 谁验谁 | 拿什么验 | 参数 |
|---|---|---|---|
| agent → 接收端 | agent 验服务端证书 | 固定的 SHA256 指纹 | agent `--pin` |
| 接收端 → agent | 接收端验客户端证书 | 指纹白名单或 CA | server `--allow-agent-fp` / `--client-ca` |

token 退化成第三道门，不再是唯一凭证。三道都过才给公网端口。

### 一个循环：

```bash
# ① 接收端先起，把服务端证书指纹抄下来（日志里会打印）
./relay-start.sh

# ② agent 首次启动会自己生成客户端证书，并把指纹打出来
./start.sh
# 2026-xx-xx 客户端证书指纹 SHA256: <AGENT_FP>（接收端用 --allow-agent-fp <AGENT_FP> 固定）

# ③ 把 <AGENT_FP> 写进 relay.conf 的 ALLOW_FP，同时把服务端指纹写进 publish.conf 的 PIN
# ④ 两端各重启一次，之后任何一端换了证书都会立刻被另一端拒绝
```

验证做法（两条都应该失败）：

```bash
./dist/publish-linux-amd64 agent --relay <relay>:7000 --token x --local 127.0.0.1:22 --once --state /tmp/a.json
# remote error: tls: certificate required     ← 没证书
./dist/publish-linux-amd64 agent ... --cert /tmp/other.crt --key /tmp/other.key
# remote error: tls: bad certificate          ← 证书不在白名单
```

## 2. sshdsrv：不用 root 也能有个 SSH 服务端

openssh 的 `sshd` 要求 euid=0，没 root 的机器（容器、共享机、公司笔记本）起不来。
`sshdsrv` 是纯 Go 写的用户态 SSH 服务端，普通用户身份就能跑，适合当穿透的「本地目标」。

```bash
./dist/sshdsrv-linux-amd64 --listen 127.0.0.1:2222 --allow-user $(id -un)
# 主机密钥指纹 SHA256: ...
# 已加载 1 把授权公钥，来自 ~/.ssh/authorized_keys
# sshdsrv 监听 127.0.0.1:2222，非特权运行 uid=1000

ssh -p 2222 $(id -un)@127.0.0.1 'uname -a'
```

要点：

- 认证只用 `authorized_keys` 里的公钥，不碰 PAM、不碰密码、不读 `/etc/shadow`。
- 主机密钥落在 `--hostkey`，重启后指纹不变（否则每次重启客户端都要重收指纹）。
- 端口必须 >=1024（这是内核限制，不是程序限制）。
- 支持 `exec`（`ssh host 'cmd'`）与交互 shell；没做 PTY，所以 `vim`、`top` 这类全屏程序不要指望。
- 要真 PTY 就在前面套 openssh（有 root 时）或换 `ptyless` 方案，本项目不引额外依赖。

## 3. 组合起来

```
访客 ssh -p 7100 → 接收端公网端口 → TLS(双向证书) → agent → 127.0.0.1:2222 (sshdsrv，非 root)
```

实测：`ssh -p 7100 user@127.0.0.1 'echo TUNNEL_SSH_OK'` → `TUNNEL_SSH_OK`。
