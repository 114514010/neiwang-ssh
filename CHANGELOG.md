# 变更记录

## v1.1.0 （2026-12-20）

第三方安全审计（`审计-neiwang-ssh.md`）指出的高危项收敛，并统一模块名。

| 编号 | 问题 | 处理 |
|---|---|---|
| N-1 | `start.sh` 默认 `--pin -`，等于不校验服务端 | 程序层：`--pin` 为空直接 `os.Exit(2)`；脚本层：PIN 没填不启动 |
| N-2 | token 走 argv，`ps` 可见 | 新增 `--token-file`，脚本把 token 写进 0600 的 `.token` 再传路径 |
| N-3 | 数据连接无自身凭据；未配客户端证书时可裸连 | 接收端没 `--allow-agent-fp`/`--client-ca` 时直接拒绝启动 |
| N-4 | token 非常量时间比较 | 改 `crypto/subtle.ConstantTimeCompare` |
| N-5 | 控制通道读行无长度上限 | `readLine` 上限 4096，超长断开 |
| N-6 | `send` 与 `close(out)` 有 panic 竞态 | `send` 加 `recover` 兜底 |
| N-7 | sshdsrv 对 `pty-req`/`env` 假应答 true | 如实回 `false`，客户端自己降级 |
| N-8 | sshdsrv 握手无超时 | 未做（当前只绑 127.0.0.1；开放监听前会补） |
| N-9 | 审计/状态文件 0644 | 改 0600 |
| - | 逃生口 | 新增 `--insecure`，跳过校验时持续告警，不再静默 |

模块名 `publish` → `neiwang-ssh`，与仓库名统一；二进制名保持 `publish-linux-*` 不变（脚本、systemd 单元都按这个名找）。

## v1.0.0 （2026-12-20）

首个版本：双向证书认证（agent 固定服务端指纹 + 接收端固定 agent 证书白名单 + token）、审计日志、bore 兼容、`sshdsrv` 无 root SSH 服务端。
