import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../common.dart';
import '../consts.dart';
import '../models/platform_model.dart';
import '../models/peer_model.dart';
import 'lite_config.dart';
import 'registry.dart';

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
      // Read native service state, but require click approval for every session.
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
        !RegExp(r'^[A-Za-z0-9_-]{6,64}
    timer?.cancel();
    scanTimer?.cancel();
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
          onSelectionChanged: (value) {
            setState(() => tab = value.first);
            if (tab == 1) {
              bind.mainLoadRecentPeers();
              if (deviceTab == 1) scanLan();
            }
          },
        )),
        Expanded(child: Center(child: SingleChildScrollView(child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Image.asset('assets/icon.png', width: 82, height: 82),
            const SizedBox(height: 20),
            if (tab == 0) ...[
              const Text('我的验证码', style: TextStyle(fontSize: 24)),
              SelectableText(registry.code.isEmpty ? '----' : registry.code,
                style: const TextStyle(fontSize: 70, fontWeight: FontWeight.bold, color: Colors.blue)),
              const Text('将验证码告诉家人；仅接受您认识的人的连接请求。', textAlign: TextAlign.center),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: busy || (!sharing && !online) ? null : () => unawaited(setSharing(!sharing)),
                child: Text(sharing ? '停止接受新连接' : '开启远程协助', style: const TextStyle(fontSize: 21)),
              ),
              const SizedBox(height: 12),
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
              const Text('需要对方确认；请仅传输您有权访问的文件。', textAlign: TextAlign.center),
              devicePanel(),
            ],
          ]),
        )))),
        Align(alignment: Alignment.bottomRight, child: Text('$liteServerIp · $status',
          style: TextStyle(fontSize: 12, color: online ? Colors.green : Colors.grey))),
      ]),
    );
  }
}
).hasMatch(peer.id)) return;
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
          '仅发现已开启协助的桌面设备；连接仍需服务器和对方确认。')),
      if (!(lan && (scanning || !scanned))) AnimatedBuilder(
        animation: model,
        builder: (context, _) {
          final seen = <String>{};
          final peers = model.peers.where((peer) =>
            RegExp(r'^[A-Za-z0-9_-]{6,64}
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
              const Text('将验证码告诉家人；仅接受您认识的人的连接请求。', textAlign: TextAlign.center),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: busy || (!sharing && !online) ? null : () => unawaited(setSharing(!sharing)),
                child: Text(sharing ? '停止接受新连接' : '开启远程协助', style: const TextStyle(fontSize: 21)),
              ),
              const SizedBox(height: 12),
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
              const Text('需要对方确认；请仅传输您有权访问的文件。', textAlign: TextAlign.center),
            ],
          ]),
        )))),
        Align(alignment: Alignment.bottomRight, child: Text('$liteServerIp · $status',
          style: TextStyle(fontSize: 12, color: online ? Colors.green : Colors.grey))),
      ]),
    );
  }
}
).hasMatch(peer.id) &&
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
              const Text('将验证码告诉家人；仅接受您认识的人的连接请求。', textAlign: TextAlign.center),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: busy || (!sharing && !online) ? null : () => unawaited(setSharing(!sharing)),
                child: Text(sharing ? '停止接受新连接' : '开启远程协助', style: const TextStyle(fontSize: 21)),
              ),
              const SizedBox(height: 12),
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
              const Text('需要对方确认；请仅传输您有权访问的文件。', textAlign: TextAlign.center),
            ],
          ]),
        )))),
        Align(alignment: Alignment.bottomRight, child: Text('$liteServerIp · $status',
          style: TextStyle(fontSize: 12, color: online ? Colors.green : Colors.grey))),
      ]),
    );
  }
}
