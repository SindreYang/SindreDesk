"""源码变换的快速回归测试，不替代跨平台构建。"""
import importlib.util
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("prepare_client", ROOT / "scripts/prepare-client.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class PrepareClientTests(unittest.TestCase):
    def test_replace_once(self):
        self.assertEqual(module.replace_once("a b", "a", "c"), "c b")
        for source in ("b", "a a"):
            with self.assertRaises(RuntimeError):
                module.replace_once(source, "a", "c")

    def test_regex_literal(self):
        self.assertEqual(module.replace_regex("a", "^a$", r"$&\\1"), r"$&\\1")

    def test_android_roles(self):
        for role in ("host", "client", "dual"):
            text = module.patch_gradle('applicationId "com.carriez.flutter_hbb"', role)
            self.assertIn(f'com.sindre.desk.{role}', text)
            self.assertIn('abiFilters "arm64-v8a"', text)

    def test_dual_role_foundation(self):
        source = (ROOT / "scripts/prepare-client.py").read_text()
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        self.assertIn('("is_outgoing_only", role == "client")', source)
        self.assertIn('choices=["host", "client", "dual"]', source)
        self.assertIn("bool get dual => !bind.isIncomingOnly() && !bind.isOutgoingOnly()", ui)
        self.assertIn("isFileTransfer: files, isTcpTunneling: ssh", ui)
        self.assertIn("if (canHost)", ui)
        self.assertIn("if (canControl)", ui)

    def test_native_guard(self):
        source = ('pub fn main_start_service() {\n}\n'
                  '        log::debug!("startService from jvm");\n')
        result = module.patch_android_native(source)
        self.assertEqual(result.count("if config::is_outgoing_only()"), 2)
        self.assertNotIn(r"\n", result)
        self.assertIn("main_start_service() {\n    if", result)

    def test_ui_single_declaration(self):
        text = (ROOT / "client/flutter/sindre_home.dart").read_text()
        self.assertEqual(text.count("class SindreHome extends"), 1)
        self.assertEqual(text.count("bool validServer("), 1)

    def test_signing_properties_escape(self):
        signing_spec = importlib.util.spec_from_file_location(
            "write_android_signing", ROOT / "scripts/write-android-signing.py")
        signing = importlib.util.module_from_spec(signing_spec)
        signing_spec.loader.exec_module(signing)
        self.assertEqual(signing.escape("a b:c=d#e!"), r"a\ b\:c\=d\#e\!")
        self.assertEqual(signing.escape("a\\b"), r"a\\b")
        self.assertEqual(signing.escape("中"), r"\u4e2d")
        self.assertEqual(signing.escape("😀"), r"\ud83d\ude00")

    def test_legacy_host_config_patch(self):
        source = "        Config::with_extension(Self::path(name))"
        result = module.patch_legacy_host_config(source)
        self.assertIn('ProjectDirs::from("", "", "SindreDesk Host")', result)
        self.assertIn("create_new(true)", result)
        self.assertIn("std::fs::hard_link(&tmp, &path)", result)
        self.assertIn("return legacy;", result)
        with self.assertRaises(RuntimeError):
            module.patch_legacy_host_config("")

    def test_desktop_service_scope(self):
        source = (ROOT / "client/flutter/desktop_autostart.dart").read_text()
        self.assertIn("--install-service", source)
        self.assertIn("--uninstall-service", source)
        self.assertNotIn("Startup", source)
        self.assertNotIn("autostart/", source)
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        self.assertIn("Random.secure()", ui)
        self.assertIn("List.generate(6,", ui)
        self.assertIn("mainSetPermanentPasswordWithResult", ui)
        self.assertIn("setVerificationMethod(kUsePermanentPassword)", ui)
        self.assertNotIn("kUseTemporaryPassword", ui)
        self.assertNotIn("mainUpdateTemporaryPassword", ui)
        unit = (ROOT / "deploy/sindredesk-host.service").read_text()
        self.assertIn("ExecStart=/usr/lib/sindredesk-host/start-sindredesk-host --service", unit)

    def test_compact_desktop_home(self):
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        self.assertIn("Widget build(BuildContext context)", ui)
        self.assertIn("bottomNavigationBar: host ? SafeArea", ui)
        self.assertIn("const _LanConnectionInfo()", ui)
        self.assertIn("FilteringTextInputFormatter.allow(RegExp(r'[0-9.: ]'))", ui)
        source = (ROOT / "scripts/prepare-client.py").read_text()
        self.assertIn("TitleBarStyle.normal", source)
        for bound in ("size", "minimumSize", "maximumSize"):
            self.assertIn(f"{bound}: const Size(420, 480)", source)
        main_patch = source.split("def patch_main", 1)[1].split("def patch_desktop_tab", 1)[0]
        self.assertIn("setResizable(false);", main_patch)
        self.assertIn("await windowManager.setMaximizable(false);", main_patch)
        self.assertNotIn("setResizable(true);", main_patch)

    def test_host_info_independent_of_server(self):
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        # Android 面板位于 Host 专属分支，Client TAB 不得包含被控入口。
        body = ui.split("body: SafeArea(child: host", 1)[1].split("class _LanConnectionInfo", 1)[0]
        host_body, client_body = body.split(": Padding(", 1)
        self.assertIn("_surfaceCard(context, _hostDesktop())", host_body)
        self.assertIn("if (isAndroid) const _AndroidHostPanel()", host_body)
        self.assertNotIn("_AndroidHostPanel()", client_body)
        self.assertIn("Expanded(child: _client())", client_body)
        android = ui.split("class _AndroidHostPanelState", 1)[1].split("class _ServerSettings", 1)[0]
        self.assertNotIn("configured", android)
        self.assertIn("gFFI.serverModel.fetchID();", android)
        self.assertIn("'本机连接码', model.serverId.text", ui)
        self.assertIn("const _FixedPasswordPanel()", ui)
        self.assertNotIn("model.serverPasswd.text", ui)
        self.assertIn("if (!model.isStart) mobile.ServiceNotRunningNotification()", android)
        source = (ROOT / "scripts/prepare-client.py").read_text()
        self.assertNotIn('Secure offline LAN mode is not available', source)
        self.assertIn('sindre_trust::check(peer, &host_key)', source)
        self.assertIn('Some(host_sign_pk)', source)
        self.assertIn('is_private()', source)
        self.assertIn('patch_rendezvous_mediator', source)
        self.assertIn('patch_lan', source)
        self.assertIn('mainDiscover', ui)
        self.assertIn('NetworkInterface.list', ui)
        self.assertIn('Incoming connections require Host role and encryption', source)


    def test_fixed_password_native_cache(self):
        source = ('pub fn main_set_permanent_password_with_result(password: String) -> bool {\n'
                  '    ui_interface::set_permanent_password_with_result(password)\n}\n'
                  'pub fn main_get_common(key: String) -> String {\n}')
        result = module.patch_fixed_password(source)
        self.assertIn('sindre_encrypt_password(&password)', result)
        self.assertIn('sindre_decrypt_password(&cipher)', result)
        # hbb_common re-exports base64 0.22, whereas Variant belongs to sodiumoxide.
        self.assertIn('hbb_common::sodiumoxide::base64::decode(cached, hbb_common::sodiumoxide::base64::Variant::Original)', result)
        self.assertIn('hbb_common::sodiumoxide::base64::encode(cipher, hbb_common::sodiumoxide::base64::Variant::Original)', result)
        self.assertNotIn('hbb_common::base64::Variant', result)
        self.assertIn('secretbox::gen_nonce()', result)
        self.assertIn('secretbox::seal', result)
        self.assertIn('secretbox::open', result)
        self.assertIn('let (secret, _) = config::Config::get_key_pair()', result)
        self.assertIn('decode_permanent_password_h1_from_storage', result)
        self.assertIn('Ok(Some(value)) if value == "N"', result)
        self.assertIn('return "unavailable".to_owned()', result)
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        self.assertIn("state == 'missing'", ui)
        self.assertIn("sindre-fixed-password", ui)
        self.assertIn("state.startsWith('ready:')", ui)

    def test_host_password_policy(self):
        source = ('fn verification_method() -> VerificationMethod {\n}\n'
                  'pub fn approve_mode() -> ApproveMode {\n}\n'
                  'pub fn hide_cm() -> bool {\n}')
        result = module.patch_host_password_policy(source)
        self.assertIn('return VerificationMethod::OnlyUsePermanentPassword;', result)
        self.assertIn('return ApproveMode::Password;', result)
        self.assertIn('return false;', result)

    def test_lan_peer_model_patch(self):
        source = '''class Peer {
  final String id;
  Peer.fromJson(Map<String, dynamic> json)
      : id = json['id'] ?? '',
        hash = json['hash'] ?? '';
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      "id": id,
      "hash": hash,
    };
  }
  Peer({
    required this.id,
  });
  bool equal(Peer other) {
    return id == other.id &&
        hash == other.hash;
  }
  factory Peer.copy(Peer other) {
    final peer = Peer(
        id: other.id,
        hash: other.hash);
    return peer;
  }
}'''
        result = module.patch_peer_model(source)
        self.assertIn("final String ip;", result)
        self.assertIn("ip = json['ip'] ?? ''", result)
        self.assertIn("ip: other.ip", result)

    def test_native_lan_security_guards(self):
        source = (ROOT / "scripts/prepare-client.py").read_text()
        self.assertIn("sindre_trust::check(peer, &host_key)", source)
        self.assertIn("Some(host_sign_pk)", source)
        self.assertIn("peer.parse::<SocketAddr>().is_ok()", source)
        self.assertIn("const LAN_DIRECT_PORT: u16", source)
        self.assertIn("let address: SocketAddr = if let Ok(ip) = peer.parse::<std::net::Ipv4Addr>()", source)
        self.assertIn("ip.to_ipv4_mapped()", source)
        self.assertIn("address.port() == LAN_DIRECT_PORT", source)
        self.assertIn("connect_tcp_local(address, None, CONNECT_TIMEOUT)", source)
        self.assertNotIn("connect_tcp_local(&address, None, CONNECT_TIMEOUT)", source)
        self.assertIn("peer_id.parse::<SocketAddr>().is_ok()", source)
        self.assertIn("host_signing_pk.into()", source)
        self.assertIn("IpAddr::V4(ip) if ip.is_private()", source)
        self.assertIn("Config::set_option(OPTION_DIRECT_SERVER.to_owned(),", source)
        self.assertIn('Config::set_option("direct-access-port".to_owned()', source)
        self.assertIn("sindre_discovery: true", source)
        self.assertNotIn("Secure offline LAN mode is not available", source)

    def test_lan_peer_data_patches(self):
        lan = '''    let sockets = send_query()?;
    let rx = spawn_wait_responses(sockets);
p.cmd == "ping"
cmd: "ping".to_owned()
cmd: "pong".to_owned()
if p.cmd == "pong" {
                                    platform: p.platform.clone(),
                                    online: true,
    let mut peers = config::LanPeers::load().peers;
    peers.iter_mut().for_each(|peer| {
        peer.online = false;
    });'''
        result = module.patch_lan(lan)
        self.assertIn("sindre_discovery: true", result)
        self.assertIn('p.cmd == "sindredesk-ping-v1"', result)
        self.assertIn('p.cmd == "sindredesk-pong-v1" && addr.port() == get_broadcast_port()', result)
        self.assertIn("Vec<config::DiscoveryPeer> = Vec::new()", result)
        query = result.split("let rx = spawn_wait_responses", 1)[0]
        self.assertIn("Ok(sockets) => sockets", query)
        self.assertIn("config::LanPeers::store(&[]);", query)
        self.assertIn('''#[cfg(feature = "flutter")]
            crate::flutter_ffi::main_load_lan_peers();''', query)
        self.assertLess(query.index("LanPeers::store"), query.index("main_load_lan_peers"))
        self.assertLess(query.index("main_load_lan_peers"), query.index("return Err(err)"))
        ui = '''pub fn discover() {
    std::thread::spawn(move || {
        allow_err!(crate::lan::discover());
    });
}
    config::LanPeers::load()
        .peers
        .iter()
        .map(|peer| {
            HashMap::<&str, String>::from_iter([
                ("platform", peer.platform.clone()),
            ])
        })'''
        result = module.patch_ui_interface(ui)
        self.assertIn("peer.online && peer.sindre_discovery", result)
        self.assertIn('("ip", ip.clone())', result)
        self.assertIn("addr.is_private()", result)
        self.assertIn("SCANNING.swap(true", result)

    def test_remember_connections(self):
        source = '''        self.remember = !config.password.is_empty();
    } else if err == LOGIN_MSG_PASSWORD_WRONG {
        lc.write().unwrap().password = Default::default();
        interface.msgbox("re-input-password", err, "Do you want to enter again?", "");'''
        result = module.patch_remember_connections(source)
        self.assertIn("self.remember = !config::is_incoming_only()", result)
        self.assertIn("saved.password == handler.password", result)
        self.assertIn("saved.password.clear()", result)
        self.assertIn("handler.save_config(saved)", result)
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text(encoding="utf-8")
        self.assertIn("bind.mainLoadRecentPeers()", ui)
        self.assertIn("gFFI.recentPeersModel", ui)
        self.assertIn("最近连接", ui)
        self.assertEqual(ui.count("Widget _client()"), 1)
        self.assertIn("Widget _client() => DefaultTabController(", ui)
        self.assertIn("length: 3,", ui)
        self.assertIn("Tab(text: '连接')", ui)
        self.assertIn("Tab(text: '最近连接')", ui)
        self.assertIn("Tab(text: '局域网设备')", ui)
        self.assertIn("Expanded(child: TabBarView(children: [", ui)
        self.assertIn("Expanded(child: _client())", ui)
        self.assertIn("ListView.separated(", ui)
        self.assertIn("seen.add(peer.ip)", ui)
        self.assertEqual(ui.count("Widget _lanDiscoveryPanel()"), 1)
        self.assertEqual(ui.count("Widget _recentPanel()"), 1)
        self.assertIn("bind.mainRemovePeer(id: peer.id)", ui)
        self.assertIn("_connect(target: peer.ip)", ui)
        self.assertIn("password: password.isEmpty ? null : password", ui)

    def test_android_icon_and_role_resources(self):
        import struct
        from tempfile import TemporaryDirectory
        with TemporaryDirectory() as tmp:
            res = Path(tmp) / "flutter/android/app/src/main/res"
            for density in ("mdpi", "hdpi", "xhdpi", "xxhdpi", "xxxhdpi"):
                (res / f"mipmap-{density}").mkdir(parents=True)
            (res / "values").mkdir()
            (res / "values/ic_launcher_background.xml").write_text("#ffffff")
            module.patch_android_icons(Path(tmp))
            for density, scale in (("mdpi", 1), ("hdpi", 1.5), ("xhdpi", 2),
                                   ("xxhdpi", 3), ("xxxhdpi", 4)):
                for name, size in (("ic_launcher", 48), ("ic_launcher_round", 48),
                                   ("ic_launcher_foreground", 108), ("ic_stat_logo", 24)):
                    png = (res / f"mipmap-{density}/{name}.png").read_bytes()
                    self.assertEqual(png[:8], bytes.fromhex("89504e470d0a1a0a"))
                    self.assertEqual(struct.unpack_from(">II", png, 16),
                                     (round(size * scale), round(size * scale)))
            self.assertIn("#1668d3", (res / "values/ic_launcher_background.xml").read_text())
        round_icon = module.android_round_rgba(48)
        self.assertEqual(round_icon[3], 0)
        self.assertEqual(round_icon[(24 * 48 + 24) * 4 + 3], 255)
        glyph = module.android_glyph_rgba(24, 1.0)
        self.assertIn(0, glyph[3::4])
        self.assertIn(255, glyph[3::4])
        self.assertTrue(all(glyph[i:i+3] == bytes((255, 255, 255))
                            for i in range(0, len(glyph), 4) if glyph[i+3]))
        manifest = '''android:label="RustDesk"
android:label="RustDesk Input"
android:roundIcon="@mipmap/ic_launcher"
            <!-- Intent for deep linking-->
            <intent-filter><data android:scheme="rustdesk" /></intent-filter>
android:name=".BootReceiver"
            android:enabled="true"
android:name=".InputService"
            android:enabled="true"
android:name=".MainService"
            android:enabled="true"
android:name=".FloatingWindowService"
            android:enabled="true"
android:name=".PermissionRequestTransparentActivity"'''
        host = module.patch_android_manifest(manifest, "host")
        client = module.patch_android_manifest(manifest, "client")
        self.assertIn("SindreDesk 被控端", host)
        self.assertIn("SindreDesk 控制端", client)
        self.assertIn('android:roundIcon="@mipmap/ic_launcher_round"', client)
        self.assertNotIn('android:scheme="rustdesk"', host)
        self.assertNotIn('android:scheme="rustdesk"', client)
        self.assertEqual(host.count('android:enabled="false"'), 0)
        self.assertEqual(client.count('android:enabled="false"'), 5)
        activity = '                "init_service" -> {'
        self.assertEqual(module.patch_android_activity(activity, "host"), activity)
        self.assertIn('activity.packageName == "com.sindre.desk.client"',
                      module.patch_android_activity(activity, "client"))


    def test_native_branding_covers_system_surfaces(self):
        android = '''const DEFAULT_NOTIFY_TITLE = "RustDesk"
        val channelName = "RustDesk Service"
        val channelDescription = "RustDesk Service Channel"
        val virtualDisplay = "RustDeskVD"
        val wakeLock = "rustdesk:wakelock"
        translate("Show RustDesk")'''
        patched = module.patch_android_kotlin_branding(android, "dual")
        for old in ("RustDesk", "rustdesk:wakelock"):
            self.assertNotIn(old, patched)
        self.assertIn('"SindreDesk"', patched)
        self.assertIn('"Show SindreDesk"', patched)
        self.assertIn('"SindreDeskVD"', patched)

        linux = '''const char* channel = "org.rustdesk.rustdesk/side_buttons";
        "org.rustdesk.rustdesk/host";
        gtk_header_bar_set_title(header_bar, "rustdesk");
        gtk_window_set_title(window, "rustdesk");'''
        patched_linux = module.patch_linux_native_branding(linux, "dual")
        self.assertNotIn("org.rustdesk.rustdesk", patched_linux)
        self.assertIn("com.sindre.desk.dual/side_buttons", patched_linux)
        self.assertIn('gtk_window_set_title(window, "SindreDesk")', patched_linux)

        resource = '''VALUE "FileDescription", "RustDesk Remote Desktop"
        VALUE "OriginalFilename", "rustdesk.exe"
        VALUE "InternalName", "rustdesk"
        VALUE "ProductName", "RustDesk"'''
        patched_resource = module.patch_windows_resource_metadata(resource, "host")
        for old in ("RustDesk", "rustdesk.exe", '"rustdesk"'):
            self.assertNotIn(old, patched_resource)
        self.assertIn('"InternalName", "SindreDeskHost"', patched_resource)
        self.assertIn('"ProductName", "SindreDesk"', patched_resource)

        helper = '''let dir = get_temp_dir().join("rustdesk-sciter");
        let dst = dir.join("rustdesk.exe");'''
        patched_helper = module.patch_windows_helper_branding(helper)
        self.assertNotIn("rustdesk-sciter", patched_helper)
        self.assertNotIn('dir.join("rustdesk.exe")', patched_helper)

    def test_server_configuration_is_single_address(self):
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        self.assertIn("_fetchServerBootstrap(server)", ui)
        self.assertIn("服务器 IP / 域名", ui)
        self.assertIn("relayServer: relayServer", ui)
        self.assertIn("key: bootstrap.publicKey", ui)
        self.assertIn("sindre-server-fingerprint", ui)
        self.assertIn("SelectableText(info.fingerprint", ui)
        self.assertIn("SindreDeskServer info", ui)
        self.assertNotIn("final _key = TextEditingController", ui)
        self.assertIn("validServer(_stripServerPort(bind.mainGetOptionSync", ui)
        self.assertEqual(ui.count("class _ServerSettings extends"), 1)

    def test_desktop_icon_format(self):
        import struct
        png, ico = module.desktop_icon_files()
        self.assertEqual(png[:8], bytes.fromhex("89504e470d0a1a0a"))
        self.assertEqual(struct.unpack_from("<HHH", ico), (0, 1, 7))
        for i in range(7):
            width, height, _, _, planes, depth, size, offset = struct.unpack_from(
                "<BBBBHHII", ico, 6 + i * 16)
            self.assertEqual(width, height)
            self.assertEqual((planes, depth), (1, 32))
            self.assertLessEqual(offset + size, len(ico))
        self.assertEqual(ico[-len(png):], png)

    def test_isolated_lan_and_diagnostics(self):
        self.assertEqual(module.LAN_DIRECT_PORT, 32118)
        self.assertEqual(module.LAN_DISCOVERY_PORT, 32119)
        self.assertIn("SINDRE_LAN_DISCOVERY_PORT", module.patch_lan_ports(
            "config::{self, RENDEZVOUS_PORT},\n(RENDEZVOUS_PORT + 3) as _\n    let socket = std::net::UdpSocket::bind(addr)?;"))
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        self.assertIn("const int _lanDirectPort = 32118", ui)
        self.assertIn("局域网端口不可用", ui)
        source = (ROOT / "scripts/prepare-client.py").read_text()
        self.assertIn("sindre_lan_status", source)
        self.assertIn("lan-tcp-bind-failed", source)
        self.assertIn("lan-invalid-host-identity", source)
        log = (ROOT / "client/native/sindre_diag.rs").read_text()
        self.assertIn("OpenOptions", log)
        workflow = (ROOT / ".github/workflows/client-build-verify.yml").read_text()
        self.assertIn("session-login-rejected", source)
        self.assertIn("lan-identity-timeout", source)
        self.assertIn("sha256sum *.apk *.exe *.deb", workflow)
        self.assertIn("--skip-portable-pack", workflow)
        self.assertIn("runner/Release/", workflow)
        self.assertIn("Build Windows EXE installer", workflow)
        self.assertNotIn("python generate.py", workflow)
        self.assertNotIn("patch_windows_portable", source)
        self.assertIn("std::env::current_exe()", log)
        self.assertIn("Config::log_path()", log)

    def test_password_only_lan(self):
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        for obsolete in ("validFingerprint", "_confirmIdentity", "_forgetIdentity", "设备指纹"):
            self.assertNotIn(obsolete, ui)
        source = (ROOT / "scripts/prepare-client.py").read_text()
        self.assertIn("sindre_trust::check(peer, &host_key)", source)
        self.assertIn("Some(host_key)", source)
        self.assertIn("Some(login_response::Union::PeerInfo(pi))", source)
        self.assertIn("sindre_trust::remember", source)
        self.assertIn("Some(host_sign_pk)", source)
        self.assertIn("if !conn.is_secured()", source)
        trust = (ROOT / "client/native/sindre_trust.rs").read_text()
        self.assertIn("fs::hard_link(&tmp, target)", trust)
        self.assertIn("create_new(true)", trust)
        self.assertIn("Ok(saved) if saved == key", trust)
        self.assertNotIn("sindre-lan-peer-fingerprint:", ui)

    def test_lan_trust_session_patch(self):
        fixture = ("    sent_close_reason: bool,\n"
                   "            sent_close_reason: false,\n"
                   "                let is_secured = peer.is_secured();\n"
                   "                    Some(login_response::Union::PeerInfo(pi)) => {")
        result = module.patch_lan_trust_session(fixture)
        self.assertIn("sindre_lan_key: Option<Vec<u8>>", result)
        self.assertIn("pk.clone()", result)
        self.assertIn("if let Some(key) = self.sindre_lan_key.take()", result)
        self.assertIn("sindre_trust::remember", result)

    def test_lan_compatibility_fallback(self):
        source = (ROOT / "scripts/prepare-client.py").read_text()
        compat = (ROOT / "client/native/sindre_lan_compat.rs").read_text()
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        self.assertIn('Config::get_option("sindre-lan-compat") == "Y"', compat)
        self.assertIn("identity_rejected || !crate::sindre_lan_compat::enabled()", source)
        self.assertIn("create_plain_lan_connection", source)
        self.assertIn("private_address(addr)", source)
        self.assertIn("Incoming connections require Host role and encryption", source)
        self.assertIn("receive_ack(&mut plain)", source)
        self.assertIn("lan-plain-fallback-ready", source)
        self.assertIn("局域网兼容模式", ui)

    def test_role_titles_and_settings_credit(self):
        source = (ROOT / "scripts/prepare-client.py").read_text()
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        self.assertIn("title: host ? '被控端' : (bind.isOutgoingOnly() ? '控制端' : 'SindreDesk')", source)
        self.assertIn("windowManager.setTitle(host ? '被控端' : (bind.isOutgoingOnly() ? '控制端' : 'SindreDesk'))", source)
        self.assertIn("Text(host ? '客户端（被控端）' : '控制端'", ui)
        self.assertIn("Expanded(child: Text('基于SindreDesk研发--开源且免费'", ui)
        self.assertIn("fontSize: 10", ui)
        for name, label in (("host-home.svg", "被控端"),
                            ("client-home.svg", "控制端"),
                            ("host-settings.svg", "基于SindreDesk研发--开源且免费")):
            self.assertIn(label, (ROOT / "docs/images" / name).read_text(encoding="utf-8"))

    def test_release_packages_only(self):
        workflow = (ROOT / ".github/workflows/client-build-verify.yml").read_text()
        publish = workflow.split("  publish:\n", 1)[1]
        self.assertIn("release/*.apk release/*.exe release/*.deb", publish)
        self.assertIn("if: github.event_name == 'release'", publish)
        for name in ("SindreDesk-linux-x64.deb", "SindreDesk-windows-x64.exe", "SindreDeskHost-windows-x64.exe", "SindreDesk-android-arm64"):
            self.assertIn(name, publish)
        self.assertIn('role: [host, dual]', workflow)
        android = workflow.split("  build_other:\n", 1)[1].split("  publish:\n", 1)[0]
        self.assertEqual(android.count("platform: android"), 1)
        self.assertIn("- role: dual", android)
        self.assertNotIn("release/*.zip", publish)

    def test_linux_desktop_package(self):
        workflow = (ROOT / ".github/workflows/client-build-verify.yml").read_text()
        script = (ROOT / "scripts/package-linux-host.sh").read_text()
        deb = (ROOT / "scripts/package-linux-desktop.sh").read_text()
        smoke = (ROOT / "scripts/smoke-linux-host.sh").read_text()
        self.assertIn("libapp.so|libflutter_linux_gtk.so) continue", script)
        self.assertIn("FLUTTER_APP_SHA256", script)
        self.assertIn("FLUTTER_ENGINE_SHA256", script)
        self.assertIn("libxdo3 | libxdo4", deb)
        self.assertIn("libxtst6", deb)
        for dependency in ("libegl1", "libegl-mesa0", "libgl1", "libgl1-mesa-dri", "libglx-mesa0"):
            self.assertIn(dependency, deb)
        self.assertIn("libEGL.so.1", workflow)
        checker = (ROOT / "scripts/check-linux-host.sh").read_text()
        self.assertIn('bash -n "$bundle/start-$APP"', checker)
        self.assertNotIn('bash -n "$bundle/start-sindredesk-host"', checker)
        self.assertIn("install -y /tmp/sindre.deb", workflow)
        self.assertIn('ubuntu: ["22.04", "24.04"]', workflow)
        self.assertIn("Invalid vm isolate snapshot seen", smoke)
        self.assertIn("bash /checks/test-x11-input.sh", workflow)
        self.assertIn("needs: [build_windows, build_other, verify_linux_desktop]", workflow)

    def test_server_settings_icon_has_accessible_button(self):
        source = (ROOT / "client" / "flutter" / "sindre_home.dart").read_text(encoding="utf-8")
        header = source.split("Widget _header(", 1)[1].split("@override", 1)[0]
        self.assertRegex(header, r"Semantics\(\s*button: true,\s*label: '设置',")
        self.assertIn("onTap: _settings", header)
        self.assertIn("onPressed: _settings", header)

    def test_server_reset_limits_scope_and_preserves_recovery(self):
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        dialog = ui.split("class _ServerSettingsState", 1)[1].split("class _FixedPasswordPanel", 1)[0]
        reset = dialog.split("Future<void> _resetServer()", 1)[1].split("Future<void> _save", 1)[0]
        self.assertIn("if (confirmed == true && mounted) await _save(reset: true);", reset)
        self.assertIn("onPressed: _busy ? null : _resetServer", dialog)
        clear = dialog.split("if (reset) {", 1)[1].split("final bootstrap", 1)[0]
        keys = ("key", "custom-rendezvous-server", "relay-server", "api-server",
                "sindre-server-address", "sindre-server-fingerprint")
        self.assertEqual(clear.count("mainSetOption"), len(keys))
        for key in keys:
            self.assertIn(f"mainSetOption(key: '{key}', value: '')", clear)
            self.assertIn(f"mainGetOptionSync(key: '{key}').isNotEmpty", clear)
        self.assertIn("await restore();", dialog)
        self.assertIn("if (!sameServer || oldKey.isEmpty)", dialog)

    def test_server_blank_save_cannot_reset_settings(self):
        ui = (ROOT / "client/flutter/sindre_home.dart").read_text()
        dialog = ui.split("class _ServerSettingsState", 1)[1].split("class _FixedPasswordPanel", 1)[0]
        save = dialog.split("Future<void> _save({bool reset = false}) async {", 1)[1]
        empty_guard = save.split("if (!reset && server.isEmpty) {", 1)[1].split("}", 1)[0]
        self.assertIn("return;", empty_guard)
        self.assertIn("清除原配置请点击「重置」", empty_guard)
        self.assertLess(save.index("if (!reset && server.isEmpty)"), save.index("if (reset)"))
        self.assertEqual(dialog.count("_save(reset: true)"), 1)
        self.assertIn("onPressed: _busy ? null : _save", dialog)

    def test_workflow_release_only(self):
        paths = sorted((ROOT / ".github/workflows").glob("*.yml"))
        self.assertEqual([p.name for p in paths], ["client-build-verify.yml", "server.yml"])
        for path in paths:
            text = path.read_text()
            self.assertIn("on:\n  release:\n    types: [published]", text)

if __name__ == "__main__":
    unittest.main()
