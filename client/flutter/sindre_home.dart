import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'desktop_autostart.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../common.dart';
import '../models/platform_model.dart';
import '../models/peer_model.dart';
import '../models/server_model.dart' show kUsePermanentPassword;
import '../mobile/pages/server_page.dart' as mobile;

bool validPublicKey(String value) {
  try {
    return base64Decode(value.trim()).length == 32;
  } catch (_) {
    return false;
  }
}

bool _isPrivateIPv4(String value) {
  final ip = InternetAddress.tryParse(value);
  if (ip == null || ip.type != InternetAddressType.IPv4) return false;
  final parts = value.split('.').map(int.tryParse).toList();
  if (parts.length != 4 || parts.any((part) => part == null)) return false;
  final a = parts[0]!;
  final b = parts[1]!;
  return a == 10 ||
      (a == 192 && b == 168) ||
      (a == 172 && b >= 16 && b <= 31);
}

const int _lanDirectPort = 32118;

bool _isPrivateLanAddress(String value) {
  final parts = value.trim().split(':');
  if (parts.length > 2) return false;
  final port = parts.length == 2 ? int.tryParse(parts[1]) : _lanDirectPort;
  return port == _lanDirectPort && _isPrivateIPv4(parts.first);
}

String _stripIPv6Brackets(String value) {
  final host = value.trim();
  if (host.startsWith('[') && host.endsWith(']')) return host.substring(1, host.length - 1);
  return host;
}

String _stripServerPort(String value) {
  final host = value.trim();
  if (host.startsWith('[')) {
    final end = host.indexOf(']');
    if (end > 0) return host.substring(1, end);
  }
  final parsed = InternetAddress.tryParse(host);
  if (parsed?.type == InternetAddressType.IPv6) return host;
  final colon = host.lastIndexOf(':');
  if (colon > 0 && int.tryParse(host.substring(colon + 1)) != null) {
    return host.substring(0, colon);
  }
  return host;
}

String _savedServerHost() {
  final saved = bind.mainGetOptionSync(key: 'sindre-server-address').trim();
  if (saved.isNotEmpty) return saved;
  return _stripServerPort(bind.mainGetOptionSync(key: 'custom-rendezvous-server'));
}

bool validServer(String value) {
  final host = _stripIPv6Brackets(value);
  if (host.isEmpty || host.length > 253 || host.contains('/') ||
      host.contains('@') || host.contains('://') || host.contains(' ')) return false;
  final ip = InternetAddress.tryParse(host);
  if (ip != null) {
    return !RegExp(r'(^|\\.)rustdesk\\.com

Widget _connectionValue(BuildContext context, String title, String value,
    {VoidCallback? edit, bool copy = true}) {
  final theme = Theme.of(context);
  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(title, style: theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant)),
    const SizedBox(height: 4),
    Row(children: [
      Expanded(child: SelectableText(value, style: theme.textTheme.headlineMedium
          ?.copyWith(fontWeight: FontWeight.w500))),
      if (edit != null)
        IconButton(tooltip: '修改密码', onPressed: edit,
          icon: const Icon(Icons.edit_outlined, size: 20)),
      if (copy)
        IconButton(tooltip: '复制', onPressed: value.isEmpty ? null :
          () => Clipboard.setData(ClipboardData(text: value)),
          icon: const Icon(Icons.copy_outlined, size: 20)),
    ]),
  ]);
}

Widget _surfaceCard(BuildContext context, Widget child,
    {EdgeInsetsGeometry padding = const EdgeInsets.all(20)}) => Container(
  padding: padding,
  decoration: BoxDecoration(
    color: Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF21242A) : Colors.white,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
  ),
  child: child,
);

String _lanIp(String value) => value.trim().split(':').first;

class SindreHome extends StatefulWidget {
  const SindreHome({super.key});

  @override
  State<SindreHome> createState() => _SindreHomeState();
}

class _SindreHomeState extends State<SindreHome> {
  final _id = TextEditingController();
  final _password = TextEditingController();
  Timer? _timer;
  Timer? _lanScanTimer;
  Timer? _recentTimer;
  bool _busy = false;
  bool _showPassword = false;
  String _lanStatus = 'unavailable';
  bool _checkingLan = false;
  Timer? _lanStatusTimer;
  String _message = '';

  bool _showHost = true;
  bool get dual => !bind.isIncomingOnly() && !bind.isOutgoingOnly();
  bool get canHost => !bind.isOutgoingOnly();
  bool get canControl => !bind.isIncomingOnly();
  bool get host => bind.isIncomingOnly() || (dual && _showHost);
  bool get configured =>
      validServer(bind.mainGetOptionSync(key: 'custom-rendezvous-server')) &&
      validPublicKey(bind.mainGetOptionSync(key: 'key'));

  @override
  void initState() {
    super.initState();
    if (canHost) {
      // 保留原生连接管理窗口，确保桌面被控者可断开会话。
      gFFI.serverModel.hideCm = false;
      unawaited(gFFI.serverModel.setApproveMode('password'));
      unawaited(gFFI.serverModel.setVerificationMethod(kUsePermanentPassword));
      unawaited(_readLanStatus());
      _lanStatusTimer = Timer.periodic(const Duration(seconds: 3), (_) => _readLanStatus());
    }
    if (canControl) {
      _scanLan();
      bind.mainLoadRecentPeers();
      _recentTimer = Timer.periodic(const Duration(seconds: 4), (_) => bind.mainLoadRecentPeers());
      _lanScanTimer = Timer.periodic(const Duration(seconds: 15), (_) => _scanLan());
    }
    if (canHost && isDesktop) {
      gFFI.serverModel.fetchID();
      _timer = Timer.periodic(const Duration(seconds: 2), (_) {
        gFFI.serverModel.fetchID();
      });
    }
  }


  @override
  void dispose() {
    _timer?.cancel();
    _id.dispose();
    _password.dispose();
    _lanScanTimer?.cancel();
    _recentTimer?.cancel();
    _lanStatusTimer?.cancel();
    super.dispose();
  }

  Future<void> _readLanStatus() async {
    if (!mounted || _checkingLan || !canHost) return;
    _checkingLan = true;
    try {
      final status = await bind.mainGetCommon(key: 'sindre-lan-status');
      if (mounted && _lanStatus != status) setState(() => _lanStatus = status);
    } catch (_) {
      if (mounted && _lanStatus != 'unavailable') setState(() => _lanStatus = 'unavailable');
    } finally {
      _checkingLan = false;
    }
  }

  Future<void> _settings() async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ServerSettings(host: host),
    );
    if (mounted) {
      setState(() { if (saved == true) _message = ''; });
    }
  }

  void _onIdChanged(String value) => setState(() => _message = '');

  void _scanLan() {
    if (!mounted || !canControl) return;
    bind.mainDiscover();
  }

  void _selectLanPeer(Peer peer) {
    if (_busy || !_isPrivateIPv4(peer.ip)) return;
    unawaited(_connect(target: peer.ip));
  }

  Future<void> _connect({String? target, bool files = false, bool ssh = false}) async {
    if (_busy || !canControl) return;
    final id = (target ?? _id.text).replaceAll(' ', '').trim();
    // 点击设备时读取对应设备的原生凭据，不误用其他设备密码。
    final password = target == null ? _password.text : '';
    if (target != null) {
      _id.text = id;
      _password.clear();
    }
    final direct = _isPrivateLanAddress(id);
    if (!direct && !RegExp(r'^[0-9]+$').hasMatch(id)) {
      setState(() => _message = '请输入连接码或局域网 IP 地址');
      return;
    }
    if (!direct && !configured) {
      setState(() => _message = '使用连接码前请在右上角配置服务器');
      return;
    }
    // 留空时由原生会话读取已保存凭据，首次连接则弹出密码输入框。
    setState(() { _busy = true; _message = ''; });
    try {
      _password.clear();
      await connect(context, direct ? _lanIp(id) : id,
        isFileTransfer: files, isTcpTunneling: ssh, forceRelay: false,
        password: password.isEmpty ? null : password);
    } catch (_) {
      if (mounted) setState(() => _message = '连接失败，请检查对方设备及连接信息');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeRecentPeer(Peer peer) async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('删除连接记录？'),
        content: const Text('将同时删除该设备已保存的密码。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ]));
    if (confirmed != true || !mounted) return;
    try {
      await bind.mainRemovePeer(id: peer.id);
      if (mounted) bind.mainLoadRecentPeers();
    } catch (_) {
      if (mounted) setState(() => _message = '删除连接记录失败');
    }
  }

  Widget _recentPanel() => AnimatedBuilder(
    animation: gFFI.recentPeersModel,
    builder: (_, __) {
      final peers = gFFI.recentPeersModel.peers.where((peer) =>
        (peer.hostname.isNotEmpty || peer.platform.isNotEmpty) &&
        (_isPrivateLanAddress(peer.id) || RegExp(r'^[0-9]+$').hasMatch(peer.id))).toList();
      if (peers.isEmpty) return const Center(child: Text('暂无连接记录'));
      return ListView.separated(
        padding: const EdgeInsets.only(bottom: 4),
        itemCount: peers.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (context, index) {
          final peer = peers[index];
          return _surfaceCard(context, ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.history),
            title: Text(peer.hostname.isEmpty ? peer.id : peer.hostname,
              maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(peer.id),
            trailing: IconButton(tooltip: '删除记录及密码',
              onPressed: _busy ? null : () => _removeRecentPeer(peer),
              icon: const Icon(Icons.close, size: 18)),
            onTap: _busy ? null : () => _connect(target: peer.id),
          ), padding: const EdgeInsets.symmetric(horizontal: 12));
        },
      );
    },
  );

  Widget _lanDiscoveryPanel() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(children: [
        const Spacer(),
        TextButton.icon(onPressed: _scanLan,
          icon: const Icon(Icons.refresh, size: 18), label: const Text('刷新设备')),
      ]),
      Expanded(child: AnimatedBuilder(
        animation: gFFI.lanPeersModel,
        builder: (context, _) {
          // 同一 IP 只显示一次，不限制发现设备数量。
          final seen = <String>{};
          final peers = gFFI.lanPeersModel.peers.where((peer) =>
              _isPrivateIPv4(peer.ip) && seen.add(peer.ip)).toList();
          if (peers.isEmpty) return const Center(child: Text('暂未发现设备'));
          return ListView.separated(
            padding: const EdgeInsets.only(bottom: 4),
            itemCount: peers.length,
            separatorBuilder: (_, __) => const SizedBox(height: 6),
            itemBuilder: (context, index) {
              final peer = peers[index];
              return _surfaceCard(context, ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.computer_outlined),
                title: Text(peer.hostname.isEmpty ? peer.id : peer.hostname,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(peer.ip),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : () => _selectLanPeer(peer),
              ), padding: const EdgeInsets.symmetric(horizontal: 12));
            },
          );
        },
      )),
    ],
  );

  Widget _hostDesktop() {
    final model = gFFI.serverModel;
    return AnimatedBuilder(
      animation: model,
      builder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _connectionValue(context, '本机连接码', model.serverId.text),
          const Divider(height: 24),
          const _FixedPasswordPanel(),
        ],
      ),
    );
  }

  Widget _connectionForm() {
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(8));
    return _surfaceCard(context, Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('连接码或 IP 地址', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        TextField(controller: _id, enabled: !_busy,
          keyboardType: TextInputType.text, textInputAction: TextInputAction.next,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.: ]'))],
          onChanged: _onIdChanged,
          decoration: InputDecoration(hintText: '输入连接码或 IP 地址',
            isDense: true, border: border)),
        const SizedBox(height: 16),
        Text('连接密码', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        TextField(controller: _password, enabled: !_busy,
          obscureText: !_showPassword, autocorrect: false, enableSuggestions: false,
          textInputAction: TextInputAction.done, onSubmitted: (_) => _connect(),
          decoration: InputDecoration(hintText: '输入密码（已保存可留空）', isDense: true, border: border,
            suffixIcon: IconButton(tooltip: _showPassword ? '隐藏密码' : '显示密码',
              onPressed: () => setState(() => _showPassword = !_showPassword),
              icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20)))),
        const SizedBox(height: 18),
        Row(children: [Expanded(child: FilledButton(style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF1769D2), foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(44),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
          onPressed: _busy ? null : _connect,
          child: Text(_busy ? '连接中…' : '连接设备'))),
        PopupMenuButton<String>(
          enabled: !_busy,
          tooltip: '其他连接方式',
          icon: const Icon(Icons.more_horiz),
          onSelected: (value) => unawaited(_connect(
            files: value == 'files', ssh: value == 'ssh')),
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'files', child: Text('文件传输')),
            if (isDesktop) const PopupMenuItem(value: 'ssh', child: Text('SSH 隧道')),
          ],
        )]),
      ]), padding: const EdgeInsets.all(16));
  }

  // TAB 导航固定，各页只有内容区域可滚动。
  Widget _client() => DefaultTabController(
    length: 3,
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const TabBar(
        labelPadding: EdgeInsets.zero,
        tabs: [
          Tab(text: '连接'),
          Tab(text: '最近连接'),
          Tab(text: '局域网设备'),
        ],
      ),
      const SizedBox(height: 10),
      if (_message.isNotEmpty)
        Padding(padding: const EdgeInsets.only(bottom: 8),
          child: Text(_message, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Theme.of(context).colorScheme.error))),
      Expanded(child: TabBarView(children: [
        SingleChildScrollView(child: _connectionForm()),
        _recentPanel(),
        _lanDiscoveryPanel(),
      ])),
    ]),
  );

  Widget _header(ThemeData theme) => Row(children: [
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(host ? '客户端（被控端）' : '控制端',
        style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
      const SizedBox(height: 2),
      Text(host ? '允许其他设备连接本机' : '连接其他设备',
        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
    ])),
    if (dual) IconButton(
      tooltip: host ? '切换到控制端' : '切换到被控端',
      icon: const Icon(Icons.swap_horiz),
      onPressed: _busy ? null : () => setState(() {
        _showHost = !_showHost;
        _message = '';
      })),
    IconButton(tooltip: '设置', onPressed: _settings, icon: const Icon(Icons.settings_outlined)),
  ]);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final background = theme.brightness == Brightness.dark
        ? const Color(0xFF17191D) : const Color(0xFFF4F6F9);
    return Scaffold(
      backgroundColor: background,
      bottomNavigationBar: host ? SafeArea(child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
        child: Row(children: [
          Expanded(child: AnimatedBuilder(animation: gFFI.serverModel, builder: (_, __) {
            final model = gFFI.serverModel;
            final connected = model.clients.any((client) => !client.disconnected);
            final stopped = isAndroid && !model.isStart;
            final bindError = _lanStatus == 'bind-error';
            final ready = _lanStatus == 'ready';
            final status = stopped ? '未启动共享' : connected ? '连接中'
                : bindError ? '局域网端口不可用' : ready ? '等待连接' : '局域网未就绪';
            return Row(children: [
              Icon(Icons.circle, size: 8, color: bindError ? colors.error : ready && !stopped ? Colors.green : colors.outline),
              const SizedBox(width: 6),
              Flexible(child: Text(status, style: theme.textTheme.bodySmall)),
            ]);
          })),
          const _LanConnectionInfo(),
        ]),
      )) : null,
      body: SafeArea(child: host
        ? SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _header(theme),
                const SizedBox(height: 16),
                _surfaceCard(context, _hostDesktop()),
                if (isAndroid) const _AndroidHostPanel(),
              ]),
            )),
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            child: Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _header(theme),
                const SizedBox(height: 4),
                Expanded(child: _client()),
              ]),
            )),
          )),
    );
  }
}

class _LanConnectionInfo extends StatefulWidget {
  const _LanConnectionInfo();

  @override
  State<_LanConnectionInfo> createState() => _LanConnectionInfoState();
}

class _LanConnectionInfoState extends State<_LanConnectionInfo> {
  Timer? _timer;
  List<String> _addresses = [];

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // 优先采用系统默认路由对应的物理网络，不按 IP 网段猜测。
  bool _virtual(String name) => RegExp(
      r'vethernet|hyper-v|wsl|docker|vbox|vmware|virtual|tailscale|zerotier|wireguard|(^|\W)(tun|tap|utun|virbr|veth|br-)',
      caseSensitive: false).hasMatch(name);

  Future<String?> _defaultAddress(List<NetworkInterface> interfaces) async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('powershell.exe', [
          '-NoProfile', '-NonInteractive', '-Command',
          r'''$physical = @(Get-NetAdapter -Physical | Where-Object Status -eq Up | Select-Object -ExpandProperty ifIndex); Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $physical -contains $_.InterfaceIndex } | Sort-Object { $_.NetIPv4Interface.InterfaceMetric } | ForEach-Object { $_.IPv4Address.IPAddress }''',
        ]).timeout(const Duration(seconds: 5));
        if (result.exitCode == 0) {
          for (final ip in result.stdout.toString().split(RegExp(r'\s+'))) {
            if (_isPrivateIPv4(ip)) return ip;
          }
        }
      } else if (Platform.isLinux) {
        final result = await Process.run('ip', ['-4', 'route', 'show', 'default'])
          .timeout(const Duration(seconds: 3));
        if (result.exitCode == 0) {
          for (final line in result.stdout.toString().split('\n')) {
            final name = RegExp(r'\bdev\s+(\S+)').firstMatch(line)?.group(1);
            if (name == null || _virtual(name)) continue;
            for (final interface in interfaces.where((item) => item.name == name)) {
              for (final address in interface.addresses) {
                if (_isPrivateIPv4(address.address)) return address.address;
              }
            }
          }
        }
      }
    } catch (_) {
      // 缺少系统命令或权限时回退到接口名称排序。
    }
    return null;
  }

  bool _refreshing = false;
  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final interfaces = (await NetworkInterface.list(type: InternetAddressType.IPv4,
          includeLoopback: false)).toList();
      int priority(NetworkInterface item) {
        if (_virtual(item.name)) return 2;
        if (RegExp(r'eth|en[opsx]|wlan|wi-fi|wifi|ethernet', caseSensitive: false)
            .hasMatch(item.name)) return 0;
        return 1;
      }
      interfaces.sort((a, b) => priority(a).compareTo(priority(b)));
      final addresses = interfaces.expand((item) => item.addresses)
          .map((address) => address.address).where(_isPrivateIPv4).toSet().toList();
      final preferred = await _defaultAddress(interfaces);
      if (preferred != null && addresses.contains(preferred)) {
        addresses.remove(preferred);
        addresses.insert(0, preferred);
      }
      if (mounted && addresses.join(',') != _addresses.join(',')) {
        setState(() => _addresses = addresses);
      }
    } catch (_) {
      // Network enumeration may be temporarily unavailable.
    } finally {
      _refreshing = false;
    }
  }

  Widget _copyable(String label, String value) => Row(children: [
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: Theme.of(context).textTheme.labelMedium),
      SelectableText(value),
    ])),
    IconButton(tooltip: '复制', onPressed: value.isEmpty ? null :
      () => Clipboard.setData(ClipboardData(text: value)), icon: const Icon(Icons.copy_outlined, size: 18)),
  ]);

  Future<void> _details() async {
    await showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: const Text('本机网络信息'), scrollable: true,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final address in _addresses) _copyable('局域网 IP', address),
        if (_addresses.isEmpty) const Text('未检测到局域网地址'),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
    ));
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: _details,
    borderRadius: BorderRadius.circular(4),
    child: Padding(padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
      child: Text(_addresses.isEmpty ? '无局域网' : _addresses.first,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant))),
  );
}

class _AndroidHostPanel extends StatefulWidget {
  const _AndroidHostPanel();

  @override
  State<_AndroidHostPanel> createState() => _AndroidHostPanelState();
}

class _AndroidHostPanelState extends State<_AndroidHostPanel> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    gFFI.serverModel.checkAndroidPermission();
    mobile.checkService();
    gFFI.serverModel.fetchID();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      gFFI.serverModel.fetchID();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider.value(
    value: gFFI.serverModel,
    child: AnimatedBuilder(animation: gFFI.serverModel, builder: (_, __) {
      final model = gFFI.serverModel;
      return Column(children: [
        if (!model.isStart) mobile.ServiceNotRunningNotification(),
        for (final client in model.clients.where((c) => !c.disconnected))
          ListTile(title: Text('会话 ${client.peerId}'),
            trailing: TextButton(onPressed: () => bind.cmCloseConnection(connId: client.id),
              child: const Text('断开连接'))),
        if (model.isStart)
          OutlinedButton(onPressed: () => model.stopService(), child: const Text('停止共享')),
        ExpansionTile(title: const Text('系统权限'), children: const [mobile.PermissionChecker()]),
      ]);
    }),
  );
}

class _ServerSettings extends StatefulWidget {
  const _ServerSettings({required this.host});
  final bool host;

  @override
  State<_ServerSettings> createState() => _ServerSettingsState();
}

class _ServerSettingsState extends State<_ServerSettings> {
  final _server = TextEditingController(text: _savedServerHost());
  bool _busy = false;
  String? _error;
  bool _lanCompat = bind.mainGetOptionSync(key: 'sindre-lan-compat') == 'Y';

  Future<void> _setLanCompat(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await bind.mainSetOption(key: 'sindre-lan-compat', value: enabled ? 'Y' : '');
      final saved = bind.mainGetOptionSync(key: 'sindre-lan-compat') == 'Y';
      if (mounted) setState(() {
        _lanCompat = saved;
        _error = saved == enabled ? null : '局域网兼容模式保存失败';
      });
    } catch (_) {
      if (mounted) setState(() => _error = '局域网兼容模式保存失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _server.dispose();
    super.dispose();
  }

  Future<void> _clearLanTrust() async {
    if (_busy || widget.host) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('清除局域网信任记录？'),
        content: const Text('仅在确认被控设备更换时使用。下次连接将重新建立信任，请仅在可信网络操作。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('清除')),
        ]));
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final ok = await bind.mainGetCommon(key: 'sindre-clear-lan-trust');
      if (mounted) setState(() => _error = ok == 'true' ? '已清除局域网信任记录' : '清除失败');
    } catch (_) {
      if (mounted) setState(() => _error = '清除失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmFirstTrust(_ServerBootstrapInfo info) async {
    final shortFingerprint = info.fingerprint.length > 27
        ? '${info.fingerprint.substring(0, 27)}…'
        : info.fingerprint;
    return await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('首次连接此服务器'),
        content: Text('将保存此服务器的身份信息。指纹：$shortFingerprint\\n\\n请确认输入的 IP 或域名属于你信任的服务器。后续公钥发生变化时，SindreDesk 会阻止自动连接。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('信任并保存')),
        ],
      ),
    ) == true;
  }

  Future<void> _save() async {
    if (_busy) return;
    final server = _server.text.trim();
    if (server.isNotEmpty && !validServer(server)) {
      setState(() => _error = '请输入有效的服务器 IPv4、IPv6 或域名');
      return;
    }
    setState(() { _busy = true; _error = null; });
    final oldServer = bind.mainGetOptionSync(key: 'custom-rendezvous-server');
    final oldKey = bind.mainGetOptionSync(key: 'key');
    final oldRelay = bind.mainGetOptionSync(key: 'relay-server');
    final oldApi = bind.mainGetOptionSync(key: 'api-server');
    final oldAddress = bind.mainGetOptionSync(key: 'sindre-server-address');
    final oldFingerprint = bind.mainGetOptionSync(key: 'sindre-server-fingerprint');
    var configTouched = false;

    Future<void> restore() async {
      await bind.mainSetOption(key: 'key', value: '');
      await bind.mainSetOption(key: 'custom-rendezvous-server', value: oldServer);
      await bind.mainSetOption(key: 'relay-server', value: oldRelay);
      await bind.mainSetOption(key: 'api-server', value: oldApi);
      await bind.mainSetOption(key: 'key', value: oldKey);
      await bind.mainSetOption(key: 'sindre-server-address', value: oldAddress);
      await bind.mainSetOption(key: 'sindre-server-fingerprint', value: oldFingerprint);
      if (bind.mainGetOptionSync(key: 'custom-rendezvous-server') != oldServer ||
          bind.mainGetOptionSync(key: 'key') != oldKey ||
          bind.mainGetOptionSync(key: 'relay-server') != oldRelay ||
          bind.mainGetOptionSync(key: 'api-server') != oldApi ||
          bind.mainGetOptionSync(key: 'sindre-server-address') != oldAddress ||
          bind.mainGetOptionSync(key: 'sindre-server-fingerprint') != oldFingerprint) {
        throw StateError('恢复配置未生效');
      }
    }

    try {
      if (server.isEmpty) {
        configTouched = true;
        await bind.mainSetOption(key: 'key', value: '');
        await bind.mainSetOption(key: 'custom-rendezvous-server', value: '');
        await bind.mainSetOption(key: 'relay-server', value: '');
        await bind.mainSetOption(key: 'api-server', value: '');
        await bind.mainSetOption(key: 'sindre-server-address', value: '');
        await bind.mainSetOption(key: 'sindre-server-fingerprint', value: '');
        if (bind.mainGetOptionSync(key: 'custom-rendezvous-server').isNotEmpty ||
            bind.mainGetOptionSync(key: 'key').isNotEmpty ||
            bind.mainGetOptionSync(key: 'relay-server').isNotEmpty) {
          throw StateError('清除配置未完整生效');
        }
        if (mounted) Navigator.of(context).pop(true);
        return;
      }

      final bootstrap = await _fetchServerBootstrap(server);
      final oldHost = _stripServerPort(oldAddress.isNotEmpty ? oldAddress : oldServer);
      final sameServer = oldHost.toLowerCase() == server.toLowerCase();
      if (sameServer && oldKey.isNotEmpty && oldKey != bootstrap.publicKey) {
        if (mounted) setState(() => _error =
            '服务器身份发生变化，已阻止自动替换。若确认服务器已重装，请先清空服务器地址，再重新添加。');
        return;
      }
      if (!sameServer || oldKey.isEmpty) {
        if (!mounted) return;
        final trusted = await _confirmFirstTrust(bootstrap);
        if (!trusted) {
          if (mounted) setState(() => _error = '未保存服务器配置');
          return;
        }
      }

      final host = _stripIPv6Brackets(server);
      final endpointHost = host.contains(':') ? '[$host]' : host;
      final idServer = '$endpointHost:${bootstrap.idServerPort}';
      final relayServer = '$endpointHost:${bootstrap.relayServerPort}';
      configTouched = true;
      await bind.mainSetOption(key: 'key', value: '');
      final ok = await setServerConfig(null, null, ServerConfig(
        idServer: idServer,
        relayServer: relayServer,
        key: bootstrap.publicKey,
      ));
      if (!ok ||
          bind.mainGetOptionSync(key: 'custom-rendezvous-server') != idServer ||
          bind.mainGetOptionSync(key: 'relay-server') != relayServer ||
          bind.mainGetOptionSync(key: 'key') != bootstrap.publicKey) {
        throw StateError('服务器配置未完整保存');
      }
      await bind.mainSetOption(key: 'sindre-server-address', value: server);
      await bind.mainSetOption(key: 'sindre-server-fingerprint', value: bootstrap.fingerprint);
      if (bind.mainGetOptionSync(key: 'sindre-server-address') != server ||
          bind.mainGetOptionSync(key: 'sindre-server-fingerprint') != bootstrap.fingerprint) {
        throw StateError('服务器地址保存失败');
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (configTouched) {
        try {
          await restore();
          if (mounted) setState(() =>
              _error = '服务器配置失败，已恢复原配置。请检查地址、网络及服务器 TCP 21120。');
        } catch (_) {
          if (mounted) setState(() => _error = '配置失败且恢复失败，请重新检查服务器设置');
        }
      } else if (mounted) {
        setState(() => _error = '无法读取服务器信息，请检查 IP / 域名、网络及 TCP 21120');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('设置'),
    scrollable: true,
    content: SizedBox(width: 380, child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('填写服务器 IP 或域名，其他连接配置自动完成'),
        TextField(
          controller: _server,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: '服务器 IP / 域名'),
        ),
        const SizedBox(height: 6),
        const Align(
          alignment: Alignment.centerLeft,
          child: Text('首次连接会保存服务器身份；后续身份变化时将阻止连接。',
            style: TextStyle(fontSize: 12)),
        ),
        if (_error != null) Padding(
          padding: const EdgeInsets.only(top: 12), child: Text(_error!)),
        const Divider(height: 24),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('局域网兼容模式'),
          subtitle: const Text('测试用：加密握手失败后允许非加密直连，两端均需开启'),
          value: _lanCompat,
          onChanged: _busy ? null : _setLanCompat,
        ),
        if (!widget.host) ...[
          const Divider(height: 24),
          TextButton(onPressed: _busy ? null : _clearLanTrust,
            child: const Text('清除局域网信任记录')),
        ],
        if (widget.host && DesktopAutostart.supported) ...[
          const Divider(height: 24),
          const _DesktopAutostartSwitch(),
        ],
      ],
    )),
    actions: [
      Row(children: [
        Expanded(child: Text('基于SindreDesk研发--开源且免费',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            fontSize: 10,
            fontWeight: FontWeight.normal,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ))),
        const SizedBox(width: 8),
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消')),
        const SizedBox(width: 8),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('保存')),
      ]),
    ],
  );
}


/// 永久密码验证仍由原生服务完成；只读取本机加密缓存。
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
    return List.generate(6, (_) => alphabet[random.nextInt(alphabet.length)]).join();
  }

  Future<void> _read() async {
    if (_busy || bind.isOutgoingOnly()) return;
    _busy = true;
    try {
      if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword) {
        await gFFI.serverModel.setVerificationMethod(kUsePermanentPassword);
      }
      var state = await bind.mainGetCommon(key: 'sindre-fixed-password');
      if (state == 'missing') {
        final ok = await bind.mainSetPermanentPasswordWithResult(password: _randomPassword());
        state = ok ? await bind.mainGetCommon(key: 'sindre-fixed-password') : 'unavailable';
      }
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
    if (_busy || bind.isOutgoingOnly()) return;
    _busy = true;
    try {
      final password = _randomPassword();
      final confirm = await showDialog<bool>(context: context, builder: (context) =>
        AlertDialog(title: const Text('更换固定密码？'),
          content: const Text('确认后旧密码失效，新密码将显示在首页。'),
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
    _state == 'ready' ? _password : _state == 'legacy' ? '已设置' : '准备中…',
    copy: _state == 'ready', edit: _state == 'ready' || _state == 'legacy' ? _change : null);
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
    if (_busy || bind.isOutgoingOnly()) return;
    setState(() { _busy = true; _error = null; });
    try {
      if (value) {
        if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword ||
            await bind.mainGetCommon(key: 'permanent-password-set') != 'true') {
          if (mounted) setState(() => _error = '请先设置固定连接密码');
          return;
        }
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-host') == 'true'
            : const ['/usr/lib/sindredesk-host/sindredesk-host', '/usr/lib/sindredesk-dual/sindredesk-dual'].contains(Platform.resolvedExecutable);
        if (!installed) {
          if (Platform.isWindows) {
            await bind.mainSetOption(key: 'stop-service', value: '');
            bind.mainGotoInstall();
          } else if (mounted) {
            setState(() => _error = '请先按 README 安装 Linux 系统服务，再从已安装目录启动 Host');
          }
          return;
        }
      }
      if (!value) {
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-host') == 'true'
            : const ['/usr/lib/sindredesk-host/sindredesk-host', '/usr/lib/sindredesk-dual/sindredesk-dual'].contains(Platform.resolvedExecutable);
        if (!installed) {
          if (mounted) setState(() => _error = '请从正式安装目录打开 Host 后操作');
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
, caseSensitive: false).hasMatch(host);
  }
  if (host.contains(':')) return false;
  final parts = host.split('.');
  if (!parts.every((p) => p.isNotEmpty && p.length <= 63 &&
      RegExp(r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?

Widget _connectionValue(BuildContext context, String title, String value,
    {VoidCallback? edit, bool copy = true}) {
  final theme = Theme.of(context);
  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(title, style: theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant)),
    const SizedBox(height: 4),
    Row(children: [
      Expanded(child: SelectableText(value, style: theme.textTheme.headlineMedium
          ?.copyWith(fontWeight: FontWeight.w500))),
      if (edit != null)
        IconButton(tooltip: '修改密码', onPressed: edit,
          icon: const Icon(Icons.edit_outlined, size: 20)),
      if (copy)
        IconButton(tooltip: '复制', onPressed: value.isEmpty ? null :
          () => Clipboard.setData(ClipboardData(text: value)),
          icon: const Icon(Icons.copy_outlined, size: 20)),
    ]),
  ]);
}

Widget _surfaceCard(BuildContext context, Widget child,
    {EdgeInsetsGeometry padding = const EdgeInsets.all(20)}) => Container(
  padding: padding,
  decoration: BoxDecoration(
    color: Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF21242A) : Colors.white,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
  ),
  child: child,
);

String _lanIp(String value) => value.trim().split(':').first;

class SindreHome extends StatefulWidget {
  const SindreHome({super.key});

  @override
  State<SindreHome> createState() => _SindreHomeState();
}

class _SindreHomeState extends State<SindreHome> {
  final _id = TextEditingController();
  final _password = TextEditingController();
  Timer? _timer;
  Timer? _lanScanTimer;
  Timer? _recentTimer;
  bool _busy = false;
  bool _showPassword = false;
  String _lanStatus = 'unavailable';
  bool _checkingLan = false;
  Timer? _lanStatusTimer;
  String _message = '';

  bool _showHost = true;
  bool get dual => !bind.isIncomingOnly() && !bind.isOutgoingOnly();
  bool get canHost => !bind.isOutgoingOnly();
  bool get canControl => !bind.isIncomingOnly();
  bool get host => bind.isIncomingOnly() || (dual && _showHost);
  bool get configured =>
      validServer(bind.mainGetOptionSync(key: 'custom-rendezvous-server')) &&
      validPublicKey(bind.mainGetOptionSync(key: 'key'));

  @override
  void initState() {
    super.initState();
    if (canHost) {
      // 保留原生连接管理窗口，确保桌面被控者可断开会话。
      gFFI.serverModel.hideCm = false;
      unawaited(gFFI.serverModel.setApproveMode('password'));
      unawaited(gFFI.serverModel.setVerificationMethod(kUsePermanentPassword));
      unawaited(_readLanStatus());
      _lanStatusTimer = Timer.periodic(const Duration(seconds: 3), (_) => _readLanStatus());
    }
    if (canControl) {
      _scanLan();
      bind.mainLoadRecentPeers();
      _recentTimer = Timer.periodic(const Duration(seconds: 4), (_) => bind.mainLoadRecentPeers());
      _lanScanTimer = Timer.periodic(const Duration(seconds: 15), (_) => _scanLan());
    }
    if (canHost && isDesktop) {
      gFFI.serverModel.fetchID();
      _timer = Timer.periodic(const Duration(seconds: 2), (_) {
        gFFI.serverModel.fetchID();
      });
    }
  }


  @override
  void dispose() {
    _timer?.cancel();
    _id.dispose();
    _password.dispose();
    _lanScanTimer?.cancel();
    _recentTimer?.cancel();
    _lanStatusTimer?.cancel();
    super.dispose();
  }

  Future<void> _readLanStatus() async {
    if (!mounted || _checkingLan || !canHost) return;
    _checkingLan = true;
    try {
      final status = await bind.mainGetCommon(key: 'sindre-lan-status');
      if (mounted && _lanStatus != status) setState(() => _lanStatus = status);
    } catch (_) {
      if (mounted && _lanStatus != 'unavailable') setState(() => _lanStatus = 'unavailable');
    } finally {
      _checkingLan = false;
    }
  }

  Future<void> _settings() async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ServerSettings(host: host),
    );
    if (mounted) {
      setState(() { if (saved == true) _message = ''; });
    }
  }

  void _onIdChanged(String value) => setState(() => _message = '');

  void _scanLan() {
    if (!mounted || !canControl) return;
    bind.mainDiscover();
  }

  void _selectLanPeer(Peer peer) {
    if (_busy || !_isPrivateIPv4(peer.ip)) return;
    unawaited(_connect(target: peer.ip));
  }

  Future<void> _connect({String? target, bool files = false, bool ssh = false}) async {
    if (_busy || !canControl) return;
    final id = (target ?? _id.text).replaceAll(' ', '').trim();
    // 点击设备时读取对应设备的原生凭据，不误用其他设备密码。
    final password = target == null ? _password.text : '';
    if (target != null) {
      _id.text = id;
      _password.clear();
    }
    final direct = _isPrivateLanAddress(id);
    if (!direct && !RegExp(r'^[0-9]+$').hasMatch(id)) {
      setState(() => _message = '请输入连接码或局域网 IP 地址');
      return;
    }
    if (!direct && !configured) {
      setState(() => _message = '使用连接码前请在右上角配置服务器');
      return;
    }
    // 留空时由原生会话读取已保存凭据，首次连接则弹出密码输入框。
    setState(() { _busy = true; _message = ''; });
    try {
      _password.clear();
      await connect(context, direct ? _lanIp(id) : id,
        isFileTransfer: files, isTcpTunneling: ssh, forceRelay: false,
        password: password.isEmpty ? null : password);
    } catch (_) {
      if (mounted) setState(() => _message = '连接失败，请检查对方设备及连接信息');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeRecentPeer(Peer peer) async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('删除连接记录？'),
        content: const Text('将同时删除该设备已保存的密码。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ]));
    if (confirmed != true || !mounted) return;
    try {
      await bind.mainRemovePeer(id: peer.id);
      if (mounted) bind.mainLoadRecentPeers();
    } catch (_) {
      if (mounted) setState(() => _message = '删除连接记录失败');
    }
  }

  Widget _recentPanel() => AnimatedBuilder(
    animation: gFFI.recentPeersModel,
    builder: (_, __) {
      final peers = gFFI.recentPeersModel.peers.where((peer) =>
        (peer.hostname.isNotEmpty || peer.platform.isNotEmpty) &&
        (_isPrivateLanAddress(peer.id) || RegExp(r'^[0-9]+$').hasMatch(peer.id))).toList();
      if (peers.isEmpty) return const Center(child: Text('暂无连接记录'));
      return ListView.separated(
        padding: const EdgeInsets.only(bottom: 4),
        itemCount: peers.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (context, index) {
          final peer = peers[index];
          return _surfaceCard(context, ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.history),
            title: Text(peer.hostname.isEmpty ? peer.id : peer.hostname,
              maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(peer.id),
            trailing: IconButton(tooltip: '删除记录及密码',
              onPressed: _busy ? null : () => _removeRecentPeer(peer),
              icon: const Icon(Icons.close, size: 18)),
            onTap: _busy ? null : () => _connect(target: peer.id),
          ), padding: const EdgeInsets.symmetric(horizontal: 12));
        },
      );
    },
  );

  Widget _lanDiscoveryPanel() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(children: [
        const Spacer(),
        TextButton.icon(onPressed: _scanLan,
          icon: const Icon(Icons.refresh, size: 18), label: const Text('刷新设备')),
      ]),
      Expanded(child: AnimatedBuilder(
        animation: gFFI.lanPeersModel,
        builder: (context, _) {
          // 同一 IP 只显示一次，不限制发现设备数量。
          final seen = <String>{};
          final peers = gFFI.lanPeersModel.peers.where((peer) =>
              _isPrivateIPv4(peer.ip) && seen.add(peer.ip)).toList();
          if (peers.isEmpty) return const Center(child: Text('暂未发现设备'));
          return ListView.separated(
            padding: const EdgeInsets.only(bottom: 4),
            itemCount: peers.length,
            separatorBuilder: (_, __) => const SizedBox(height: 6),
            itemBuilder: (context, index) {
              final peer = peers[index];
              return _surfaceCard(context, ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.computer_outlined),
                title: Text(peer.hostname.isEmpty ? peer.id : peer.hostname,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(peer.ip),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : () => _selectLanPeer(peer),
              ), padding: const EdgeInsets.symmetric(horizontal: 12));
            },
          );
        },
      )),
    ],
  );

  Widget _hostDesktop() {
    final model = gFFI.serverModel;
    return AnimatedBuilder(
      animation: model,
      builder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _connectionValue(context, '本机连接码', model.serverId.text),
          const Divider(height: 24),
          const _FixedPasswordPanel(),
        ],
      ),
    );
  }

  Widget _connectionForm() {
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(8));
    return _surfaceCard(context, Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('连接码或 IP 地址', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        TextField(controller: _id, enabled: !_busy,
          keyboardType: TextInputType.text, textInputAction: TextInputAction.next,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.: ]'))],
          onChanged: _onIdChanged,
          decoration: InputDecoration(hintText: '输入连接码或 IP 地址',
            isDense: true, border: border)),
        const SizedBox(height: 16),
        Text('连接密码', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        TextField(controller: _password, enabled: !_busy,
          obscureText: !_showPassword, autocorrect: false, enableSuggestions: false,
          textInputAction: TextInputAction.done, onSubmitted: (_) => _connect(),
          decoration: InputDecoration(hintText: '输入密码（已保存可留空）', isDense: true, border: border,
            suffixIcon: IconButton(tooltip: _showPassword ? '隐藏密码' : '显示密码',
              onPressed: () => setState(() => _showPassword = !_showPassword),
              icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20)))),
        const SizedBox(height: 18),
        Row(children: [Expanded(child: FilledButton(style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF1769D2), foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(44),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
          onPressed: _busy ? null : _connect,
          child: Text(_busy ? '连接中…' : '连接设备'))),
        PopupMenuButton<String>(
          enabled: !_busy,
          tooltip: '其他连接方式',
          icon: const Icon(Icons.more_horiz),
          onSelected: (value) => unawaited(_connect(
            files: value == 'files', ssh: value == 'ssh')),
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'files', child: Text('文件传输')),
            if (isDesktop) const PopupMenuItem(value: 'ssh', child: Text('SSH 隧道')),
          ],
        )]),
      ]), padding: const EdgeInsets.all(16));
  }

  // TAB 导航固定，各页只有内容区域可滚动。
  Widget _client() => DefaultTabController(
    length: 3,
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const TabBar(
        labelPadding: EdgeInsets.zero,
        tabs: [
          Tab(text: '连接'),
          Tab(text: '最近连接'),
          Tab(text: '局域网设备'),
        ],
      ),
      const SizedBox(height: 10),
      if (_message.isNotEmpty)
        Padding(padding: const EdgeInsets.only(bottom: 8),
          child: Text(_message, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Theme.of(context).colorScheme.error))),
      Expanded(child: TabBarView(children: [
        SingleChildScrollView(child: _connectionForm()),
        _recentPanel(),
        _lanDiscoveryPanel(),
      ])),
    ]),
  );

  Widget _header(ThemeData theme) => Row(children: [
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(host ? '客户端（被控端）' : '控制端',
        style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
      const SizedBox(height: 2),
      Text(host ? '允许其他设备连接本机' : '连接其他设备',
        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
    ])),
    if (dual) IconButton(
      tooltip: host ? '切换到控制端' : '切换到被控端',
      icon: const Icon(Icons.swap_horiz),
      onPressed: _busy ? null : () => setState(() {
        _showHost = !_showHost;
        _message = '';
      })),
    IconButton(tooltip: '设置', onPressed: _settings, icon: const Icon(Icons.settings_outlined)),
  ]);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final background = theme.brightness == Brightness.dark
        ? const Color(0xFF17191D) : const Color(0xFFF4F6F9);
    return Scaffold(
      backgroundColor: background,
      bottomNavigationBar: host ? SafeArea(child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
        child: Row(children: [
          Expanded(child: AnimatedBuilder(animation: gFFI.serverModel, builder: (_, __) {
            final model = gFFI.serverModel;
            final connected = model.clients.any((client) => !client.disconnected);
            final stopped = isAndroid && !model.isStart;
            final bindError = _lanStatus == 'bind-error';
            final ready = _lanStatus == 'ready';
            final status = stopped ? '未启动共享' : connected ? '连接中'
                : bindError ? '局域网端口不可用' : ready ? '等待连接' : '局域网未就绪';
            return Row(children: [
              Icon(Icons.circle, size: 8, color: bindError ? colors.error : ready && !stopped ? Colors.green : colors.outline),
              const SizedBox(width: 6),
              Flexible(child: Text(status, style: theme.textTheme.bodySmall)),
            ]);
          })),
          const _LanConnectionInfo(),
        ]),
      )) : null,
      body: SafeArea(child: host
        ? SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _header(theme),
                const SizedBox(height: 16),
                _surfaceCard(context, _hostDesktop()),
                if (isAndroid) const _AndroidHostPanel(),
              ]),
            )),
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            child: Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _header(theme),
                const SizedBox(height: 4),
                Expanded(child: _client()),
              ]),
            )),
          )),
    );
  }
}

class _LanConnectionInfo extends StatefulWidget {
  const _LanConnectionInfo();

  @override
  State<_LanConnectionInfo> createState() => _LanConnectionInfoState();
}

class _LanConnectionInfoState extends State<_LanConnectionInfo> {
  Timer? _timer;
  List<String> _addresses = [];

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // 优先采用系统默认路由对应的物理网络，不按 IP 网段猜测。
  bool _virtual(String name) => RegExp(
      r'vethernet|hyper-v|wsl|docker|vbox|vmware|virtual|tailscale|zerotier|wireguard|(^|\W)(tun|tap|utun|virbr|veth|br-)',
      caseSensitive: false).hasMatch(name);

  Future<String?> _defaultAddress(List<NetworkInterface> interfaces) async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('powershell.exe', [
          '-NoProfile', '-NonInteractive', '-Command',
          r'''$physical = @(Get-NetAdapter -Physical | Where-Object Status -eq Up | Select-Object -ExpandProperty ifIndex); Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $physical -contains $_.InterfaceIndex } | Sort-Object { $_.NetIPv4Interface.InterfaceMetric } | ForEach-Object { $_.IPv4Address.IPAddress }''',
        ]).timeout(const Duration(seconds: 5));
        if (result.exitCode == 0) {
          for (final ip in result.stdout.toString().split(RegExp(r'\s+'))) {
            if (_isPrivateIPv4(ip)) return ip;
          }
        }
      } else if (Platform.isLinux) {
        final result = await Process.run('ip', ['-4', 'route', 'show', 'default'])
          .timeout(const Duration(seconds: 3));
        if (result.exitCode == 0) {
          for (final line in result.stdout.toString().split('\n')) {
            final name = RegExp(r'\bdev\s+(\S+)').firstMatch(line)?.group(1);
            if (name == null || _virtual(name)) continue;
            for (final interface in interfaces.where((item) => item.name == name)) {
              for (final address in interface.addresses) {
                if (_isPrivateIPv4(address.address)) return address.address;
              }
            }
          }
        }
      }
    } catch (_) {
      // 缺少系统命令或权限时回退到接口名称排序。
    }
    return null;
  }

  bool _refreshing = false;
  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final interfaces = (await NetworkInterface.list(type: InternetAddressType.IPv4,
          includeLoopback: false)).toList();
      int priority(NetworkInterface item) {
        if (_virtual(item.name)) return 2;
        if (RegExp(r'eth|en[opsx]|wlan|wi-fi|wifi|ethernet', caseSensitive: false)
            .hasMatch(item.name)) return 0;
        return 1;
      }
      interfaces.sort((a, b) => priority(a).compareTo(priority(b)));
      final addresses = interfaces.expand((item) => item.addresses)
          .map((address) => address.address).where(_isPrivateIPv4).toSet().toList();
      final preferred = await _defaultAddress(interfaces);
      if (preferred != null && addresses.contains(preferred)) {
        addresses.remove(preferred);
        addresses.insert(0, preferred);
      }
      if (mounted && addresses.join(',') != _addresses.join(',')) {
        setState(() => _addresses = addresses);
      }
    } catch (_) {
      // Network enumeration may be temporarily unavailable.
    } finally {
      _refreshing = false;
    }
  }

  Widget _copyable(String label, String value) => Row(children: [
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: Theme.of(context).textTheme.labelMedium),
      SelectableText(value),
    ])),
    IconButton(tooltip: '复制', onPressed: value.isEmpty ? null :
      () => Clipboard.setData(ClipboardData(text: value)), icon: const Icon(Icons.copy_outlined, size: 18)),
  ]);

  Future<void> _details() async {
    await showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: const Text('本机网络信息'), scrollable: true,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final address in _addresses) _copyable('局域网 IP', address),
        if (_addresses.isEmpty) const Text('未检测到局域网地址'),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
    ));
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: _details,
    borderRadius: BorderRadius.circular(4),
    child: Padding(padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
      child: Text(_addresses.isEmpty ? '无局域网' : _addresses.first,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant))),
  );
}

class _AndroidHostPanel extends StatefulWidget {
  const _AndroidHostPanel();

  @override
  State<_AndroidHostPanel> createState() => _AndroidHostPanelState();
}

class _AndroidHostPanelState extends State<_AndroidHostPanel> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    gFFI.serverModel.checkAndroidPermission();
    mobile.checkService();
    gFFI.serverModel.fetchID();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      gFFI.serverModel.fetchID();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider.value(
    value: gFFI.serverModel,
    child: AnimatedBuilder(animation: gFFI.serverModel, builder: (_, __) {
      final model = gFFI.serverModel;
      return Column(children: [
        if (!model.isStart) mobile.ServiceNotRunningNotification(),
        for (final client in model.clients.where((c) => !c.disconnected))
          ListTile(title: Text('会话 ${client.peerId}'),
            trailing: TextButton(onPressed: () => bind.cmCloseConnection(connId: client.id),
              child: const Text('断开连接'))),
        if (model.isStart)
          OutlinedButton(onPressed: () => model.stopService(), child: const Text('停止共享')),
        ExpansionTile(title: const Text('系统权限'), children: const [mobile.PermissionChecker()]),
      ]);
    }),
  );
}

class _ServerSettings extends StatefulWidget {
  const _ServerSettings({required this.host});
  final bool host;

  @override
  State<_ServerSettings> createState() => _ServerSettingsState();
}

class _ServerSettingsState extends State<_ServerSettings> {
  final _server = TextEditingController(
    text: bind.mainGetOptionSync(key: 'custom-rendezvous-server'));
  final _key = TextEditingController(text: bind.mainGetOptionSync(key: 'key'));
  bool _busy = false;
  String? _error;
  bool _lanCompat = bind.mainGetOptionSync(key: 'sindre-lan-compat') == 'Y';

  Future<void> _setLanCompat(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await bind.mainSetOption(key: 'sindre-lan-compat', value: enabled ? 'Y' : '');
      final saved = bind.mainGetOptionSync(key: 'sindre-lan-compat') == 'Y';
      if (mounted) setState(() {
        _lanCompat = saved;
        _error = saved == enabled ? null : '局域网兼容模式保存失败';
      });
    } catch (_) {
      if (mounted) setState(() => _error = '局域网兼容模式保存失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _server.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _clearLanTrust() async {
    if (_busy || widget.host) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('清除局域网信任记录？'),
        content: const Text('仅在确认被控设备更换时使用。下次连接将重新建立信任，请仅在可信网络操作。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('清除')),
        ]));
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final ok = await bind.mainGetCommon(key: 'sindre-clear-lan-trust');
      if (mounted) setState(() => _error = ok == 'true' ? '已清除局域网信任记录' : '清除失败');
    } catch (_) {
      if (mounted) setState(() => _error = '清除失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final server = _server.text.trim();
    final key = _key.text.trim();
    final clear = server.isEmpty && key.isEmpty;
    if (!clear && (!validServer(server) || !validPublicKey(key))) {
      setState(() => _error = '请输入有效的服务器 IPv4 / 域名及 32 字节 Base64 公钥');
      return;
    }
    setState(() { _busy = true; _error = null; });
    final oldServer = bind.mainGetOptionSync(key: 'custom-rendezvous-server');
    final oldKey = bind.mainGetOptionSync(key: 'key');
    final oldRelay = bind.mainGetOptionSync(key: 'relay-server');
    final oldApi = bind.mainGetOptionSync(key: 'api-server');
    Future<void> restore() async {
      await bind.mainSetOption(key: 'key', value: '');
      await bind.mainSetOption(key: 'custom-rendezvous-server', value: oldServer);
      await bind.mainSetOption(key: 'relay-server', value: oldRelay);
      await bind.mainSetOption(key: 'api-server', value: oldApi);
      await bind.mainSetOption(key: 'key', value: oldKey);
      if (bind.mainGetOptionSync(key: 'custom-rendezvous-server') != oldServer ||
          bind.mainGetOptionSync(key: 'key') != oldKey ||
          bind.mainGetOptionSync(key: 'relay-server') != oldRelay ||
          bind.mainGetOptionSync(key: 'api-server') != oldApi) {
        throw StateError('恢复配置未生效');
      }
    }
    try {
      // 先清空旧公钥，切换地址期间禁止新连接。
      await bind.mainSetOption(key: 'key', value: '');
      bool ok;
      if (clear) {
        await bind.mainSetOption(key: 'custom-rendezvous-server', value: '');
        await bind.mainSetOption(key: 'relay-server', value: '');
        await bind.mainSetOption(key: 'api-server', value: '');
        ok = true;
      } else {
        ok = await setServerConfig(null, null, ServerConfig(idServer: server, key: key));
      }
      if (!ok || bind.mainGetOptionSync(key: 'custom-rendezvous-server') != server ||
          bind.mainGetOptionSync(key: 'key') != key) {
        throw StateError('配置未完整保存');
      }
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _error = '保存失败');
      }
    } catch (_) {
      try {
        await restore();
        if (mounted) setState(() => _error = '保存失败，已恢复原配置');
      } catch (_) {
        if (mounted) setState(() => _error = '保存及恢复失败，请重新配置');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('设置'),
    scrollable: true,
    content: SizedBox(width: 380, child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('服务器配置（跨网络连接）'),
        TextField(controller: _server,
          decoration: const InputDecoration(labelText: '服务器 IP / 域名')),
        const SizedBox(height: 12),
        TextField(controller: _key, autocorrect: false, enableSuggestions: false,
          decoration: const InputDecoration(labelText: '服务器公钥')),
        if (_error != null) Padding(
          padding: const EdgeInsets.only(top: 12), child: Text(_error!)),
        const Divider(height: 24),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('局域网兼容模式'),
          subtitle: const Text('测试用：加密握手失败后允许非加密直连，两端均需开启'),
          value: _lanCompat,
          onChanged: _busy ? null : _setLanCompat,
        ),
        if (!widget.host) ...[
          const Divider(height: 24),
          TextButton(onPressed: _busy ? null : _clearLanTrust,
            child: const Text('清除局域网信任记录')),
        ],
        if (widget.host && DesktopAutostart.supported) ...[
          const Divider(height: 24),
          const _DesktopAutostartSwitch(),
        ],
      ],
    )),
    actions: [
      Row(children: [
        Expanded(child: Text('基于SindreDesk研发--开源且免费',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            fontSize: 10,
            fontWeight: FontWeight.normal,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ))),
        const SizedBox(width: 8),
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消')),
        const SizedBox(width: 8),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('保存')),
      ]),
    ],
  );
}


/// 永久密码验证仍由原生服务完成；只读取本机加密缓存。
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
    return List.generate(6, (_) => alphabet[random.nextInt(alphabet.length)]).join();
  }

  Future<void> _read() async {
    if (_busy || bind.isOutgoingOnly()) return;
    _busy = true;
    try {
      if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword) {
        await gFFI.serverModel.setVerificationMethod(kUsePermanentPassword);
      }
      var state = await bind.mainGetCommon(key: 'sindre-fixed-password');
      if (state == 'missing') {
        final ok = await bind.mainSetPermanentPasswordWithResult(password: _randomPassword());
        state = ok ? await bind.mainGetCommon(key: 'sindre-fixed-password') : 'unavailable';
      }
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
    if (_busy || bind.isOutgoingOnly()) return;
    _busy = true;
    try {
      final password = _randomPassword();
      final confirm = await showDialog<bool>(context: context, builder: (context) =>
        AlertDialog(title: const Text('更换固定密码？'),
          content: const Text('确认后旧密码失效，新密码将显示在首页。'),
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
    _state == 'ready' ? _password : _state == 'legacy' ? '已设置' : '准备中…',
    copy: _state == 'ready', edit: _state == 'ready' || _state == 'legacy' ? _change : null);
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
    if (_busy || bind.isOutgoingOnly()) return;
    setState(() { _busy = true; _error = null; });
    try {
      if (value) {
        if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword ||
            await bind.mainGetCommon(key: 'permanent-password-set') != 'true') {
          if (mounted) setState(() => _error = '请先设置固定连接密码');
          return;
        }
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-host') == 'true'
            : const ['/usr/lib/sindredesk-host/sindredesk-host', '/usr/lib/sindredesk-dual/sindredesk-dual'].contains(Platform.resolvedExecutable);
        if (!installed) {
          if (Platform.isWindows) {
            await bind.mainSetOption(key: 'stop-service', value: '');
            bind.mainGotoInstall();
          } else if (mounted) {
            setState(() => _error = '请先按 README 安装 Linux 系统服务，再从已安装目录启动 Host');
          }
          return;
        }
      }
      if (!value) {
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-host') == 'true'
            : const ['/usr/lib/sindredesk-host/sindredesk-host', '/usr/lib/sindredesk-dual/sindredesk-dual'].contains(Platform.resolvedExecutable);
        if (!installed) {
          if (mounted) setState(() => _error = '请从正式安装目录打开 Host 后操作');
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
).hasMatch(p))) {
    return false;
  }
  if (RegExp(r'^[0-9.]+

Widget _connectionValue(BuildContext context, String title, String value,
    {VoidCallback? edit, bool copy = true}) {
  final theme = Theme.of(context);
  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(title, style: theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant)),
    const SizedBox(height: 4),
    Row(children: [
      Expanded(child: SelectableText(value, style: theme.textTheme.headlineMedium
          ?.copyWith(fontWeight: FontWeight.w500))),
      if (edit != null)
        IconButton(tooltip: '修改密码', onPressed: edit,
          icon: const Icon(Icons.edit_outlined, size: 20)),
      if (copy)
        IconButton(tooltip: '复制', onPressed: value.isEmpty ? null :
          () => Clipboard.setData(ClipboardData(text: value)),
          icon: const Icon(Icons.copy_outlined, size: 20)),
    ]),
  ]);
}

Widget _surfaceCard(BuildContext context, Widget child,
    {EdgeInsetsGeometry padding = const EdgeInsets.all(20)}) => Container(
  padding: padding,
  decoration: BoxDecoration(
    color: Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF21242A) : Colors.white,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
  ),
  child: child,
);

String _lanIp(String value) => value.trim().split(':').first;

class SindreHome extends StatefulWidget {
  const SindreHome({super.key});

  @override
  State<SindreHome> createState() => _SindreHomeState();
}

class _SindreHomeState extends State<SindreHome> {
  final _id = TextEditingController();
  final _password = TextEditingController();
  Timer? _timer;
  Timer? _lanScanTimer;
  Timer? _recentTimer;
  bool _busy = false;
  bool _showPassword = false;
  String _lanStatus = 'unavailable';
  bool _checkingLan = false;
  Timer? _lanStatusTimer;
  String _message = '';

  bool _showHost = true;
  bool get dual => !bind.isIncomingOnly() && !bind.isOutgoingOnly();
  bool get canHost => !bind.isOutgoingOnly();
  bool get canControl => !bind.isIncomingOnly();
  bool get host => bind.isIncomingOnly() || (dual && _showHost);
  bool get configured =>
      validServer(bind.mainGetOptionSync(key: 'custom-rendezvous-server')) &&
      validPublicKey(bind.mainGetOptionSync(key: 'key'));

  @override
  void initState() {
    super.initState();
    if (canHost) {
      // 保留原生连接管理窗口，确保桌面被控者可断开会话。
      gFFI.serverModel.hideCm = false;
      unawaited(gFFI.serverModel.setApproveMode('password'));
      unawaited(gFFI.serverModel.setVerificationMethod(kUsePermanentPassword));
      unawaited(_readLanStatus());
      _lanStatusTimer = Timer.periodic(const Duration(seconds: 3), (_) => _readLanStatus());
    }
    if (canControl) {
      _scanLan();
      bind.mainLoadRecentPeers();
      _recentTimer = Timer.periodic(const Duration(seconds: 4), (_) => bind.mainLoadRecentPeers());
      _lanScanTimer = Timer.periodic(const Duration(seconds: 15), (_) => _scanLan());
    }
    if (canHost && isDesktop) {
      gFFI.serverModel.fetchID();
      _timer = Timer.periodic(const Duration(seconds: 2), (_) {
        gFFI.serverModel.fetchID();
      });
    }
  }


  @override
  void dispose() {
    _timer?.cancel();
    _id.dispose();
    _password.dispose();
    _lanScanTimer?.cancel();
    _recentTimer?.cancel();
    _lanStatusTimer?.cancel();
    super.dispose();
  }

  Future<void> _readLanStatus() async {
    if (!mounted || _checkingLan || !canHost) return;
    _checkingLan = true;
    try {
      final status = await bind.mainGetCommon(key: 'sindre-lan-status');
      if (mounted && _lanStatus != status) setState(() => _lanStatus = status);
    } catch (_) {
      if (mounted && _lanStatus != 'unavailable') setState(() => _lanStatus = 'unavailable');
    } finally {
      _checkingLan = false;
    }
  }

  Future<void> _settings() async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ServerSettings(host: host),
    );
    if (mounted) {
      setState(() { if (saved == true) _message = ''; });
    }
  }

  void _onIdChanged(String value) => setState(() => _message = '');

  void _scanLan() {
    if (!mounted || !canControl) return;
    bind.mainDiscover();
  }

  void _selectLanPeer(Peer peer) {
    if (_busy || !_isPrivateIPv4(peer.ip)) return;
    unawaited(_connect(target: peer.ip));
  }

  Future<void> _connect({String? target, bool files = false, bool ssh = false}) async {
    if (_busy || !canControl) return;
    final id = (target ?? _id.text).replaceAll(' ', '').trim();
    // 点击设备时读取对应设备的原生凭据，不误用其他设备密码。
    final password = target == null ? _password.text : '';
    if (target != null) {
      _id.text = id;
      _password.clear();
    }
    final direct = _isPrivateLanAddress(id);
    if (!direct && !RegExp(r'^[0-9]+$').hasMatch(id)) {
      setState(() => _message = '请输入连接码或局域网 IP 地址');
      return;
    }
    if (!direct && !configured) {
      setState(() => _message = '使用连接码前请在右上角配置服务器');
      return;
    }
    // 留空时由原生会话读取已保存凭据，首次连接则弹出密码输入框。
    setState(() { _busy = true; _message = ''; });
    try {
      _password.clear();
      await connect(context, direct ? _lanIp(id) : id,
        isFileTransfer: files, isTcpTunneling: ssh, forceRelay: false,
        password: password.isEmpty ? null : password);
    } catch (_) {
      if (mounted) setState(() => _message = '连接失败，请检查对方设备及连接信息');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeRecentPeer(Peer peer) async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('删除连接记录？'),
        content: const Text('将同时删除该设备已保存的密码。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ]));
    if (confirmed != true || !mounted) return;
    try {
      await bind.mainRemovePeer(id: peer.id);
      if (mounted) bind.mainLoadRecentPeers();
    } catch (_) {
      if (mounted) setState(() => _message = '删除连接记录失败');
    }
  }

  Widget _recentPanel() => AnimatedBuilder(
    animation: gFFI.recentPeersModel,
    builder: (_, __) {
      final peers = gFFI.recentPeersModel.peers.where((peer) =>
        (peer.hostname.isNotEmpty || peer.platform.isNotEmpty) &&
        (_isPrivateLanAddress(peer.id) || RegExp(r'^[0-9]+$').hasMatch(peer.id))).toList();
      if (peers.isEmpty) return const Center(child: Text('暂无连接记录'));
      return ListView.separated(
        padding: const EdgeInsets.only(bottom: 4),
        itemCount: peers.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (context, index) {
          final peer = peers[index];
          return _surfaceCard(context, ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.history),
            title: Text(peer.hostname.isEmpty ? peer.id : peer.hostname,
              maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(peer.id),
            trailing: IconButton(tooltip: '删除记录及密码',
              onPressed: _busy ? null : () => _removeRecentPeer(peer),
              icon: const Icon(Icons.close, size: 18)),
            onTap: _busy ? null : () => _connect(target: peer.id),
          ), padding: const EdgeInsets.symmetric(horizontal: 12));
        },
      );
    },
  );

  Widget _lanDiscoveryPanel() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(children: [
        const Spacer(),
        TextButton.icon(onPressed: _scanLan,
          icon: const Icon(Icons.refresh, size: 18), label: const Text('刷新设备')),
      ]),
      Expanded(child: AnimatedBuilder(
        animation: gFFI.lanPeersModel,
        builder: (context, _) {
          // 同一 IP 只显示一次，不限制发现设备数量。
          final seen = <String>{};
          final peers = gFFI.lanPeersModel.peers.where((peer) =>
              _isPrivateIPv4(peer.ip) && seen.add(peer.ip)).toList();
          if (peers.isEmpty) return const Center(child: Text('暂未发现设备'));
          return ListView.separated(
            padding: const EdgeInsets.only(bottom: 4),
            itemCount: peers.length,
            separatorBuilder: (_, __) => const SizedBox(height: 6),
            itemBuilder: (context, index) {
              final peer = peers[index];
              return _surfaceCard(context, ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.computer_outlined),
                title: Text(peer.hostname.isEmpty ? peer.id : peer.hostname,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(peer.ip),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : () => _selectLanPeer(peer),
              ), padding: const EdgeInsets.symmetric(horizontal: 12));
            },
          );
        },
      )),
    ],
  );

  Widget _hostDesktop() {
    final model = gFFI.serverModel;
    return AnimatedBuilder(
      animation: model,
      builder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _connectionValue(context, '本机连接码', model.serverId.text),
          const Divider(height: 24),
          const _FixedPasswordPanel(),
        ],
      ),
    );
  }

  Widget _connectionForm() {
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(8));
    return _surfaceCard(context, Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('连接码或 IP 地址', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        TextField(controller: _id, enabled: !_busy,
          keyboardType: TextInputType.text, textInputAction: TextInputAction.next,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.: ]'))],
          onChanged: _onIdChanged,
          decoration: InputDecoration(hintText: '输入连接码或 IP 地址',
            isDense: true, border: border)),
        const SizedBox(height: 16),
        Text('连接密码', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        TextField(controller: _password, enabled: !_busy,
          obscureText: !_showPassword, autocorrect: false, enableSuggestions: false,
          textInputAction: TextInputAction.done, onSubmitted: (_) => _connect(),
          decoration: InputDecoration(hintText: '输入密码（已保存可留空）', isDense: true, border: border,
            suffixIcon: IconButton(tooltip: _showPassword ? '隐藏密码' : '显示密码',
              onPressed: () => setState(() => _showPassword = !_showPassword),
              icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20)))),
        const SizedBox(height: 18),
        Row(children: [Expanded(child: FilledButton(style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF1769D2), foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(44),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
          onPressed: _busy ? null : _connect,
          child: Text(_busy ? '连接中…' : '连接设备'))),
        PopupMenuButton<String>(
          enabled: !_busy,
          tooltip: '其他连接方式',
          icon: const Icon(Icons.more_horiz),
          onSelected: (value) => unawaited(_connect(
            files: value == 'files', ssh: value == 'ssh')),
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'files', child: Text('文件传输')),
            if (isDesktop) const PopupMenuItem(value: 'ssh', child: Text('SSH 隧道')),
          ],
        )]),
      ]), padding: const EdgeInsets.all(16));
  }

  // TAB 导航固定，各页只有内容区域可滚动。
  Widget _client() => DefaultTabController(
    length: 3,
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const TabBar(
        labelPadding: EdgeInsets.zero,
        tabs: [
          Tab(text: '连接'),
          Tab(text: '最近连接'),
          Tab(text: '局域网设备'),
        ],
      ),
      const SizedBox(height: 10),
      if (_message.isNotEmpty)
        Padding(padding: const EdgeInsets.only(bottom: 8),
          child: Text(_message, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Theme.of(context).colorScheme.error))),
      Expanded(child: TabBarView(children: [
        SingleChildScrollView(child: _connectionForm()),
        _recentPanel(),
        _lanDiscoveryPanel(),
      ])),
    ]),
  );

  Widget _header(ThemeData theme) => Row(children: [
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(host ? '客户端（被控端）' : '控制端',
        style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
      const SizedBox(height: 2),
      Text(host ? '允许其他设备连接本机' : '连接其他设备',
        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
    ])),
    if (dual) IconButton(
      tooltip: host ? '切换到控制端' : '切换到被控端',
      icon: const Icon(Icons.swap_horiz),
      onPressed: _busy ? null : () => setState(() {
        _showHost = !_showHost;
        _message = '';
      })),
    IconButton(tooltip: '设置', onPressed: _settings, icon: const Icon(Icons.settings_outlined)),
  ]);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final background = theme.brightness == Brightness.dark
        ? const Color(0xFF17191D) : const Color(0xFFF4F6F9);
    return Scaffold(
      backgroundColor: background,
      bottomNavigationBar: host ? SafeArea(child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
        child: Row(children: [
          Expanded(child: AnimatedBuilder(animation: gFFI.serverModel, builder: (_, __) {
            final model = gFFI.serverModel;
            final connected = model.clients.any((client) => !client.disconnected);
            final stopped = isAndroid && !model.isStart;
            final bindError = _lanStatus == 'bind-error';
            final ready = _lanStatus == 'ready';
            final status = stopped ? '未启动共享' : connected ? '连接中'
                : bindError ? '局域网端口不可用' : ready ? '等待连接' : '局域网未就绪';
            return Row(children: [
              Icon(Icons.circle, size: 8, color: bindError ? colors.error : ready && !stopped ? Colors.green : colors.outline),
              const SizedBox(width: 6),
              Flexible(child: Text(status, style: theme.textTheme.bodySmall)),
            ]);
          })),
          const _LanConnectionInfo(),
        ]),
      )) : null,
      body: SafeArea(child: host
        ? SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _header(theme),
                const SizedBox(height: 16),
                _surfaceCard(context, _hostDesktop()),
                if (isAndroid) const _AndroidHostPanel(),
              ]),
            )),
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            child: Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _header(theme),
                const SizedBox(height: 4),
                Expanded(child: _client()),
              ]),
            )),
          )),
    );
  }
}

class _LanConnectionInfo extends StatefulWidget {
  const _LanConnectionInfo();

  @override
  State<_LanConnectionInfo> createState() => _LanConnectionInfoState();
}

class _LanConnectionInfoState extends State<_LanConnectionInfo> {
  Timer? _timer;
  List<String> _addresses = [];

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // 优先采用系统默认路由对应的物理网络，不按 IP 网段猜测。
  bool _virtual(String name) => RegExp(
      r'vethernet|hyper-v|wsl|docker|vbox|vmware|virtual|tailscale|zerotier|wireguard|(^|\W)(tun|tap|utun|virbr|veth|br-)',
      caseSensitive: false).hasMatch(name);

  Future<String?> _defaultAddress(List<NetworkInterface> interfaces) async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('powershell.exe', [
          '-NoProfile', '-NonInteractive', '-Command',
          r'''$physical = @(Get-NetAdapter -Physical | Where-Object Status -eq Up | Select-Object -ExpandProperty ifIndex); Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $physical -contains $_.InterfaceIndex } | Sort-Object { $_.NetIPv4Interface.InterfaceMetric } | ForEach-Object { $_.IPv4Address.IPAddress }''',
        ]).timeout(const Duration(seconds: 5));
        if (result.exitCode == 0) {
          for (final ip in result.stdout.toString().split(RegExp(r'\s+'))) {
            if (_isPrivateIPv4(ip)) return ip;
          }
        }
      } else if (Platform.isLinux) {
        final result = await Process.run('ip', ['-4', 'route', 'show', 'default'])
          .timeout(const Duration(seconds: 3));
        if (result.exitCode == 0) {
          for (final line in result.stdout.toString().split('\n')) {
            final name = RegExp(r'\bdev\s+(\S+)').firstMatch(line)?.group(1);
            if (name == null || _virtual(name)) continue;
            for (final interface in interfaces.where((item) => item.name == name)) {
              for (final address in interface.addresses) {
                if (_isPrivateIPv4(address.address)) return address.address;
              }
            }
          }
        }
      }
    } catch (_) {
      // 缺少系统命令或权限时回退到接口名称排序。
    }
    return null;
  }

  bool _refreshing = false;
  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final interfaces = (await NetworkInterface.list(type: InternetAddressType.IPv4,
          includeLoopback: false)).toList();
      int priority(NetworkInterface item) {
        if (_virtual(item.name)) return 2;
        if (RegExp(r'eth|en[opsx]|wlan|wi-fi|wifi|ethernet', caseSensitive: false)
            .hasMatch(item.name)) return 0;
        return 1;
      }
      interfaces.sort((a, b) => priority(a).compareTo(priority(b)));
      final addresses = interfaces.expand((item) => item.addresses)
          .map((address) => address.address).where(_isPrivateIPv4).toSet().toList();
      final preferred = await _defaultAddress(interfaces);
      if (preferred != null && addresses.contains(preferred)) {
        addresses.remove(preferred);
        addresses.insert(0, preferred);
      }
      if (mounted && addresses.join(',') != _addresses.join(',')) {
        setState(() => _addresses = addresses);
      }
    } catch (_) {
      // Network enumeration may be temporarily unavailable.
    } finally {
      _refreshing = false;
    }
  }

  Widget _copyable(String label, String value) => Row(children: [
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: Theme.of(context).textTheme.labelMedium),
      SelectableText(value),
    ])),
    IconButton(tooltip: '复制', onPressed: value.isEmpty ? null :
      () => Clipboard.setData(ClipboardData(text: value)), icon: const Icon(Icons.copy_outlined, size: 18)),
  ]);

  Future<void> _details() async {
    await showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: const Text('本机网络信息'), scrollable: true,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final address in _addresses) _copyable('局域网 IP', address),
        if (_addresses.isEmpty) const Text('未检测到局域网地址'),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
    ));
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: _details,
    borderRadius: BorderRadius.circular(4),
    child: Padding(padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
      child: Text(_addresses.isEmpty ? '无局域网' : _addresses.first,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant))),
  );
}

class _AndroidHostPanel extends StatefulWidget {
  const _AndroidHostPanel();

  @override
  State<_AndroidHostPanel> createState() => _AndroidHostPanelState();
}

class _AndroidHostPanelState extends State<_AndroidHostPanel> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    gFFI.serverModel.checkAndroidPermission();
    mobile.checkService();
    gFFI.serverModel.fetchID();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      gFFI.serverModel.fetchID();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider.value(
    value: gFFI.serverModel,
    child: AnimatedBuilder(animation: gFFI.serverModel, builder: (_, __) {
      final model = gFFI.serverModel;
      return Column(children: [
        if (!model.isStart) mobile.ServiceNotRunningNotification(),
        for (final client in model.clients.where((c) => !c.disconnected))
          ListTile(title: Text('会话 ${client.peerId}'),
            trailing: TextButton(onPressed: () => bind.cmCloseConnection(connId: client.id),
              child: const Text('断开连接'))),
        if (model.isStart)
          OutlinedButton(onPressed: () => model.stopService(), child: const Text('停止共享')),
        ExpansionTile(title: const Text('系统权限'), children: const [mobile.PermissionChecker()]),
      ]);
    }),
  );
}

class _ServerSettings extends StatefulWidget {
  const _ServerSettings({required this.host});
  final bool host;

  @override
  State<_ServerSettings> createState() => _ServerSettingsState();
}

class _ServerSettingsState extends State<_ServerSettings> {
  final _server = TextEditingController(
    text: bind.mainGetOptionSync(key: 'custom-rendezvous-server'));
  final _key = TextEditingController(text: bind.mainGetOptionSync(key: 'key'));
  bool _busy = false;
  String? _error;
  bool _lanCompat = bind.mainGetOptionSync(key: 'sindre-lan-compat') == 'Y';

  Future<void> _setLanCompat(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await bind.mainSetOption(key: 'sindre-lan-compat', value: enabled ? 'Y' : '');
      final saved = bind.mainGetOptionSync(key: 'sindre-lan-compat') == 'Y';
      if (mounted) setState(() {
        _lanCompat = saved;
        _error = saved == enabled ? null : '局域网兼容模式保存失败';
      });
    } catch (_) {
      if (mounted) setState(() => _error = '局域网兼容模式保存失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _server.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _clearLanTrust() async {
    if (_busy || widget.host) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('清除局域网信任记录？'),
        content: const Text('仅在确认被控设备更换时使用。下次连接将重新建立信任，请仅在可信网络操作。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('清除')),
        ]));
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final ok = await bind.mainGetCommon(key: 'sindre-clear-lan-trust');
      if (mounted) setState(() => _error = ok == 'true' ? '已清除局域网信任记录' : '清除失败');
    } catch (_) {
      if (mounted) setState(() => _error = '清除失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final server = _server.text.trim();
    final key = _key.text.trim();
    final clear = server.isEmpty && key.isEmpty;
    if (!clear && (!validServer(server) || !validPublicKey(key))) {
      setState(() => _error = '请输入有效的服务器 IPv4 / 域名及 32 字节 Base64 公钥');
      return;
    }
    setState(() { _busy = true; _error = null; });
    final oldServer = bind.mainGetOptionSync(key: 'custom-rendezvous-server');
    final oldKey = bind.mainGetOptionSync(key: 'key');
    final oldRelay = bind.mainGetOptionSync(key: 'relay-server');
    final oldApi = bind.mainGetOptionSync(key: 'api-server');
    Future<void> restore() async {
      await bind.mainSetOption(key: 'key', value: '');
      await bind.mainSetOption(key: 'custom-rendezvous-server', value: oldServer);
      await bind.mainSetOption(key: 'relay-server', value: oldRelay);
      await bind.mainSetOption(key: 'api-server', value: oldApi);
      await bind.mainSetOption(key: 'key', value: oldKey);
      if (bind.mainGetOptionSync(key: 'custom-rendezvous-server') != oldServer ||
          bind.mainGetOptionSync(key: 'key') != oldKey ||
          bind.mainGetOptionSync(key: 'relay-server') != oldRelay ||
          bind.mainGetOptionSync(key: 'api-server') != oldApi) {
        throw StateError('恢复配置未生效');
      }
    }
    try {
      // 先清空旧公钥，切换地址期间禁止新连接。
      await bind.mainSetOption(key: 'key', value: '');
      bool ok;
      if (clear) {
        await bind.mainSetOption(key: 'custom-rendezvous-server', value: '');
        await bind.mainSetOption(key: 'relay-server', value: '');
        await bind.mainSetOption(key: 'api-server', value: '');
        ok = true;
      } else {
        ok = await setServerConfig(null, null, ServerConfig(idServer: server, key: key));
      }
      if (!ok || bind.mainGetOptionSync(key: 'custom-rendezvous-server') != server ||
          bind.mainGetOptionSync(key: 'key') != key) {
        throw StateError('配置未完整保存');
      }
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _error = '保存失败');
      }
    } catch (_) {
      try {
        await restore();
        if (mounted) setState(() => _error = '保存失败，已恢复原配置');
      } catch (_) {
        if (mounted) setState(() => _error = '保存及恢复失败，请重新配置');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('设置'),
    scrollable: true,
    content: SizedBox(width: 380, child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('服务器配置（跨网络连接）'),
        TextField(controller: _server,
          decoration: const InputDecoration(labelText: '服务器 IP / 域名')),
        const SizedBox(height: 12),
        TextField(controller: _key, autocorrect: false, enableSuggestions: false,
          decoration: const InputDecoration(labelText: '服务器公钥')),
        if (_error != null) Padding(
          padding: const EdgeInsets.only(top: 12), child: Text(_error!)),
        const Divider(height: 24),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('局域网兼容模式'),
          subtitle: const Text('测试用：加密握手失败后允许非加密直连，两端均需开启'),
          value: _lanCompat,
          onChanged: _busy ? null : _setLanCompat,
        ),
        if (!widget.host) ...[
          const Divider(height: 24),
          TextButton(onPressed: _busy ? null : _clearLanTrust,
            child: const Text('清除局域网信任记录')),
        ],
        if (widget.host && DesktopAutostart.supported) ...[
          const Divider(height: 24),
          const _DesktopAutostartSwitch(),
        ],
      ],
    )),
    actions: [
      Row(children: [
        Expanded(child: Text('基于SindreDesk研发--开源且免费',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            fontSize: 10,
            fontWeight: FontWeight.normal,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ))),
        const SizedBox(width: 8),
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消')),
        const SizedBox(width: 8),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('保存')),
      ]),
    ],
  );
}


/// 永久密码验证仍由原生服务完成；只读取本机加密缓存。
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
    return List.generate(6, (_) => alphabet[random.nextInt(alphabet.length)]).join();
  }

  Future<void> _read() async {
    if (_busy || bind.isOutgoingOnly()) return;
    _busy = true;
    try {
      if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword) {
        await gFFI.serverModel.setVerificationMethod(kUsePermanentPassword);
      }
      var state = await bind.mainGetCommon(key: 'sindre-fixed-password');
      if (state == 'missing') {
        final ok = await bind.mainSetPermanentPasswordWithResult(password: _randomPassword());
        state = ok ? await bind.mainGetCommon(key: 'sindre-fixed-password') : 'unavailable';
      }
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
    if (_busy || bind.isOutgoingOnly()) return;
    _busy = true;
    try {
      final password = _randomPassword();
      final confirm = await showDialog<bool>(context: context, builder: (context) =>
        AlertDialog(title: const Text('更换固定密码？'),
          content: const Text('确认后旧密码失效，新密码将显示在首页。'),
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
    _state == 'ready' ? _password : _state == 'legacy' ? '已设置' : '准备中…',
    copy: _state == 'ready', edit: _state == 'ready' || _state == 'legacy' ? _change : null);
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
    if (_busy || bind.isOutgoingOnly()) return;
    setState(() { _busy = true; _error = null; });
    try {
      if (value) {
        if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword ||
            await bind.mainGetCommon(key: 'permanent-password-set') != 'true') {
          if (mounted) setState(() => _error = '请先设置固定连接密码');
          return;
        }
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-host') == 'true'
            : const ['/usr/lib/sindredesk-host/sindredesk-host', '/usr/lib/sindredesk-dual/sindredesk-dual'].contains(Platform.resolvedExecutable);
        if (!installed) {
          if (Platform.isWindows) {
            await bind.mainSetOption(key: 'stop-service', value: '');
            bind.mainGotoInstall();
          } else if (mounted) {
            setState(() => _error = '请先按 README 安装 Linux 系统服务，再从已安装目录启动 Host');
          }
          return;
        }
      }
      if (!value) {
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-host') == 'true'
            : const ['/usr/lib/sindredesk-host/sindredesk-host', '/usr/lib/sindredesk-dual/sindredesk-dual'].contains(Platform.resolvedExecutable);
        if (!installed) {
          if (mounted) setState(() => _error = '请从正式安装目录打开 Host 后操作');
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
).hasMatch(host)) return false;
  return !RegExp(r'(^|\\.)rustdesk\\.com

Widget _connectionValue(BuildContext context, String title, String value,
    {VoidCallback? edit, bool copy = true}) {
  final theme = Theme.of(context);
  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(title, style: theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant)),
    const SizedBox(height: 4),
    Row(children: [
      Expanded(child: SelectableText(value, style: theme.textTheme.headlineMedium
          ?.copyWith(fontWeight: FontWeight.w500))),
      if (edit != null)
        IconButton(tooltip: '修改密码', onPressed: edit,
          icon: const Icon(Icons.edit_outlined, size: 20)),
      if (copy)
        IconButton(tooltip: '复制', onPressed: value.isEmpty ? null :
          () => Clipboard.setData(ClipboardData(text: value)),
          icon: const Icon(Icons.copy_outlined, size: 20)),
    ]),
  ]);
}

Widget _surfaceCard(BuildContext context, Widget child,
    {EdgeInsetsGeometry padding = const EdgeInsets.all(20)}) => Container(
  padding: padding,
  decoration: BoxDecoration(
    color: Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF21242A) : Colors.white,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
  ),
  child: child,
);

String _lanIp(String value) => value.trim().split(':').first;

class SindreHome extends StatefulWidget {
  const SindreHome({super.key});

  @override
  State<SindreHome> createState() => _SindreHomeState();
}

class _SindreHomeState extends State<SindreHome> {
  final _id = TextEditingController();
  final _password = TextEditingController();
  Timer? _timer;
  Timer? _lanScanTimer;
  Timer? _recentTimer;
  bool _busy = false;
  bool _showPassword = false;
  String _lanStatus = 'unavailable';
  bool _checkingLan = false;
  Timer? _lanStatusTimer;
  String _message = '';

  bool _showHost = true;
  bool get dual => !bind.isIncomingOnly() && !bind.isOutgoingOnly();
  bool get canHost => !bind.isOutgoingOnly();
  bool get canControl => !bind.isIncomingOnly();
  bool get host => bind.isIncomingOnly() || (dual && _showHost);
  bool get configured =>
      validServer(bind.mainGetOptionSync(key: 'custom-rendezvous-server')) &&
      validPublicKey(bind.mainGetOptionSync(key: 'key'));

  @override
  void initState() {
    super.initState();
    if (canHost) {
      // 保留原生连接管理窗口，确保桌面被控者可断开会话。
      gFFI.serverModel.hideCm = false;
      unawaited(gFFI.serverModel.setApproveMode('password'));
      unawaited(gFFI.serverModel.setVerificationMethod(kUsePermanentPassword));
      unawaited(_readLanStatus());
      _lanStatusTimer = Timer.periodic(const Duration(seconds: 3), (_) => _readLanStatus());
    }
    if (canControl) {
      _scanLan();
      bind.mainLoadRecentPeers();
      _recentTimer = Timer.periodic(const Duration(seconds: 4), (_) => bind.mainLoadRecentPeers());
      _lanScanTimer = Timer.periodic(const Duration(seconds: 15), (_) => _scanLan());
    }
    if (canHost && isDesktop) {
      gFFI.serverModel.fetchID();
      _timer = Timer.periodic(const Duration(seconds: 2), (_) {
        gFFI.serverModel.fetchID();
      });
    }
  }


  @override
  void dispose() {
    _timer?.cancel();
    _id.dispose();
    _password.dispose();
    _lanScanTimer?.cancel();
    _recentTimer?.cancel();
    _lanStatusTimer?.cancel();
    super.dispose();
  }

  Future<void> _readLanStatus() async {
    if (!mounted || _checkingLan || !canHost) return;
    _checkingLan = true;
    try {
      final status = await bind.mainGetCommon(key: 'sindre-lan-status');
      if (mounted && _lanStatus != status) setState(() => _lanStatus = status);
    } catch (_) {
      if (mounted && _lanStatus != 'unavailable') setState(() => _lanStatus = 'unavailable');
    } finally {
      _checkingLan = false;
    }
  }

  Future<void> _settings() async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ServerSettings(host: host),
    );
    if (mounted) {
      setState(() { if (saved == true) _message = ''; });
    }
  }

  void _onIdChanged(String value) => setState(() => _message = '');

  void _scanLan() {
    if (!mounted || !canControl) return;
    bind.mainDiscover();
  }

  void _selectLanPeer(Peer peer) {
    if (_busy || !_isPrivateIPv4(peer.ip)) return;
    unawaited(_connect(target: peer.ip));
  }

  Future<void> _connect({String? target, bool files = false, bool ssh = false}) async {
    if (_busy || !canControl) return;
    final id = (target ?? _id.text).replaceAll(' ', '').trim();
    // 点击设备时读取对应设备的原生凭据，不误用其他设备密码。
    final password = target == null ? _password.text : '';
    if (target != null) {
      _id.text = id;
      _password.clear();
    }
    final direct = _isPrivateLanAddress(id);
    if (!direct && !RegExp(r'^[0-9]+$').hasMatch(id)) {
      setState(() => _message = '请输入连接码或局域网 IP 地址');
      return;
    }
    if (!direct && !configured) {
      setState(() => _message = '使用连接码前请在右上角配置服务器');
      return;
    }
    // 留空时由原生会话读取已保存凭据，首次连接则弹出密码输入框。
    setState(() { _busy = true; _message = ''; });
    try {
      _password.clear();
      await connect(context, direct ? _lanIp(id) : id,
        isFileTransfer: files, isTcpTunneling: ssh, forceRelay: false,
        password: password.isEmpty ? null : password);
    } catch (_) {
      if (mounted) setState(() => _message = '连接失败，请检查对方设备及连接信息');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeRecentPeer(Peer peer) async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('删除连接记录？'),
        content: const Text('将同时删除该设备已保存的密码。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ]));
    if (confirmed != true || !mounted) return;
    try {
      await bind.mainRemovePeer(id: peer.id);
      if (mounted) bind.mainLoadRecentPeers();
    } catch (_) {
      if (mounted) setState(() => _message = '删除连接记录失败');
    }
  }

  Widget _recentPanel() => AnimatedBuilder(
    animation: gFFI.recentPeersModel,
    builder: (_, __) {
      final peers = gFFI.recentPeersModel.peers.where((peer) =>
        (peer.hostname.isNotEmpty || peer.platform.isNotEmpty) &&
        (_isPrivateLanAddress(peer.id) || RegExp(r'^[0-9]+$').hasMatch(peer.id))).toList();
      if (peers.isEmpty) return const Center(child: Text('暂无连接记录'));
      return ListView.separated(
        padding: const EdgeInsets.only(bottom: 4),
        itemCount: peers.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (context, index) {
          final peer = peers[index];
          return _surfaceCard(context, ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.history),
            title: Text(peer.hostname.isEmpty ? peer.id : peer.hostname,
              maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(peer.id),
            trailing: IconButton(tooltip: '删除记录及密码',
              onPressed: _busy ? null : () => _removeRecentPeer(peer),
              icon: const Icon(Icons.close, size: 18)),
            onTap: _busy ? null : () => _connect(target: peer.id),
          ), padding: const EdgeInsets.symmetric(horizontal: 12));
        },
      );
    },
  );

  Widget _lanDiscoveryPanel() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(children: [
        const Spacer(),
        TextButton.icon(onPressed: _scanLan,
          icon: const Icon(Icons.refresh, size: 18), label: const Text('刷新设备')),
      ]),
      Expanded(child: AnimatedBuilder(
        animation: gFFI.lanPeersModel,
        builder: (context, _) {
          // 同一 IP 只显示一次，不限制发现设备数量。
          final seen = <String>{};
          final peers = gFFI.lanPeersModel.peers.where((peer) =>
              _isPrivateIPv4(peer.ip) && seen.add(peer.ip)).toList();
          if (peers.isEmpty) return const Center(child: Text('暂未发现设备'));
          return ListView.separated(
            padding: const EdgeInsets.only(bottom: 4),
            itemCount: peers.length,
            separatorBuilder: (_, __) => const SizedBox(height: 6),
            itemBuilder: (context, index) {
              final peer = peers[index];
              return _surfaceCard(context, ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.computer_outlined),
                title: Text(peer.hostname.isEmpty ? peer.id : peer.hostname,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(peer.ip),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : () => _selectLanPeer(peer),
              ), padding: const EdgeInsets.symmetric(horizontal: 12));
            },
          );
        },
      )),
    ],
  );

  Widget _hostDesktop() {
    final model = gFFI.serverModel;
    return AnimatedBuilder(
      animation: model,
      builder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _connectionValue(context, '本机连接码', model.serverId.text),
          const Divider(height: 24),
          const _FixedPasswordPanel(),
        ],
      ),
    );
  }

  Widget _connectionForm() {
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(8));
    return _surfaceCard(context, Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('连接码或 IP 地址', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        TextField(controller: _id, enabled: !_busy,
          keyboardType: TextInputType.text, textInputAction: TextInputAction.next,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.: ]'))],
          onChanged: _onIdChanged,
          decoration: InputDecoration(hintText: '输入连接码或 IP 地址',
            isDense: true, border: border)),
        const SizedBox(height: 16),
        Text('连接密码', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        TextField(controller: _password, enabled: !_busy,
          obscureText: !_showPassword, autocorrect: false, enableSuggestions: false,
          textInputAction: TextInputAction.done, onSubmitted: (_) => _connect(),
          decoration: InputDecoration(hintText: '输入密码（已保存可留空）', isDense: true, border: border,
            suffixIcon: IconButton(tooltip: _showPassword ? '隐藏密码' : '显示密码',
              onPressed: () => setState(() => _showPassword = !_showPassword),
              icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20)))),
        const SizedBox(height: 18),
        Row(children: [Expanded(child: FilledButton(style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF1769D2), foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(44),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
          onPressed: _busy ? null : _connect,
          child: Text(_busy ? '连接中…' : '连接设备'))),
        PopupMenuButton<String>(
          enabled: !_busy,
          tooltip: '其他连接方式',
          icon: const Icon(Icons.more_horiz),
          onSelected: (value) => unawaited(_connect(
            files: value == 'files', ssh: value == 'ssh')),
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'files', child: Text('文件传输')),
            if (isDesktop) const PopupMenuItem(value: 'ssh', child: Text('SSH 隧道')),
          ],
        )]),
      ]), padding: const EdgeInsets.all(16));
  }

  // TAB 导航固定，各页只有内容区域可滚动。
  Widget _client() => DefaultTabController(
    length: 3,
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const TabBar(
        labelPadding: EdgeInsets.zero,
        tabs: [
          Tab(text: '连接'),
          Tab(text: '最近连接'),
          Tab(text: '局域网设备'),
        ],
      ),
      const SizedBox(height: 10),
      if (_message.isNotEmpty)
        Padding(padding: const EdgeInsets.only(bottom: 8),
          child: Text(_message, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Theme.of(context).colorScheme.error))),
      Expanded(child: TabBarView(children: [
        SingleChildScrollView(child: _connectionForm()),
        _recentPanel(),
        _lanDiscoveryPanel(),
      ])),
    ]),
  );

  Widget _header(ThemeData theme) => Row(children: [
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(host ? '客户端（被控端）' : '控制端',
        style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
      const SizedBox(height: 2),
      Text(host ? '允许其他设备连接本机' : '连接其他设备',
        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
    ])),
    if (dual) IconButton(
      tooltip: host ? '切换到控制端' : '切换到被控端',
      icon: const Icon(Icons.swap_horiz),
      onPressed: _busy ? null : () => setState(() {
        _showHost = !_showHost;
        _message = '';
      })),
    IconButton(tooltip: '设置', onPressed: _settings, icon: const Icon(Icons.settings_outlined)),
  ]);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final background = theme.brightness == Brightness.dark
        ? const Color(0xFF17191D) : const Color(0xFFF4F6F9);
    return Scaffold(
      backgroundColor: background,
      bottomNavigationBar: host ? SafeArea(child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
        child: Row(children: [
          Expanded(child: AnimatedBuilder(animation: gFFI.serverModel, builder: (_, __) {
            final model = gFFI.serverModel;
            final connected = model.clients.any((client) => !client.disconnected);
            final stopped = isAndroid && !model.isStart;
            final bindError = _lanStatus == 'bind-error';
            final ready = _lanStatus == 'ready';
            final status = stopped ? '未启动共享' : connected ? '连接中'
                : bindError ? '局域网端口不可用' : ready ? '等待连接' : '局域网未就绪';
            return Row(children: [
              Icon(Icons.circle, size: 8, color: bindError ? colors.error : ready && !stopped ? Colors.green : colors.outline),
              const SizedBox(width: 6),
              Flexible(child: Text(status, style: theme.textTheme.bodySmall)),
            ]);
          })),
          const _LanConnectionInfo(),
        ]),
      )) : null,
      body: SafeArea(child: host
        ? SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _header(theme),
                const SizedBox(height: 16),
                _surfaceCard(context, _hostDesktop()),
                if (isAndroid) const _AndroidHostPanel(),
              ]),
            )),
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            child: Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _header(theme),
                const SizedBox(height: 4),
                Expanded(child: _client()),
              ]),
            )),
          )),
    );
  }
}

class _LanConnectionInfo extends StatefulWidget {
  const _LanConnectionInfo();

  @override
  State<_LanConnectionInfo> createState() => _LanConnectionInfoState();
}

class _LanConnectionInfoState extends State<_LanConnectionInfo> {
  Timer? _timer;
  List<String> _addresses = [];

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // 优先采用系统默认路由对应的物理网络，不按 IP 网段猜测。
  bool _virtual(String name) => RegExp(
      r'vethernet|hyper-v|wsl|docker|vbox|vmware|virtual|tailscale|zerotier|wireguard|(^|\W)(tun|tap|utun|virbr|veth|br-)',
      caseSensitive: false).hasMatch(name);

  Future<String?> _defaultAddress(List<NetworkInterface> interfaces) async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('powershell.exe', [
          '-NoProfile', '-NonInteractive', '-Command',
          r'''$physical = @(Get-NetAdapter -Physical | Where-Object Status -eq Up | Select-Object -ExpandProperty ifIndex); Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $physical -contains $_.InterfaceIndex } | Sort-Object { $_.NetIPv4Interface.InterfaceMetric } | ForEach-Object { $_.IPv4Address.IPAddress }''',
        ]).timeout(const Duration(seconds: 5));
        if (result.exitCode == 0) {
          for (final ip in result.stdout.toString().split(RegExp(r'\s+'))) {
            if (_isPrivateIPv4(ip)) return ip;
          }
        }
      } else if (Platform.isLinux) {
        final result = await Process.run('ip', ['-4', 'route', 'show', 'default'])
          .timeout(const Duration(seconds: 3));
        if (result.exitCode == 0) {
          for (final line in result.stdout.toString().split('\n')) {
            final name = RegExp(r'\bdev\s+(\S+)').firstMatch(line)?.group(1);
            if (name == null || _virtual(name)) continue;
            for (final interface in interfaces.where((item) => item.name == name)) {
              for (final address in interface.addresses) {
                if (_isPrivateIPv4(address.address)) return address.address;
              }
            }
          }
        }
      }
    } catch (_) {
      // 缺少系统命令或权限时回退到接口名称排序。
    }
    return null;
  }

  bool _refreshing = false;
  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final interfaces = (await NetworkInterface.list(type: InternetAddressType.IPv4,
          includeLoopback: false)).toList();
      int priority(NetworkInterface item) {
        if (_virtual(item.name)) return 2;
        if (RegExp(r'eth|en[opsx]|wlan|wi-fi|wifi|ethernet', caseSensitive: false)
            .hasMatch(item.name)) return 0;
        return 1;
      }
      interfaces.sort((a, b) => priority(a).compareTo(priority(b)));
      final addresses = interfaces.expand((item) => item.addresses)
          .map((address) => address.address).where(_isPrivateIPv4).toSet().toList();
      final preferred = await _defaultAddress(interfaces);
      if (preferred != null && addresses.contains(preferred)) {
        addresses.remove(preferred);
        addresses.insert(0, preferred);
      }
      if (mounted && addresses.join(',') != _addresses.join(',')) {
        setState(() => _addresses = addresses);
      }
    } catch (_) {
      // Network enumeration may be temporarily unavailable.
    } finally {
      _refreshing = false;
    }
  }

  Widget _copyable(String label, String value) => Row(children: [
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: Theme.of(context).textTheme.labelMedium),
      SelectableText(value),
    ])),
    IconButton(tooltip: '复制', onPressed: value.isEmpty ? null :
      () => Clipboard.setData(ClipboardData(text: value)), icon: const Icon(Icons.copy_outlined, size: 18)),
  ]);

  Future<void> _details() async {
    await showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: const Text('本机网络信息'), scrollable: true,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final address in _addresses) _copyable('局域网 IP', address),
        if (_addresses.isEmpty) const Text('未检测到局域网地址'),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
    ));
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: _details,
    borderRadius: BorderRadius.circular(4),
    child: Padding(padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
      child: Text(_addresses.isEmpty ? '无局域网' : _addresses.first,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant))),
  );
}

class _AndroidHostPanel extends StatefulWidget {
  const _AndroidHostPanel();

  @override
  State<_AndroidHostPanel> createState() => _AndroidHostPanelState();
}

class _AndroidHostPanelState extends State<_AndroidHostPanel> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    gFFI.serverModel.checkAndroidPermission();
    mobile.checkService();
    gFFI.serverModel.fetchID();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      gFFI.serverModel.fetchID();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider.value(
    value: gFFI.serverModel,
    child: AnimatedBuilder(animation: gFFI.serverModel, builder: (_, __) {
      final model = gFFI.serverModel;
      return Column(children: [
        if (!model.isStart) mobile.ServiceNotRunningNotification(),
        for (final client in model.clients.where((c) => !c.disconnected))
          ListTile(title: Text('会话 ${client.peerId}'),
            trailing: TextButton(onPressed: () => bind.cmCloseConnection(connId: client.id),
              child: const Text('断开连接'))),
        if (model.isStart)
          OutlinedButton(onPressed: () => model.stopService(), child: const Text('停止共享')),
        ExpansionTile(title: const Text('系统权限'), children: const [mobile.PermissionChecker()]),
      ]);
    }),
  );
}

class _ServerSettings extends StatefulWidget {
  const _ServerSettings({required this.host});
  final bool host;

  @override
  State<_ServerSettings> createState() => _ServerSettingsState();
}

class _ServerSettingsState extends State<_ServerSettings> {
  final _server = TextEditingController(
    text: bind.mainGetOptionSync(key: 'custom-rendezvous-server'));
  final _key = TextEditingController(text: bind.mainGetOptionSync(key: 'key'));
  bool _busy = false;
  String? _error;
  bool _lanCompat = bind.mainGetOptionSync(key: 'sindre-lan-compat') == 'Y';

  Future<void> _setLanCompat(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await bind.mainSetOption(key: 'sindre-lan-compat', value: enabled ? 'Y' : '');
      final saved = bind.mainGetOptionSync(key: 'sindre-lan-compat') == 'Y';
      if (mounted) setState(() {
        _lanCompat = saved;
        _error = saved == enabled ? null : '局域网兼容模式保存失败';
      });
    } catch (_) {
      if (mounted) setState(() => _error = '局域网兼容模式保存失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _server.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _clearLanTrust() async {
    if (_busy || widget.host) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('清除局域网信任记录？'),
        content: const Text('仅在确认被控设备更换时使用。下次连接将重新建立信任，请仅在可信网络操作。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('清除')),
        ]));
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final ok = await bind.mainGetCommon(key: 'sindre-clear-lan-trust');
      if (mounted) setState(() => _error = ok == 'true' ? '已清除局域网信任记录' : '清除失败');
    } catch (_) {
      if (mounted) setState(() => _error = '清除失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final server = _server.text.trim();
    final key = _key.text.trim();
    final clear = server.isEmpty && key.isEmpty;
    if (!clear && (!validServer(server) || !validPublicKey(key))) {
      setState(() => _error = '请输入有效的服务器 IPv4 / 域名及 32 字节 Base64 公钥');
      return;
    }
    setState(() { _busy = true; _error = null; });
    final oldServer = bind.mainGetOptionSync(key: 'custom-rendezvous-server');
    final oldKey = bind.mainGetOptionSync(key: 'key');
    final oldRelay = bind.mainGetOptionSync(key: 'relay-server');
    final oldApi = bind.mainGetOptionSync(key: 'api-server');
    Future<void> restore() async {
      await bind.mainSetOption(key: 'key', value: '');
      await bind.mainSetOption(key: 'custom-rendezvous-server', value: oldServer);
      await bind.mainSetOption(key: 'relay-server', value: oldRelay);
      await bind.mainSetOption(key: 'api-server', value: oldApi);
      await bind.mainSetOption(key: 'key', value: oldKey);
      if (bind.mainGetOptionSync(key: 'custom-rendezvous-server') != oldServer ||
          bind.mainGetOptionSync(key: 'key') != oldKey ||
          bind.mainGetOptionSync(key: 'relay-server') != oldRelay ||
          bind.mainGetOptionSync(key: 'api-server') != oldApi) {
        throw StateError('恢复配置未生效');
      }
    }
    try {
      // 先清空旧公钥，切换地址期间禁止新连接。
      await bind.mainSetOption(key: 'key', value: '');
      bool ok;
      if (clear) {
        await bind.mainSetOption(key: 'custom-rendezvous-server', value: '');
        await bind.mainSetOption(key: 'relay-server', value: '');
        await bind.mainSetOption(key: 'api-server', value: '');
        ok = true;
      } else {
        ok = await setServerConfig(null, null, ServerConfig(idServer: server, key: key));
      }
      if (!ok || bind.mainGetOptionSync(key: 'custom-rendezvous-server') != server ||
          bind.mainGetOptionSync(key: 'key') != key) {
        throw StateError('配置未完整保存');
      }
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _error = '保存失败');
      }
    } catch (_) {
      try {
        await restore();
        if (mounted) setState(() => _error = '保存失败，已恢复原配置');
      } catch (_) {
        if (mounted) setState(() => _error = '保存及恢复失败，请重新配置');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('设置'),
    scrollable: true,
    content: SizedBox(width: 380, child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('服务器配置（跨网络连接）'),
        TextField(controller: _server,
          decoration: const InputDecoration(labelText: '服务器 IP / 域名')),
        const SizedBox(height: 12),
        TextField(controller: _key, autocorrect: false, enableSuggestions: false,
          decoration: const InputDecoration(labelText: '服务器公钥')),
        if (_error != null) Padding(
          padding: const EdgeInsets.only(top: 12), child: Text(_error!)),
        const Divider(height: 24),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('局域网兼容模式'),
          subtitle: const Text('测试用：加密握手失败后允许非加密直连，两端均需开启'),
          value: _lanCompat,
          onChanged: _busy ? null : _setLanCompat,
        ),
        if (!widget.host) ...[
          const Divider(height: 24),
          TextButton(onPressed: _busy ? null : _clearLanTrust,
            child: const Text('清除局域网信任记录')),
        ],
        if (widget.host && DesktopAutostart.supported) ...[
          const Divider(height: 24),
          const _DesktopAutostartSwitch(),
        ],
      ],
    )),
    actions: [
      Row(children: [
        Expanded(child: Text('基于SindreDesk研发--开源且免费',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            fontSize: 10,
            fontWeight: FontWeight.normal,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ))),
        const SizedBox(width: 8),
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消')),
        const SizedBox(width: 8),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('保存')),
      ]),
    ],
  );
}


/// 永久密码验证仍由原生服务完成；只读取本机加密缓存。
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
    return List.generate(6, (_) => alphabet[random.nextInt(alphabet.length)]).join();
  }

  Future<void> _read() async {
    if (_busy || bind.isOutgoingOnly()) return;
    _busy = true;
    try {
      if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword) {
        await gFFI.serverModel.setVerificationMethod(kUsePermanentPassword);
      }
      var state = await bind.mainGetCommon(key: 'sindre-fixed-password');
      if (state == 'missing') {
        final ok = await bind.mainSetPermanentPasswordWithResult(password: _randomPassword());
        state = ok ? await bind.mainGetCommon(key: 'sindre-fixed-password') : 'unavailable';
      }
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
    if (_busy || bind.isOutgoingOnly()) return;
    _busy = true;
    try {
      final password = _randomPassword();
      final confirm = await showDialog<bool>(context: context, builder: (context) =>
        AlertDialog(title: const Text('更换固定密码？'),
          content: const Text('确认后旧密码失效，新密码将显示在首页。'),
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
    _state == 'ready' ? _password : _state == 'legacy' ? '已设置' : '准备中…',
    copy: _state == 'ready', edit: _state == 'ready' || _state == 'legacy' ? _change : null);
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
    if (_busy || bind.isOutgoingOnly()) return;
    setState(() { _busy = true; _error = null; });
    try {
      if (value) {
        if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword ||
            await bind.mainGetCommon(key: 'permanent-password-set') != 'true') {
          if (mounted) setState(() => _error = '请先设置固定连接密码');
          return;
        }
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-host') == 'true'
            : const ['/usr/lib/sindredesk-host/sindredesk-host', '/usr/lib/sindredesk-dual/sindredesk-dual'].contains(Platform.resolvedExecutable);
        if (!installed) {
          if (Platform.isWindows) {
            await bind.mainSetOption(key: 'stop-service', value: '');
            bind.mainGotoInstall();
          } else if (mounted) {
            setState(() => _error = '请先按 README 安装 Linux 系统服务，再从已安装目录启动 Host');
          }
          return;
        }
      }
      if (!value) {
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-host') == 'true'
            : const ['/usr/lib/sindredesk-host/sindredesk-host', '/usr/lib/sindredesk-dual/sindredesk-dual'].contains(Platform.resolvedExecutable);
        if (!installed) {
          if (mounted) setState(() => _error = '请从正式安装目录打开 Host 后操作');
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
, caseSensitive: false).hasMatch(host);
}

class _ServerBootstrapInfo {
  const _ServerBootstrapInfo({
    required this.publicKey,
    required this.fingerprint,
    required this.idServerPort,
    required this.relayServerPort,
  });
  final String publicKey;
  final String fingerprint;
  final int idServerPort;
  final int relayServerPort;
}

Future<_ServerBootstrapInfo> _fetchServerBootstrap(String address) async {
  final host = _stripIPv6Brackets(address);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  try {
    final uri = Uri(scheme: 'http', host: host, port: 21120, path: '/v1/server-info');
    final request = await client.getUrl(uri).timeout(const Duration(seconds: 7));
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close().timeout(const Duration(seconds: 7));
    final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 7));
    if (response.statusCode != HttpStatus.ok) {
      throw StateError('服务器信息接口返回 HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic> || decoded['schema_version'] != 1) {
      throw const FormatException('服务器信息版本不兼容');
    }
    final key = (decoded['public_key'] ?? '').toString().trim();
    final fingerprint = (decoded['fingerprint'] ?? '').toString().trim();
    final idPort = decoded['id_server_port'];
    final relayPort = decoded['relay_server_port'];
    if (!validPublicKey(key) || !fingerprint.startsWith('sha256:') ||
        idPort is! int || idPort < 1 || idPort > 65535 ||
        relayPort is! int || relayPort < 1 || relayPort > 65535) {
      throw const FormatException('服务器信息不完整或公钥无效');
    }
    return _ServerBootstrapInfo(
      publicKey: key,
      fingerprint: fingerprint,
      idServerPort: idPort,
      relayServerPort: relayPort,
    );
  } finally {
    client.close(force: true);
  }
}

Widget _connectionValue(BuildContext context, String title, String value,
    {VoidCallback? edit, bool copy = true}) {
  final theme = Theme.of(context);
  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(title, style: theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant)),
    const SizedBox(height: 4),
    Row(children: [
      Expanded(child: SelectableText(value, style: theme.textTheme.headlineMedium
          ?.copyWith(fontWeight: FontWeight.w500))),
      if (edit != null)
        IconButton(tooltip: '修改密码', onPressed: edit,
          icon: const Icon(Icons.edit_outlined, size: 20)),
      if (copy)
        IconButton(tooltip: '复制', onPressed: value.isEmpty ? null :
          () => Clipboard.setData(ClipboardData(text: value)),
          icon: const Icon(Icons.copy_outlined, size: 20)),
    ]),
  ]);
}

Widget _surfaceCard(BuildContext context, Widget child,
    {EdgeInsetsGeometry padding = const EdgeInsets.all(20)}) => Container(
  padding: padding,
  decoration: BoxDecoration(
    color: Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF21242A) : Colors.white,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
  ),
  child: child,
);

String _lanIp(String value) => value.trim().split(':').first;

class SindreHome extends StatefulWidget {
  const SindreHome({super.key});

  @override
  State<SindreHome> createState() => _SindreHomeState();
}

class _SindreHomeState extends State<SindreHome> {
  final _id = TextEditingController();
  final _password = TextEditingController();
  Timer? _timer;
  Timer? _lanScanTimer;
  Timer? _recentTimer;
  bool _busy = false;
  bool _showPassword = false;
  String _lanStatus = 'unavailable';
  bool _checkingLan = false;
  Timer? _lanStatusTimer;
  String _message = '';

  bool _showHost = true;
  bool get dual => !bind.isIncomingOnly() && !bind.isOutgoingOnly();
  bool get canHost => !bind.isOutgoingOnly();
  bool get canControl => !bind.isIncomingOnly();
  bool get host => bind.isIncomingOnly() || (dual && _showHost);
  bool get configured =>
      validServer(bind.mainGetOptionSync(key: 'custom-rendezvous-server')) &&
      validPublicKey(bind.mainGetOptionSync(key: 'key'));

  @override
  void initState() {
    super.initState();
    if (canHost) {
      // 保留原生连接管理窗口，确保桌面被控者可断开会话。
      gFFI.serverModel.hideCm = false;
      unawaited(gFFI.serverModel.setApproveMode('password'));
      unawaited(gFFI.serverModel.setVerificationMethod(kUsePermanentPassword));
      unawaited(_readLanStatus());
      _lanStatusTimer = Timer.periodic(const Duration(seconds: 3), (_) => _readLanStatus());
    }
    if (canControl) {
      _scanLan();
      bind.mainLoadRecentPeers();
      _recentTimer = Timer.periodic(const Duration(seconds: 4), (_) => bind.mainLoadRecentPeers());
      _lanScanTimer = Timer.periodic(const Duration(seconds: 15), (_) => _scanLan());
    }
    if (canHost && isDesktop) {
      gFFI.serverModel.fetchID();
      _timer = Timer.periodic(const Duration(seconds: 2), (_) {
        gFFI.serverModel.fetchID();
      });
    }
  }


  @override
  void dispose() {
    _timer?.cancel();
    _id.dispose();
    _password.dispose();
    _lanScanTimer?.cancel();
    _recentTimer?.cancel();
    _lanStatusTimer?.cancel();
    super.dispose();
  }

  Future<void> _readLanStatus() async {
    if (!mounted || _checkingLan || !canHost) return;
    _checkingLan = true;
    try {
      final status = await bind.mainGetCommon(key: 'sindre-lan-status');
      if (mounted && _lanStatus != status) setState(() => _lanStatus = status);
    } catch (_) {
      if (mounted && _lanStatus != 'unavailable') setState(() => _lanStatus = 'unavailable');
    } finally {
      _checkingLan = false;
    }
  }

  Future<void> _settings() async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ServerSettings(host: host),
    );
    if (mounted) {
      setState(() { if (saved == true) _message = ''; });
    }
  }

  void _onIdChanged(String value) => setState(() => _message = '');

  void _scanLan() {
    if (!mounted || !canControl) return;
    bind.mainDiscover();
  }

  void _selectLanPeer(Peer peer) {
    if (_busy || !_isPrivateIPv4(peer.ip)) return;
    unawaited(_connect(target: peer.ip));
  }

  Future<void> _connect({String? target, bool files = false, bool ssh = false}) async {
    if (_busy || !canControl) return;
    final id = (target ?? _id.text).replaceAll(' ', '').trim();
    // 点击设备时读取对应设备的原生凭据，不误用其他设备密码。
    final password = target == null ? _password.text : '';
    if (target != null) {
      _id.text = id;
      _password.clear();
    }
    final direct = _isPrivateLanAddress(id);
    if (!direct && !RegExp(r'^[0-9]+$').hasMatch(id)) {
      setState(() => _message = '请输入连接码或局域网 IP 地址');
      return;
    }
    if (!direct && !configured) {
      setState(() => _message = '使用连接码前请在右上角配置服务器');
      return;
    }
    // 留空时由原生会话读取已保存凭据，首次连接则弹出密码输入框。
    setState(() { _busy = true; _message = ''; });
    try {
      _password.clear();
      await connect(context, direct ? _lanIp(id) : id,
        isFileTransfer: files, isTcpTunneling: ssh, forceRelay: false,
        password: password.isEmpty ? null : password);
    } catch (_) {
      if (mounted) setState(() => _message = '连接失败，请检查对方设备及连接信息');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeRecentPeer(Peer peer) async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('删除连接记录？'),
        content: const Text('将同时删除该设备已保存的密码。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ]));
    if (confirmed != true || !mounted) return;
    try {
      await bind.mainRemovePeer(id: peer.id);
      if (mounted) bind.mainLoadRecentPeers();
    } catch (_) {
      if (mounted) setState(() => _message = '删除连接记录失败');
    }
  }

  Widget _recentPanel() => AnimatedBuilder(
    animation: gFFI.recentPeersModel,
    builder: (_, __) {
      final peers = gFFI.recentPeersModel.peers.where((peer) =>
        (peer.hostname.isNotEmpty || peer.platform.isNotEmpty) &&
        (_isPrivateLanAddress(peer.id) || RegExp(r'^[0-9]+$').hasMatch(peer.id))).toList();
      if (peers.isEmpty) return const Center(child: Text('暂无连接记录'));
      return ListView.separated(
        padding: const EdgeInsets.only(bottom: 4),
        itemCount: peers.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (context, index) {
          final peer = peers[index];
          return _surfaceCard(context, ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.history),
            title: Text(peer.hostname.isEmpty ? peer.id : peer.hostname,
              maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(peer.id),
            trailing: IconButton(tooltip: '删除记录及密码',
              onPressed: _busy ? null : () => _removeRecentPeer(peer),
              icon: const Icon(Icons.close, size: 18)),
            onTap: _busy ? null : () => _connect(target: peer.id),
          ), padding: const EdgeInsets.symmetric(horizontal: 12));
        },
      );
    },
  );

  Widget _lanDiscoveryPanel() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(children: [
        const Spacer(),
        TextButton.icon(onPressed: _scanLan,
          icon: const Icon(Icons.refresh, size: 18), label: const Text('刷新设备')),
      ]),
      Expanded(child: AnimatedBuilder(
        animation: gFFI.lanPeersModel,
        builder: (context, _) {
          // 同一 IP 只显示一次，不限制发现设备数量。
          final seen = <String>{};
          final peers = gFFI.lanPeersModel.peers.where((peer) =>
              _isPrivateIPv4(peer.ip) && seen.add(peer.ip)).toList();
          if (peers.isEmpty) return const Center(child: Text('暂未发现设备'));
          return ListView.separated(
            padding: const EdgeInsets.only(bottom: 4),
            itemCount: peers.length,
            separatorBuilder: (_, __) => const SizedBox(height: 6),
            itemBuilder: (context, index) {
              final peer = peers[index];
              return _surfaceCard(context, ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.computer_outlined),
                title: Text(peer.hostname.isEmpty ? peer.id : peer.hostname,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(peer.ip),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : () => _selectLanPeer(peer),
              ), padding: const EdgeInsets.symmetric(horizontal: 12));
            },
          );
        },
      )),
    ],
  );

  Widget _hostDesktop() {
    final model = gFFI.serverModel;
    return AnimatedBuilder(
      animation: model,
      builder: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _connectionValue(context, '本机连接码', model.serverId.text),
          const Divider(height: 24),
          const _FixedPasswordPanel(),
        ],
      ),
    );
  }

  Widget _connectionForm() {
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(8));
    return _surfaceCard(context, Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('连接码或 IP 地址', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        TextField(controller: _id, enabled: !_busy,
          keyboardType: TextInputType.text, textInputAction: TextInputAction.next,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.: ]'))],
          onChanged: _onIdChanged,
          decoration: InputDecoration(hintText: '输入连接码或 IP 地址',
            isDense: true, border: border)),
        const SizedBox(height: 16),
        Text('连接密码', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        TextField(controller: _password, enabled: !_busy,
          obscureText: !_showPassword, autocorrect: false, enableSuggestions: false,
          textInputAction: TextInputAction.done, onSubmitted: (_) => _connect(),
          decoration: InputDecoration(hintText: '输入密码（已保存可留空）', isDense: true, border: border,
            suffixIcon: IconButton(tooltip: _showPassword ? '隐藏密码' : '显示密码',
              onPressed: () => setState(() => _showPassword = !_showPassword),
              icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20)))),
        const SizedBox(height: 18),
        Row(children: [Expanded(child: FilledButton(style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF1769D2), foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(44),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
          onPressed: _busy ? null : _connect,
          child: Text(_busy ? '连接中…' : '连接设备'))),
        PopupMenuButton<String>(
          enabled: !_busy,
          tooltip: '其他连接方式',
          icon: const Icon(Icons.more_horiz),
          onSelected: (value) => unawaited(_connect(
            files: value == 'files', ssh: value == 'ssh')),
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'files', child: Text('文件传输')),
            if (isDesktop) const PopupMenuItem(value: 'ssh', child: Text('SSH 隧道')),
          ],
        )]),
      ]), padding: const EdgeInsets.all(16));
  }

  // TAB 导航固定，各页只有内容区域可滚动。
  Widget _client() => DefaultTabController(
    length: 3,
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const TabBar(
        labelPadding: EdgeInsets.zero,
        tabs: [
          Tab(text: '连接'),
          Tab(text: '最近连接'),
          Tab(text: '局域网设备'),
        ],
      ),
      const SizedBox(height: 10),
      if (_message.isNotEmpty)
        Padding(padding: const EdgeInsets.only(bottom: 8),
          child: Text(_message, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Theme.of(context).colorScheme.error))),
      Expanded(child: TabBarView(children: [
        SingleChildScrollView(child: _connectionForm()),
        _recentPanel(),
        _lanDiscoveryPanel(),
      ])),
    ]),
  );

  Widget _header(ThemeData theme) => Row(children: [
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(host ? '客户端（被控端）' : '控制端',
        style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
      const SizedBox(height: 2),
      Text(host ? '允许其他设备连接本机' : '连接其他设备',
        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
    ])),
    if (dual) IconButton(
      tooltip: host ? '切换到控制端' : '切换到被控端',
      icon: const Icon(Icons.swap_horiz),
      onPressed: _busy ? null : () => setState(() {
        _showHost = !_showHost;
        _message = '';
      })),
    IconButton(tooltip: '设置', onPressed: _settings, icon: const Icon(Icons.settings_outlined)),
  ]);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final background = theme.brightness == Brightness.dark
        ? const Color(0xFF17191D) : const Color(0xFFF4F6F9);
    return Scaffold(
      backgroundColor: background,
      bottomNavigationBar: host ? SafeArea(child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
        child: Row(children: [
          Expanded(child: AnimatedBuilder(animation: gFFI.serverModel, builder: (_, __) {
            final model = gFFI.serverModel;
            final connected = model.clients.any((client) => !client.disconnected);
            final stopped = isAndroid && !model.isStart;
            final bindError = _lanStatus == 'bind-error';
            final ready = _lanStatus == 'ready';
            final status = stopped ? '未启动共享' : connected ? '连接中'
                : bindError ? '局域网端口不可用' : ready ? '等待连接' : '局域网未就绪';
            return Row(children: [
              Icon(Icons.circle, size: 8, color: bindError ? colors.error : ready && !stopped ? Colors.green : colors.outline),
              const SizedBox(width: 6),
              Flexible(child: Text(status, style: theme.textTheme.bodySmall)),
            ]);
          })),
          const _LanConnectionInfo(),
        ]),
      )) : null,
      body: SafeArea(child: host
        ? SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _header(theme),
                const SizedBox(height: 16),
                _surfaceCard(context, _hostDesktop()),
                if (isAndroid) const _AndroidHostPanel(),
              ]),
            )),
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            child: Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _header(theme),
                const SizedBox(height: 4),
                Expanded(child: _client()),
              ]),
            )),
          )),
    );
  }
}

class _LanConnectionInfo extends StatefulWidget {
  const _LanConnectionInfo();

  @override
  State<_LanConnectionInfo> createState() => _LanConnectionInfoState();
}

class _LanConnectionInfoState extends State<_LanConnectionInfo> {
  Timer? _timer;
  List<String> _addresses = [];

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // 优先采用系统默认路由对应的物理网络，不按 IP 网段猜测。
  bool _virtual(String name) => RegExp(
      r'vethernet|hyper-v|wsl|docker|vbox|vmware|virtual|tailscale|zerotier|wireguard|(^|\W)(tun|tap|utun|virbr|veth|br-)',
      caseSensitive: false).hasMatch(name);

  Future<String?> _defaultAddress(List<NetworkInterface> interfaces) async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('powershell.exe', [
          '-NoProfile', '-NonInteractive', '-Command',
          r'''$physical = @(Get-NetAdapter -Physical | Where-Object Status -eq Up | Select-Object -ExpandProperty ifIndex); Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $physical -contains $_.InterfaceIndex } | Sort-Object { $_.NetIPv4Interface.InterfaceMetric } | ForEach-Object { $_.IPv4Address.IPAddress }''',
        ]).timeout(const Duration(seconds: 5));
        if (result.exitCode == 0) {
          for (final ip in result.stdout.toString().split(RegExp(r'\s+'))) {
            if (_isPrivateIPv4(ip)) return ip;
          }
        }
      } else if (Platform.isLinux) {
        final result = await Process.run('ip', ['-4', 'route', 'show', 'default'])
          .timeout(const Duration(seconds: 3));
        if (result.exitCode == 0) {
          for (final line in result.stdout.toString().split('\n')) {
            final name = RegExp(r'\bdev\s+(\S+)').firstMatch(line)?.group(1);
            if (name == null || _virtual(name)) continue;
            for (final interface in interfaces.where((item) => item.name == name)) {
              for (final address in interface.addresses) {
                if (_isPrivateIPv4(address.address)) return address.address;
              }
            }
          }
        }
      }
    } catch (_) {
      // 缺少系统命令或权限时回退到接口名称排序。
    }
    return null;
  }

  bool _refreshing = false;
  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final interfaces = (await NetworkInterface.list(type: InternetAddressType.IPv4,
          includeLoopback: false)).toList();
      int priority(NetworkInterface item) {
        if (_virtual(item.name)) return 2;
        if (RegExp(r'eth|en[opsx]|wlan|wi-fi|wifi|ethernet', caseSensitive: false)
            .hasMatch(item.name)) return 0;
        return 1;
      }
      interfaces.sort((a, b) => priority(a).compareTo(priority(b)));
      final addresses = interfaces.expand((item) => item.addresses)
          .map((address) => address.address).where(_isPrivateIPv4).toSet().toList();
      final preferred = await _defaultAddress(interfaces);
      if (preferred != null && addresses.contains(preferred)) {
        addresses.remove(preferred);
        addresses.insert(0, preferred);
      }
      if (mounted && addresses.join(',') != _addresses.join(',')) {
        setState(() => _addresses = addresses);
      }
    } catch (_) {
      // Network enumeration may be temporarily unavailable.
    } finally {
      _refreshing = false;
    }
  }

  Widget _copyable(String label, String value) => Row(children: [
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: Theme.of(context).textTheme.labelMedium),
      SelectableText(value),
    ])),
    IconButton(tooltip: '复制', onPressed: value.isEmpty ? null :
      () => Clipboard.setData(ClipboardData(text: value)), icon: const Icon(Icons.copy_outlined, size: 18)),
  ]);

  Future<void> _details() async {
    await showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: const Text('本机网络信息'), scrollable: true,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final address in _addresses) _copyable('局域网 IP', address),
        if (_addresses.isEmpty) const Text('未检测到局域网地址'),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
    ));
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: _details,
    borderRadius: BorderRadius.circular(4),
    child: Padding(padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
      child: Text(_addresses.isEmpty ? '无局域网' : _addresses.first,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant))),
  );
}

class _AndroidHostPanel extends StatefulWidget {
  const _AndroidHostPanel();

  @override
  State<_AndroidHostPanel> createState() => _AndroidHostPanelState();
}

class _AndroidHostPanelState extends State<_AndroidHostPanel> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    gFFI.serverModel.checkAndroidPermission();
    mobile.checkService();
    gFFI.serverModel.fetchID();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      gFFI.serverModel.fetchID();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider.value(
    value: gFFI.serverModel,
    child: AnimatedBuilder(animation: gFFI.serverModel, builder: (_, __) {
      final model = gFFI.serverModel;
      return Column(children: [
        if (!model.isStart) mobile.ServiceNotRunningNotification(),
        for (final client in model.clients.where((c) => !c.disconnected))
          ListTile(title: Text('会话 ${client.peerId}'),
            trailing: TextButton(onPressed: () => bind.cmCloseConnection(connId: client.id),
              child: const Text('断开连接'))),
        if (model.isStart)
          OutlinedButton(onPressed: () => model.stopService(), child: const Text('停止共享')),
        ExpansionTile(title: const Text('系统权限'), children: const [mobile.PermissionChecker()]),
      ]);
    }),
  );
}

class _ServerSettings extends StatefulWidget {
  const _ServerSettings({required this.host});
  final bool host;

  @override
  State<_ServerSettings> createState() => _ServerSettingsState();
}

class _ServerSettingsState extends State<_ServerSettings> {
  final _server = TextEditingController(
    text: bind.mainGetOptionSync(key: 'custom-rendezvous-server'));
  final _key = TextEditingController(text: bind.mainGetOptionSync(key: 'key'));
  bool _busy = false;
  String? _error;
  bool _lanCompat = bind.mainGetOptionSync(key: 'sindre-lan-compat') == 'Y';

  Future<void> _setLanCompat(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await bind.mainSetOption(key: 'sindre-lan-compat', value: enabled ? 'Y' : '');
      final saved = bind.mainGetOptionSync(key: 'sindre-lan-compat') == 'Y';
      if (mounted) setState(() {
        _lanCompat = saved;
        _error = saved == enabled ? null : '局域网兼容模式保存失败';
      });
    } catch (_) {
      if (mounted) setState(() => _error = '局域网兼容模式保存失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _server.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _clearLanTrust() async {
    if (_busy || widget.host) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) =>
      AlertDialog(title: const Text('清除局域网信任记录？'),
        content: const Text('仅在确认被控设备更换时使用。下次连接将重新建立信任，请仅在可信网络操作。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('清除')),
        ]));
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final ok = await bind.mainGetCommon(key: 'sindre-clear-lan-trust');
      if (mounted) setState(() => _error = ok == 'true' ? '已清除局域网信任记录' : '清除失败');
    } catch (_) {
      if (mounted) setState(() => _error = '清除失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final server = _server.text.trim();
    final key = _key.text.trim();
    final clear = server.isEmpty && key.isEmpty;
    if (!clear && (!validServer(server) || !validPublicKey(key))) {
      setState(() => _error = '请输入有效的服务器 IPv4 / 域名及 32 字节 Base64 公钥');
      return;
    }
    setState(() { _busy = true; _error = null; });
    final oldServer = bind.mainGetOptionSync(key: 'custom-rendezvous-server');
    final oldKey = bind.mainGetOptionSync(key: 'key');
    final oldRelay = bind.mainGetOptionSync(key: 'relay-server');
    final oldApi = bind.mainGetOptionSync(key: 'api-server');
    Future<void> restore() async {
      await bind.mainSetOption(key: 'key', value: '');
      await bind.mainSetOption(key: 'custom-rendezvous-server', value: oldServer);
      await bind.mainSetOption(key: 'relay-server', value: oldRelay);
      await bind.mainSetOption(key: 'api-server', value: oldApi);
      await bind.mainSetOption(key: 'key', value: oldKey);
      if (bind.mainGetOptionSync(key: 'custom-rendezvous-server') != oldServer ||
          bind.mainGetOptionSync(key: 'key') != oldKey ||
          bind.mainGetOptionSync(key: 'relay-server') != oldRelay ||
          bind.mainGetOptionSync(key: 'api-server') != oldApi) {
        throw StateError('恢复配置未生效');
      }
    }
    try {
      // 先清空旧公钥，切换地址期间禁止新连接。
      await bind.mainSetOption(key: 'key', value: '');
      bool ok;
      if (clear) {
        await bind.mainSetOption(key: 'custom-rendezvous-server', value: '');
        await bind.mainSetOption(key: 'relay-server', value: '');
        await bind.mainSetOption(key: 'api-server', value: '');
        ok = true;
      } else {
        ok = await setServerConfig(null, null, ServerConfig(idServer: server, key: key));
      }
      if (!ok || bind.mainGetOptionSync(key: 'custom-rendezvous-server') != server ||
          bind.mainGetOptionSync(key: 'key') != key) {
        throw StateError('配置未完整保存');
      }
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _error = '保存失败');
      }
    } catch (_) {
      try {
        await restore();
        if (mounted) setState(() => _error = '保存失败，已恢复原配置');
      } catch (_) {
        if (mounted) setState(() => _error = '保存及恢复失败，请重新配置');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('设置'),
    scrollable: true,
    content: SizedBox(width: 380, child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('服务器配置（跨网络连接）'),
        TextField(controller: _server,
          decoration: const InputDecoration(labelText: '服务器 IP / 域名')),
        const SizedBox(height: 12),
        TextField(controller: _key, autocorrect: false, enableSuggestions: false,
          decoration: const InputDecoration(labelText: '服务器公钥')),
        if (_error != null) Padding(
          padding: const EdgeInsets.only(top: 12), child: Text(_error!)),
        const Divider(height: 24),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('局域网兼容模式'),
          subtitle: const Text('测试用：加密握手失败后允许非加密直连，两端均需开启'),
          value: _lanCompat,
          onChanged: _busy ? null : _setLanCompat,
        ),
        if (!widget.host) ...[
          const Divider(height: 24),
          TextButton(onPressed: _busy ? null : _clearLanTrust,
            child: const Text('清除局域网信任记录')),
        ],
        if (widget.host && DesktopAutostart.supported) ...[
          const Divider(height: 24),
          const _DesktopAutostartSwitch(),
        ],
      ],
    )),
    actions: [
      Row(children: [
        Expanded(child: Text('基于SindreDesk研发--开源且免费',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            fontSize: 10,
            fontWeight: FontWeight.normal,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ))),
        const SizedBox(width: 8),
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消')),
        const SizedBox(width: 8),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('保存')),
      ]),
    ],
  );
}


/// 永久密码验证仍由原生服务完成；只读取本机加密缓存。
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
    return List.generate(6, (_) => alphabet[random.nextInt(alphabet.length)]).join();
  }

  Future<void> _read() async {
    if (_busy || bind.isOutgoingOnly()) return;
    _busy = true;
    try {
      if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword) {
        await gFFI.serverModel.setVerificationMethod(kUsePermanentPassword);
      }
      var state = await bind.mainGetCommon(key: 'sindre-fixed-password');
      if (state == 'missing') {
        final ok = await bind.mainSetPermanentPasswordWithResult(password: _randomPassword());
        state = ok ? await bind.mainGetCommon(key: 'sindre-fixed-password') : 'unavailable';
      }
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
    if (_busy || bind.isOutgoingOnly()) return;
    _busy = true;
    try {
      final password = _randomPassword();
      final confirm = await showDialog<bool>(context: context, builder: (context) =>
        AlertDialog(title: const Text('更换固定密码？'),
          content: const Text('确认后旧密码失效，新密码将显示在首页。'),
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
    _state == 'ready' ? _password : _state == 'legacy' ? '已设置' : '准备中…',
    copy: _state == 'ready', edit: _state == 'ready' || _state == 'legacy' ? _change : null);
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
    if (_busy || bind.isOutgoingOnly()) return;
    setState(() { _busy = true; _error = null; });
    try {
      if (value) {
        if (bind.mainGetOptionSync(key: 'verification-method') != kUsePermanentPassword ||
            await bind.mainGetCommon(key: 'permanent-password-set') != 'true') {
          if (mounted) setState(() => _error = '请先设置固定连接密码');
          return;
        }
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-host') == 'true'
            : const ['/usr/lib/sindredesk-host/sindredesk-host', '/usr/lib/sindredesk-dual/sindredesk-dual'].contains(Platform.resolvedExecutable);
        if (!installed) {
          if (Platform.isWindows) {
            await bind.mainSetOption(key: 'stop-service', value: '');
            bind.mainGotoInstall();
          } else if (mounted) {
            setState(() => _error = '请先按 README 安装 Linux 系统服务，再从已安装目录启动 Host');
          }
          return;
        }
      }
      if (!value) {
        final installed = Platform.isWindows
            ? await bind.mainGetCommon(key: 'sindre-installed-host') == 'true'
            : const ['/usr/lib/sindredesk-host/sindredesk-host', '/usr/lib/sindredesk-dual/sindredesk-dual'].contains(Platform.resolvedExecutable);
        if (!installed) {
          if (mounted) setState(() => _error = '请从正式安装目录打开 Host 后操作');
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
