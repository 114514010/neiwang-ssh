// sshdsrv：纯 Go 写的用户态 SSH 服务端，不需要 root、不需要装 openssh-server。
// 只做一件正经事：按 ~/.ssh/authorized_keys 里的公钥认证，然后执行命令或给对方一个 shell。
// 典型用途：给内网穿透做“本地目标”，在没 root 的机器上也能有个真 SSH。
package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/pem"
	"flag"
	"fmt"
	"log"
	"net"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strings"
	"time"

	"golang.org/x/crypto/ssh"
)

func logf(f string, a ...any) { log.Printf(f, a...) }

// 握手超时与并发上限：绑 127.0.0.1 时无所谓，一旦 --listen 0.0.0.0 就是标准 slowloris 面
const (
	handshakeTimeout = 30 * time.Second
	maxConns         = 64
)

// 主机密钥：没有就生成一份存下来，保证重启后 host key 指纹不变
func loadOrCreateHostKey(path string) (ssh.Signer, error) {
	if b, err := os.ReadFile(path); err == nil {
		return ssh.ParsePrivateKey(b)
	}
	_, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return nil, err
	}
	der, err := marshalPKCS8(priv)
	if err != nil {
		return nil, err
	}
	pemBlock := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})
	if err := os.WriteFile(path, pemBlock, 0o600); err != nil {
		return nil, err
	}
	return ssh.NewSignerFromKey(priv)
}

// 手工拼 PKCS#8 PrivateKeyInfo，避开 x509.MarshalPKCS8 的版本差异
func marshalPKCS8(priv ed25519.PrivateKey) ([]byte, error) {
	seed := priv.Seed()
	oid := []byte{0x06, 0x03, 0x2b, 0x65, 0x70} // OBJECT IDENTIFIER 1.3.101.112 (Ed25519)
	alg := append([]byte{0x30, byte(len(oid))}, oid...)
	inner := append([]byte{0x04, 0x22, 0x04, 0x20}, seed...)
	body := append(append([]byte{0x02, 0x01, 0x00}, alg...), inner...)
	return append([]byte{0x30, byte(len(body))}, body...), nil
}

// authorized_keys 解析：取公钥，忽略选项字段和注释
func loadAuthorizedKeys(path string) ([]ssh.PublicKey, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var keys []ssh.PublicKey
	for _, line := range strings.Split(string(b), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if k, _, _, _, err := ssh.ParseAuthorizedKey([]byte(line)); err == nil {
			keys = append(keys, k)
		}
	}
	return keys, nil
}

func main() {
	addr := flag.String("listen", "127.0.0.1:2222", "监听地址（非特权用户只能用 >=1024 的端口）")
	hostKey := flag.String("hostkey", "sshd_hostkey", "主机密钥路径，没有自动生成")
	authKeys := flag.String("authorized-keys", "", "授权公钥文件，默认为 ~/.ssh/authorized_keys")
	shell := flag.String("shell", "/bin/bash", "交互 shell 与命令解释器")
	allowUser := flag.String("allow-user", "", "只允许这个用户名登录，空表示不校验")
	flag.Parse()

	if *authKeys == "" {
		if u, err := user.Current(); err == nil {
			*authKeys = filepath.Join(u.HomeDir, ".ssh", "authorized_keys")
		} else {
			*authKeys = ".ssh/authorized_keys"
		}
	}
	keys, err := loadAuthorizedKeys(*authKeys)
	if err != nil || len(keys) == 0 {
		logf("读不到可用授权公钥 %s: %v（先用 ssh-keygen 生成并写进 authorized_keys）", *authKeys, err)
		os.Exit(1)
	}
	signer, err := loadOrCreateHostKey(*hostKey)
	if err != nil {
		logf("主机密钥失败: %v", err)
		os.Exit(1)
	}
	logf("主机密钥指纹 %s", ssh.FingerprintSHA256(signer.PublicKey()))
	logf("已加载 %d 把授权公钥，来自 %s", len(keys), *authKeys)

	cfg := &ssh.ServerConfig{
		ServerVersion: "SSH-2.0-sshdsrv",
		PublicKeyCallback: func(c ssh.ConnMetadata, key ssh.PublicKey) (*ssh.Permissions, error) {
			if *allowUser != "" && c.User() != *allowUser {
				return nil, fmt.Errorf("用户 %s 不在允许列表", c.User())
			}
			for _, k := range keys {
				if string(k.Marshal()) == string(key.Marshal()) {
					logf("登录成功 %s@%s key=%s", c.User(), c.RemoteAddr(), ssh.FingerprintSHA256(key))
					return &ssh.Permissions{}, nil
				}
			}
			logf("拒绝：未知公钥 %s 来自 %s", ssh.FingerprintSHA256(key), c.RemoteAddr())
			return nil, fmt.Errorf("公钥不在 authorized_keys 里")
		},
	}
	cfg.AddHostKey(signer)

	ln, err := net.Listen("tcp", *addr)
	if err != nil {
		logf("监听失败: %v（1024 以下端口要 root，换个高位端口）", err)
		os.Exit(1)
	}
	logf("sshdsrv 监听 %s，非特权运行 uid=%d", *addr, os.Getuid())
	sem := make(chan struct{}, maxConns)
	for {
		c, err := ln.Accept()
		if err != nil {
			logf("accept 失败: %v", err)
			continue
		}
		select {
		case sem <- struct{}{}:
		default:
			logf("并发已满（%d），直接断开 %s", maxConns, c.RemoteAddr())
			c.Close()
			continue
		}
		go func(c net.Conn) {
			defer func() { <-sem }()
			if err := serve(c, cfg, *shell); err != nil {
				logf("会话结束: %v", err)
			}
		}(c)
	}
}

func serve(nc net.Conn, cfg *ssh.ServerConfig, shell string) error {
	defer nc.Close()
	// 握手阶段必须有超时，否则慢速连接能白占一个 slot
	nc.SetDeadline(time.Now().Add(handshakeTimeout))
	sc, chans, reqs, err := ssh.NewServerConn(nc, cfg)
	if err != nil {
		return err
	}
	defer sc.Close()
	nc.SetDeadline(time.Time{})
	go ssh.DiscardRequests(reqs)

	for nch := range chans {
		if nch.ChannelType() != "session" {
			nch.Reject(ssh.UnknownChannelType, "只支持 session 通道")
			continue
		}
		ch, requests, err := nch.Accept()
		if err != nil {
			continue
		}
		go handleSession(ch, requests, shell, sc.User())
	}
	return nil
}

func handleSession(ch ssh.Channel, reqs <-chan *ssh.Request, shell, username string) {
	defer ch.Close()
	var cmdStr string
	start := make(chan struct{})

	go func() {
		started := false
		for req := range reqs {
			switch req.Type {
			case "pty-req":
				// 没实现 PTY，就老实回 false，让客户端自己降级，别骗出个假 TTY
				req.Reply(false, nil)
			case "env":
				// 环境变量也没实现（只塞了 SSHDSRV_USER），同样回 false
				req.Reply(false, nil)
			case "shell":
				req.Reply(true, nil)
				if !started {
					started = true
					close(start)
				}
			case "exec":
				var p struct{ Cmd string }
				ssh.Unmarshal(req.Payload, &p)
				cmdStr = p.Cmd
				req.Reply(true, nil)
				if !started {
					started = true
					close(start)
				}
			case "window-change":
				req.Reply(false, nil)
			default:
				if req.WantReply {
					req.Reply(false, nil)
				}
			}
		}
	}()

	<-start
	var cmd *exec.Cmd
	if cmdStr != "" {
		cmd = exec.Command(shell, "-c", cmdStr)
	} else {
		cmd = exec.Command(shell, "-i")
	}
	cmd.Env = append(os.Environ(), "SSHDSRV_USER="+username)
	cmd.Stdin = ch
	cmd.Stdout = ch
	cmd.Stderr = ch.Stderr()
	err := cmd.Run()
	code := uint32(0)
	if err != nil {
		if ee, ok := err.(*exec.ExitError); ok {
			code = uint32(ee.ExitCode())
		} else {
			code = 1
		}
	}
	// 回 exit-status，客户端才能拿到真实返回码
	ch.SendRequest("exit-status", false, ssh.Marshal(struct{ Status uint32 }{code}))
}
