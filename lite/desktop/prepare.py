"""从固定 RustDesk 提交生成 Linux / Windows 双向远程协助客户端。"""
import base64
import hashlib
import ipaddress
import json
import re
import shutil
import ssl
import subprocess
import tempfile
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
REV = "6c578292e8ebbbec708b76986ba8c4bc7c509747"


def replace(path, old, new):
    value = path.read_text(encoding="utf-8")
    if value.count(old) != 1:
        raise RuntimeError(f"上游锚点变化: {path}: {old[:120]}")
    path.write_text(value.replace(old, new, 1), encoding="utf-8")


def substitute(path, pattern, new):
    value, count = re.subn(pattern, lambda m: new, path.read_text(encoding="utf-8"), flags=re.M | re.S)
    if count != 1:
        raise RuntimeError(f"上游匹配失败: {path}: {pattern}, {count}")
    path.write_text(value, encoding="utf-8")


def run(*args):
    subprocess.run(args, check=True)


def replace_text_once(text, old, new):
    if text.count(old) != 1:
        raise RuntimeError(f"Password patch anchor changed: {old[:100]}")
    return text.replace(old, new, 1)


def patch_fixed_password(text):
    text = replace_text_once(text,
        'pub fn main_set_permanent_password_with_result(password: String) -> bool {\n    ui_interface::set_permanent_password_with_result(password)\n}',
        '''fn sindre_cache_key() -> Option<hbb_common::sodiumoxide::crypto::secretbox::Key> {
    use hbb_common::{sha2::{Digest, Sha256}, sodiumoxide::crypto::secretbox};
    // Use private signing material, not the advertised public key or machine ID.
    let (secret, _) = config::Config::get_key_pair();
    if secret.len() != hbb_common::sodiumoxide::crypto::sign::SECRETKEYBYTES {
        return None;
    }
    let mut hasher = Sha256::new();
    hasher.update(b"sindredesk-local-password-cache-v1");
    hasher.update(&secret);
    secretbox::Key::from_slice(&hasher.finalize())
}

fn sindre_encrypt_password(password: &str) -> Option<Vec<u8>> {
    use hbb_common::sodiumoxide::crypto::secretbox;
    let key = sindre_cache_key()?;
    let nonce = secretbox::gen_nonce();
    let mut cipher = nonce.0.to_vec();
    cipher.extend(secretbox::seal(password.as_bytes(), &nonce, &key));
    Some(cipher)
}

fn sindre_decrypt_password(cipher: &[u8]) -> Option<Vec<u8>> {
    use hbb_common::sodiumoxide::crypto::secretbox;
    if cipher.len() < secretbox::NONCEBYTES + secretbox::MACBYTES {
        return None;
    }
    let key = sindre_cache_key()?;
    let nonce = secretbox::Nonce::from_slice(&cipher[..secretbox::NONCEBYTES])?;
    secretbox::open(&cipher[secretbox::NONCEBYTES..], &nonce, &key).ok()
}

fn sindre_password_state() -> String {
    // A failed desktop IPC query is not evidence that the password is unset.
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        match crate::ipc::get_config("permanent-password-set") {
            Ok(Some(value)) if value == "N" => return "missing".to_owned(),
            Ok(Some(value)) if value == "Y" => {},
            _ => return "unavailable".to_owned(),
        }
        if crate::ipc::sync_permanent_password_storage_from_daemon().is_err() {
            return "unavailable".to_owned();
        }
    }
    #[cfg(any(target_os = "android", target_os = "ios"))]
    if !config::Config::has_permanent_password() {
        return "missing".to_owned();
    }
    let cached = LocalConfig::get_option("sindre-fixed-password-encrypted");
    let Ok(cipher) = hbb_common::sodiumoxide::base64::decode(cached, hbb_common::sodiumoxide::base64::Variant::Original) else {
        return "legacy".to_owned();
    };
    let Some(plain) = sindre_decrypt_password(&cipher) else {
        return "legacy".to_owned();
    };
    let Ok(password) = String::from_utf8(plain) else {
        return "legacy".to_owned();
    };
    let (storage, salt) = config::Config::get_local_permanent_password_storage_and_salt();
    if !salt.is_empty() && config::decode_permanent_password_h1_from_storage(&storage)
        == Some(config::compute_permanent_password_h1(&password, &salt)) {
        return format!("ready:{}", password);
    }
    "legacy".to_owned()
}

pub fn main_set_permanent_password_with_result(password: String) -> bool {
    if password.len() < 12 {
        return false;
    }
    // Only the local GUI cache is reversible; native authentication keeps its salted hash.
    // Encryption failure must not silently fall back to plaintext.
    let Some(cipher) = sindre_encrypt_password(&password) else {
        return false;
    };
    let encoded = hbb_common::sodiumoxide::base64::encode(cipher, hbb_common::sodiumoxide::base64::Variant::Original);
    if !ui_interface::set_permanent_password_with_result(password) {
        return false;
    }
    LocalConfig::set_option("sindre-fixed-password-encrypted".to_owned(), encoded.clone());
    LocalConfig::get_option_from_file("sindre-fixed-password-encrypted") == encoded
}''')
    return replace_text_once(text, 'pub fn main_get_common(key: String) -> String {',
        '''pub fn main_get_common(key: String) -> String {
    if key == "sindre-fixed-password" {
        return sindre_password_state();
    }''')


def prepare():
    settings = json.loads((ROOT / "android/server.json").read_text(encoding="utf-8"))
    ip = str(ipaddress.IPv4Address(settings["ip"]))
    key = settings["rustdesk_key"].strip()
    if len(base64.b64decode(key, validate=True)) != 32:
        raise ValueError("无效服务端公钥")
    cert = settings["tls_certificate"].strip() + "\n"
    if hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert)).hexdigest() != settings["tls_sha256"].lower():
        raise ValueError("TLS 证书指纹不一致")
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "api.crt"
        path.write_text(cert, encoding="ascii")
        run("openssl", "verify", "-CAfile", str(path), "-verify_ip", ip, "-purpose", "sslserver", str(path))
    src = ROOT / "upstream"
    if src.exists():
        raise RuntimeError("上游工作树已存在，请使用干净的构建目录")
    run("git", "init", str(src))
    run("git", "-C", str(src), "remote", "add", "origin", "https://github.com/rustdesk/rustdesk.git")
    run("git", "-C", str(src), "fetch", "--depth", "1", "origin", REV)
    run("git", "-C", str(src), "checkout", "--detach", REV)
    run("git", "-C", str(src), "submodule", "update", "--init", "--recursive")
    config = src / "libs/hbb_common/src/config.rs"
    for name, result in (("is_incoming_only", "false"), ("is_outgoing_only", "false"),
                         ("is_disable_ab", "true"), ("is_disable_account", "true")):
        substitute(config, rf"^pub fn {name}\(\) -> bool \{{\n.*?^\}}",
                   f"pub fn {name}() -> bool {{\n    {result}\n}}")
    substitute(config, r"^    pub static ref APP_NAME: RwLock<String> = [^;]+;",
               '''    pub static ref APP_NAME: RwLock<String> = RwLock::new(
        (if cfg!(target_os = "linux") { "sindredesklite" } else { "SindreDeskLite" }).to_owned());''')
    substitute(config, r"^    pub fn get_rendezvous_server\(\) -> String \{\n.*?^    \}",
               f'    pub fn get_rendezvous_server() -> String {{\n        "{ip}:22116".to_owned()\n    }}')
    substitute(config, r"^    pub fn get_rendezvous_servers\(\) -> Vec<String> \{\n.*?^    \}",
               "    pub fn get_rendezvous_servers() -> Vec<String> {\n        vec![Self::get_rendezvous_server()]\n    }")
    substitute(config, r"^pub const RENDEZVOUS_SERVERS: &\[&str\] = [^;]+;",
               f'pub const RENDEZVOUS_SERVERS: &[&str] = &["{ip}:22116"];')
    substitute(config, r"^pub const RS_PUB_KEY: &str = [^;]+;",
               f'pub const RS_PUB_KEY: &str = "{key}";')
    # Native processes need the same private-server trust before Flutter starts.
    replace(config, '    pub fn get_option(k: &str) -> String {\n        get_or(\n            &OVERWRITE_SETTINGS,',
            f'''    pub fn get_option(k: &str) -> String {{
        match k {{
            "key" => return "{key}".to_owned(),
            "custom-rendezvous-server" => return "{ip}:22116".to_owned(),
            "relay-server" => return "{ip}:22117".to_owned(),
            "allow-logon-screen-password" | "allow-deep-link-password" |
            "allow-deep-link-server-settings" | "enable-camera" | "enable-terminal" |
            "enable-tunnel" | "enable-remote-printer" | "enable-audio" => return "N".to_owned(),
            "direct-server" => return "".to_owned(),
            _ => {{}}
        }}
        get_or(
            &OVERWRITE_SETTINGS,''')
    password = src / "libs/hbb_common/src/password_security.rs"
    substitute(password, r"^pub fn approve_mode\(\) -> ApproveMode \{\n.*?^\}",
               "pub fn approve_mode() -> ApproveMode {\n    ApproveMode::Password\n}")
    substitute(password, r"^fn verification_method\(\) -> VerificationMethod \{\n.*?^\}",
               "fn verification_method() -> VerificationMethod {\n    VerificationMethod::OnlyUsePermanentPassword\n}")
    substitute(password, r"^pub fn hide_cm\(\) -> bool \{\n.*?^\}",
               "pub fn hide_cm() -> bool {\n    false\n}")
    # Do not accidentally use the upstream product's installed Windows service.
    substitute(src / "src/platform/windows.rs", r"^fn get_valid_subkey\(\) -> String \{\n.*?^\}",
               'fn get_valid_subkey() -> String {\n    get_subkey(&crate::get_app_name(), false)\n}')
    # Reuse the original SindreDesk Host native password-cache and installation hardening.
    ffi = src / "src/flutter_ffi.rs"
    ffi.write_text(patch_fixed_password(ffi.read_text(encoding="utf-8")), encoding="utf-8")
    replace(ffi, 'pub fn main_get_common(key: String) -> String {',
            '''pub fn main_get_common(key: String) -> String {
    if key == "sindre-installed-lite" {
        #[cfg(target_os = "windows")]
        return crate::platform::is_cur_exe_the_installed().to_string();
        #[cfg(not(target_os = "windows"))]
        return false.to_string();
    }''')
    windows_native = src / "src/platform/windows.rs"
    substitute(windows_native, r"^fn get_default_install_path\(\) -> String \{\n.*?^\}",
               '''fn get_default_install_path() -> String {
    let pf = get_reg_of(r"HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Windows\\CurrentVersion", "ProgramFilesDir");
    let pf = if std::path::Path::new(&pf).is_absolute() { pf } else { r"C:\\Program Files".to_owned() };
    format!(r"{}\\{}", pf, crate::get_app_name())
}''')
    replace(windows_native, "    let mut path = path.trim_end_matches('\\\\').to_owned();",
            "    let mut path = String::new();")
    linux_native = src / "src/platform/linux.rs"
    replace(linux_native, 'format!("cp -f {} {}; cp -f {} {};", src1, dst, src2, dst)',
            'format!("install -d -m 700 {} && install -m 600 {} {} && install -m 600 {} {} &&", dst, src1, dst, src2, dst)')
    replace(linux_native, '"{cp} systemctl enable {app_name}; systemctl start {app_name};"',
            '"{cp} systemctl enable {app_name} && systemctl start {app_name};"')
    # Require encryption for rendezvous connections; do not support raw IP or alternate servers.
    client = src / "src/client.rs"
    replace(client, '        let other_server = interface.get_lch().read().unwrap().other_server.clone();',
            '''        let other_server = interface.get_lch().read().unwrap().other_server.clone();
        if other_server.is_some() || hbb_common::is_ip_str(peer) || hbb_common::is_domain_port_str(peer) {
            bail!("Only the configured assistance server is supported");
        }''')
    # The upstream direct-IP branches occur before other_server; reject at the connection entry.
    replace(client, '        if config::is_incoming_only() {\n            bail!("Incoming only mode");\n        }',
            '''        if config::is_incoming_only() || hbb_common::is_ip_str(peer) || hbb_common::is_domain_port_str(peer) {
            bail!("Only device IDs on the configured assistance server are supported");
        }''')
    replace(src / "src/server.rs", "    Connection::start(addr, stream, id, Arc::downgrade(&server), meta).await;",
            '''    if !stream.is_secured() {
        bail!("Encrypted peer connection required");
    }
    Connection::start(addr, stream, id, Arc::downgrade(&server), meta).await;''')
    # Separate local discovery from original RustDesk; discovery is not authentication.
    lan = src / "src/lan.rs"
    replace(lan, "config::{self, RENDEZVOUS_PORT},", "config,")
    replace(lan, "(RENDEZVOUS_PORT + 3) as _", "32129")
    replace(lan, 'if p.cmd == "ping"\n                            && config::option2bool(',
            '''if p.cmd == "ping"
                            && matches!(addr.ip(), IpAddr::V4(ip) if ip.is_private())
                            && !config::option2bool("stop-service", &Config::get_option("stop-service"))
                            && config::option2bool(''')
    replace(lan, 'if p.cmd == "pong" {',
            'if p.cmd == "pong" && matches!(addr.ip(), IpAddr::V4(ip) if ip.is_private()) {')
    replace(lan, '            ipv4s.push(ipv4.addr.clone());',
            '            if ipv4.addr.is_private() { ipv4s.push(ipv4.addr); }')
    replace(lan, '    ipv4s.push(Ipv4Addr::UNSPECIFIED); // for robustness',
            '    // Do not broadcast on public interfaces.')
    replace(lan, 'IpAddr, Ipv4Addr, SocketAddr,', 'IpAddr, SocketAddr,')
    replace(lan, '    let mut last_recv_time = Instant::now();',
            '    let started = Instant::now();\n    let mut last_recv_time = started;')
    replace(lan, 'if last_recv_time.elapsed().as_millis() > 3_000 {',
            'if started.elapsed().as_millis() > 3_000 || last_recv_time.elapsed().as_millis() > 3_000 {')
    replace(src / "src/rendezvous_mediator.rs",
            "let start_lan_listening = crate::platform::is_installed();",
            "let start_lan_listening = true;")
    replace(src / "src/ui_interface.rs",
            "config::LanPeers::load()\n        .peers\n        .iter()\n        .map(|peer| {",
            "config::LanPeers::load()\n        .peers\n        .iter()\n        .filter(|peer| peer.online)\n        .map(|peer| {")
    # Fail closed when peer authentication cannot establish encryption.
    replace(client, '                return Ok(option_pk);', '                bail!("Verified peer identity required");')
    replace(client, '        Ok(option_pk)\n    }',
            '        if !conn.is_secured() { bail!("Encrypted peer handshake required"); }\n        Ok(option_pk)\n    }')
    flutter = src / "flutter"
    dest = flutter / "lib/sindre_lite"
    dest.mkdir()
    # Identical four-digit registration and TLS validation implementation on both clients.
    android = (ROOT / "android/lite_home.dart").read_text(encoding="utf-8")
    registry = android.split("class LiteHome extends StatefulWidget", 1)[0]
    begin = registry.index("/// 只在受信任")
    (dest / "registry.dart").write_text(
        "import 'dart:convert';\nimport 'dart:io';\nimport 'dart:math';\nimport 'package:path_provider/path_provider.dart';\nimport 'lite_config.dart';\n\n" + registry[begin:], encoding="utf-8")
    shutil.copy2(ROOT / "desktop/lite_home.dart", dest / "lite_home.dart")
    shutil.copy2(ROOT / "desktop/desktop_autostart.dart", dest / "desktop_autostart.dart")
    (dest / "lite_config.dart").write_text(
        f"const liteServerIp = {json.dumps(ip)};\n"
        f"const liteCertificate = {json.dumps(cert)};\n", encoding="utf-8")
    main = flutter / "lib/main.dart"
    replace(main, "  await initEnv(kAppTypeMain);\n  checkUpdate();\n  // trigger connection status updater",
            "  await initEnv(kAppTypeMain);\n  // trigger connection status updater")
    replace(main, "    bind.pluginSyncUi(syncTo: kAppTypeMain);\n    bind.pluginListReload();", "")
    replace(main, "  await Future.wait([gFFI.abModel.loadCache(), gFFI.groupModel.loadCache()]);\n  gFFI.userModel.refreshCurrentUser();\n  runApp(App());\n\n  bool? alwaysOnTop;", "  runApp(App());\n\n  bool? alwaysOnTop;")
    replace(main, "    final handledByUniLinks = await initUniLinks();\n    debugPrint(\"handled by uni links: $handledByUniLinks\");\n    if (handledByUniLinks || handleUriLink(cmdArgs: kBootArgs)) {",
            "    if (false) {")
    replace(main, ": bind.mainGetAppNameSync(),", ': "在一起",')
    tab = flutter / "lib/desktop/pages/desktop_tab_page.dart"
    replace(tab, "import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';",
            "import 'package:flutter_hbb/sindre_lite/lite_home.dart';")
    replace(tab, "page: DesktopHomePage(", "page: DesktopLiteHome(")
    replace(tab, "offstage: bind.isIncomingOnly() || bind.isDisableSettings(),", "offstage: true,")
    replace(flutter / "lib/desktop/widgets/tabbar_widget.dart",
            '"RustDesk",\n                              style: TextStyle(fontSize: 13),',
            '"在一起",\n                              style: TextStyle(fontSize: 13),')
    common = flutter / "lib/common.dart"
    replace(common, "String getWindowName({WindowType? overrideType}) {\n  final name = bind.mainGetAppNameSync();",
            'String getWindowName({WindowType? overrideType}) {\n  const name = "在一起";')
    replace(common, "Widget loadLogo() => const _Logo();",
            'Widget loadLogo() => Image.asset("assets/icon.png", width: 60, height: 60);')
    replace(src / "src/lang.rs", "        s\n    };", '''        if name != "powered_by_me" {
            s = s.replace("SindreDeskLite", "在一起").replace("sindredesklite", "在一起");
            s = s.replace("RustDesk", "在一起");
        }
        s
    };''')
    image = Image.open(ROOT / "android/icon.webp").convert("RGB")
    for name in ("icon", "logo", "logo_light", "logo_dark"):
        image.save(flutter / f"assets/{name}.png")
    image.save(flutter / "assets/icon.ico", sizes=[(16,16),(32,32),(48,48),(64,64),(128,128)])
    shutil.copyfile(flutter / "assets/icon.ico", flutter / "windows/runner/resources/app_icon.ico")
    (flutter / "assets/icon.svg").write_text(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" rx="14" fill="#318DF1"/><path d="M32 51 13 32C0 12 24 5 32 21 40 5 64 12 51 32Z" fill="#fff"/></svg>', encoding="utf-8")
    replace(flutter / "windows/CMakeLists.txt", 'set(BINARY_NAME "rustdesk")', 'set(BINARY_NAME "SindreDeskLite")')
    replace(flutter / "linux/CMakeLists.txt", 'set(BINARY_NAME "rustdesk")', 'set(BINARY_NAME "sindredesklite")')
    replace(flutter / "linux/CMakeLists.txt", 'set(APPLICATION_ID "com.carriez.flutter_hbb")',
            'set(APPLICATION_ID "com.sindre.desk.lite")')
    rc = flutter / "windows/runner/Runner.rc"
    for old, new in (('VALUE "FileDescription", "RustDesk Remote Desktop"', 'VALUE "FileDescription", "在一起"'),
                     ('VALUE "OriginalFilename", "rustdesk.exe"', 'VALUE "OriginalFilename", "SindreDeskLite.exe"'),
                     ('VALUE "InternalName", "rustdesk"', 'VALUE "InternalName", "SindreDeskLite"'),
                     ('VALUE "ProductName", "RustDesk"', 'VALUE "ProductName", "在一起"')):
        replace(rc, old, new)
    linux = flutter / "linux/my_application.cc"
    substitute(linux, r"^  // try setting icon for rustdesk, which uses the system cache\n.*?^  // Use a header bar",
               '''  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", NULL);
  if (executable != NULL) {
    g_autofree gchar* directory = g_path_get_dirname(executable);
    g_autofree gchar* icon_path = g_build_filename(directory, "data", "flutter_assets",
        "assets", "icon.png", NULL);
    gtk_window_set_icon_from_file(window, icon_path, NULL);
  }
  // Use a header bar''')
    replace(linux, 'gtk_header_bar_set_title(header_bar, "rustdesk");', 'gtk_header_bar_set_title(header_bar, "在一起");')
    replace(linux, 'gtk_window_set_title(window, "rustdesk");', 'gtk_window_set_title(window, "在一起");')
    print("在一起桌面源码准备完成；远控和文件传输继续使用原生授权窗口。")


if __name__ == "__main__":
    prepare()
