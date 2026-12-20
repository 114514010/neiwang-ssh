# publish — 把一台内网机器的 SSH 发布到公网

一个静态二进制、两个子命令，解决「手机热点 / 校园网 / 家用宽带后面那台机器，怎么用 ssh 连进去」。

- **接收端 `publish server`**：跑在有公网 IP 的机器上，等客户端上门登记，分配一个公网端口。
- **发送端 `publish agent`**：跑在要被连的内网机器上，主动连出去，把本地 `127.0.0.1:22`（或任意端口）挂到接收端。
- **免费兜底 `publish bore`**：两边都没公网 IP 时，借 bore.pub 当中转（免注册、免账号）。
- **`sshdsrv`**：纯 Go 写的用户态 SSH 服务端，**不需要 root**，给没权限装 openssh 的机器当本地目标。

---

## 1. 结构

```
访客 ssh ──> 接收端公网端口 :7100 ──TLS（双端证书）──> 发送端 ──> 本地 127.0.0.1:2222 (sshdsrv / sshd)
                     │                                │
                 audit.jsonl                    agent-audit.jsonl
```

- 控制面（登记、拉流）走 **TLS 双向认证**：发送端固定接收端证书指纹，接收端也固定发送端证书指纹，任何一端被换都会立即断连。数据面是裸 TCP 转发（访客就是普通 ssh 客户端，不讲 TLS）。
- 一条控制连接 + 每条访客连接各开一条数据连接，互不阻塞；单端口支持任意并发会话。
- 发送端内建指数退避重连（1→2→4…60 秒），接收端重启后自动拿回端口。

## 2. 三种用法

### A. 接收端有公网 IP（自建，最稳）

服务器上：

```bash
./publish-linux-amd64 server --listen :7000 --port-min 7100 --port-max 7199 \
  --token 你的令牌 --cert relay.crt --key relay.key --allow-agent-fp AGENT指纹
# 启动时打印证书指纹 SHA256: xxxx，记下来给发送端用
```

内网机器上：

```bash
./publish agent --relay 服务器地址:7000 --token 你的令牌 --local 127.0.0.1:2222 \
  --pin xxxx --cert agent.crt --key agent.key
# 首次启动会自己生成 agent.crt/agent.key，并把指纹打印出来，抄到服务器的 --allow-agent-fp
```

输出 `已发布 -> 服务器地址:7100`，之后 `ssh -p 7100 用户名@服务器地址` 就是那台内网机器。

### B. 两边都在 NAT 后（都没有公网 IP）

```bash
./publish bore --to bore.pub --local 127.0.0.1:2222
# 已发布 -> bore.pub:随机端口
ssh -p 随机端口 用户名@bore.pub
```

bore.pub 是公共中继：**免注册、给裸 TCP 端口**，但端口随机、谁扫到谁能连，所以必须靠 ssh 自己的密钥认证兜底（务必关掉密码登录）。

### C. 一键脚本

| 脚本 | 作用 |
|---|---|
| `relay-start.sh` | 起接收端（读 `relay.conf`），首次自动生成并复用 `relay.crt/key`，重启指纹不变 |
| `start.sh` | 起发送端（读 `publish.conf`），带客户端证书，单实例锁，3 秒后回显公网入口 |
| `stop.sh` / `status.sh` | 停 / 查 |
| `connect.sh` | 读 `state.json` 里的端口直接 `ssh` 过去 |
| `start-bore.sh` | 走 bore 模式起发送端，打印端口和连入命令 |

脚本按 `uname -m` 自动选 `dist/publish-linux-amd64` 或 `dist/publish-linux-arm64`，平板（aarch64）直接跑。

## 3. 没 root 也能有 SSH：sshdsrv

openssh 的 `sshd` 要求 euid=0，容器、公司共享机、Termux 里都起不来。`sshdsrv` 是纯 Go 写的，普通用户身份就能跑，只认 `~/.ssh/authorized_keys`，不碰 PAM、不读 `/etc/shadow`。

```bash
./dist/sshdsrv-linux-amd64 --listen 127.0.0.1:2222 --allow-user $(id -un) --hostkey sshd_hostkey
# 主机密钥指纹 SHA256: ...
ssh -p 2222 $(id -un)@127.0.0.1 'uname -a'
```

注意：端口必须 >=1024（内核限制）；主机密钥落盘所以重启指纹不变；支持 `exec` 和交互 shell，**没做 PTY**，所以 vim/top 这类全屏程序不要指望。

## 4. 配置

`relay.conf`（接收端）

```
LISTEN=:7000
PORT_MIN=7100
PORT_MAX=7199
TOKEN=你自己的随机令牌
AUDIT=audit.jsonl
CERT=relay.crt          # 证书落盘，重启后指纹不变
KEY=relay.key
ALLOW_FP=               # 只接受这个指纹的 agent 证书（双向认证，必填）
```

`publish.conf`（发送端）

```
RELAY=服务器地址:7000
TOKEN=你自己的随机令牌
LOCAL=127.0.0.1:2222     # 要发布的本地服务
WANT_PORT=0              # 0=自动分配，非 0=指定端口
STATE=state.json
LOG=agent.log
PIN=                     # 接收端证书指纹，必填
AGENT_CERT=agent.crt     # 客户端证书，首次自动生成
AGENT_KEY=agent.key
```

## 5. 安全设计

**双向证书认证，三道门全过才给端口：**

| 方向 | 谁验谁 | 拿什么验 | 失败表现 |
|---|---|---|---|
| agent → 接收端 | agent 验服务端证书 | `--pin` SHA256 指纹 | `指纹不匹配` |
| 接收端 → agent | 接收端验客户端证书 | `--allow-agent-fp` 白名单 / `--client-ca` | `tls: certificate required` / `tls: bad certificate` |
| 双端 | token | 第三重校验 | `注册被拒: ERR bad-token` |

只做单向 pin 防不住「中间人偷到 token 就去接收端冒充 agent 注册端口」，所以两端都要验。token 退化成第三道门，不再是唯一凭证，私钥永不上线路传输。

**访问审计。** 两端各写 JSONL，一行一个事件。接收端 `audit.jsonl`：

```json
{"ev":"register","peer":"1.2.3.4:5510","port":7100,"ts":"..."}
{"ev":"open","id":"s-7100-1","peer":"5.6.7.8:3344","port":7100,"ts":"..."}
{"ev":"close","id":"s-7100-1","peer":"5.6.7.8:3344","up":51234,"down":88012,"ms":4321,"ts":"..."}
{"ev":"offline","port":7100,"ts":"..."}
```

发送端 `agent-audit.jsonl` 记 `conn` 事件并带 `live` 并发计数。

**建议再加一层**：sshd/sshdsrv 只允许密钥、禁 root、`AllowUsers` 白名单；bore 模式端口公开，尤其要靠这层。

## 6. 实测（2 核 4G 沙箱，Ubuntu 22.04）

| 项目 | 结果 |
|---|---|
| 双向认证正向（经隧道 ssh 登录） | 通过 |
| 不带客户端证书 | `tls: certificate required` 被拒 |
| 伪造客户端证书 | `tls: bad certificate` 被拒 |
| 错误服务端指纹 | `指纹不匹配` 被拒 |
| 错误 token | 被拒 |
| 5 MB 传输 md5 | 一致 |
| 10 并发 | 10/10 |
| 多实例 | 第二实例自动拿 7101，互不冲突 |
| 停发送端 | 2 秒内公网端口释放 |
| 重启恢复 | 重新分配端口，立即可登录 |
| 静态链接 | `ldd` 报 not a dynamic executable |
| sshdsrv 非 root 运行 | uid=1234 下跑通，exec/shell 正常 |

## 7. 产物与版本

二进制不跟源码混在一起，按版本放在 [`artifacts/`](artifacts/README.md) 里，每个版本一个子目录：

```
artifacts/
  v1.0.0/
    SHA256SUMS       四个二进制的 sha256
    build-info.txt   构建时间、Go 版本、编译参数、产物清单
```

拿产物两种方式：

1. 去 Releases 页面下对应 tag 的附件（与 `artifacts/<版本>/` 一一对应）；
2. 自己编：`make linux` / `make arm64`，产物落在 `dist/`，与 `SHA256SUMS` 应逐字节一致。

**为什么二进制不直接提交进 git：** 单个 3–5 MB，四个就十几 MB，且 git 历史里每改一次就多存一份，仓库很快被塞肿。目录里只放 `SHA256SUMS` + `build-info.txt`，既能校验也能追溯。

## 8. 装成系统服务

```bash
sudo cp systemd/publish-relay.service /etc/systemd/system/   # 服务器
sudo cp systemd/publish-agent.service /etc/systemd/system/   # 内网机器
sudo cp systemd/relay-env.example /opt/publish/relay-env     # 填好后改名去掉 .example
sudo systemctl daemon-reload && sudo systemctl enable --now publish-relay
```

没有 systemd 的环境（Termux/proot 容器）就 `nohup ./start.sh &`，或加一条 crontab `@reboot`。

## 9. 踩过的坑（都是真事）

1. **信号被吞，进程杀不掉。** `signal.Notify` 开了 channel 却没人读，TERM/INT 被静默吞掉，只能 `kill -9`。修法：起一个 goroutine 真 `<-sig`，顺带清 `state.json`。
2. **公网端口不能挂 TLS 监听。** 访客不讲 TLS，一挂就 `kex_exchange_identification: Connection closed`。
3. **`pkill -f` 会杀掉自己。** 模式串含命令自身文本就匹配到执行它的 bash。用 `pgrep -x` 或按端口找 pid。
4. **`ss -lntp` 里的 pid 是监听者。** 查发送端端口要看 `state.json`，别从 `ss` 猜。
5. **阻塞 `accept()` 导致端口假活。** 给 `Accept` 设 deadline，超时回头查会话存活。
6. **测试脚本自己把被测进程干掉了。** 清理要按 pid 文件走。
7. **每次重启换证书 → 指纹失配。** 反证了 pin 有效，但对运维是灾难。修法：证书落盘复用（`CERT`/`KEY`，首启用 openssl 生成）。
8. **证书文件路径给了但文件不存在，程序会报错而不是自己生成。** 第一版没做 `os.Stat` 判断，首启直接 `open xxx: no such file`。

## 10. 已知限制

- 接收端单进程、单端口段（默认 7100–7199）。多人用建议每人独立 token + 端口段 + 独立 agent 证书。
- bore 模式的帧格式已按 bore 源码在本地 mock 服务端验证通过，但到真实 bore.pub 的连通性要在有公网的机器上跑一次才算定论。
- 只转发 TCP，没有 UDP。
- `sshdsrv` 没做 PTY，只能跑非交互命令；要全屏程序请在有 root 的机器上用 openssh。
