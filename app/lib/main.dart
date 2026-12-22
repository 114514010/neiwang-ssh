import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

import 'ssh_session.dart';

void main() => runApp(const NeiwangApp());

class NeiwangApp extends StatelessWidget {
  const NeiwangApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '内网 ssh',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFF0B0B0B),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF4CAF50),
          surface: Color(0xFF141414),
        ),
      ),
      home: const HostListPage(),
    );
  }
}

const _storeKey = 'neiwang.hosts.v1';

Future<List<HostConfig>> _loadHosts() async {
  final sp = await SharedPreferences.getInstance();
  final raw = sp.getString(_storeKey);
  if (raw == null || raw.isEmpty) return [];
  try {
    final list = jsonDecode(raw) as List<dynamic>;
    return list.map((e) => HostConfig.fromJson(e as Map<String, Object?>)).toList();
  } catch (_) {
    return [];
  }
}

Future<void> _saveHosts(List<HostConfig> hosts) async {
  final sp = await SharedPreferences.getInstance();
  await sp.setString(_storeKey, jsonEncode(hosts.map((h) => h.toJson()).toList()));
}

/// 已保存的主机列表。点一台就连过去，长按编辑或删除。
class HostListPage extends StatefulWidget {
  const HostListPage({super.key});

  @override
  State<HostListPage> createState() => _HostListPageState();
}

class _HostListPageState extends State<HostListPage> {
  List<HostConfig>? _hosts;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final h = await _loadHosts();
    if (mounted) setState(() => _hosts = h);
  }

  Future<void> _edit({HostConfig? existing, int? index}) async {
    final result = await Navigator.of(context).push<HostConfig>(
      MaterialPageRoute(builder: (_) => HostEditPage(existing: existing)),
    );
    if (result == null) return;
    final hosts = List<HostConfig>.from(_hosts ?? const []);
    if (index == null) {
      hosts.add(result);
    } else {
      hosts[index] = result;
    }
    await _saveHosts(hosts);
    await _load();
  }

  Future<void> _remove(int index) async {
    final hosts = List<HostConfig>.from(_hosts ?? const []);
    final removed = hosts.removeAt(index);
    await _saveHosts(hosts);
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已删除 ${removed.label}')),
    );
  }

  void _connect(HostConfig host) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => TerminalTabsPage(initial: host)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hosts = _hosts;
    return Scaffold(
      appBar: AppBar(title: const Text('内网 ssh')),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _edit(),
        tooltip: '新建连接',
        child: const Icon(Icons.add),
      ),
      body: hosts == null
          ? const Center(child: CircularProgressIndicator())
          : hosts.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(32),
                    child: Text('还没有主机。\n点右下角 + 添加一台要连的机器。',
                        textAlign: TextAlign.center),
                  ),
                )
              : ListView.builder(
                  itemCount: hosts.length,
                  itemBuilder: (context, i) {
                    final h = hosts[i];
                    return ListTile(
                      leading: const Icon(Icons.dns_outlined),
                      title: Text(h.label.isEmpty ? h.host : h.label),
                      subtitle: Text('${h.user}@${h.host}:${h.port}'),
                      onTap: () => _connect(h),
                      onLongPress: () => showModalBottomSheet<void>(
                        context: context,
                        builder: (sheet) => SafeArea(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ListTile(
                                leading: const Icon(Icons.edit),
                                title: const Text('编辑'),
                                onTap: () {
                                  Navigator.pop(sheet);
                                  _edit(existing: h, index: i);
                                },
                              ),
                              ListTile(
                                leading: const Icon(Icons.delete_outline),
                                title: const Text('删除'),
                                onTap: () {
                                  Navigator.pop(sheet);
                                  _remove(i);
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}

/// 新增 / 编辑一台主机。私钥和密码二选一，填了私钥就不用密码。
class HostEditPage extends StatefulWidget {
  final HostConfig? existing;
  const HostEditPage({super.key, this.existing});

  @override
  State<HostEditPage> createState() => _HostEditPageState();
}

class _HostEditPageState extends State<HostEditPage> {
  late final _label = TextEditingController(text: widget.existing?.label ?? '');
  late final _host = TextEditingController(text: widget.existing?.host ?? '');
  late final _port =
      TextEditingController(text: (widget.existing?.port ?? 22).toString());
  late final _user = TextEditingController(text: widget.existing?.user ?? '');
  late final _password = TextEditingController(text: widget.existing?.password ?? '');
  late final _key = TextEditingController(text: widget.existing?.privateKeyPem ?? '');

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.existing == null ? '新建连接' : '编辑连接'),
        actions: [
          TextButton(
            onPressed: () {
              final host = HostConfig(
                label: _label.text.trim(),
                host: _host.text.trim(),
                port: int.tryParse(_port.text.trim()) ?? 22,
                user: _user.text.trim(),
                password: _password.text.isEmpty ? null : _password.text,
                privateKeyPem: _key.text.trim().isEmpty ? null : _key.text,
              );
              if (host.host.isEmpty || host.user.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('地址和用户名不能为空')),
                );
                return;
              }
              Navigator.pop(context, host);
            },
            child: const Text('保存'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _label,
            decoration: const InputDecoration(labelText: '名字（随便起）'),
          ),
          TextField(
            controller: _host,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: '地址',
              hintText: '100.x.x.x 或 bore 给的域名',
            ),
          ),
          TextField(
            controller: _port,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '端口'),
          ),
          TextField(
            controller: _user,
            decoration: const InputDecoration(labelText: '用户名'),
          ),
          TextField(
            controller: _password,
            obscureText: true,
            decoration: const InputDecoration(labelText: '密码（用私钥可留空）'),
          ),
          TextField(
            controller: _key,
            maxLines: 6,
            decoration: const InputDecoration(
              labelText: '私钥 PEM（可留空）',
              hintText: '-----BEGIN OPENSSH PRIVATE KEY-----',
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            '密码和私钥以明文保存在本机，手机丢了等于丢钥匙。'
            '正式使用建议只放私钥，并在被控端限定来源地址。',
            style: TextStyle(fontSize: 12, color: Colors.orangeAccent),
          ),
        ],
      ),
    );
  }
}

/// 打开后就是一个会话；点 + 再加一个标签，各自独立连接。
class TerminalTabsPage extends StatefulWidget {
  final HostConfig initial;
  const TerminalTabsPage({super.key, required this.initial});

  @override
  State<TerminalTabsPage> createState() => _TerminalTabsPageState();
}

class _TerminalTabsPageState extends State<TerminalTabsPage> {
  final List<SshSession> _sessions = [];
  int _index = 0;
  double _fontSize = 13;

  @override
  void initState() {
    super.initState();
    _open(widget.initial);
  }

  void _open(HostConfig host) {
    final s = SshSession(host);
    setState(() {
      _sessions.add(s);
      _index = _sessions.length - 1;
    });
    s.connect();
  }

  @override
  void dispose() {
    for (final s in _sessions) {
      s.close();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = _sessions.isEmpty ? null : _sessions[_index];
    return Scaffold(
      appBar: AppBar(
        title: Text(current == null
            ? '终端'
            : current.host.label.isEmpty
                ? '${current.host.user}@${current.host.host}'
                : current.host.label),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: '新标签',
            onPressed: () async {
              final host = await Navigator.of(context).push<HostConfig>(
                MaterialPageRoute(builder: (_) => const HostEditPage()),
              );
              if (host != null) _open(host);
            },
          ),
        ],
        bottom: _sessions.length <= 1
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(38),
                child: SizedBox(
                  height: 38,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    itemCount: _sessions.length,
                    itemBuilder: (context, i) {
                      final active = i == _index;
                      final s = _sessions[i];
                      return InkWell(
                        onTap: () => setState(() => _index = i),
                        onLongPress: () {
                          setState(() {
                            _sessions.removeAt(i);
                            if (_index >= _sessions.length) {
                              _index = _sessions.length - 1;
                            }
                          });
                          s.close();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: active ? Colors.greenAccent : Colors.transparent,
                                width: 2,
                              ),
                            ),
                          ),
                          child: Text(
                            s.host.label.isEmpty ? s.host.host : s.host.label,
                            style: TextStyle(
                              fontSize: 12,
                              color: active ? Colors.white : Colors.white54,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
      ),
      body: current == null
          ? const Center(child: Text('没有会话'))
          : Column(
              children: [
                Expanded(
                  child: IndexedStack(
                    index: _index,
                    children: _sessions
                        .map((s) => TerminalView(
                              s.terminal,
                              autofocus: true,
                              textStyle: TerminalStyle(fontSize: _fontSize),
                              theme: _darkTheme,
                            ))
                        .toList(),
                  ),
                ),
                _KeyBar(
                  onSend: (data) => current.sendString(data),
                  onBigger: () =>
                      setState(() => _fontSize = (_fontSize + 1).clamp(9, 24)),
                  onSmaller: () =>
                      setState(() => _fontSize = (_fontSize - 1).clamp(9, 24)),
                ),
              ],
            ),
    );
  }
}

/// Termux 那套黑底终端配色，只留必要项。
const _darkTheme = TerminalTheme(
  cursor: Color(0xFFFFFFFF),
  selection: Color(0xFF444444),
  foreground: Color(0xFFE0E0E0),
  background: Color(0xFF0B0B0B),
  black: Color(0xFF1C1C1C),
  red: Color(0xFFE06C75),
  green: Color(0xFF98C379),
  yellow: Color(0xFFE5C07B),
  blue: Color(0xFF61AFEF),
  magenta: Color(0xFFC678DD),
  cyan: Color(0xFF56B6C2),
  white: Color(0xFFDCDFE4),
  brightBlack: Color(0xFF5C6370),
  brightRed: Color(0xFFE06C75),
  brightGreen: Color(0xFF98C379),
  brightYellow: Color(0xFFE5C07B),
  brightBlue: Color(0xFF61AFEF),
  brightMagenta: Color(0xFFC678DD),
  brightCyan: Color(0xFF56B6C2),
  brightWhite: Color(0xFFFFFFFF),
  searchHitBackground: Color(0xFF444444),
  searchHitBackgroundCurrent: Color(0xFF666666),
  searchHitForeground: Color(0xFFFFFFFF),
);

/// 底部功能键行：终端里最缺的就是这些控制键。
class _KeyBar extends StatelessWidget {
  final void Function(String) onSend;
  final VoidCallback onBigger;
  final VoidCallback onSmaller;

  const _KeyBar({
    required this.onSend,
    required this.onBigger,
    required this.onSmaller,
  });

  static const _keys = <(String, String)>[
    ('ESC', '\x1b'),
    ('TAB', '\t'),
    ('^C', '\x03'),
    ('^D', '\x04'),
    ('^Z', '\x1a'),
    ('↑', '\x1b[A'),
    ('↓', '\x1b[B'),
    ('←', '\x1b[D'),
    ('→', '\x1b[C'),
    ('HOME', '\x1b[H'),
    ('END', '\x1b[F'),
    ('|', '|'),
    ('~', '~'),
    ('/', '/'),
    ('-', '-'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFF141414),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: SizedBox(
        height: 40,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          itemCount: _keys.length + 2,
          separatorBuilder: (context, index) => const SizedBox(width: 6),
          itemBuilder: (context, i) {
            if (i == _keys.length) return _barButton('A-', onSmaller);
            if (i == _keys.length + 1) return _barButton('A+', onBigger);
            final k = _keys[i];
            return _barButton(k.$1, () {
              onSend(k.$2);
              HapticFeedback.selectionClick();
            });
          },
        ),
      ),
    );
  }

  Widget _barButton(String label, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0xFF242424),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(label, style: const TextStyle(fontSize: 13, color: Colors.white70)),
      ),
    );
  }
}
