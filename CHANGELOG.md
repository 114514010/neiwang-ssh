# 更新记录

## v1.3.0（2026-12-20）

第三轮审计的收官项，全部改完并重新跑通 15 项验收。

### 安全
- **N-14 配置文件不再被 source**：新增 `conf.sh`（只按 `KEY=VALUE` 逐行解析、去掉行尾 `#` 注释），`start.sh`/`relay-start.sh`/`status.sh`/`connect.sh`/`start-bore.sh`/`test-publish.sh` 全部改用 `conf_load`。此前 `. ./publish.conf` 等于"配置文件可写 = 任意命令执行"，现在配置里写 `TOKEN=$(rm -rf ~)` 也只会被当成字面值。
- **N-16 会话与待配对访客加上限**：`maxSessions=128`（超限直接回 `ERR too-many-sessions`，不再分配端口）、`maxPendingPerSession=512`（超限断开并记 `busy why=pending-full`），避免长期运行被无限注册或无限挂待配对连接吃满内存。
- 并发安全用 `go build -race` 版本跑完整验收验证：`DATA RACE` 计数 0。
- **补充（无服务器方案）**：`start-bore.sh` 不再强制 `PIN`（bore 模式用不到它，之前却会拦住没配 pin 的人），改为打印公共中继告警并透传 `WANT_PORT`；新增 `docs/nat-traversal.md`，把 bore.pub、免费 frp 服务、临时隧道、Tailscale Funnel、Cloudflare Tunnel 的取舍和安全边界一次讲清。

### 变更
- `version` 子命令返回 `1.3.0`。
- `artifacts/v1.3.0/{SHA256SUMS,build-info.txt}` 记录四个产物的哈希；同源码多次 `make` 哈希一致（可复现构建）。
- Release `v1.3.0` 已挂 `neiwang-ssh-v1.3.0-binaries.zip`（四个静态二进制 + 哈希清单），包 sha256 `c8bc95…0be37e`。

## v1.2.0（2026-12-20）

修第三方审计第三轮指出的问题，并补上 v1.1.0 遗留的两条（`stop.sh` 误报、sshdsrv 握手）。

**运维侧（NW-3，这条不修真装不起来）**

- 重写 `systemd/publish-agent.service`、`publish-relay.service`：令牌改走 `--token-file`，不再出现在 argv / `/proc/<pid>/environ` 之外的可见处；参数一律 `--flag=值` 等号形式，变量为空也不会把后面的参数吃掉；`EnvironmentFile` 去掉 `-` 前缀，缺文件直接失败；`ExecStartPre` 跑 `preflight.sh` 校验 `PIN`、`TOKEN_FILE`（必须 0600）、agent 证书与白名单。
- 新增 `preflight.sh`：`PIN` 空、令牌文件不是 0600、`ALLOW_AGENT_FP`/`CLIENT_CA` 都空，启动前直接打回。
- `systemd/*-env.example` 改为新变量（`TOKEN_FILE`/`PIN`/`AGENT_CERT`/`CERT`/`ALLOW_AGENT_FP`/`CLIENT_CA`），并写明 `chmod 600`。安装目录统一到 `/opt/neiwang-ssh`。
- `stop.sh` / `status.sh` 改用 `pgrep -f 'publish-linux-(amd64|arm64) agent'` 精确匹配，不再信任 `setsid` 后的 `$!`（老版本可能报“已停止”而隧道仍在公网挂着）；`start.sh` 启动后也用 `pgrep` 复核并写入真实 pid。
- `connect.sh` 改用 `status --json` 取端口，不再 `grep` 输出里的第一个数字。
- `start-bore.sh` 强制要求 `PIN`（bore.pub 是第三方中继，不校验就是天然中间人），pid/状态/日志文件名带本地端口后缀。

**协议与代码**

- **NW-4** 数据连接带凭据：`DATA <token> <cid>`，服务端常量时间校验；之前只认 cid，`--insecure` 下任何人都能顶替待配对的访客连接。
- **NW-5** 同一 cid 的第二条数据连接直接拒绝（记 `data-dup`），不再顶掉正在用的那条；会话断开时统一关闭并清空 `pending`，消掉 fd 泄漏。
- **NW-6** 访客端口加配额：单端口 128 并发、单来源 IP 16 并发，超限立即断开并记 `busy` 审计。
- **NW-7** token/数据连接失败日志按来源限流（5 秒一桶，附“同键另有 N 次”），公网撞库刷不满日志。
- **N-13** `status` 支持 `--json`，输出 `running/relay_host/public_port/local/pid/since`。
- sshdsrv：握手加 30 秒 deadline，成功握手后清空；并发上限 64（N-11）。
- `window-change` 改回 `false`，`pty-req`/`env` 保持 `false`（没实现就别骗客户端）。

**验收**

`./test-publish.sh` 15 项全 PASS；另外单独验了单 IP 24 并发只放行 16 条、无令牌 `DATA` 被断开、`status --json` 端口正确。产物哈希见 `artifacts/v1.2.0/SHA256SUMS`。

## v1.1.0（2026-12-20）

按第二轮审计修：`--pin` 为空拒绝启动、`--token-file`、`subtle.ConstantTimeCompare`、控制帧 4 KB 上限、`send()` 加 `recover`、审计/状态文件 0600、`--insecure` 显式逃生口、双向 mTLS（`--cert/--key` + `--allow-agent-fp`/`--client-ca`）、`sshdsrv` 的 `pty-req`/`env` 回 `false`。模块名由 `publish` 统一为 `neiwang-ssh`。

## v1.0.0（2026-12-19）

首个可用版本：控制通道 TLS + 指纹固定、token 注册、公网端口池、访问审计、bore 兼容、无 root 的 `sshdsrv`。
