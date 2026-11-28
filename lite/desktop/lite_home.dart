import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../common.dart';
import '../consts.dart';
import '../models/platform_model.dart';
import '../models/peer_model.dart';
import 'lite_config.dart';
import 'registry.dart';
import 'desktop_autostart.dart';

/// 桌面端使用同一设备码注册服务及原生远控/文件传输窗口。
class DesktopLiteHome extends StatefulWidget {
  const DesktopLiteHome({super.key});

  @override
  State<DesktopLiteHome> createState() => _DesktopLiteHomeState();
}

class _DesktopLiteHomeState extends State<DesktopLiteHome> {
  final registry = LiteRegistry();
  final input = TextEditingController();
  Timer? timer, scanTimer;
  bool scanning = false, scanned = false;
  int deviceTab = 0;
  bool ready = false, online = false, polling = false, busy = false;
  bool connecting = true, sharing = false;
  DateTime? registeredAt;
  int tab = 0;

  @override
  void initState() {
    super.initState();
    bind.mainLoadRecentPeers();
    unawaited(initialize());
  }

  Future<void> initialize() async {
    try {
      // Read native service state; password-only desktop authentication is enforced in Rust.
      sharing = !await mainGetBoolOption(kOptionStopService);
      await registry.init();
      if (!mounted) return;
      ready = true;
      await poll();
      if (mounted) timer = Timer.periodic(const Duration(seconds: 5), (_) {
        unawaited(poll());
        if (tab == 1) bind.mainLoadRecentPeers();
      });
    } catch (_) {
      if (mounted) setState(() => connecting = false);
    }
  }

  Future<void> poll() async {
    if (!mounted || !ready || polling) return;
    polling = true;
    try {
      final health = await registry.request('/health');
      if (health['status'] != 'online' || health['service'] != 'sindredesk-lite') {
        throw StateError('服务器不可用');
      }
      final peer = await bind.mainGetMyId();
      if (!RegExp(r'^[A-Za-z0-9_-]{6,64}$').hasMatch(peer)) {
        throw StateError('设备初始化中');
      }
      final now = DateTime.now();
      if (registeredAt == null || now.difference(registeredAt!) >= const Duration(minutes: 1)) {
        await registry.register(peer);
        registeredAt = now;
      }
      if (peer != registry.registeredPeer) throw StateError('设备身份发生变化');
      final stopped = await mainGetBoolOption(kOptionStopService);
      if (mounted) setState(() {
        online = true;
        connecting = false;
        sharing = !stopped;
      });
    } catch (_) {
      registeredAt = null;
      if (mounted) setState(() { online = false; connecting = false; });
    } finally {
      polling = false;
    }
  }

  void hint(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> setSharing(bool enabled) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      // Desktop start/stop uses the native stop-service option (not Android's media service).
      if (enabled && await bind.mainGetCommon(key: 'permanent-password-set') != 'true') {
        hint('请先设置固定密码');
        return;
      }
      await mainSetBoolOption(kOptionStopService, !enabled);
      final stopped = await mainGetBoolOption(kOptionStopService);
      if (mounted) setState(() => sharing = !stopped);
    } catch (_) {
      hint('无法更改协助状态，请重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> openPeer({required bool files}) async {
    if (!online || busy || !RegExp(r'^\d{4}$').hasMatch(input.text) || input.text == registry.code) return;
    setState(() => busy = true);
    try {
      final peer = await registry.lookup(input.text);
      if (!mounted) return;
      await connect(context, peer, isFileTransfer: files);
    } catch (_) {
      hint('连接失败，请核对设备码');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void scanLan() {
    if (!mounted || scanning) return;
    setState(() { scanning = true; scanned = false; });
    bind.mainDiscover();
    scanTimer?.cancel();
    scanTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      bind.mainLoadLanPeers();
      setState(() { scanning = false; scanned = true; });
    });
  }

  Future<void> openSaved(Peer peer, {required bool files}) async {
    // LAN device names and discovery packets are untrusted; only connect using
    // the server-authenticated ID, never an address or stored password.
    if (!online || busy || peer.id == registry.registeredPeer ||
        !RegExp(r'^[A-Za-z0-9_-]{6,64}$').hasMatch(peer.id)) return;
    setState(() => busy = true);
    try {
      await connect(context, peer.id, isFileTransfer: files);
    } catch (_) {
      hint('连接失败，请确认对方在线');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> removeRecent(Peer peer) async {
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) =>
      AlertDialog(title: const Text('删除连接记录？'),
        content: const Text('将同时删除该设备保存的连接信息。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
        ]));
    if (confirmed != true || !mounted) return;
    try {
      await bind.mainRemovePeer(id: peer.id);
      bind.mainLoadRecentPeers();
    } catch (_) {
      hint('删除失败，请重试');
    }
  }

  Widget devicePanel() {
    final lan = deviceTab == 1;
    final model = lan ? gFFI.lanPeersModel : gFFI.recentPeersModel;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Divider(height: 28),
      Row(children: [
        Expanded(child: SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('最近连接')),
            ButtonSegment(value: 1, label: Text('局域网设备')),
          ],
          selected: {deviceTab},
          onSelectionChanged: (value) {
            setState(() => deviceTab = value.first);
            if (deviceTab == 1) scanLan();
            else bind.mainLoadRecentPeers();
          },
        )),
        IconButton(tooltip: '刷新', icon: const Icon(Icons.refresh),
          onPressed: lan && scanning ? null : () {
            if (lan) scanLan();
            else bind.mainLoadRecentPeers();
          }),
      ]),
      if (lan) Padding(padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(scanning ? '正在查找同一局域网的设备…' :
          '仅发现已开启协助的桌面设备；连接仍需服务器认证和固定密码。')),
      if (!(lan && (scanning || !scanned))) AnimatedBuilder(
        animation: model,
        builder: (context, _) {
          final seen = <String>{};
          final peers = model.peers.where((peer) =>
            RegExp(r'^[A-Za-z0-9_-]{6,64}$').hasMatch(peer.id) &&
            peer.id != registry.registeredPeer && seen.add(peer.id) &&
            (lan || peer.hostname.isNotEmpty || peer.platform.isNotEmpty)).toList();
          if (peers.isEmpty) return Padding(padding: const EdgeInsets.all(16),
            child: Center(child: Text(lan ? '暂未发现设备' : '暂无连接记录')));
          return ListView.builder(
            shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
            itemCount: peers.length,
            itemBuilder: (context, index) {
              final peer = peers[index];
              final title = peer.alias.isNotEmpty ? peer.alias :
                peer.hostname.isNotEmpty ? peer.hostname : peer.id;
              return Card(child: ListTile(
                leading: Icon(lan ? Icons.computer_outlined : Icons.history),
                title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(peer.platform, maxLines: 1),
                onTap: online && !busy ? () => unawaited(openSaved(peer, files: false)) : null,
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(tooltip: '远程控制', icon: const Icon(Icons.desktop_windows_outlined),
                    onPressed: online && !busy ? () => unawaited(openSaved(peer, files: false)) : null),
                  IconButton(tooltip: '文件传输', icon: const Icon(Icons.folder_outlined),
                    onPressed: online && !busy ? () => unawaited(openSaved(peer, files: true)) : null),
                  if (!lan) IconButton(tooltip: '删除记录', icon: const Icon(Icons.close),
                    onPressed: busy ? null : () => unawaited(removeRecent(peer))),
                ]),
              ));
            },
          );
        },
      ),
    ]);
  }

  @override
  void dispose() {
    timer?.cancel();
    registry.close();
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final usable = online && !busy && input.text.length == 4 && input.text != registry.code;
    final status = connecting ? '连接中' : online ? '在线' : '离线';
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(children: [
        Center(child: SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('被控', style: TextStyle(fontSize: 20))),
            ButtonSegment(value: 1, label: Text('控制', style: TextStyle(fontSize: 20))),
          ],
          selected: {tab},
          onSelectionChanged: (value) => setState(() => tab = value.first),
        )),
        Expanded(child: Center(child: SingleChildScrollView(child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Image.asset('assets/icon.png', width: 82, height: 82),
            const SizedBox(height: 20),
            if (tab == 0) ...[
              const Text('我的验证码', style: TextStyle(fontSize: 24)),
              SelectableText(registry.code.isEmpty ? '----' : registry.code,
                style: const TextStyle(fontSize: 70, fontWeight: FontWeight.bold, color: Colors.blue)),
              const Text('将设备码和固定密码仅告诉您信任的家人。', textAlign: TextAlign.center),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: busy || (!sharing && !online) ? null : () => unawaited(setSharing(!sharing)),
                child: Text(sharing ? '停止接受新连接' : '开启远程协助', style: const TextStyle(fontSize: 21)),
              ),
              const SizedBox(height: 12),
              const _FixedPasswordPanel(),
              const _DesktopAutostartSwitch(),
              const _RemoteRestartSwitch(),
              const Text('正在进行的会话可在原生连接窗口中结束。', textAlign: TextAlign.center),
            ] else ...[
              const Text('对方的验证码', style: TextStyle(fontSize: 24)),
              TextField(controller: input, keyboardType: TextInputType.number,
                maxLength: 4, inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 52, letterSpacing: 8),
                decoration: const InputDecoration(counterText: '', hintText: '----'),
                onChanged: (_) => setState(() {})),
              const SizedBox(height: 20),
              Row(children: [
                Expanded(child: FilledButton(onPressed: usable ? () => unawaited(openPeer(files: false)) : null,
                  child: const Text('开始控制', style: TextStyle(fontSize: 20)))),
                const SizedBox(width: 12),
                Expanded(child: OutlinedButton(onPressed: usable ? () => unawaited(openPeer(files: true)) : null,
                  child: const Text('文件传输', style: TextStyle(fontSize: 20)))),
              ]),
              const SizedBox(height: 12),
              const Text('电脑使用固定密码；手机需要对方确认。', textAlign: TextAlign.center),
            ],
          ]),
        )))),
        Align(alignment: Alignment.bottomRight, child: Text('$liteServerIp · $status',
          style: TextStyle(fontSize: 12, color: online ? Colors.green : Colors.grey))),
      ]),
    );
  }
}

Widget _connectionValue(BuildContext context, String label, String value,
    {bool copy = false, Future<void> Function()? edit}) => ListTile(
  contentPadding: EdgeInsets.zero,
  title: Text(label),
  subtitle: Text(value, style: const TextStyle(fontSize: 20)),
  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
    if (copy) IconButton(tooltip: '复制', onPressed: () => Clipboard.setData(ClipboardData(text: value)), icon: const Icon(Icons.copy)),
    if (edit != null) TextButton(onPressed: () => unawaited(edit()), child: const Text('设置/更换')),
  ]),
);

class _RemoteRestartSwitch extends StatefulWidget {
  const _RemoteRestartSwitch();
  @override
  State<_RemoteRestartSwitch> createState() => _RemoteRestartSwitchState();
}

class _RemoteRestartSwitchState extends State<_RemoteRestartSwitch> {
  bool? enabled;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    unawaited(refresh());
  }
  Future<void> refresh() async {
    try {
      final v = await mainGetBoolOption('enable-remote-restart');
      if (mounted) setState(() => enabled = v);
    } catch (_) {}
  }
  Future<void> change(bool value) async {
    setState(() => busy = true);
    try {
      if (value && (await bind.mainGetCommon(key: 'permanent-password-set') != 'true' || !await DesktopAutostart.enabled())) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('请先设置固定密码并开启系统级开机自启')));
        return;
      }
      await mainSetBoolOption('enable-remote-restart', value);
      await refresh();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('无法修改远程重启权限')));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
  @override
  Widget build(BuildContext context) => SwitchListTile(
    contentPadding: EdgeInsets.zero, title: const Text('允许远程重启电脑'),
    subtitle: const Text('通过已认证的远程会话重启系统'),
    value: enabled ?? false, onChanged: busy || enabled == null ? null : change);
}

class _FixedPasswordPanel extends StatefulWidget {
  const _FixedPasswordPanel();
  @override
  State<_FixedPasswordPanel> createState() => _FixedPasswordPanelState();
}

class _FixedPasswordPanelState extends State<_FixedPasswordPanel> {
  bool _busy = false;
  String _state = 'unavailable';
  String _password = '';
  Timer? _retry;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
    _retry = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!_busy) unawaited(_read());
    });
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  String _randomPassword() {
    final random = Random.secure();
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789';
    return List.generate(12, (_) => alphabet[random.nextInt(alphabet.length)]).join();
  }

  Future<void> _read() async {
    if (_busy) return;
    _busy = true;
    try {
      if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword) {
        await gFFI.serverModel.setVerificationMethod(kUsePermanentPassword);
      }
      var state = await bind.mainGetCommon(key: 'sindre-fixed-password');

      if (mounted) setState(() {
        _state = state.startsWith('ready:') ? 'ready' : state;
        _password = _state == 'ready' ? state.substring(6) : '';
      });
    } catch (_) {
      if (mounted) setState(() { _state = 'unavailable'; _password = ''; });
    } finally {
      _busy = false;
    }
  }

  Future<void> _change() async {
    if (_busy) return;
    _busy = true;
    try {
      final password = _randomPassword();
      final confirm = await showDialog<bool>(context: context, builder: (context) =>
        AlertDialog(title: const Text('设置或更换固定密码？'),
          content: const Text('固定密码允许受信任的家人无需您每次点击确认即可连接电脑。请妥善保管密码。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('更换')),
          ]));
      if (confirm != true || !mounted) return;
      final ok = await bind.mainSetPermanentPasswordWithResult(password: password);
      if (!ok) throw StateError('Password update failed');
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('密码更换失败，请检查共享服务状态')));
    } finally {
      _busy = false;
      if (mounted) unawaited(_read());
    }
  }

  @override
  Widget build(BuildContext context) => _connectionValue(context, '固定密码',
    _state == 'ready' ? _password : _state == 'legacy' ? '已设置' : '未设置或准备中…',
    copy: _state == 'ready', edit: _state == 'ready' || _state == 'legacy' || _state == 'missing' ? _change : null);
}

class _DesktopAutostartSwitch extends StatefulWidget {
  const _DesktopAutostartSwitch();

  @override
  State<_DesktopAutostartSwitch> createState() => _DesktopAutostartSwitchState();
}

class _DesktopAutostartSwitchState extends State<_DesktopAutostartSwitch> {
  bool? _enabled;
  bool _busy = false;
  String? _error;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
    _poll = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_busy) unawaited(_read());
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _read() async {
    try {
      final enabled = await DesktopAutostart.enabled();
      if (mounted) setState(() => _enabled = enabled);
    } catch (_) {
      if (mounted) setState(() => _enabled = null);
    }
  }

  Future<void> _change(bool value) async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      if (value) {
        if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword ||
            await bind.mainGetCommon(key: 'permanent-password-set') != 'true') {
          if (mounted) setState(() => _error = '请先设置固定连接密码');
          return;
        }
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-lite') == 'true'
            : Platform.resolvedExecutable == '/usr/lib/sindredesklite/sindredesklite';
        if (!installed) {
          if (Platform.isWindows) {
            if (mounted) setState(() => _error = '请先安装正式 Windows 安装包');
          } else if (mounted) {
            setState(() => _error = '请先按 README 安装 Linux 系统服务，再从已安装目录启动在一起');
          }
          return;
        }
      }
      if (!value) {
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-lite') == 'true'
            : Platform.resolvedExecutable == '/usr/lib/sindredesklite/sindredesklite';
        if (!installed) {
          if (mounted) setState(() => _error = '请从正式安装目录打开在一起 后操作');
          return;
        }
      }
      await DesktopAutostart.requestChange(value);
      // 原生安装器可能关闭并重启当前界面；不将发出请求视为安装成功。
      for (var i = 0; i < 15 && mounted; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        await _read();
        if (_enabled == value) return;
      }
      if (mounted) setState(() => _error = '尚未确认系统服务状态，请检查管理员授权');
    } catch (_) {
      if (mounted) setState(() => _error = '系统服务操作失败，请检查安装及权限');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('系统级开机自启'),
        subtitle: const Text('需要管理员授权；系统服务在登录前启动'),
        value: _enabled ?? false,
        onChanged: _busy || _enabled == null ? null : _change,
      ),
      if (_error != null)
        Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
    ],
  );
}
