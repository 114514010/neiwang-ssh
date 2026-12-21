# neiwang-ssh（内网 ssh）— 把一台内网机器的 SSH 发布到公网

Go 模块名 `neiwang-ssh`，可执行文件仍叫 `publish-linux-*`（脚本和 systemd 按这个名字找）。

一个静态二进制、两个子命令，解决「手机热点 / 校园网 / 家用宽带后面那台机器，怎么用 ssh 连进去」。

- **接收端 `publish server`**：跑在有公网 IP 的机器上，等客户端上门登记，分配一个公网端口。
- **发送端 `publish agent`**：跑在要被连的内网机器上，主动连出去，把本地 `127.0.0.1:22`（或任意端口）挂到接收端。
- **免费兜底 `publish bore`**：两边都没公网 IP 时，借 bore.pub 当中转（免注册、免账号、免自己买服务器）。

---

## 1. 结构

```
访客 ssh ──> 接收端公网端口 :7100 ──TLS 控制通道──> 发送端 ──> 本地 127.0.0.1:2222 (sshd)
                     │                                │
                 audit.jsonl                    agent-audit.jsonl
```

- 控制面（登记、拉流）走 **TLS**，发送端用 **证书指纹固定** 防中间人；数据面是裸 TCP 转发（访客就是普通 ssh 客户端，不讲 TLS）。
- 一条控制连接 + 每条访客连接各开一条数据连接，互不阻塞；单端口支持任意并发会话。
- 发送端内建指数退避重连（1→2→4…60 秒），接收端重启后自动拿回端口。

## 2. 三种用法

### A. 接收端有公网 IP（自建，最稳）

服务器上：

```bash
./publish-linux-amd64 server --listen :7000 --port-min 7100 --port-max 7199 --token 你的令牌
# 启动时打印证书指纹 SHA256: xxxx，记下来
```

内网机器上：

```bash
./publish agent --relay 服务器地址:7000 --token 你的令牌 --local 127.0.0.1:22 --pin xxxx
```

输出 `已发布 -> 服务器地址:7100`，之后 `ssh -p 7100 用户名@服务器地址` 就是那台内网机器。

### B. 两边都在 NAT 后、也不想租服务器（借公共中继）

```bash
./publish-linux-amd64 bore --to bore.pub --local 127.0.0.1:22
# 已发布 -> bore.pub:随机端口
ssh -p 随机端口 用户名@bore.pub
```

bore.pub **免注册、给裸 TCP 端口**，一条命令就能从公网连回来。代价要清楚：端口随机、谁扫到谁能连，中继本身不带 TLS
（隧道里跑的是 ssh，内容仍是端到端加密的），且维持时间以 bore.pub 为准（社区反馈约 24 小时断一次，本项目会自动重连，端口可能变）。

安全加固清单（这一步不能省）：`PasswordAuthentication no`、`PermitRootLogin no`、`AllowUsers` 只列一个用户、
sshd 只监听 `127.0.0.1`、装 `fail2ban`。几种"无服务器"方案的对比见 [`docs/nat-traversal.md`](docs/nat-traversal.md)。

### C. 一键脚本

| 脚本 | 作用 |
|---|---|
| `relay-start.sh` | 起接收端（读 `relay.conf`），打印指纹；写 `relayd.pid` |
| `start.sh` | 起发送端（读 `publish.conf`），单实例锁，3 秒后回显公网入口 |
| `stop.sh` / `status.sh` | 停 / 查 |
| `connect.sh` | 读 `state.json` 里的端口直接 `ssh` 过去 |
| `start-bore.sh` | 走 bore 模式起发送端，打印端口和连入命令 |

脚本按 `uname -m` 自动选 `dist/publish-linux-amd64` 或 `dist/publish-linux-arm64`，平板（aarch64）直接跑。

> 从网页/压缩包拿到仓库时脚本可能没有执行位（GitHub 网页下载会丢文件模式），先 `chmod +x *.sh` 再跑。

## 3. 配置

`relay.conf`（接收端）

```
LISTEN=:7000
PORT_MIN=7100
PORT_MAX=7199
TOKEN=你自己的随机令牌        # 脚本会落成 0600 的 .token，二进制走 --token-file
AUDIT=audit.jsonl
CERT=relay.crt               # 首次启动自动生成，重启指纹不变
KEY=relay.key
ALLOW_FP=agent 证书指纹       # 或 CLIENT_CA=ca.pem；两者都空则拒绝启动
```

`publish.conf`（发送端）

```
RELAY=127.0.0.1:7000
TOKEN=你自己的随机令牌
LOCAL=127.0.0.1:2222     # 要发布的本地服务
WANT_PORT=0              # 0=自动分配，非 0=指定端口（bore 模式也认它）
STATE=state.json
LOG=agent.log
PIN=                     # 接收端证书指纹；留空直接拒绝启动（bore 模式不用它）
AGENT_CERT=agent.crt     # 首次启动自动生成并打印指纹
AGENT_KEY=agent.key
# INSECURE=1             # 确实要跳校验时的逃生口，会持续告警
```

令牌不会出现在 `ps` 里：两个脚本都把 `TOKEN` 写进 0600 的 `.token`，再传 `--token-file .token`。

## 4. 安全设计

**控制通道 TLS + 指纹固定。** 接收端启动时自签证书并打印 `SHA256:` 指纹；发送端 `--pin` 传指纹，握手后比对，不一致立即断开（实测错误指纹被拒）。指纹留空或写 `-`，程序直接 exit 2，必须显式加 `--insecure` 才放过。

**双向证书。** 接收端用 `--allow-agent-fp`/`--client-ca` 固定 agent 证书；agent 用 `--cert/--key`（首启自生成）。只配单向时中间人能冒充服务端骗走令牌，所以两边都是必填，缺了直接 exit 2。

**令牌认证。** 发送端首帧必须带正确 token，否则接收端回 `注册被拒` 并断开（实测通过）。比较用 `crypto/subtle` 常量时间，避免时序侧信道。

**数据连接也带令牌。** 数据面首帧是 `DATA <token> <cid>`，同样常量时间校验；不带令牌或令牌错的 `DATA` 直接断开（实测被拒）。同一 cid 的第二条数据连接会被拒绝，不会顶掉正在用的那条。

**配额。** 单个公网端口最多 128 个并发访客、单个来源 IP 最多 16 个，超了立即断开并记 `busy` 审计事件（实测 24 条连接只放进 16 条）；接收端最多同时挂 128 个发送端会话（超了回 `ERR too-many-sessions`），单个会话最多 512 个待配对访客；控制帧上限 4 KB；失败日志按来源限流，避免撞库把日志打满。

**配置不当代码执行。** 脚本不再 `source` 配置文件，改用 `conf.sh` 里的 `conf_load` 逐行取 `KEY=VALUE`，配置文件被改写成 `TOKEN=$(任意命令)` 也只会当字面值读进来（值里别写引号、别写 `#`，行尾 `#` 之后一律当注释）。

**访问审计。** 两端各写 JSONL，一行一个事件。

接收端 `audit.jsonl`：

```json
{"ev":"register","peer":"1.2.3.4:5510","port":7100,"ts":"..."}
{"ev":"open","id":"s-7100-1","peer":"5.6.7.8:3344","port":7100,"ts":"..."}
{"ev":"close","id":"s-7100-1","peer":"5.6.7.8:3344","port":7100,"up":51234,"down":88012,"ms":4321,"ts":"..."}
{"ev":"offline","port":7100,"ts":"..."}
```

发送端 `agent-audit.jsonl` 记 `conn` 事件并带 `live` 并发计数。

**建议再加一层**：sshd 只允许密钥、禁 root、`AllowUsers` 白名单；bore 模式端口公开，尤其要靠这层。

## 5. 实测（2 核 4G 沙箱，Ubuntu 22.04）

| 项目 | 结果 |
|---|---|
| TLS 中继登录 | 通过 |
| 5 MB 传输 md5 | 一致，365 ms ≈ 12 MB/s |
| bore 模式 SSH 登录（本地 mock 中继） | 通过 |
| bore 模式 5 MB | 一致，md5 逐字节相同 |
| 10 并发 | 10/10 |
| 错误 token | 被拒 |
| 错误证书指纹 | 被拒 |
| 多实例 | 第二实例自动拿 7101，互不冲突 |
| 停发送端 | 2 秒内公网端口释放 |
| 重启恢复 | 重新分配端口，立即可登录 |
| 静态链接 | `ldd` 报 not a dynamic executable |

另外本轮新增实测：单 IP 24 并发只放行 16 条（`busy` 审计 8 条）；无令牌 `DATA` 被断开；`status --json` 端口可机器读。

`./test-publish.sh` 跑完整 15 项回归；v1.3.0 另在**全新克隆**的仓库上重编重跑一遍，15/15 PASS，且克隆构建哈希与 `artifacts/v1.3.0/SHA256SUMS` 一致。

## 6. 装成系统服务

```bash
# 1) 目录与用户
sudo useradd --system --home /opt/neiwang-ssh --shell /usr/sbin/nologin publish || true
sudo mkdir -p /opt/neiwang-ssh && sudo cp publish-linux-amd64 preflight.sh conf.sh /opt/neiwang-ssh/
sudo chmod +x /opt/neiwang-ssh/preflight.sh

# 2) 令牌：内容就是令牌本身，权限必须 600（preflight 会检查）
sudo sh -c 'printf %s "你的随机令牌" > /opt/neiwang-ssh/token' && sudo chmod 600 /opt/neiwang-ssh/token

# 3) 环境变量：填好 TOKEN_FILE / PIN / ALLOW_AGENT_FP，并且 chmod 600
sudo cp systemd/relay-env.example /opt/neiwang-ssh/relay-env     # 服务器
sudo cp systemd/publish-env.example /opt/neiwang-ssh/publish-env # 内网机器
sudo chmod 600 /opt/neiwang-ssh/*-env && sudo chown publish:publish /opt/neiwang-ssh/*-env

# 4) 单元
sudo cp systemd/publish-relay.service /etc/systemd/system/
sudo cp systemd/publish-agent.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now publish-relay
```

单元里几个刻意的点：`EnvironmentFile` 不带 `-` 前缀（缺文件就失败而不是全空着跑）；`ExecStartPre` 跑 `preflight.sh`，`PIN` 空、令牌文件不是 0600、白名单没配都会在启动前打回；参数一律 `--flag=值` 等号形式，变量为空也不会把后面的参数吃掉；`User=publish` + `ProtectSystem=strict` 等一套加固。

老版本用的是 `/opt/publish` 和 `--token` 明文 argv，升级时把目录挪到 `/opt/neiwang-ssh` 并按上面重写 env 文件。

没有 systemd 的环境（Termux/proot 容器）就 `nohup ./start.sh &`，或加一条 crontab `@reboot`。

## 7. 踩过的坑（都是真事）

1. **信号被吞，进程杀不掉。** `signal.Notify` 开了 channel 却没人读，TERM/INT 被静默吞掉，只能 `kill -9`，公网端口也就一直不释放。修法：起一个 goroutine 真正 `<-sig`，顺带清 `state.json`。
2. **公网端口不能挂 TLS 监听。** 访客是普通 ssh 客户端、不讲 TLS，一挂就 `kex_exchange_identification: Connection closed by remote host`。TLS 只用在发送端↔接收端之间。
3. **`pkill -f` 会杀掉自己。** 模式串里只要含命令自身文本，就会匹配到执行这条命令的 bash（exit 143 / 137）。用 `pgrep -x <进程名>` 或按端口找 pid。
4. **`ss -lntp` 里的 pid 是监听者。** 查“发送端用了哪个端口”要看它自己写的 `state.json`，别从 `ss` 里猜。
5. **阻塞 `accept()` 导致端口假活。** 会话断开后循环卡在 `accept` 上，端口一直 LISTEN 却不响应。给 `Accept` 设 deadline，超时回头查会话存活。
6. **测试脚本自己把被测进程干掉了。** 清理时按端口 kill，结果拿的是接收端的 pid。清理要按 pid 文件走。
7. **带 `.git` 的克隆编译出来哈希不一样。** Go 默认 `-buildvcs` 会把提交信息嵌进二进制，同一份源码在有/无 `.git` 的目录里产出两种哈希。Makefile 里加 `-buildvcs=false` 后两边一致。
8. **限流写成“全局桶”会把正常日志也吞了。** 初期给失败日志按来源限流后，发现同来源正常事件也进同一个桶；限流键必须带事件类型（`bad-token:<ip>` 而不是 `<ip>`）。

## 8. 已知限制

- 接收端单进程、单端口段（默认 7100–7199，可调），没有多租户隔离；自己用没问题，多人用建议每人独立 token + 端口段。
- 端口池默认 100 个，占满后合法 agent 拿到 `ERR no-free-port`；配额与端口池都只做单机内限制，没有跨机协调。
- `conf.sh` 的解析刻意做得很笨：不支持引号包裹的值、不支持多行值、值里不能含 `#`。够用就好，别为它加复杂度。
- bore 模式的帧格式已按 bore 源码在本地 mock 服务端验证通过（SSH 登录 + 5 MB 传输），但到真实 bore.pub 的连通性要在能上网的机器上跑一次才算定论。
- bore 模式没有 TLS、也没有双向证书，安全完全依赖 ssh 自身的密钥认证；端口公开，必须关密码登录。
- 只转发 TCP，没有 UDP。
