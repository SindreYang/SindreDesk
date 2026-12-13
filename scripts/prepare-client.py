"""从固定上游源码生成独立角色工作树；不直接修改上游仓库。"""
import argparse
import re
import struct
import zlib
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
UPSTREAM = "https://github.com/rustdesk/rustdesk.git"
REVISION = "6c578292e8ebbbec708b76986ba8c4bc7c509747"
LAN_DIRECT_PORT = 32118
LAN_DISCOVERY_PORT = 32119


def git(path, *args):
    subprocess.run(["git", "-C", str(path), *args], check=True)


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise RuntimeError(f"上游匹配失败: {old[:100]!r}")
    return text.replace(old, new, 1)


def replace_regex(text, pattern, replacement):
    text, count = re.subn(pattern, lambda _: replacement, text, flags=re.M | re.S)
    if count != 1:
        raise RuntimeError(f"上游函数匹配失败: {pattern!r}, count={count}")
    return text


def patch(path, transform):
    text = path.read_text(encoding="utf-8")
    path.write_text(transform(text), encoding="utf-8")


def patch_config(text, role):
    host = role == "host"
    name = "SindreDesk Host" if host else "SindreDesk Client" if role == "client" else "SindreDesk"
    for function, value in [
        ("is_incoming_only", host),
        ("is_outgoing_only", role == "client"),
        ("is_disable_ab", True),
        ("is_disable_account", True),
    ]:
        text = replace_regex(text, rf"^pub fn {function}\(\) -> bool \{{\n.*?^\}}",
                             f"pub fn {function}() -> bool {{\n    {str(value).lower()}\n}}")
    # Desktop Host native service/process names must match actual executable names.
    app_name = ('''    pub static ref APP_NAME: RwLock<String> = RwLock::new(
        (if cfg!(target_os = "windows") { "SindreDeskHost" }
        else if cfg!(target_os = "linux") { "sindredesk-host" }
        else { "SindreDesk Host" }).to_owned());''' if host else
        '''    pub static ref APP_NAME: RwLock<String> = RwLock::new(
        (if cfg!(target_os = "windows") { "SindreDeskDual" }
        else if cfg!(target_os = "linux") { "sindredesk-dual" }
        else { "SindreDesk" }).to_owned());''' if role == "dual" else
        f'    pub static ref APP_NAME: RwLock<String> = RwLock::new("{name}".to_owned());')
    text = replace_regex(text,
        r'^    pub static ref APP_NAME: RwLock<String> = [^;]+;', app_name)
    if host:
        text = patch_legacy_host_config(text)
    # 禁止旧配置、EXE 文件名及公共服务器自动回退；空配置仅使用不可用的本地端口。
    text = replace_regex(text,
        r'^    pub fn get_rendezvous_server\(\) -> String \{\n.*?^    \}',
        '''    pub fn get_rendezvous_server() -> String {
        let server = Self::get_option("custom-rendezvous-server");
        let key = Self::get_option("key");
        if server.trim().is_empty() || key.trim().is_empty()
            || server.to_ascii_lowercase().contains("rustdesk.com") {
            return "127.0.0.1:0".to_owned();
        }
        if server.contains(':') { server } else { format!("{server}:{RENDEZVOUS_PORT}") }
    }''')
    text = replace_regex(text,
        r'^    pub fn get_rendezvous_servers\(\) -> Vec<String> \{\n.*?^    \}',
        '''    pub fn get_rendezvous_servers() -> Vec<String> {
        vec![Self::get_rendezvous_server()]
    }''')
    text = replace_regex(text, r'^pub const RENDEZVOUS_SERVERS: &\[&str\] = [^;]+;',
                         'pub const RENDEZVOUS_SERVERS: &[&str] = &["127.0.0.1:0"];')
    text = replace_once(text, 'pub const RELAY_PORT: i32 = 21117;',
        f'pub const RELAY_PORT: i32 = 21117;\npub const SINDRE_LAN_DIRECT_PORT: u16 = {LAN_DIRECT_PORT};\npub const SINDRE_LAN_DISCOVERY_PORT: u16 = {LAN_DISCOVERY_PORT};')
    text = replace_once(text, "pub struct DiscoveryPeer {",
        'pub struct DiscoveryPeer {\n    #[serde(default)]\n    pub sindre_discovery: bool,')
    return text


def patch_legacy_host_config(text):
    # Migrate only the two native configuration files in the current account.
    # The old files remain untouched, and a new existing config is never overwritten.
    return replace_once(text,
        '        Config::with_extension(Self::path(name))',
        '''        let path = Config::with_extension(Self::path(name));
        #[cfg(any(target_os = "windows", target_os = "linux"))]
        if (suffix.is_empty() || suffix == "2") && !path.exists() {
            if let Some(project) = directories_next::ProjectDirs::from("", "", "SindreDesk Host") {
                let legacy = Config::with_extension(
                    patch(project.config_dir().to_path_buf()).join(format!("SindreDesk Host{suffix}"))
                );
                if legacy != path && std::fs::symlink_metadata(&legacy)
                    .map(|m| m.file_type().is_file()).unwrap_or(false) {
                    if let Some(parent) = path.parent() {
                        let tmp = parent.join(format!(".sindre-migrate-{:016x}", rand::random::<u64>()));
                        let result = (|| -> std::io::Result<()> {
                            std::fs::create_dir_all(parent)?;
                            let mut options = std::fs::OpenOptions::new();
                            options.write(true).create_new(true);
                            #[cfg(unix)]
                            {
                                use std::os::unix::fs::OpenOptionsExt;
                                options.mode(0o600);
                            }
                            let mut output = options.open(&tmp)?;
                            let copied = (|| -> std::io::Result<()> {
                                std::io::copy(&mut std::fs::File::open(&legacy)?, &mut output)?;
                                output.sync_all()?;
                                Ok(())
                            })();
                            drop(output);
                            let linked = copied.and_then(|_| std::fs::hard_link(&tmp, &path));
                            let _ = std::fs::remove_file(&tmp);
                            linked
                        })();
                        if result.is_err() && !path.exists() {
                            // Do not lose the old machine identity when migration fails.
                            log::warn!("SindreDesk Host config migration deferred");
                            return legacy;
                        }
                    }
                }
            }
        }
        path''')


def patch_host_password_policy(text):
    text = replace_once(text, 'fn verification_method() -> VerificationMethod {',
        '''fn verification_method() -> VerificationMethod {
    if !crate::config::is_outgoing_only() {
        return VerificationMethod::OnlyUsePermanentPassword;
    }''')
    text = replace_once(text, 'pub fn approve_mode() -> ApproveMode {',
        '''pub fn approve_mode() -> ApproveMode {
    if !crate::config::is_outgoing_only() {
        return ApproveMode::Password;
    }''')
    return replace_once(text, 'pub fn hide_cm() -> bool {',
        '''pub fn hide_cm() -> bool {
    if !crate::config::is_outgoing_only() {
        return false;
    }''')


def patch_fixed_password(text):
    text = replace_once(text,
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
    if config::is_outgoing_only() {
        return "unavailable".to_owned();
    }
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
    if config::is_outgoing_only() || password.is_empty() {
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
    return replace_once(text, 'pub fn main_get_common(key: String) -> String {',
        '''pub fn main_get_common(key: String) -> String {
    if key == "sindre-fixed-password" {
        return sindre_password_state();
    }''')


def patch_client(text):
    text = replace_once(text, '    net::SocketAddr,', '    net::{IpAddr, SocketAddr},')
    text = replace_once(text,
        '        if config::is_incoming_only() {\n            bail!("Incoming only mode");\n        }\n        // to-do: remember the port for each peer, so that we can retry easier\n        if hbb_common::is_ip_str(peer) {\n            return Ok((\n                (\n                    connect_tcp_local(check_port(peer, RELAY_PORT + 1), None, CONNECT_TIMEOUT)\n                        .await?,\n                    true,\n                    None,\n                    None,\n                    "TCP",\n                ),\n                (0, "".to_owned()),\n                false,\n            ));\n        }\n        // Allow connect to {domain}:{port}\n        if hbb_common::is_domain_port_str(peer) {\n            return Ok((\n                (\n                    connect_tcp_local(peer, None, CONNECT_TIMEOUT).await?,\n                    true,\n                    None,\n                    None,\n                    "TCP",\n                ),\n                (0, "".to_owned()),\n                false,\n            ));\n        }',
        '''        if config::is_incoming_only() {
            bail!("Incoming only mode");
        }
        // Private IPv4 only. The signed handshake is mandatory. Previously
        // authenticated keys are checked before sending password authentication data.
        if hbb_common::is_ip_str(peer) || peer.parse::<SocketAddr>().is_ok() {
            // Keep the destination as a resolved SocketAddr: the socket API
            // accepts this type directly and SocketAddr::port() returns u16.
            const LAN_DIRECT_PORT: u16 = config::SINDRE_LAN_DIRECT_PORT;
            let address: SocketAddr = if let Ok(ip) = peer.parse::<std::net::Ipv4Addr>() {
                SocketAddr::new(IpAddr::V4(ip), LAN_DIRECT_PORT)
            } else {
                peer.parse()
                    .map_err(|_| anyhow!("LAN direct access requires an IPv4 address and port"))?
            };
            match address.ip() {
                IpAddr::V4(ip) if ip.is_private() && address.port() == LAN_DIRECT_PORT => {}
                _ => bail!("LAN direct access requires private IPv4 and port {}", LAN_DIRECT_PORT),
            }
            crate::sindre_diag::record("lan-connect-start", Some(address), None);
            let mut conn = connect_tcp_local(address, None, CONNECT_TIMEOUT).await
                .map_err(|err| {
                    crate::sindre_diag::record("lan-tcp-failed", Some(address), None);
                    err
                })?;
            crate::sindre_diag::record("lan-tcp-connected", Some(address), None);
            let mut identity_rejected = false;
            let attempt: ResultType<(Stream, Vec<u8>)> = async {
            let bytes = timeout(READ_TIMEOUT, conn.next())
                .await.map_err(|err| {
                    crate::sindre_diag::record("lan-identity-timeout", Some(address), None);
                    err
                })?
                .ok_or_else(|| {
                    crate::sindre_diag::record("lan-identity-peer-closed", Some(address), None);
                    anyhow!("LAN host closed before identity exchange")
                })?
                .map_err(|err| {
                    crate::sindre_diag::record("lan-identity-read-failed", Some(address), None);
                    err
                })?;
            let identity = Message::parse_from_bytes(&bytes).map_err(|err| {
                crate::sindre_diag::record("lan-invalid-protobuf", Some(address), None);
                err
            })?;
            let host_sign_pk = match identity.union {
                Some(message::Union::PublicKey(pk))
                    if pk.symmetric_value.is_empty()
                        && pk.asymmetric_value.len() == sign::PUBLICKEYBYTES =>
                {
                    sign::PublicKey(
                        pk.asymmetric_value
                            .as_ref()
                            .try_into()
                            .map_err(|_| anyhow!("Invalid LAN host signing key"))?,
                    )
                }
                _ => {
                    crate::sindre_diag::record("lan-invalid-host-identity", Some(address), None);
                    bail!("目标不是兼容的 SindreDesk Host，请检查被控端版本和局域网端口");
                }
            };
            let host_key = host_sign_pk.0.to_vec();
            if let Err(err) = crate::sindre_trust::check(peer, &host_key) {
                identity_rejected = true;
                return Err(err);
            }
            crate::sindre_diag::record("lan-identity-checked", Some(address), None);
            Self::secure_connection(peer, Vec::new(), "", &mut conn, Some(host_sign_pk)).await
                .map_err(|err| {
                    crate::sindre_diag::record("lan-encryption-failed", Some(address), None);
                    err
                })?;
            if !conn.is_secured() {
                bail!("LAN connection did not establish encryption");
            }
            crate::sindre_diag::record("lan-encryption-ready", Some(address), None);
            Ok((conn, host_key))
            }.await;
            match attempt {
                Ok((conn, host_key)) => {
                    return Ok(((conn, true, Some(host_key), None, "TCP"), (0, "".to_owned()), false));
                }
                Err(err) if identity_rejected || !crate::sindre_lan_compat::enabled() => return Err(err),
                Err(_) => {
                    crate::sindre_diag::record("lan-plain-fallback-start", Some(address), None);
                    // New TCP connection: never reuse a partially encrypted stream.
                    let mut plain = connect_tcp_local(address, None, CONNECT_TIMEOUT).await?;
                    crate::sindre_lan_compat::send_request(&mut plain).await?;
                    crate::sindre_lan_compat::receive_ack(&mut plain).await?;
                    crate::sindre_diag::record("lan-plain-fallback-ready", Some(address), None);
                    return Ok(((plain, true, None, None, "TCP"), (0, "".to_owned()), false));
                }
            }
        }
        if Config::get_option("custom-rendezvous-server").trim().is_empty()
            || key.is_empty()
            || get_rs_pk(key).is_none()
        {
            bail!("Configure the private server and valid public key for connection-code access");
        }''')
    text = replace_once(text,
        '        let res = Self::secure_connection(peer_id, signed_id_pk, key, &mut conn).await;',
        '        let res = Self::secure_connection(peer_id, signed_id_pk, key, &mut conn, None).await;')
    text = replace_once(text,
        '                            Self::secure_connection(&peer, signed_id_pk, &key, &mut conn).await?;',
        '                            Self::secure_connection(&peer, signed_id_pk, &key, &mut conn, None).await?;')
    text = replace_once(text,
        '''        key: &str,
        conn: &mut Stream,
    ) -> ResultType<Option<Vec<u8>>> {
        let rs_pk''',
        '''        key: &str,
        conn: &mut Stream,
        trusted_peer_pk: Option<sign::PublicKey>,
    ) -> ResultType<Option<Vec<u8>>> {
        let rs_pk''')
    text = replace_once(text, '        let mut sign_pk = None;\n        let mut option_pk = None;\n        if !signed_id_pk.is_empty() {',
        '        let mut sign_pk = trusted_peer_pk;\n        let mut option_pk = None;\n        if sign_pk.is_none() && !signed_id_pk.is_empty() {')
    text = replace_once(text,
        '''                        if let Ok((id, their_pk_b)) = decode_id_pk(&si.id, &sign_pk) {
                            if id == peer_id {''',
        '''                        if let Ok((id, their_pk_b)) = decode_id_pk(&si.id, &sign_pk) {
                            if id == peer_id
                                || hbb_common::is_ip_str(peer_id)
                                || peer_id.parse::<SocketAddr>().is_ok()
                            {''')
    text = replace_once(text,
        '        let other_server = interface.get_lch().read().unwrap().other_server.clone();',
        '''        let other_server = interface.get_lch().read().unwrap().other_server.clone();
        if other_server.is_some() {
            bail!("Alternate rendezvous servers are disabled");
        }''')
    text = replace_once(text, '        Ok(option_pk)\n    }',
        '''        if !conn.is_secured() {
            bail!("Encrypted peer handshake is required");
        }
        Ok(option_pk)
    }''')
    text = replace_once(text,
        '''                // send an empty message out in case server is setting up secure and waiting for first message
                conn.send(&Message::new()).await?;
                return Ok(option_pk);''',
        '''                bail!("Invalid or missing peer identity signature");''')
    return text

def patch_rendezvous_mediator(text):
    text = replace_once(text, '    net::SocketAddr,', '    net::{IpAddr, SocketAddr},')
    text = replace_once(text,
        '''        if config::is_outgoing_only() {
            loop {
                sleep(1.).await;
            }
        }''',
        '''        if config::is_outgoing_only() {
            loop {
                sleep(1.).await;
            }
        }
        // Host-only: enable local discovery; identity is checked over the TCP handshake.
        Config::set_option("enable-lan-discovery".to_owned(), "Y".to_owned());
        Config::set_option(OPTION_DIRECT_SERVER.to_owned(), "Y".to_owned());
        Config::set_option("direct-access-port".to_owned(), hbb_common::config::SINDRE_LAN_DIRECT_PORT.to_string());''')
    text = replace_once(text,
        '''        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        let start_lan_listening = crate::platform::is_installed();''',
        '''        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        let start_lan_listening = true;''')
    text = replace_once(text,
        '''            if let Ok(Ok((stream, addr))) = hbb_common::timeout(1000, l.accept()).await {
                stream.set_nodelay(true).ok();''',
        '''            if let Ok(Ok((stream, addr))) = hbb_common::timeout(1000, l.accept()).await {
                let private = match addr.ip() {
                    IpAddr::V4(ip) => ip.is_private(),
                    IpAddr::V6(ip) => ip.to_ipv4_mapped().map_or(false, |v4| v4.is_private()),
                };
                if !private {
                    log::warn!("Reject non-private direct connection from {}", addr);
                    continue;
                }
                stream.set_nodelay(true).ok();''')
    text = replace_once(text,
        '''                tokio::spawn(async move {
                    allow_err!(
                        crate::server::create_tcp_connection(
                            server,
                            hbb_common::Stream::from(stream, local_addr),
                            addr,
                            false,
                            ConnectionMeta::default(), // Direct connections don't have server-side user context.
                        )
                        .await
                    );
                });''',
        '''                tokio::spawn(async move {
                    let mut stream = hbb_common::Stream::from(stream, local_addr);
                    if crate::sindre_lan_compat::enabled() {
                        match hbb_common::timeout(1000, stream.next()).await {
                            Ok(Some(Ok(bytes))) if crate::sindre_lan_compat::is_request(&bytes) => {
                                allow_err!(crate::server::create_plain_lan_connection(server, stream, addr).await);
                                return;
                            }
                            // Normal encrypted clients wait for the server identity first.
                            Err(_) => {}
                            _ => {
                                crate::sindre_diag::record("lan-mode-request-invalid", Some(addr), None);
                                return;
                            }
                        }
                    }
                    let (_, host_signing_pk) = Config::get_key_pair();
                    let mut identity = hbb_common::message_proto::Message::new();
                    identity.set_public_key(hbb_common::message_proto::PublicKey {
                        asymmetric_value: host_signing_pk.into(),
                        ..Default::default()
                    });
                    allow_err!(async {
                        // Send the signing key for the authenticated encrypted handshake.
                        crate::sindre_diag::record("lan-host-identity-send", Some(addr), None);
                        stream.send(&identity).await?;
                        crate::server::create_tcp_connection(
                            server,
                            stream,
                            addr,
                            true,
                            ConnectionMeta::default(), // Direct connections don't have server-side user context.
                        )
                        .await
                    }.await);
                });''')
    return text


def patch_lan_status(text):
    text = replace_regex(text, r'^fn get_direct_port\(\) -> i32 \{\n.*?^\}',
        '''static SINDRE_LAN_STATUS: std::sync::atomic::AtomicU8 =
    std::sync::atomic::AtomicU8::new(0);

pub(crate) fn sindre_lan_status() -> String {
    match SINDRE_LAN_STATUS.load(std::sync::atomic::Ordering::Relaxed) {
        1 => "ready",
        2 => "bind-error",
        _ => "stopped",
    }.to_owned()
}

fn get_direct_port() -> i32 {
    i32::from(hbb_common::config::SINDRE_LAN_DIRECT_PORT)
}''')
    text = replace_once(text,
        '        if !disabled && listener.is_none() {',
        '''        if disabled {
            SINDRE_LAN_STATUS.store(0, std::sync::atomic::Ordering::Relaxed);
        }
        if !disabled && listener.is_none() {''')
    text = replace_once(text, '                    listener = Some(l);',
        '''                    listener = Some(l);
                    SINDRE_LAN_STATUS.store(1, std::sync::atomic::Ordering::Relaxed);
                    crate::sindre_diag::record("lan-tcp-listening", None, Some(port));''')
    text = replace_once(text,
        '''                    loop {
                        if port != get_direct_port() {
                            break;
                        }
                        sleep(1.).await;
                    }''',
        '''                    SINDRE_LAN_STATUS.store(2, std::sync::atomic::Ordering::Relaxed);
                    crate::sindre_diag::record("lan-tcp-bind-failed", None, Some(port));
                    sleep(3.).await;''')
    text = replace_once(text, '                listener = None;\n                continue;',
        '                listener = None;\n                SINDRE_LAN_STATUS.store(0, std::sync::atomic::Ordering::Relaxed);\n                continue;')
    return replace_once(text, '                allow_err!(super::lan::start_listening());',
        '''                loop {
                    allow_err!(super::lan::start_listening());
                    std::thread::sleep(std::time::Duration::from_secs(5));
                }''')


def patch_lan_ports(text):
    text = replace_once(text, 'config::{self, RENDEZVOUS_PORT},',
        'config::{self, SINDRE_LAN_DISCOVERY_PORT},')
    text = replace_once(text, '(RENDEZVOUS_PORT + 3) as _', 'SINDRE_LAN_DISCOVERY_PORT')
    return replace_once(text, '    let socket = std::net::UdpSocket::bind(addr)?;',
        '''    let socket = std::net::UdpSocket::bind(addr).map_err(|err| {
        crate::sindre_diag::record("lan-udp-bind-failed", Some(addr), None);
        err
    })?;
    crate::sindre_diag::record("lan-udp-listening", Some(addr), None);''')


def patch_lan_status_ipc(text):
    return replace_once(text, '                } else if name == "fingerprint" {',
        '''                } else if name == "sindre-lan-status" {
                    value = Some(crate::rendezvous_mediator::sindre_lan_status());
                } else if name == "fingerprint" {''')


def patch_lan_status_ffi(text):
    return replace_once(text, 'pub fn main_get_common(key: String) -> String {',
        '''pub fn main_get_common(key: String) -> String {
    if key == "sindre-lan-status" && !config::is_outgoing_only() {
        #[cfg(any(target_os = "android", target_os = "ios"))]
        return crate::rendezvous_mediator::sindre_lan_status();
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        return crate::ipc::get_config("sindre-lan-status")
            .ok().flatten().unwrap_or_else(|| "unavailable".to_owned());
    }''')


def patch_lan(text):
    # 发现协议与原版 RustDesk 隔离，旧缓存不作为发现结果。
    text = replace_once(text, '    let sockets = send_query()?;',
        '''    let sockets = match send_query() {
        Ok(sockets) => sockets,
        Err(err) => {
            // 网络断开或无可绑定接口时，不再显示上一个网络的设备。
            config::LanPeers::store(&[]);
            #[cfg(feature = "flutter")]
            crate::flutter_ffi::main_load_lan_peers();
            return Err(err);
        }
    };''')
    text = replace_once(text, 'p.cmd == "ping"', 'p.cmd == "sindredesk-ping-v1"')
    text = replace_once(text, 'cmd: "ping".to_owned()', 'cmd: "sindredesk-ping-v1".to_owned()')
    text = replace_once(text, 'cmd: "pong".to_owned()', 'cmd: "sindredesk-pong-v1".to_owned()')
    text = replace_once(text, 'if p.cmd == "pong" {', 'if p.cmd == "sindredesk-pong-v1" && addr.port() == get_broadcast_port() {')
    text = replace_once(text,
        '''                                    platform: p.platform.clone(),
                                    online: true,''',
        '''                                    platform: p.platform.clone(),
                                    sindre_discovery: true,
                                    online: true,''')
    return replace_once(text,
        '''    let mut peers = config::LanPeers::load().peers;
    peers.iter_mut().for_each(|peer| {
        peer.online = false;
    });''',
        '    let mut peers: Vec<config::DiscoveryPeer> = Vec::new();')


def patch_ui_interface(text):
    text = replace_once(text,
        '''    config::LanPeers::load()
        .peers
        .iter()
        .map(|peer| {
            HashMap::<&str, String>::from_iter([''',
        '''    config::LanPeers::load()
        .peers
        .iter()
        .filter(|peer| peer.online && peer.sindre_discovery)
        .flat_map(|peer| peer.ip_mac.keys().filter_map(move |ip| {
            if !ip.parse::<std::net::Ipv4Addr>().map_or(false, |addr| addr.is_private()) {
                return None;
            }
            Some(HashMap::<&str, String>::from_iter([''')
    text = replace_once(text,
        '''                ("platform", peer.platform.clone()),
            ])
        })''',
        '''                ("platform", peer.platform.clone()),
                ("ip", ip.clone()),
            ]))
        }))''')
    return replace_once(text,
        '''pub fn discover() {
    std::thread::spawn(move || {
        allow_err!(crate::lan::discover());
    });
}''',
        '''pub fn discover() {
    use std::sync::atomic::{AtomicBool, Ordering};
    static SCANNING: AtomicBool = AtomicBool::new(false);
    if SCANNING.swap(true, Ordering::AcqRel) {
        return;
    }
    std::thread::spawn(move || {
        allow_err!(crate::lan::discover());
        SCANNING.store(false, Ordering::Release);
    });
}''')


def patch_remember_connections(text):
    # 原生 handle_peer_info 在认证成功后才持久化加盐密码哈希。
    text = replace_once(text,
        '        self.remember = !config.password.is_empty();',
        '        self.remember = !config::is_incoming_only() || !config.password.is_empty();')
    return replace_once(text,
        '''    } else if err == LOGIN_MSG_PASSWORD_WRONG {
        lc.write().unwrap().password = Default::default();
        interface.msgbox("re-input-password", err, "Do you want to enter again?", "");''',
        '''    } else if err == LOGIN_MSG_PASSWORD_WRONG {
        {
            let mut handler = lc.write().unwrap();
            let mut saved = handler.load_config();
            if !config::is_incoming_only() && !saved.password.is_empty()
                && saved.password == handler.password {
                saved.password.clear();
                handler.save_config(saved);
            }
            handler.password = Default::default();
        }
        interface.msgbox("re-input-password", err, "Do you want to enter again?", "");''')



def patch_peer_model(text):
    text = replace_once(text, '  final String id;\n', '  final String id;\n  final String ip;\n')
    text = replace_once(text, "      : id = json['id'] ?? '',\n", "      : id = json['id'] ?? '',\n        ip = json['ip'] ?? '',\n")
    text = replace_once(text,
        '''    return <String, dynamic>{
      "id": id,
      "hash": hash,''',
        '''    return <String, dynamic>{
      "id": id,
      "ip": ip,
      "hash": hash,''')
    text = replace_once(text, '    required this.id,\n', "    required this.id,\n    this.ip = '',\n")
    text = replace_once(text, '    return id == other.id &&\n', '    return id == other.id &&\n        ip == other.ip &&\n')
    return replace_once(text, '        id: other.id,\n', '        id: other.id,\n        ip: other.ip,\n')


def patch_common(text):
    text = replace_regex(text, r'^pub fn get_api_server\(api: String, custom: String\) -> String \{\n.*?^\}',
                         'pub fn get_api_server(_api: String, _custom: String) -> String {\n    String::new()\n}')
    # 固定服务端配置，不读取 EXE 文件名中的旧许可证地址。
    text = replace_regex(text, r'^pub fn get_custom_rendezvous_server\(custom: String\) -> String \{\n.*?^\}',
                         'pub fn get_custom_rendezvous_server(custom: String) -> String {\n    custom\n}')
    return text


def patch_main(text):
    text = replace_once(text, 'import \'common.dart\';',
                        'import \'common.dart\';\nimport \'sindre/sindre_home.dart\';')
    text = replace_once(text, '  debugPrint("launch args: $args");\n', '')
    text = text.replace('  checkUpdate();\n', '')
    text = text.replace('  gFFI.userModel.refreshCurrentUser();\n', '')
    text = text.replace('  await Future.wait([gFFI.abModel.loadCache(), gFFI.groupModel.loadCache()]);\n', '')
    text = replace_once(text, '  if (startService) {', '  if (startService && !bind.isOutgoingOnly()) {')
    text = replace_once(text, ': HomePage(),', ': const SindreHome(),')
    text = replace_once(text,
        '''  WindowOptions windowOptions = getHiddenTitleBarWindowOptions(
      isMainWindow: true, alwaysOnTop: alwaysOnTop);''',
        '''  final host = bind.isIncomingOnly();
  final windowOptions = WindowOptions(
    size: const Size(420, 480),
    minimumSize: const Size(420, 480),
    maximumSize: const Size(420, 480),
    center: true,
    alwaysOnTop: alwaysOnTop,
    titleBarStyle: TitleBarStyle.normal,
    title: host ? '被控端' : (bind.isOutgoingOnly() ? '控制端' : 'SindreDesk'),
  );''')
    text = replace_once(text, '    await restoreWindowPosition(WindowType.Main);',
        '''    // 固定主窗口；Linux 使用窗口大小约束和自定义边框开关。
    setResizable(false);
    if (isWindows) await windowManager.setMaximizable(false);
    await windowManager.center();''')
    text = replace_once(text, '    windowManager.setTitle(getWindowName());',
        "    windowManager.setTitle(host ? '被控端' : (bind.isOutgoingOnly() ? '控制端' : 'SindreDesk'));")
    text = replace_once(text, '    // Do not use `windowManager.setResizable()` here.\n    setResizable(!bind.isIncomingOnly());\n', '')
    return text


def patch_desktop_tab(text):
    text = "import '../../sindre/sindre_home.dart';\n" + text
    text = replace_once(text, 'page: DesktopHomePage(', 'page: const SindreHome(')
    text = replace_once(text, 'offstage: bind.isIncomingOnly() || bind.isDisableSettings(),', 'offstage: true,')
    # 设置是对话框，不沿用上游标签页的窗口伸缩逻辑。
    text = replace_once(text, '''    if (bind.isIncomingOnly()) {
      tabController.onSelected = (key) {
        if (key == kTabLabelHomePage) {
          windowManager.setSize(getIncomingOnlyHomeSize());
          setResizable(false);
        } else {
          windowManager.setSize(getIncomingOnlySettingsSize());
          setResizable(true);
        }
      };
    }
''', '')
    return text


def patch_gradle(text, role):
    text = replace_once(text, 'applicationId "com.carriez.flutter_hbb"',
                        f'applicationId "com.sindre.desk.{role}"\n        ndk {{ abiFilters "arm64-v8a" }}')
    return text


def icon_rgba(size):
    """SindreDesk: blue rounded square, white monitor and connection arrow."""
    def sample(x, y):
        # Supersampled geometric drawing; independent of OS fonts and image libraries.
        dx = max(abs(x - 0.5) - 0.32, 0)
        dy = max(abs(y - 0.5) - 0.32, 0)
        if dx * dx + dy * dy > 0.13 ** 2:
            return (0, 0, 0, 0)
        blue = (22, 104, 211, 255)
        white = (255, 255, 255, 255)
        screen = 0.22 <= x <= 0.78 and 0.24 <= y <= 0.65
        edge = screen and (x < 0.29 or x > 0.71 or y < 0.31 or y > 0.58)
        stand = 0.465 <= x <= 0.535 and 0.65 <= y <= 0.76
        base = 0.34 <= x <= 0.66 and 0.74 <= y <= 0.80
        arrow = (0.36 <= x <= 0.63 and 0.415 <= y <= 0.475) or (
            0.50 <= x <= 0.65 and abs(abs(y - 0.445) - (0.65 - x)) <= 0.035)
        return white if edge or stand or base or arrow else blue

    pixels = bytearray()
    for y in range(size):
        for x in range(size):
            samples = [sample((x + (i + 0.5) / 4) / size,
                              (y + (j + 0.5) / 4) / size)
                       for i in range(4) for j in range(4)]
            alpha = sum(p[3] for p in samples)
            if alpha:
                pixels.extend([sum(p[c] * p[3] for p in samples) // alpha
                               for c in range(3)] + [round(alpha / 16)])
            else:
                pixels.extend((0, 0, 0, 0))
    return bytes(pixels)


def icon_png(size, rgba):
    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data +
                struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff))
    rows = b"".join(b"\0" + rgba[y * size * 4:(y + 1) * size * 4]
                    for y in range(size))
    return (b"\x89PNG\r\n\x1a\n" +
            chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)) +
            chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def icon_dib(size, rgba):
    stride = ((size + 31) // 32) * 4
    pixels, mask = bytearray(), bytearray()
    for y in reversed(range(size)):
        row = bytearray(stride)
        for x in range(size):
            r, g, b, a = rgba[(y * size + x) * 4:(y * size + x + 1) * 4]
            pixels.extend((b, g, r, a))
            if a == 0:
                row[x // 8] |= 0x80 >> (x % 8)
        mask.extend(row)
    header = struct.pack("<IiiHHIIiiII", 40, size, size * 2, 1, 32,
                         0, len(pixels) + len(mask), 0, 0, 0, 0)
    return header + pixels + mask


def desktop_icon_files():
    sizes = (16, 24, 32, 48, 64, 128, 256)
    data = [(size, icon_rgba(size)) for size in sizes]
    png = icon_png(256, data[-1][1])
    payloads = [icon_dib(size, rgba) if size < 256 else png
                for size, rgba in data]
    offset = 6 + 16 * len(sizes)
    directory = bytearray(struct.pack("<HHH", 0, 1, len(sizes)))
    for size, payload in zip(sizes, payloads):
        directory.extend(struct.pack("<BBBBHHII", size % 256, size % 256,
                                     0, 0, 1, 32, len(payload), offset))
        offset += len(payload)
    return png, bytes(directory) + b"".join(payloads)


def desktop_display_name(role):
    return "SindreDesk Host" if role == "host" else "SindreDesk"


def patch_windows_resource_metadata(text, role):
    app_name = "SindreDesk" + role.title()
    display = desktop_display_name(role)
    for key, old, new in [
        ("FileDescription", "RustDesk Remote Desktop", display + " Remote Desktop"),
        ("OriginalFilename", "rustdesk.exe", app_name + ".exe"),
        ("InternalName", "rustdesk", app_name),
        ("ProductName", "RustDesk", "SindreDesk"),
    ]:
        text = replace_once(text, f'VALUE "{key}", "{old}"', f'VALUE "{key}", "{new}"')
    return text


def patch_linux_native_branding(text, role):
    display = desktop_display_name(role)
    suffix = role
    text = text.replace('"org.rustdesk.rustdesk/side_buttons"',
                        f'"com.sindre.desk.{suffix}/side_buttons"')
    text = text.replace('"org.rustdesk.rustdesk/host',
                        f'"com.sindre.desk.{suffix}/host')
    text = text.replace('gtk_header_bar_set_title(header_bar, "rustdesk");',
                        f'gtk_header_bar_set_title(header_bar, "{display}");')
    text = text.replace('gtk_window_set_title(window, "rustdesk");',
                        f'gtk_window_set_title(window, "{display}");')
    return text


def patch_android_kotlin_branding(text, role):
    display = desktop_display_name(role)
    text = text.replace('"RustDesk"', f'"{display}"')
    text = text.replace('"RustDesk Service"', '"SindreDesk 服务"')
    text = text.replace('"RustDesk Service Channel"', '"SindreDesk 服务通知"')
    text = text.replace('"RustDesk is Open"', '"SindreDesk 已启动"')
    text = text.replace('"Show RustDesk"', '"Show SindreDesk"')
    text = text.replace('"RustDeskVD"', '"SindreDeskVD"')
    text = text.replace('"rustdesk:wakelock"', '"sindredesk:wakelock"')
    return text


def patch_windows_helper_branding(text):
    text = replace_once(text, '.join("rustdesk-sciter");',
        '.join(format!("{}-sciter", crate::get_app_name().to_lowercase()));')
    return replace_once(text, 'dir.join("rustdesk.exe");',
        'dir.join(format!("{}.exe", crate::get_app_name()));')


def patch_desktop_icons(source, role):
    png, ico = desktop_icon_files()
    assets = source / "flutter/assets"
    (assets / "sindredesk_icon.png").write_bytes(png)
    (assets / "sindredesk_icon.ico").write_bytes(ico)
    # Windows resource icon and runtime icon use the same original artwork.
    (source / "flutter/windows/runner/resources/app_icon.ico").write_bytes(ico)
    windows = source / "flutter/windows/runner/win32_window.cpp"
    patch(windows, lambda s: replace_once(s,
        r'icon_path += L"data\\flutter_assets\\assets\\icon.ico";',
        r'icon_path += L"data\\flutter_assets\\assets\\sindredesk_icon.ico";'))
    patch(source / "src/platform/windows.rs", lambda s: replace_once(s,
        r'const RELATIVE_ICON_PATH: &str = "data\\flutter_assets\\assets\\icon.ico";',
        r'const RELATIVE_ICON_PATH: &str = "data\\flutter_assets\\assets\\sindredesk_icon.ico";'))
    rc = source / "flutter/windows/runner/Runner.rc"
    patch(rc, lambda s: patch_windows_resource_metadata(s, role))
    linux = source / "flutter/linux/my_application.cc"
    patch(linux, lambda s: replace_regex(s,
        r'  // try setting icon for rustdesk, which uses the system cache\n.*?^  // Use a header bar',
        '''  // Use the bundled SindreDesk icon, not the installed RustDesk icon theme.
  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", NULL);
  if (executable != NULL) {
    g_autofree gchar* directory = g_path_get_dirname(executable);
    g_autofree gchar* icon_path = g_build_filename(directory, "data", "flutter_assets",
        "assets", "sindredesk_icon.png", NULL);
    gtk_window_set_icon_from_file(window, icon_path, NULL);
  }
  // Use a header bar'''))
    patch(linux, lambda s: patch_linux_native_branding(s, role))
    patch(source / "src/platform/windows.rs", patch_windows_helper_branding)
    patch(source / "flutter/lib/common.dart", lambda s: replace_once(s,
        "return Image.asset('assets/icon.png',",
        "return Image.asset('assets/sindredesk_icon.png',"))
    # 避免 Flutter 加载失败时回退到旧 RustDesk Logo。
    patch(source / "flutter/lib/common.dart", lambda s: replace_once(s,
        "'assets/icon.svg',",
        "'assets/sindredesk_icon.svg',"))
    (assets / "sindredesk_icon.svg").write_text(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
        '<rect x="5" y="5" width="90" height="90" rx="13" fill="#1668d3"/>'
        '<path d="M25 28h50v34H25zM50 62v15M34 77h32M36 44h28m-9-10 10 10-10 10" '
        'fill="none" stroke="white" stroke-width="6" stroke-linejoin="round"/>'
        '</svg>', encoding="utf-8")
    patch(source / "flutter/lib/desktop/widgets/tabbar_widget.dart", lambda s: replace_once(s,
        '"RustDesk",\n                              style: TextStyle(fontSize: 13),',
        '"SindreDesk",\n                              style: TextStyle(fontSize: 13),'))


def android_glyph_rgba(size, scale):
    """从统一图标提取白色图形，适用于 Adaptive Icon 和单色通知。"""
    inner = max(1, round(size * scale))
    original = icon_rgba(inner)
    result = bytearray(size * size * 4)
    offset = (size - inner) // 2
    for y in range(inner):
        for x in range(inner):
            red, _, _, alpha = original[(y * inner + x) * 4:(y * inner + x + 1) * 4]
            # 蓝色底为 R=22；白色图形为 R=255。保留抗锯齿透明度。
            opacity = round(max(0, red - 22) * alpha / 233)
            index = ((y + offset) * size + x + offset) * 4
            result[index:index + 4] = bytes((255, 255, 255, opacity))
    return bytes(result)


def android_round_rgba(size):
    # Android 7 的圆形图标单独生成，不能依赖系统裁剪普通图标。
    glyph = android_glyph_rgba(size, 1.0)
    result = bytearray(size * size * 4)
    for y in range(size):
        for x in range(size):
            index = (y * size + x) * 4
            # 4x4 采样圆形边缘，保证透明且抗锯齿。
            coverage = sum((x + (i + 0.5) / 4 - size / 2) ** 2 +
                           (y + (j + 0.5) / 4 - size / 2) ** 2 <= (size / 2) ** 2
                           for i in range(4) for j in range(4))
            opacity = glyph[index + 3]
            rgb = tuple((color * (255 - opacity) + 255 * opacity) // 255
                        for color in (22, 104, 211))
            result[index:index + 4] = bytes((*rgb, round(255 * coverage / 16)))
    return bytes(result)


def patch_android_icons(source):
    """完整替换 APK 资源；自适应图标使用留白的独立透明前景。"""
    res = source / "flutter/android/app/src/main/res"
    for density, factor in (("mdpi", 1), ("hdpi", 1.5), ("xhdpi", 2),
                            ("xxhdpi", 3), ("xxxhdpi", 4)):
        directory = res / f"mipmap-{density}"
        launcher_size = round(48 * factor)
        foreground_size = round(108 * factor)
        notification_size = round(24 * factor)
        launcher = icon_png(launcher_size, icon_rgba(launcher_size))
        (directory / "ic_launcher.png").write_bytes(launcher)
        (directory / "ic_launcher_round.png").write_bytes(
            icon_png(launcher_size, android_round_rgba(launcher_size)))
        (directory / "ic_launcher_foreground.png").write_bytes(
            icon_png(foreground_size, android_glyph_rgba(foreground_size, 0.80)))
        (directory / "ic_stat_logo.png").write_bytes(
            icon_png(notification_size, android_glyph_rgba(notification_size, 1.0)))
    patch(res / "values/ic_launcher_background.xml", lambda s: replace_once(
        s, "#ffffff", "#1668d3"))


def patch_android_manifest(text, role):
    label = "SindreDesk 被控端" if role == "host" else "SindreDesk 控制端" if role == "client" else "SindreDesk"
    text = replace_once(text, 'android:label="RustDesk"', f'android:label="{label}"')
    text = replace_once(text, 'android:label="RustDesk Input"', 'android:label="SindreDesk 远程触控"')
    text = replace_once(text, 'android:roundIcon="@mipmap/ic_launcher"',
                        'android:roundIcon="@mipmap/ic_launcher_round"')
    # 首页只接受手工输入/发现设备，移除原版 RustDesk 的公共 URL 处理器。
    text = replace_regex(text, r'            <!-- Intent for deep linking-->\n            <intent-filter>.*?</intent-filter>\n', '')
    if role == "client":
        # 控制端无需开启被控服务，包级禁用组件；仍保留远程控制需要的权限入口。
        for component in (".BootReceiver", ".InputService", ".MainService", ".FloatingWindowService"):
            text = replace_once(text,
                f'android:name="{component}"\n            android:enabled="true"',
                f'android:name="{component}"\n            android:enabled="false"')
        text = replace_once(text, 'android:name=".PermissionRequestTransparentActivity"',
            'android:name=".PermissionRequestTransparentActivity"\n            android:enabled="false"')
    return text


def patch_android_activity(text, role):
    if role != "client":
        return text
    return replace_once(text, '                "init_service" -> {',
        '''                "init_service" -> {
                    if (activity.packageName == "com.sindre.desk.client") {
                        result.success(false)
                        return@setMethodCallHandler
                    }''')


def patch_desktop_branding(source, role):
    suffix = role
    display = desktop_display_name(role)
    linux = source / "flutter/linux/CMakeLists.txt"
    patch(linux, lambda s: replace_once(
        replace_once(s, 'set(BINARY_NAME "rustdesk")',
                     f'set(BINARY_NAME "sindredesk-{suffix}")'),
        'set(APPLICATION_ID "com.carriez.flutter_hbb")',
        f'set(APPLICATION_ID "com.sindre.desk.{suffix}")'))
    windows = source / "flutter/windows/CMakeLists.txt"
    patch(windows, lambda s: replace_once(
        s, 'set(BINARY_NAME "rustdesk")',
        f'set(BINARY_NAME "SindreDesk{role.title()}")'))
    manifest = source / "flutter/android/app/src/main/AndroidManifest.xml"
    patch(manifest, lambda s: patch_android_manifest(s, role))
    kotlin = source / "flutter/android/app/src/main/kotlin"
    for path in kotlin.rglob("*.kt"):
        text = path.read_text(encoding="utf-8")
        text = patch_android_kotlin_branding(text, role)
        if path.name == "MainActivity.kt":
            text = patch_android_activity(text, role)
        path.write_text(text, encoding="utf-8")
    strings = source / "flutter/android/app/src/main/res/values/strings.xml"
    if strings.exists():
        patch(strings, lambda s: s.replace("RustDesk", display))


def patch_android_native(text):
    """禁止控制端通过 Flutter FFI 或 JNI 启动被控服务。"""
    text = replace_once(text, 'pub fn main_start_service() {',
        'pub fn main_start_service() {\n    if config::is_outgoing_only() { return; }')
    return replace_once(text, '        log::debug!("startService from jvm");',
        '        if config::is_outgoing_only() { return; }\n        log::debug!("startService from jvm");')


def patch_lan_trust_session(text):
    text = replace_once(text, '    sent_close_reason: bool,',
        '    sent_close_reason: bool,\n    sindre_lan_key: Option<Vec<u8>>,')
    text = replace_once(text, '            sent_close_reason: false,',
        '            sent_close_reason: false,\n            sindre_lan_key: None,')
    text = replace_once(text, '                let is_secured = peer.is_secured();',
        '''                let is_secured = peer.is_secured();
                let id = self.handler.get_id();
                self.sindre_lan_key = if is_secured && direct
                    && (id.parse::<std::net::Ipv4Addr>().is_ok()
                        || id.parse::<std::net::SocketAddrV4>().is_ok()) {
                    pk.clone()
                } else {
                    None
                };''')
    return replace_once(text,
        '                    Some(login_response::Union::PeerInfo(pi)) => {',
        '''                    Some(login_response::Union::PeerInfo(pi)) => {
                        if let Some(key) = self.sindre_lan_key.take() {
                            if crate::sindre_trust::remember(&self.handler.get_id(), &key).is_err() {
                                crate::sindre_diag::record("lan-trust-save-failed", None, None);
                                self.handler.on_error("无法保存局域网设备信任记录，连接已停止");
                                return false;
                            }
                        }''')


def patch_lan_trust_ffi(text):
    return replace_once(text, 'pub fn main_get_common(key: String) -> String {',
        '''pub fn main_get_common(key: String) -> String {
    if key == "sindre-clear-lan-trust" && !config::is_incoming_only() {
        return crate::sindre_trust::clear().is_ok().to_string();
    }''')


def patch_plain_lan_server(text):
    return replace_once(text, 'pub async fn create_tcp_connection(',
        '''// Only called by the dedicated private-IPv4 LAN listener after an explicit
// compatibility request. The normal rendezvous path still requires encryption.
pub(crate) async fn create_plain_lan_connection(
    server: ServerPtr,
    mut stream: Stream,
    addr: SocketAddr,
) -> ResultType<()> {
    if hbb_common::config::is_outgoing_only()
        || !crate::sindre_lan_compat::enabled()
        || !crate::sindre_lan_compat::private_address(addr)
    {
        bail!("LAN compatibility mode is disabled");
    }
    crate::sindre_lan_compat::send_ack(&mut stream).await?;
    crate::sindre_diag::record("lan-plain-host-session", Some(addr), None);
    let id = server.write().unwrap().get_new_id();
    Connection::start(addr, stream, id, Arc::downgrade(&server), ConnectionMeta::default()).await;
    Ok(())
}

pub async fn create_tcp_connection(''')


def prepare(source, role):
    patch(source / "libs/hbb_common/src/config.rs", lambda s: patch_config(s, role))
    patch(source / "src/client.rs", patch_client)
    patch(source / "src/client.rs", patch_remember_connections)
    patch(source / "src/client/io_loop.rs", patch_lan_trust_session)
    patch(source / "src/flutter_ffi.rs", patch_lan_trust_ffi)
    shutil.copy2(ROOT / "client/native/sindre_trust.rs", source / "src/sindre_trust.rs")
    patch(source / "src/common.rs", patch_common)
    if role != "client":
        # Do not discover or reuse a legacy RustDesk installation.
        patch(source / "src/platform/windows.rs", lambda s: replace_regex(s,
            r'^fn get_valid_subkey\(\) -> String \{\n.*?^\}',
            '''fn get_valid_subkey() -> String {
    let name = crate::get_app_name();
    let installer = get_subkey(&format!("{}_is1", name), false);
    if !get_reg_of(&installer, "InstallLocation").is_empty() { return installer; }
    get_subkey(&name, false)
}'''))
        # Resolve the protected Program Files directory from HKLM, not a user environment variable.
        patch(source / "src/platform/windows.rs", lambda s: replace_regex(s,
            r'^fn get_default_install_path\(\) -> String \{\n.*?^\}',
            '''fn get_default_install_path() -> String {
    let pf = get_reg_of(r"HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Windows\\CurrentVersion", "ProgramFilesDir");
    let pf = if std::path::Path::new(&pf).is_absolute() { pf } else { r"C:\\Program Files".to_owned() };
    format!(r"{}\\{}", pf, crate::get_app_name())
}'''))
        # Restrict the native Windows installer to its normal protected install path.
        patch(source / "src/platform/windows.rs", lambda s: replace_once(s,
            '    let mut path = path.trim_end_matches(\'\\\\\').to_owned();',
            '    let mut path = String::new();'))
        # The upstream Linux service copies both native configuration files to root.
        patch(source / "src/platform/linux.rs", lambda s: replace_once(s,
            'format!("cp -f {} {}; cp -f {} {};", src1, dst, src2, dst)',
            'format!("install -d -m 700 {} && install -m 600 {} {} && install -m 600 {} {} &&", dst, src1, dst, src2, dst)'))

    patch(source / "src/flutter_ffi.rs", patch_android_native)
    if role != "client":
        patch(source / "libs/hbb_common/src/password_security.rs", patch_host_password_policy)
        patch(source / "src/flutter_ffi.rs", patch_fixed_password)
        patch(source / "src/flutter_ffi.rs", lambda s: replace_once(s,
            'pub fn main_get_common(key: String) -> String {',
            '''pub fn main_get_common(key: String) -> String {
    if key == "sindre-installed-host" {
        #[cfg(target_os = "windows")]
        return (!config::is_outgoing_only() && crate::platform::is_cur_exe_the_installed()).to_string();
        #[cfg(not(target_os = "windows"))]
        return false.to_string();
    }'''))
        patch(source / "src/platform/linux.rs", lambda s: replace_once(s,
            '"{cp} systemctl enable {app_name}; systemctl start {app_name};"',
            '"{cp} systemctl enable {app_name} && systemctl start {app_name};"'))

    patch(source / "src/server.rs", lambda s: replace_once(s,
        '    Connection::start(addr, stream, id, Arc::downgrade(&server), meta).await;',
        '''    if hbb_common::config::is_outgoing_only() || !stream.is_secured() {
        bail!("Incoming connections require Host role and encryption");
    }
    Connection::start(addr, stream, id, Arc::downgrade(&server), meta).await;'''))
    patch(source / "src/server.rs", patch_plain_lan_server)
    shutil.copy2(ROOT / "client/native/sindre_lan_compat.rs", source / "src/sindre_lan_compat.rs")
    patch(source / "src/rendezvous_mediator.rs", patch_rendezvous_mediator)
    patch(source / "src/rendezvous_mediator.rs", patch_lan_status)
    patch(source / "src/lan.rs", patch_lan)
    patch(source / "src/lan.rs", patch_lan_ports)
    if role != "client":
        patch(source / "src/ipc.rs", patch_lan_status_ipc)
        patch(source / "src/flutter_ffi.rs", patch_lan_status_ffi)
    shutil.copy2(ROOT / "client/native/sindre_diag.rs", source / "src/sindre_diag.rs")
    patch(source / "src/lib.rs", lambda s: replace_once(s, 'mod rendezvous_mediator;', 'mod rendezvous_mediator;\nmod sindre_diag;\nmod sindre_trust;\nmod sindre_lan_compat;'))
    patch(source / "src/core_main.rs", lambda s: replace_once(s, '    hbb_common::init_log(false, &log_name);',
        '    hbb_common::init_log(false, &log_name);\n    crate::sindre_diag::record("desktop-start", None, None);'))
    patch(source / "src/server/connection.rs", lambda s: replace_once(
        replace_once(
            replace_once(s, '        self.authorized = true;',
                '        self.authorized = true;\n        crate::sindre_diag::record_session("session-authorized", self.lr.my_id.clone(), self.lr.session_id.to_string());'),
            '    async fn send_login_error<T: std::string::ToString>(&mut self, err: T) {',
            '    async fn send_login_error<T: std::string::ToString>(&mut self, err: T) {\n        crate::sindre_diag::record("session-login-rejected", None, None);'),
        'impl Drop for Connection {\n    fn drop(&mut self) {',
        'impl Drop for Connection {\n    fn drop(&mut self) {\n        if self.authorized { crate::sindre_diag::record_session("session-closed", self.lr.my_id.clone(), self.lr.session_id.to_string()); }'))
    patch(source / "src/ui_interface.rs", patch_ui_interface)
    patch(source / "flutter/lib/models/peer_model.dart", patch_peer_model)
    patch(source / "flutter/lib/main.dart", patch_main)
    patch(source / "flutter/lib/desktop/pages/desktop_tab_page.dart", patch_desktop_tab)
    # Main window uses the OS title bar; keep native remote/CM tab behavior.
    patch(source / "flutter/lib/desktop/widgets/tabbar_widget.dart", lambda s: replace_once(s,
        'if (stateGlobal.showTabBar.isTrue &&',
        'if (stateGlobal.showTabBar.isTrue &&\n            !(tabType == DesktopTabType.main && isHideSingleItem()) &&'))

    patch(source / "flutter/android/app/build.gradle", lambda s: patch_gradle(s, role))
    patch_desktop_branding(source, role)
    patch_desktop_icons(source, role)
    patch_android_icons(source)
    dest = source / "flutter/lib/sindre"
    dest.mkdir()
    for path in (ROOT / "client/flutter").glob("*.dart"):
        shutil.copy2(path, dest / path.name)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("role", choices=["host", "client", "dual"])
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    output = (args.output or ROOT / "upstream" / args.role).resolve()
    if output.exists():
        raise SystemExit(f"目标已存在，请选择新目录: {output}")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        source = Path(tmp) / "source"
        source.mkdir()
        git(source, "init")
        git(source, "remote", "add", "origin", UPSTREAM)
        git(source, "fetch", "--depth", "1", "origin", REVISION)
        git(source, "checkout", "--detach", REVISION)
        git(source, "submodule", "update", "--init", "--recursive")
        prepare(source, args.role)
        source.rename(output)
    print(output)


if __name__ == "__main__":
    main()
