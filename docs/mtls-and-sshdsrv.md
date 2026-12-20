# 双向认证与无 root 的 sshdsrv

## 1. 为什么要双向

单向只校验服务端，中间人能冒充接收端：agent 连上假服务端 → 指纹“没校验”或能对上某张合法证书 → 控制通道被解密 → token 被拿走 → 之后随便注册端口、劫持访客连接。

所以两端都要凭证：

| 方向 | 谁验谁 | 参数 |
| --- | --- | --- |
| 服务端 → 客户端 | agent 验接收端证书指纹 | agent `--pin <sha256>` |
| 客户端 → 服务端 | 接收端验 agent 证书 | 接收端 `--allow-agent-fp <指纹>` 或 `--client-ca <ca.pem>` |
| 应用层 | 接收端验 token | 两端 `--token-file`，常量时间比较 |
| 数据面 | 接收端验 token | 数据首帧 `DATA <token> <cid>` |

- 指纹/CA 缺失、token 缺失，接收端直接 `exit 2`；agent 缺 `--pin` 或缺 `--cert/--key` 同样 `exit 2`。
- 真要用不校验的模式，得显式加 `--insecure`，日志会持续告警，systemd 里由 `preflight.sh` 拦一道。
- 证书首次启动自动生成并落盘（`relay.crt/key`、`agent.crt/key`），重启复用，指纹不变。

## 2. 数据面

数据连接和访客连接共用控制端口，靠首帧区分：

```
agent → server:  DATA <token> <cid>
```

服务端按 cid 找挂起访客连接配对。同一个 cid 的第二条 `DATA` 会被拒绝（记 `data-dup`），正在用的那条不会被顶掉。

## 3. 配额

| 项 | 上限 | 超限行为 |
| --- | --- | --- |
| 单公网端口并发访客 | 128 | 断开 + `busy` 审计（`why=port-full`） |
| 单来源 IP 并发 | 16 | 断开 + `busy` 审计（`why=ip-full`） |
| 控制帧长度 | 4096 B | 断开 |
| sshdsrv 并发连接 | 64 | 立即断开 |
| sshdsrv 握手 | 30 s | 超时断开 |

## 4. sshdsrv（没有 root 也能起 SSH）

`openssh` 的 `sshd` 要求 euid=0，容器/平板上往往又装不了。`sshdsrv` 用 `golang.org/x/crypto/ssh` 实现最小可用服务端：

- 只认 `~/.ssh/authorized_keys`（可用 `--authorized-keys` 指定），公钥比对走 `ssh.PublicKey.Marshal()` 全等。
- 主机密钥落盘（默认 `sshd_hostkey`），重启指纹不变；没有就自动生成 ed25519。
- 监听高位端口（默认 `127.0.0.1:2222`），普通用户直接可跑。
- 没实现 PTY 和环境变量：`pty-req`、`env`、`window-change` 如实回 `false`，客户端自己降级，不会骗出个假 TTY。
- 回 `exit-status`，命令返回码能透传到 ssh 客户端。

```bash
./dist/sshdsrv-linux-amd64 --listen 127.0.0.1:2222 --hostkey sshd_hostkey --allow-user user
```

## 5. systemd 部署要点

- `EnvironmentFile` 不带 `-`：缺文件要报错，别让变量全空。
- `ExecStartPre=preflight.sh agent|relay`：`PIN` 空、`TOKEN_FILE` 非 0600、白名单为空在这里打回。
- 参数用 `--flag=值` 等号形式：变量为空也不会把下一个参数吃掉。
- 令牌只走 `--token-file`，不进 argv。
