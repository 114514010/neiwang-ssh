# neiwang-ssh — 把一台内网机器的 SSH 发布到公网

一个静态二进制、两个子命令，解决「手机热点 / 校园网 / 家用宽带后面那台机器，怎么用 ssh 连进去」。

- **接收端 `publish server`**：跑在有公网 IP 的机器上，等客户端上门登记，分配一个公网端口。
- **发送端 `publish agent`**：跑在要被连的内网机器上，主动连出去，把本地 `127.0.0.1:22`（或任意端口）挂到接收端。
- **免费兜底 `publish bore`**：两边都没公网 IP 时，借 bore.pub 当中转（免注册、免账号）。

> 本仓库是公开仓库：**任何真实令牌、证书指纹、私钥、服务器地址都不应该出现在代码、示例或提交里**。所有配置都以 `.example` 形式入库，真值只存在你自己机器上（已在 `.gitignore` 里排除）。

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

### B. 两边都在 NAT 后（都没有公网 IP）

```bash
./publish bore --to bore.pub --local 127.0.0.1:22
# 已发布 -> bore.pub:随机端口
ssh -p 随机端口 用户名@bore.pub
```

bore.pub 是公共中继：**免注册、给裸 TCP 端口**，但端口随机、谁扫到谁能连，所以必须靠 ssh 自己的密钥认证兜底（务必关掉密码登录）。

### C. 一键脚本

| 脚本 | 作用 |
|---|---|
| `relay-start.sh` | 起接收端（读 `relay.conf`），打印指纹；写 `relayd.pid` |
| `start.sh` | 起发送端（读 `publish.conf`），单实例锁，3 秒后回显公网入口 |
| `stop.sh` / `status.sh` | 停 / 查 |
| `connect.sh` | 读 `state.json` 里的端口直接 `ssh` 过去 |
| `start-bore.sh` | 走 bore 模式起发送端，打印端口和连入命令 |

脚本按 `uname -m` 自动选 `dist/publish-linux-amd64` 或 `dist/publish-linux-arm64`，平板（aarch64）直接跑。

首次使用：`cp publish.conf.example publish.conf`（接收端同理 `relay.conf`），填好后 `chmod +x *.sh`。

## 3. 配置

`relay.conf`（接收端）

```
LISTEN=:7000
PORT_MIN=7100
PORT_MAX=7199
TOKEN=你自己的随机令牌
AUDIT=audit.jsonl
```

`publish.conf`（发送端）

```
RELAY=127.0.0.1:7000
TOKEN=你自己的随机令牌
LOCAL=127.0.0.1:2222     # 要发布的本地服务
WANT_PORT=0              # 0=自动分配，非 0=指定端口
STATE=state.json
LOG=agent.log
PIN=                     # 接收端启动时打印的证书指纹，只写在本机
```

## 4. 安全设计

**控制通道 TLS + 指纹固定。** 接收端启动时自签证书并打印 `SHA256:` 指纹；发送端 `--pin` 传指纹，握手后比对，不一致立即断开（实测错误指纹被拒）。指纹留空等于不校验，只适合本机试。

**令牌认证。** 发送端首帧必须带正确 token，否则接收端回 `注册被拒` 并断开（实测通过）。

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
| bore 模式 5 MB | 一致，407 ms |
| 10 并发 | 10/10 |
| 错误 token | 被拒 |
| 错误证书指纹 | 被拒 |
| 多实例 | 第二实例自动拿 7101，互不冲突 |
| 停发送端 | 2 秒内公网端口释放 |
| 重启恢复 | 重新分配端口，立即可登录 |
| 静态链接 | `ldd` 报 not a dynamic executable |

`./test-publish.sh` 跑完整 13 项回归。

## 6. 装成系统服务

```bash
sudo cp systemd/publish-relay.service /etc/systemd/system/   # 服务器
sudo cp systemd/publish-agent.service /etc/systemd/system/   # 内网机器
sudo cp systemd/relay-env.example /opt/publish/relay-env     # 填好后改名去掉 .example
sudo systemctl daemon-reload && sudo systemctl enable --now publish-relay
```

没有 systemd 的环境（Termux/proot 容器）就 `nohup ./start.sh &`，或加一条 crontab `@reboot`。

## 7. 踩过的坑（都是真事）

1. **信号被吞，进程杀不掉。** `signal.Notify` 开了 channel 却没人读，TERM/INT 被静默吞掉，只能 `kill -9`，公网端口也就一直不释放。修法：起一个 goroutine 真正 `<-sig`，顺带清 `state.json`。
2. **公网端口不能挂 TLS 监听。** 访客是普通 ssh 客户端、不讲 TLS，一挂就 `kex_exchange_identification: Connection closed by remote host`。TLS 只用在发送端↔接收端之间。
3. **`pkill -f` 会杀掉自己。** 模式串里只要含命令自身文本，就会匹配到执行这条命令的 bash（exit 143 / 137）。用 `pgrep -x <进程名>` 或按端口找 pid。
4. **`ss -lntp` 里的 pid 是监听者。** 查“发送端用了哪个端口”要看它自己写的 `state.json`，别从 `ss` 里猜。
5. **阻塞 `accept()` 导致端口假活。** 会话断开后循环卡在 `accept` 上，端口一直 LISTEN 却不响应。给 `Accept` 设 deadline，超时回头查会话存活。
6. **测试脚本自己把被测进程干掉了。** 清理时按端口 kill，结果拿的是接收端的 pid。清理要按 pid 文件走。

## 8. 已知限制

- 接收端单进程、单端口段（默认 7100–7199，可调），没有多租户隔离；自己用没问题，多人用建议每人独立 token + 端口段。
- bore 模式的帧格式已按 bore 源码在本地 mock 服务端验证通过（SSH 穿透 + 5 MB 传输），但到真实 bore.pub 的连通性要在有公网的机器上跑一次才算定论。
- 只转发 TCP，没有 UDP。

## 9. 构建

```bash
make          # 同时出 amd64 / arm64
make amd64    # 只出 x86_64
make test     # 跑验收（需要本机 sshd）
```

需要 Go 1.23+。产物是静态二进制，`CGO_ENABLED=0`，无任何运行时依赖。

## 10. 安全提示

提交前自查一遍：

```bash
git diff --cached | grep -nE '[0-9a-fA-F]{32,}'   # 有没有把指纹/密钥捎进来
git diff --cached | grep -n 'TOKEN='             # 有没有把令牌写成真值
```

两行都无输出才推。
