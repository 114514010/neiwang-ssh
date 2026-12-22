import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:xterm/xterm.dart';

/// 一台被连机器的连接参数。
/// 密码和私钥目前是明文存在本机 SharedPreferences 里，README 有说明风险。
class HostConfig {
  final String label;
  final String host;
  final int port;
  final String user;
  final String? password;
  final String? privateKeyPem;

  const HostConfig({
    required this.label,
    required this.host,
    this.port = 22,
    required this.user,
    this.password,
    this.privateKeyPem,
  });

  Map<String, Object?> toJson() => {
        'label': label,
        'host': host,
        'port': port,
        'user': user,
        'password': password,
        'privateKeyPem': privateKeyPem,
      };

  factory HostConfig.fromJson(Map<String, Object?> j) => HostConfig(
        label: (j['label'] as String?) ?? '',
        host: (j['host'] as String?) ?? '',
        port: (j['port'] as int?) ?? 22,
        user: (j['user'] as String?) ?? '',
        password: j['password'] as String?,
        privateKeyPem: j['privateKeyPem'] as String?,
      );
}

/// 一条已经建立（或正在建立）的 SSH 会话，pty 尺寸跟着终端控件走。
class SshSession {
  final HostConfig host;
  final Terminal terminal = Terminal(maxLines: 10000);
  SSHClient? _client;
  SSHSession? _session;
  bool _closed = false;

  SshSession(this.host);

  bool get isClosed => _closed;

  /// 连接失败不抛异常，直接把原因写进终端，用户能看到而不是白屏。
  Future<void> connect() async {
    terminal.onOutput = (data) {
      final s = _session;
      if (s != null && !_closed) {
        s.stdin.add(Uint8List.fromList(utf8.encode(data)));
      }
    };
    // onResize 给的是 (列, 行, 像素宽, 像素高)，只把前两个转给 pty。
    terminal.onResize = (cols, rows, _, _) {
      final s = _session;
      if (s != null && !_closed) s.resizeTerminal(cols, rows);
    };

    try {
      final socket = await SSHSocket.connect(
        host.host,
        host.port,
        timeout: const Duration(seconds: 15),
      );
      final keyPem = host.privateKeyPem;
      _client = SSHClient(
        socket,
        username: host.user,
        identities: (keyPem == null || keyPem.trim().isEmpty)
            ? null
            : SSHKeyPair.fromPem(keyPem),
        onPasswordRequest: () => host.password ?? '',
      );
      final session = await _client!.shell(
        pty: SSHPtyConfig(
          width: terminal.viewWidth,
          height: terminal.viewHeight,
        ),
      );
      _session = session;
      session.stdout.listen((d) => terminal.write(utf8.decode(d, allowMalformed: true)));
      session.stderr.listen((d) => terminal.write(utf8.decode(d, allowMalformed: true)));
      session.done.whenComplete(() {
        _closed = true;
        terminal.write('\r\n\x1b[33m[连接已断开]\x1b[0m\r\n');
      });
    } catch (e) {
      _closed = true;
      terminal.write('\r\n\x1b[31m连接失败：$e\x1b[0m\r\n');
    }
  }

  /// 功能键行用：绕过终端控件直接把原始字节写进 pty。
  void sendString(String data) {
    final s = _session;
    if (s != null && !_closed) {
      s.stdin.add(Uint8List.fromList(utf8.encode(data)));
    }
  }

  void resize(int width, int height) {
    final s = _session;
    if (s != null && !_closed) s.resizeTerminal(width, height);
  }

  Future<void> close() async {
    _closed = true;
    _session?.close();
    await _client?.close();
  }
}
