package main

import (
	"bufio"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"flag"
	"fmt"
	"io"
	"math/big"
	"net"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const version = "1.3.0"

// 访问侧配额：单个公网端口同时在线的访客数、单个来源 IP 的并发数
const (
	maxVisitorsPerPort = 128
	maxVisitorsPerIP   = 16
	// 单接收端最多挂几个 agent 会话、单会话最多挂几个待配对访客（N-16：sessions/pending 无界会吃满内存）
	maxSessions          = 128
	maxPendingPerSession = 512
)

var exitHook func()

const maxLine = 4096

// readLine 读一行，超过 maxLine 直接判错，避免对端不发换行把内存吃光
func readLine(br *bufio.Reader) (string, error) {
	s, err := br.ReadSlice('\n')
	if err == bufio.ErrBufferFull {
		return "", fmt.Errorf("控制帧超过 %d 字节，断开", maxLine)
	}
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(string(s)), nil
}

func logf(format string, a ...any) {
	fmt.Fprintf(os.Stderr, "%s %s\n", time.Now().Format("2006-01-02 15:04:05"), fmt.Sprintf(format, a...))
}

// logLimited 对可被公网反复触发的日志做令牌桶限流，避免撞库把日志打满
var (
	limMu   sync.Mutex
	limSeen = map[string]*limEntry{}
)

type limEntry struct {
	last time.Time
	drop int
}

func logLimited(key string, every time.Duration, format string, a ...any) {
	limMu.Lock()
	e := limSeen[key]
	if e == nil {
		e = &limEntry{}
		limSeen[key] = e
	}
	if time.Since(e.last) < every {
		e.drop++
		limMu.Unlock()
		return
	}
	n := e.drop
	e.drop = 0
	e.last = time.Now()
	limMu.Unlock()
	if n > 0 {
		logf(format+"（同键另有 %d 次未打印）", append(a, n)...)
		return
	}
	logf(format, a...)
}

// ---------------------------------------------------------------- 审计

type Audit struct {
	mu sync.Mutex
	f  *os.File
}

func NewAudit(path string) *Audit {
	if path == "" {
		return nil
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		logf("审计文件打不开: %v", err)
		return nil
	}
	return &Audit{f: f}
}

func (a *Audit) Write(rec map[string]any) {
	if a == nil {
		return
	}
	rec["ts"] = time.Now().Format(time.RFC3339)
	b, _ := json.Marshal(rec)
	a.mu.Lock()
	a.f.Write(append(b, '\n'))
	a.f.Sync()
	a.mu.Unlock()
}

// ---------------------------------------------------------------- TLS

func fingerprint(cert *x509.Certificate) string {
	sum := sha256.Sum256(cert.Raw)
	return hex.EncodeToString(sum[:])
}

func loadOrCreateCert(certPath, keyPath, cn string, client bool) (tls.Certificate, string, error) {
	if certPath != "" && keyPath != "" {
		// 文件已存在就复用；不存在则往下走生成流程（首启自动落盘）
		if _, e := os.Stat(certPath); e == nil {
			if _, e2 := os.Stat(keyPath); e2 == nil {
				c, err := tls.LoadX509KeyPair(certPath, keyPath)
				if err != nil {
					return tls.Certificate{}, "", err
				}
				leaf, _ := x509.ParseCertificate(c.Certificate[0])
				return c, fingerprint(leaf), nil
			}
		}
	}
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return tls.Certificate{}, "", err
	}
	extUse := x509.ExtKeyUsageServerAuth
	if client {
		extUse = x509.ExtKeyUsageClientAuth
	}
	tmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(time.Now().UnixNano()),
		Subject:               pkix.Name{CommonName: cn},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().AddDate(10, 0, 0),
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign,
		ExtKeyUsage:           []x509.ExtKeyUsage{extUse},
		DNSNames:              []string{"localhost"},
		IPAddresses:           []net.IP{net.ParseIP("127.0.0.1")},
		IsCA:                  true,
		BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &priv.PublicKey, priv)
	if err != nil {
		return tls.Certificate{}, "", err
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	kb, _ := x509.MarshalECPrivateKey(priv)
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: kb})
	if certPath != "" {
		os.WriteFile(certPath, certPEM, 0o600)
		os.WriteFile(keyPath, keyPEM, 0o600)
	}
	pair, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		return tls.Certificate{}, "", err
	}
	return pair, hex.EncodeToString(func() []byte { s := sha256.Sum256(der); return s[:] }()), nil
}

func clientTLS(pin string, certs []tls.Certificate) *tls.Config {
	cfg := &tls.Config{InsecureSkipVerify: true}
	if len(certs) > 0 {
		cfg.Certificates = certs // 双向认证：把 agent 自己的证书交给接收端验
	}
	if pin != "" && pin != "-" {
		cfg.VerifyPeerCertificate = func(raw [][]byte, _ [][]*x509.Certificate) error {
			if len(raw) == 0 {
				return fmt.Errorf("无证书")
			}
			sum := sha256.Sum256(raw[0])
			got := hex.EncodeToString(sum[:])
			if !strings.EqualFold(got, strings.ReplaceAll(pin, ":", "")) {
				return fmt.Errorf("指纹不匹配: 期望 %s 实际 %s", pin, got)
			}
			return nil
		}
	}
	return cfg
}

// buildServerTLS 组装接收端 TLS：服务端出证书，同时要求 agent 出示客户端证书
func buildServerTLS(pair tls.Certificate, clientCA string, allow []string) *tls.Config {
	cfg := &tls.Config{Certificates: []tls.Certificate{pair}}
	var pool *x509.CertPool
	if clientCA != "" {
		pem, err := os.ReadFile(clientCA)
		if err != nil {
			logf("读客户端 CA 失败: %v", err)
			os.Exit(1)
		}
		pool = x509.NewCertPool()
		if !pool.AppendCertsFromPEM(pem) {
			logf("客户端 CA 里没有可用证书: %s", clientCA)
			os.Exit(1)
		}
		cfg.ClientCAs = pool
	}
	switch {
	case pool != nil:
		cfg.ClientAuth = tls.RequireAndVerifyClientCert
	case len(allow) > 0:
		cfg.ClientAuth = tls.RequireAnyClientCert
	}
	if len(allow) > 0 {
		cfg.VerifyPeerCertificate = func(raw [][]byte, _ [][]*x509.Certificate) error {
			if len(raw) == 0 {
				return fmt.Errorf("agent 未出示证书")
			}
			sum := sha256.Sum256(raw[0])
			got := hex.EncodeToString(sum[:])
			for _, a := range allow {
				if a == got {
					return nil
				}
			}
			return fmt.Errorf("agent 证书不在白名单: %s", got)
		}
	}
	return cfg
}

// ---------------------------------------------------------------- 服务器

type session struct {
	id      string
	conn    net.Conn
	rd      *bufio.Reader
	mu      sync.Mutex
	pending map[string]net.Conn
	// datac 标记 pending[cid] 里放的是数据连接（而不是还在等配对的访客连接）
	datac   map[string]bool
	dead    atomic.Bool
	pubPort int
	out     chan string
}

func (s *session) send(line string) {
	// 与 close(s.out) 之间仍有时间窗口，recover 兜住 send on closed channel
	defer func() { _ = recover() }()
	if s.dead.Load() {
		return
	}
	select {
	case s.out <- line:
	default:
	}
}

func (s *session) writer() {
	for line := range s.out {
		if _, err := s.conn.Write([]byte(line + "\n")); err != nil {
			return
		}
	}
}

type ports struct {
	mu   sync.Mutex
	used map[int]bool
	lo   int
	hi   int
}

func (p *ports) alloc(want int) int {
	p.mu.Lock()
	defer p.mu.Unlock()
	if want >= p.lo && want <= p.hi && !p.used[want] {
		p.used[want] = true
		return want
	}
	for i := p.lo; i <= p.hi; i++ {
		if !p.used[i] {
			p.used[i] = true
			return i
		}
	}
	return 0
}

func (p *ports) free(port int) {
	p.mu.Lock()
	delete(p.used, port)
	p.mu.Unlock()
}

type server struct {
	token    string
	pools    *ports
	tls      *tls.Config
	audit    *Audit
	mu       sync.Mutex
	sessions map[string]*session
	ipMu     sync.Mutex
	ipN      map[string]int
}

// 单来源 IP 并发配额，防止一个 IP 把端口池和 goroutine 全占满
func (sv *server) ipAcquire(ip string) bool {
	sv.ipMu.Lock()
	defer sv.ipMu.Unlock()
	if sv.ipN == nil {
		sv.ipN = map[string]int{}
	}
	if sv.ipN[ip] >= maxVisitorsPerIP {
		return false
	}
	sv.ipN[ip]++
	return true
}

func (sv *server) ipRelease(ip string) {
	sv.ipMu.Lock()
	if sv.ipN[ip] > 0 {
		sv.ipN[ip]--
		if sv.ipN[ip] == 0 {
			delete(sv.ipN, ip)
		}
	}
	sv.ipMu.Unlock()
}

func copyCount(dst io.Writer, src io.Reader, n *int64) {
	buf := make([]byte, 64*1024)
	for {
		k, err := src.Read(buf)
		if k > 0 {
			if _, werr := dst.Write(buf[:k]); werr != nil {
				return
			}
			atomic.AddInt64(n, int64(k))
		}
		if err != nil {
			return
		}
	}
}

func (sv *server) handleVisitor(s *session, v net.Conn, pubPort int) {
	peer := v.RemoteAddr().String()
	cid := fmt.Sprintf("%s-%d", s.id, time.Now().UnixNano()%1e9)
	s.mu.Lock()
	if len(s.pending) >= maxPendingPerSession {
		s.mu.Unlock()
		logLimited("pending-full", 5*time.Second, "会话 %s 待配对访客已满（%d），拒绝 %s", s.id, maxPendingPerSession, peer)
		sv.audit.Write(map[string]any{"ev": "busy", "port": pubPort, "peer": peer, "why": "pending-full"})
		v.Close()
		return
	}
	s.pending[cid] = v
	s.mu.Unlock()
	s.send("CONN " + cid)

	var data net.Conn
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		d, ok := s.pending[cid]
		if ok && d != nil && d != v {
			delete(s.pending, cid)
			delete(s.datac, cid)
			data = d
		}
		_, still := s.pending[cid]
		s.mu.Unlock()
		if data != nil || !still {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if data == nil {
		s.mu.Lock()
		delete(s.pending, cid)
		delete(s.datac, cid)
		s.mu.Unlock()
		sv.audit.Write(map[string]any{"ev": "timeout", "id": cid, "peer": peer, "port": pubPort})
		v.Close()
		return
	}
	start := time.Now()
	var up, down int64
	sv.audit.Write(map[string]any{"ev": "open", "id": cid, "peer": peer, "port": pubPort})
	done := make(chan struct{}, 2)
	go func() { copyCount(data, v, &up); data.Close(); done <- struct{}{} }()
	go func() { copyCount(v, data, &down); v.Close(); done <- struct{}{} }()
	<-done
	<-done
	sv.audit.Write(map[string]any{"ev": "close", "id": cid, "peer": peer, "port": pubPort,
		"up": up, "down": down, "ms": time.Since(start).Milliseconds()})
}

func (sv *server) servePort(s *session, port int) {
	// 公网端口必须是裸 TCP：访客是普通 ssh 客户端，不会讲 TLS
	ln, err := net.Listen("tcp", fmt.Sprintf("0.0.0.0:%d", port))
	if err != nil {
		logf("端口 %d 监听失败: %v", port, err)
		return
	}
	logf("公网端口就绪 %d", port)
	// 并发上限：端口占满/连接洪水时直接拒，别把 fd 和 goroutine 吃干净
	sem := make(chan struct{}, maxVisitorsPerPort)
	for {
		if tl, ok := ln.(interface{ SetDeadline(time.Time) error }); ok {
			tl.SetDeadline(time.Now().Add(time.Second))
		}
		c, err := ln.Accept()
		if err != nil {
			if ne, ok := err.(net.Error); ok && ne.Timeout() {
				if s.dead.Load() {
					break
				}
				continue
			}
			break
		}
		select {
		case sem <- struct{}{}:
		default:
			logLimited("busy-port", 5*time.Second, "端口 %d 并发已满（%d），拒绝 %s", port, maxVisitorsPerPort, c.RemoteAddr())
			sv.audit.Write(map[string]any{"ev": "busy", "port": port, "peer": c.RemoteAddr().String(), "why": "port-full"})
			c.Close()
			continue
		}
		ip := c.RemoteAddr().String()
		if h, _, err := net.SplitHostPort(ip); err == nil {
			ip = h
		}
		if !sv.ipAcquire(ip) {
			<-sem
			logLimited("busy-ip", 5*time.Second, "来源 %s 并发超限（%d），拒绝", ip, maxVisitorsPerIP)
			sv.audit.Write(map[string]any{"ev": "busy", "port": port, "peer": c.RemoteAddr().String(), "why": "ip-full"})
			c.Close()
			continue
		}
		go func(c net.Conn, ip string) {
			defer func() { <-sem; sv.ipRelease(ip) }()
			sv.handleVisitor(s, c, port)
		}(c, ip)
	}
	ln.Close()
}

// remoteHost 取来源 IP，供限流键使用
func remoteHost(c net.Conn) string {
	h, _, err := net.SplitHostPort(c.RemoteAddr().String())
	if err != nil {
		return c.RemoteAddr().String()
	}
	return h
}

func (sv *server) handleControl(c net.Conn) {
	defer c.Close()
	rd := bufio.NewReader(c)
	c.SetReadDeadline(time.Now().Add(15 * time.Second))
	line, err := readLine(rd)
	if err != nil {
		return
	}
	c.SetReadDeadline(time.Time{})
	f := strings.Fields(line)
	if len(f) < 2 || f[0] != "HELLO" {
		c.Write([]byte("ERR bad-handshake\n"))
		return
	}
	if sv.token != "" && subtle.ConstantTimeCompare([]byte(f[1]), []byte(sv.token)) != 1 {
		// 公网撞库会把日志刷满，同一来源限流打印
		logLimited("bad-token:"+remoteHost(c), 5*time.Second, "拒绝：token 不符 %s", c.RemoteAddr())
		c.Write([]byte("ERR bad-token\n"))
		return
	}
	want := 0
	if len(f) > 2 {
		want, _ = strconv.Atoi(f[2])
	}
	sv.mu.Lock()
	full := len(sv.sessions) >= maxSessions
	sv.mu.Unlock()
	if full {
		logLimited("sessions-full", 5*time.Second, "拒绝：会话数已满（%d）%s", maxSessions, c.RemoteAddr())
		c.Write([]byte("ERR too-many-sessions\n"))
		return
	}
	port := sv.pools.alloc(want)
	if port == 0 {
		c.Write([]byte("ERR no-free-port\n"))
		return
	}
	s := &session{id: fmt.Sprintf("%x", time.Now().UnixNano())[:8], conn: c, rd: rd,
		pending: map[string]net.Conn{}, datac: map[string]bool{}, pubPort: port, out: make(chan string, 64)}
	sv.mu.Lock()
	sv.sessions[s.id] = s
	sv.mu.Unlock()
	go s.writer()
	c.Write([]byte(fmt.Sprintf("OK %d\n", port)))
	logf("客户端注册 %s -> %d", c.RemoteAddr(), port)
	sv.audit.Write(map[string]any{"ev": "register", "id": s.id, "peer": c.RemoteAddr().String(), "port": port})

	go sv.servePort(s, port)

	for {
		line, err := readLine(rd)
		if err != nil {
			break
		}
		if strings.HasPrefix(line, "PING") {
			s.send("PONG")
		}
	}
	s.dead.Store(true)
	close(s.out)
	c.Close()
	// 会话断开时把还挂着的访客/数据连接一并收掉，否则 pending 里的 fd 会一直泄漏
	s.mu.Lock()
	for cid, pc := range s.pending {
		if pc != nil {
			pc.Close()
		}
		delete(s.pending, cid)
		delete(s.datac, cid)
	}
	s.mu.Unlock()
	sv.pools.free(port)
	sv.mu.Lock()
	delete(sv.sessions, s.id)
	sv.mu.Unlock()
	logf("客户端离线，释放端口 %d", port)
	sv.audit.Write(map[string]any{"ev": "offline", "id": s.id, "port": port})
}

func (sv *server) handleData(c net.Conn) {
	defer func() {
		if c != nil {
			c.Close()
		}
	}()
	rd := bufio.NewReader(c)
	c.SetReadDeadline(time.Now().Add(10 * time.Second))
	line, err := readLine(rd)
	if err != nil {
		return
	}
	c.SetReadDeadline(time.Time{})
	f := strings.Fields(line)
	if len(f) < 2 || f[0] != "DATA" {
		return
	}
	// 数据连接同样要凭据：DATA <token> <cid>。只认 cid 时，任何人握手成功即可顶替待配对的访客连接
	cid := f[len(f)-1]
	if sv.token != "" {
		if len(f) < 3 || subtle.ConstantTimeCompare([]byte(f[1]), []byte(sv.token)) != 1 {
			logLimited("bad-data-token:"+remoteHost(c), 5*time.Second, "拒绝：数据连接 token 不符 %s cid=%s", c.RemoteAddr(), cid)
			sv.audit.Write(map[string]any{"ev": "data-reject", "id": cid, "peer": c.RemoteAddr().String()})
			return
		}
	}
	sv.mu.Lock()
	var target *session
	for _, s := range sv.sessions {
		s.mu.Lock()
		if _, ok := s.pending[cid]; ok {
			target = s
		}
		s.mu.Unlock()
		if target != nil {
			break
		}
	}
	sv.mu.Unlock()
	if target == nil {
		logLimited("data-no-visitor", 5*time.Second, "数据连接无对应访客 %s", cid)
		return
	}
	taken := false
	target.mu.Lock()
	if old, ok := target.pending[cid]; ok && old != nil {
		if target.datac[cid] {
			// 同一 cid 已经有数据连接了：拒绝第二条，绝不顶掉正在用的那条
			target.mu.Unlock()
			logLimited("dup-data", 5*time.Second, "重复数据连接，拒绝 cid=%s 来自 %s", cid, c.RemoteAddr())
			sv.audit.Write(map[string]any{"ev": "data-dup", "id": cid, "peer": c.RemoteAddr().String()})
			return
		}
		target.pending[cid] = c
		target.datac[cid] = true
		taken = true
	}
	target.mu.Unlock()
	if !taken {
		return
	}
	c = nil // 已交给访客配对逻辑，最终由它关闭
}

func runServer(args []string) {
	fs := flag.NewFlagSet("server", flag.ExitOnError)
	listen := fs.String("listen", ":7000", "控制端口监听地址")
	lo := fs.Int("port-min", 7100, "公网端口下限")
	hi := fs.Int("port-max", 7199, "公网端口上限")
	token := fs.String("token", "", "访问令牌（会出现在 ps 里，建议改用 --token-file）")
	tokenFile := fs.String("token-file", "", "令牌文件路径（0600），优先于 --token")
	cert := fs.String("cert", "", "TLS 证书路径，空则自签")
	key := fs.String("key", "", "TLS 私钥路径")
	auditPath := fs.String("audit", "audit.jsonl", "审计日志路径")
	clientCA := fs.String("client-ca", "", "客户端证书 CA（要求 agent 持该 CA 签发的证书）")
	allowFP := fs.String("allow-agent-fp", "", "允许的 agent 证书 SHA256 指纹，逗号分隔（固定指纹用）")
	insecure := fs.Bool("insecure", false, "显式关闭安全兜底：允许空令牌、允许不校验客户端证书")
	fs.Parse(args)
	if *tokenFile != "" {
		b, err := os.ReadFile(*tokenFile)
		if err != nil {
			logf("读令牌文件失败: %v", err)
			os.Exit(1)
		}
		*token = strings.TrimSpace(string(b))
	}

	var allow []string
	for _, x := range strings.Split(*allowFP, ",") {
		if x = strings.ToLower(strings.ReplaceAll(strings.TrimSpace(x), ":", "")); x != "" {
			allow = append(allow, x)
		}
	}
	if *clientCA == "" && len(allow) == 0 {
		if !*insecure {
			logf("拒绝启动：没配 --client-ca / --allow-agent-fp，接收端无法确认 agent 身份（中间人拿到 token 就能冒充）")
			logf("要么用 --allow-agent-fp 固定 agent 证书指纹，要么显式加 --insecure 承担风险")
			os.Exit(2)
		}
		logf("警告：已按 --insecure 跳过客户端证书校验")
	}

	pair, fp, err := loadOrCreateCert(*cert, *key, "publish-relay", false)
	if err != nil {
		logf("证书错误: %v", err)
		os.Exit(1)
	}
	if *token == "" {
		if !*insecure {
			logf("拒绝启动：没设置 token（用 --token-file 或 --token）")
			os.Exit(2)
		}
		logf("警告：已按 --insecure 允许空 token，任何能连到控制端口的人都能发布端口")
	}
	sv := &server{
		token:    *token,
		pools:    &ports{used: map[int]bool{}, lo: *lo, hi: *hi},
		tls:      buildServerTLS(pair, *clientCA, allow),
		audit:    NewAudit(*auditPath),
		sessions: map[string]*session{},
	}
	logf("publish server %s 启动", version)
	logf("控制端口 %s 公网端口段 %d-%d", *listen, *lo, *hi)
	logf("证书指纹 SHA256: %s", fp)
	logf("（agent 用 --pin %s 校验）", fp)

	base, err := net.Listen("tcp", *listen)
	if err != nil {
		logf("控制端口监听失败: %v", err)
		os.Exit(1)
	}
	tl := tls.NewListener(base, sv.tls)
	for {
		c, err := tl.Accept()
		if err != nil {
			continue
		}
		go func(c net.Conn) {
			br := bufio.NewReader(c)
			c.SetReadDeadline(time.Now().Add(10 * time.Second))
			head, _ := br.Peek(5)
			c.SetReadDeadline(time.Time{})
			wrapped := &peekConn{Conn: c, r: br}
			if strings.HasPrefix(string(head), "DATA ") {
				go sv.handleData(wrapped)
			} else {
				go sv.handleControl(wrapped)
			}
		}(c)
	}
}

// peekConn 让控制/数据两条路径共用同一个 bufio.Reader，避免预读丢字节
type peekConn struct {
	net.Conn
	r *bufio.Reader
}

func (p *peekConn) Read(b []byte) (int, error) { return p.r.Read(b) }

// ---------------------------------------------------------------- 客户端（连自建 server）

func writeState(path string, m map[string]any) {
	if path == "" {
		return
	}
	b, _ := json.MarshalIndent(m, "", "  ")
	os.WriteFile(path, b, 0o600)
}

type agent struct {
	relay    string
	token    string
	local    string
	pin      string
	certs    []tls.Certificate
	wantPort int
	audit    *Audit
	mu       sync.Mutex
	live     int
}

func (a *agent) handleConn(cid string) {
	up, err := tls.Dial("tcp", a.relay, clientTLS(a.pin, a.certs))
	if err != nil {
		logf("数据连接失败 %s: %v", cid, err)
		return
	}
	// 数据连接带令牌：DATA <token> <cid>，服务端会常量时间校验
	head := "DATA " + cid + "\n"
	if a.token != "" {
		head = "DATA " + a.token + " " + cid + "\n"
	}
	if _, err := up.Write([]byte(head)); err != nil {
		up.Close()
		return
	}
	loc, err := net.DialTimeout("tcp", a.local, 10*time.Second)
	if err != nil {
		logf("本地 %s 连不上: %v", a.local, err)
		up.Close()
		return
	}
	a.mu.Lock()
	a.live++
	n := a.live
	a.mu.Unlock()
	start := time.Now()
	var upB, downB int64
	done := make(chan struct{}, 2)
	go func() { copyCount(up, loc, &upB); up.Close(); done <- struct{}{} }()
	go func() { copyCount(loc, up, &downB); loc.Close(); done <- struct{}{} }()
	<-done
	<-done
	a.mu.Lock()
	a.live--
	a.mu.Unlock()
	a.audit.Write(map[string]any{"ev": "conn", "id": cid, "up": upB, "down": downB,
		"ms": time.Since(start).Milliseconds(), "live": n - 1})
}

// runOnce 返回错误表示需要重连
func (a *agent) runOnce(statePath string) error {
	conn, err := tls.Dial("tcp", a.relay, clientTLS(a.pin, a.certs))
	if err != nil {
		return err
	}
	defer conn.Close()
	if st := conn.ConnectionState(); len(st.PeerCertificates) > 0 {
		logf("已连接 %s，服务端证书指纹 %s", a.relay, fingerprint(st.PeerCertificates[0]))
	}
	fmt.Fprintf(conn, "HELLO %s %d\n", a.token, a.wantPort)
	rd := bufio.NewReader(conn)
	conn.SetReadDeadline(time.Now().Add(15 * time.Second))
	line, err := readLine(rd)
	if err != nil {
		return err
	}
	conn.SetReadDeadline(time.Time{})
	if !strings.HasPrefix(line, "OK ") {
		return fmt.Errorf("注册被拒: %s", line)
	}
	pub, _ := strconv.Atoi(strings.Fields(line)[1])
	host, _, _ := net.SplitHostPort(a.relay)
	logf("已发布 -> %s:%d => 本地 %s", host, pub, a.local)
	writeState(statePath, map[string]any{
		"relay_host": host, "relay_port": pub, "public_port": pub,
		"local": a.local, "pid": os.Getpid(),
		"since": time.Now().Format("2006-01-02 15:04:05"),
	})
	for {
		line, err := rd.ReadString('\n')
		if err != nil {
			return err
		}
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "CONN ") {
			go a.handleConn(strings.Fields(line)[1])
		}
	}
}

func runAgent(args []string) {
	fs := flag.NewFlagSet("agent", flag.ExitOnError)
	relay := fs.String("relay", "127.0.0.1:7000", "接收端 host:port")
	token := fs.String("token", "", "与 server 一致的令牌（会出现在 ps 里，建议改用 --token-file）")
	tokenFile := fs.String("token-file", "", "令牌文件路径（0600），优先于 --token")
	local := fs.String("local", "127.0.0.1:22", "本地要发布的地址")
	port := fs.Int("port", 0, "想用的公网端口，0=自动")
	pin := fs.String("pin", "", "服务端证书 SHA256 指纹，- 表示不校验")
	acert := fs.String("cert", "", "客户端证书路径（配合接收端 --allow-agent-fp/--client-ca）")
	akey := fs.String("key", "", "客户端私钥路径")
	state := fs.String("state", "state.json", "状态文件路径")
	auditPath := fs.String("audit", "", "客户端审计日志（可选）")
	once := fs.Bool("once", false, "失败即退出，不自动重连")
	insecure := fs.Bool("insecure", false, "显式关闭安全兜底：允许不校验服务端指纹")
	fs.Parse(args)
	if *tokenFile != "" {
		b, err := os.ReadFile(*tokenFile)
		if err != nil {
			logf("读令牌文件失败: %v", err)
			os.Exit(1)
		}
		*token = strings.TrimSpace(string(b))
	}
	if *pin == "" || *pin == "-" {
		if !*insecure {
			logf("拒绝启动：没给 --pin，无法确认对面是不是真的接收端（中间人可完整解密并拿走 token）")
			logf("指纹在接收端日志里（grep 指纹 relayd.log），要么填 --pin，要么显式加 --insecure 承担风险")
			os.Exit(2)
		}
		logf("警告：已按 --insecure 跳过服务端指纹校验")
		*pin = "-"
	}

	var certs []tls.Certificate
	if *acert != "" && *akey != "" {
		cp, cfp, err := loadOrCreateCert(*acert, *akey, "publish-agent", true)
		if err != nil {
			logf("客户端证书错误: %v", err)
			os.Exit(1)
		}
		certs = []tls.Certificate{cp}
		logf("客户端证书指纹 SHA256: %s（接收端用 --allow-agent-fp %s 固定）", cfp, cfp)
	} else if !*insecure {
		logf("拒绝启动：没给 --cert/--key，接收端无法确认你的身份（只剩 token 一道门）")
		logf("首次启动会自动生成，直接写 --cert agent.crt --key agent.key；确实要跳过请加 --insecure")
		os.Exit(2)
	} else {
		logf("警告：已按 --insecure 不带客户端证书")
	}
	a := &agent{relay: *relay, token: *token, local: *local, pin: *pin, certs: certs, audit: NewAudit(*auditPath)}
	exitHook = func() { os.Remove(*state) } // TERM 时清掉 state，避免留下"幽灵端口"
	a.wantPort = *port
	backoff := time.Second
	for {
		err := a.runOnce(*state)
		if err != nil {
			logf("连接中断: %v", err)
		}
		if *once {
			os.Exit(1)
		}
		logf("%d 秒后重连", int(backoff.Seconds()))
		time.Sleep(backoff)
		backoff *= 2
		if backoff > 60*time.Second {
			backoff = 60 * time.Second
		}
	}
}

// ---------------------------------------------------------------- bore 兼容模式

const boreControlPort = 7835

type boreFrame struct {
	r *bufio.Reader
	c net.Conn
}

func (b *boreFrame) read() (map[string]any, error) {
	var buf []byte
	for len(buf) <= 256 {
		ch, err := b.r.ReadByte()
		if err != nil {
			return nil, err
		}
		if ch == 0 {
			break
		}
		buf = append(buf, ch)
	}
	if len(buf) == 0 {
		return nil, fmt.Errorf("空帧")
	}
	var m map[string]any
	if err := json.Unmarshal(buf, &m); err != nil {
		// 单位变体（如 "Heartbeat"）会解析成字符串
		var s string
		if err2 := json.Unmarshal(buf, &s); err2 == nil {
			return map[string]any{s: nil}, nil
		}
		return nil, err
	}
	return m, nil
}

func (b *boreFrame) write(v any) error {
	p, err := json.Marshal(v)
	if err != nil {
		return err
	}
	p = append(p, 0)
	_, err = b.c.Write(p)
	return err
}

func runBore(args []string) {
	fs := flag.NewFlagSet("bore", flag.ExitOnError)
	to := fs.String("to", "bore.pub", "bore 服务器地址")
	local := fs.String("local", "127.0.0.1:22", "本地要发布的地址")
	port := fs.Int("port", 0, "想用的公网端口，0=自动")
	state := fs.String("state", "state.json", "状态文件路径")
	fs.Parse(args)

	lh, lp, err := net.SplitHostPort(*local)
	if err != nil {
		logf("--local 格式应为 host:port: %v", err)
		os.Exit(1)
	}
	lpN, _ := strconv.Atoi(lp)
	backoff := time.Second
	for {
		err := boreOnce(*to, lh, lpN, *port, *state)
		if err != nil {
			logf("bore 连接中断: %v", err)
		}
		logf("%d 秒后重连", int(backoff.Seconds()))
		time.Sleep(backoff)
		backoff *= 2
		if backoff > 60*time.Second {
			backoff = 60 * time.Second
		}
	}
}

func boreOnce(host, localHost string, localPort int, wantPort int, statePath string) error {
	c, err := net.DialTimeout("tcp", fmt.Sprintf("%s:%d", host, boreControlPort), 5*time.Second)
	if err != nil {
		return err
	}
	defer c.Close()
	fr := &boreFrame{r: bufio.NewReader(c), c: c}
	if err := fr.write(map[string]any{"Hello": wantPort}); err != nil {
		return err
	}
	c.SetReadDeadline(time.Now().Add(5 * time.Second))
	msg, err := fr.read()
	if err != nil {
		return err
	}
	c.SetReadDeadline(time.Time{})
	if p, ok := msg["Hello"]; ok {
		pub := int(p.(float64))
		logf("已发布 -> %s:%d => 本地 %s:%d", host, pub, localHost, localPort)
		writeState(statePath, map[string]any{
			"relay_host": host, "public_port": pub, "local": fmt.Sprintf("%s:%d", localHost, localPort),
			"pid": os.Getpid(), "since": time.Now().Format("2006-01-02 15:04:05"),
		})
	} else if e, ok := msg["Error"]; ok {
		return fmt.Errorf("服务端拒绝: %v", e)
	} else if _, ok := msg["Challenge"]; ok {
		return fmt.Errorf("该服务端要求认证，本模式未实现 secret")
	} else {
		return fmt.Errorf("未预期的首帧: %v", msg)
	}

	for {
		msg, err := fr.read()
		if err != nil {
			return err
		}
		if id, ok := msg["Connection"]; ok {
			go func(id string) {
				dc, err := net.DialTimeout("tcp", fmt.Sprintf("%s:%d", host, boreControlPort), 5*time.Second)
				if err != nil {
					logf("数据连接失败: %v", err)
					return
				}
				df := &boreFrame{r: bufio.NewReader(dc), c: dc}
				if err := df.write(map[string]any{"Accept": id}); err != nil {
					dc.Close()
					return
				}
				loc, err := net.DialTimeout("tcp", fmt.Sprintf("%s:%d", localHost, localPort), 10*time.Second)
				if err != nil {
					logf("本地连不上: %v", err)
					dc.Close()
					return
				}
				// 帧读取器里可能已经缓冲了后续字节，先吐出来
				if n := df.r.Buffered(); n > 0 {
					head, _ := df.r.Peek(n)
					loc.Write(head)
					df.r.Discard(n)
				}
				var a, b int64
				done := make(chan struct{}, 2)
				go func() { copyCount(dc, loc, &a); dc.Close(); done <- struct{}{} }()
				go func() { copyCount(loc, dc, &b); loc.Close(); done <- struct{}{} }()
				<-done
				<-done
			}(id.(string))
		}
	}
}

func runStatus(args []string) {
	path := "state.json"
	asJSON := false
	var rest []string
	for _, a := range args {
		if a == "--json" || a == "-json" {
			asJSON = true
			continue
		}
		rest = append(rest, a)
	}
	if len(rest) > 0 {
		path = rest[0]
	}
	b, err := os.ReadFile(path)
	if err != nil {
		if asJSON {
			fmt.Println(`{"running":false}`)
			os.Exit(1)
		}
		fmt.Println("没有状态文件，agent 可能还没注册成功")
		os.Exit(1)
	}
	var m map[string]any
	json.Unmarshal(b, &m)
	pub := 0
	if v, ok := m["public_port"].(float64); ok {
		pub = int(v)
	}
	if asJSON {
		out, _ := json.Marshal(map[string]any{
			"running": true, "relay_host": m["relay_host"], "public_port": pub,
			"local": m["local"], "pid": m["pid"], "since": m["since"],
		})
		fmt.Println(string(out))
		return
	}
	fmt.Printf("公网入口 : %v:%d\n", m["relay_host"], pub)
	fmt.Printf("本地目标 : %v\n", m["local"])
	fmt.Printf("agent pid: %v  自 %v\n", m["pid"], m["since"])
	fmt.Printf("连入命令 : ssh -p %d <用户名>@%v\n", pub, m["relay_host"])
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintf(os.Stderr, "publish %s\n用法: publish server|agent|bore|status [参数]\n", version)
		os.Exit(2)
	}
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
	// 真正消费信号：否则 TERM/INT 会被吞掉，进程杀不掉
	go func() {
		s := <-sig
		logf("收到信号 %v，正在退出", s)
		if exitHook != nil {
			exitHook()
		}
		os.Exit(0)
	}()
	switch os.Args[1] {
	case "server":
		runServer(os.Args[2:])
	case "agent":
		runAgent(os.Args[2:])
	case "bore":
		runBore(os.Args[2:])
	case "status":
		runStatus(os.Args[2:])
	case "version":
		fmt.Println(version)
	default:
		fmt.Fprintf(os.Stderr, "未知子命令 %s\n", os.Args[1])
		os.Exit(2)
	}
}
