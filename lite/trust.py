"""Lite 家庭设备信任：复用原生密钥、加密会话和本机批准，不使用访问密码。"""
from pathlib import Path
import re


def replace(path: Path, old: str, new: str):
    text = path.read_text(encoding="utf-8")
    if text.count(old) != 1:
        raise RuntimeError(f"Trust patch anchor changed: {path}: {old[:100]}")
    path.write_text(text.replace(old, new, 1), encoding="utf-8")


def prefer_direct(client: Path):
    """保留服务器信令认证，直连成功后不经过中继传输数据。"""
    # 只保留真实网络限制（代理/WebSocket），不继承历史中继偏好或 /r 标记。
    replace(client, '''        self.force_relay =
            config::option2bool("force-always-relay", &self.get_option("force-always-relay"))
                || force_relay
                || use_ws()
                || Config::is_proxy();''',
            "        self.force_relay = use_ws() || Config::is_proxy();")
    # 单个信令过程已经同时尝试 TCP、UDP 和 IPv6。
    # 避免两组各自包含 relay 回退的任务互相抢占，导致中继先完成。
    source = client.read_text(encoding="utf-8")
    source, n = re.subn(
        r"(?ms)^        if udp\.0\.is_none\(\) \{\n.*?(?=^    \}\n\n    async fn _start_inner\()",
        lambda _: "        fut.await\n", source)
    if n != 1:
        raise RuntimeError("Direct connection race anchor changed")
    client.write_text(source, encoding="utf-8")
    # 局域网 TCP 优先，给本地握手足够时间。仅当本地 TCP 无法建立才尝试其他直连。
    replace(client, '''        if is_local || peer_nat_type == NatType::SYMMETRIC {
            connect_timeout = MIN;''',
            '''        if is_local {
            connect_timeout = 1500;
        } else if peer_nat_type == NatType::SYMMETRIC {
            connect_timeout = MIN;''')
    replace(client, '''        let mut connect_futures = Vec::new();
        let fut = connect_tcp_local(peer, Some(local_addr), connect_timeout);''',
            '''        if is_local && !interface.is_force_relay() {
            if let Ok(mut conn) = connect_tcp_local(peer, Some(local_addr), connect_timeout).await {
                // Authentication failures are never treated as permission to use insecure transport.
                let pk = Self::secure_connection(peer_id, signed_id_pk.clone(), key, &mut conn).await?;
                log::info!("Lite LAN direct connection established");
                return Ok((conn, true, pk, None, "TCP"));
            }
        }
        let mut connect_futures = Vec::new();
        let fut = connect_tcp_local(peer, Some(local_addr), connect_timeout);''')
    # 当信令服务器提供 RelayResponse 及可用 IPv6 地址时，先尝试该直连；
    # 直连失败才创建中继，保留原生 RelayResponse 的其他处理方式。
    replace(client, '''                                    connect_futures
                                        .push(udp_nat_connect(s, "IPv6", CONNECT_TIMEOUT).boxed());''',
            '''                                    if let Ok((mut conn, kcp, typ)) = udp_nat_connect(s, "IPv6", 1500).await {
                                        let pk = Self::secure_connection(&peer, rr.pk().into(), &key, &mut conn).await?;
                                        log::info!("Lite IPv6 direct connection established");
                                        return Ok(((conn, true, pk, kcp, typ), (rr.feedback, rendezvous_server), false));
                                    }''')
    # IPv6 is attempted above; the remaining single relay future needs no select_ok.
    replace(client, "                        let mut connect_futures = Vec::new();\n                        if let Some(s) = ipv6.0 {",
            "                        if let Some(s) = ipv6.0 {")
    replace(client, '''                        connect_futures.push(
                            async move {
                                let conn = fut.await?;
                                Ok((conn, None, if use_ws() { "WebSocket" } else { "Relay" }))
                            }
                            .boxed(),
                        );
                        // Run all connection attempts concurrently, return the first successful one
                        let (conn, kcp, typ) = match select_ok(connect_futures).await {
                            Ok(conn) => (Ok(conn.0 .0), conn.0 .1, conn.0 .2),

                            Err(e) => (Err(e), None, ""),
                        };
                        let mut conn = conn?;''',
            '''                        let mut conn = fut.await?;
                        let kcp = None;
                        let typ = if use_ws() { "WebSocket" } else { "Relay" };''')
    # 每次重新评估直连；不因上次中继而缩短下一次直连时间。
    replace(client, "        let direct_failures = interface.get_lch().read().unwrap().direct_failures;\n        let mut connect_timeout",
            "        let direct_failures = 0;\n        let mut connect_timeout")


def apply(src: Path, desktop: bool):
    # 新字段不影响服务器的 rendezvous 协议；双方均需使用新版 Lite。
    proto = src / "libs/hbb_common/protos/message.proto"
    replace(proto, "message Hash {\n  string salt = 1;\n  string challenge = 2;",
            "message Hash {\n  string salt = 1;\n  string challenge = 2;\n  bytes lite_nonce = 100;")
    replace(proto, "message LoginRequest {\n  string username = 1;",
            "message LoginRequest {\n  bytes lite_public_key = 100;\n  bytes lite_proof = 101;\n  string username = 1;")
    module = src / "src/lite_trust.rs"
    module.write_text(RUST, encoding="utf-8")
    replace(src / "src/lib.rs", "mod client;", "mod client;\nmod lite_trust;")
    client = src / "src/client.rs"
    prefer_direct(client)
    # 必须先完成目标服务器签名身份及加密握手，才能发送设备证明。
    # 桌面已有直接 IP 与握手回退限制；Android 同样阻止未认证的连接。
    if not desktop:
        replace(client, '        if config::is_incoming_only() {\n            bail!("Incoming only mode");\n        }',
                '''        if config::is_incoming_only() || hbb_common::is_ip_str(peer) || hbb_common::is_domain_port_str(peer) {
            bail!("Only device IDs on the configured assistance server are supported");
        }''')
        replace(client, '        let other_server = interface.get_lch().read().unwrap().other_server.clone();',
                '''        let other_server = interface.get_lch().read().unwrap().other_server.clone();
        if other_server.is_some() {
            bail!("Only the configured assistance server is supported");
        }''')
        replace(client, '                return Ok(option_pk);', '                bail!("Verified peer identity required");')
        replace(client, '        Ok(option_pk)\n    }',
                '        if !conn.is_secured() { bail!("Encrypted peer handshake required"); }\n        Ok(option_pk)\n    }')
    replace(client, "        msg_out.set_login_request(lr);\n        msg_out",
            "        crate::lite_trust::sign_login(&self.hash, &mut lr);\n        msg_out.set_login_request(lr);\n        msg_out")
    replace(client, '        interface.msgbox("input-password", "Password Required", "", "");\n        Vec::new()',
            '        interface.msgbox("wait-remote-accept-nook", "Prompt", "Please wait for the remote side to accept your session request...", "");\n        Vec::new()')
    if not desktop:
        return  # 手机仅签署出站证明；入站仍强制每次本机点击批准。
    config = src / "libs/hbb_common/src/config.rs"
    replace(config, "        self.time + DAYS_90 < crate::get_time()",
            '        !self.platform.starts_with("lite-family-v1:") && self.time + DAYS_90 < crate::get_time()')
    server = src / "src/server/connection.rs"
    replace(server, "            challenge: Config::get_auto_password(6),",
            "            challenge: Config::get_auto_password(6),\n            lite_nonce: hbb_common::sodiumoxide::randombytes::randombytes(32).into(),")
    replace(server, "    SwitchSides = 4,\n}", "    SwitchSides = 4,\n    LiteTrustedDevice = 5,\n}")
    # 固定首次登录请求，禁止待批准期间切换身份或会话类型。
    replace(server, "        if let Some(message::Union::LoginRequest(lr)) = msg.union {\n            self.handle_login_request_without_validation(&lr).await;",
            '''        if let Some(message::Union::LoginRequest(lr)) = msg.union {
            if !self.lr.my_id.is_empty() {
                return true;
            }
            if !self.stream.is_secured() || !crate::lite_trust::verify_login(&self.hash, &lr, &Config::get_id()) {
                self.send_login_error("请使用新版在一起连接").await;
                return false;
            }
            if !matches!(lr.union.as_ref(), None | Some(login_request::Union::FileTransfer(_))) {
                self.send_login_error("Unsupported Lite session").await;
                return false;
            }
            self.handle_login_request_without_validation(&lr).await;''')
    # 唯一允许的无人值守路径为持有已批准私钥、签署本次随机挑战的设备。
    replace(server, "            if (password::approve_mode() == ApproveMode::Click && !allow_logon_screen_password)",
            '''            if crate::lite_trust::is_trusted(&self.hash, &self.lr, &Config::get_id()) {
                self.set_conn_audit_primary_auth(ConnAuditPrimaryAuth::LiteTrustedDevice);
                if err_msg.is_empty() {
                    #[cfg(target_os = "linux")]
                    self.linux_headless_handle.wait_desktop_cm_ready().await;
                    if !self.send_logon_response_and_keep_alive().await {
                        return false;
                    }
                    self.try_start_cm(lr.my_id.clone(), lr.my_name.clone(), self.authorized);
                } else {
                    self.send_login_error(err_msg).await;
                }
                return true;
            }
            if (password::approve_mode() == ApproveMode::Click && !allow_logon_screen_password)''')
    replace(server, "                            conn.set_conn_audit_primary_auth(ConnAuditPrimaryAuth::Click);",
            '''                            // 此事件来自本机可见连接窗口的“同意并信任”按钮。
                            if !conn.authorized && conn.stream.is_secured() {
                                crate::lite_trust::remember(&conn.hash, &conn.lr, &Config::get_id());
                            }
                            conn.set_conn_audit_primary_auth(ConnAuditPrimaryAuth::Click);''')
    # 上游 2FA hwid 机制与本功能隔离，不允许凭公开 hwid 代替签名。
    replace(server, '        if self.require_2fa.is_some() && !lr.hwid.is_empty() && Self::enable_trusted_devices() {',
            '        if false && self.require_2fa.is_some() && !lr.hwid.is_empty() && Self::enable_trusted_devices() {')
    # 禁止未授权状态的原生 switch-sides 票据成为另一条无人值守入口。
    source = server.read_text(encoding="utf-8")
    source, count = re.subn(
        r"(?ms)^        \} else if let Some\(message::Union::SwitchSidesResponse\(_s\)\) = msg\.union \{\n.*?(?=^        \} else if self\.authorized \{)",
        lambda _: "        } else if let Some(message::Union::SwitchSidesResponse(_s)) = msg.union {\n            return false;\n",
        source)
    if count != 1:
        raise RuntimeError("Switch-sides patch anchor changed")
    server.write_text(source, encoding="utf-8")
    cm = src / "flutter/lib/desktop/pages/server_page.dart"
    replace(cm, "                      text: 'Accept',", "                      text: '同意并信任',")
    replace(cm, "              text: 'Accept and Elevate',", "              text: '同意并信任（提权）',")


RUST = r'''
// 家庭信任采用 Ed25519 原生签名；私钥不离开设备，公钥只能由本机批准加入。
use hbb_common::{
    config::Config,
    message_proto::{Hash, LoginRequest},
    protobuf::Message as _,
    sha2::{Digest, Sha256},
    sodiumoxide::crypto::sign,
};

fn digest(hash: &Hash, lr: &LoginRequest) -> Option<Vec<u8>> {
    if hash.lite_nonce.len() != 32 || lr.lite_public_key.len() != sign::PUBLICKEYBYTES {
        return None;
    }
    let mut unsigned = lr.clone();
    unsigned.lite_proof = Default::default();
    let bytes = unsigned.write_to_bytes().ok()?;
    if bytes.len() > 65536 {
        return None;
    }
    let mut sha = Sha256::new();
    sha.update(b"SindreDeskLite/family-device/v1");
    sha.update(&hash.lite_nonce);
    sha.update(&bytes);
    Some(sha.finalize().to_vec())
}

pub fn sign_login(hash: &Hash, lr: &mut LoginRequest) {
    if hash.lite_nonce.len() != 32 {
        return;
    }
    let (secret, public) = Config::get_key_pair();
    let Some(sk) = sign::SecretKey::from_slice(&secret) else { return };
    if public.len() != sign::PUBLICKEYBYTES {
        return;
    }
    lr.lite_public_key = public.into();
    if let Some(data) = digest(hash, lr) {
        lr.lite_proof = sign::sign(&data, &sk).into();
    }
}

pub fn verify_login(hash: &Hash, lr: &LoginRequest, host_id: &str) -> bool {
    if lr.username != host_id || lr.my_id.is_empty() || lr.my_id.len() > 64 ||
        lr.my_name.len() > 256 || lr.my_platform.len() > 64 ||
        lr.lite_proof.len() != sign::SIGNATUREBYTES + 32 {
        return false;
    }
    let Some(pk) = sign::PublicKey::from_slice(&lr.lite_public_key) else { return false };
    let Some(data) = digest(hash, lr) else { return false };
    sign::verify(&lr.lite_proof, &pk).map(|v| v == data).unwrap_or(false)
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
const PREFIX: &str = "lite-family-v1:";

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn is_trusted(hash: &Hash, lr: &LoginRequest, host_id: &str) -> bool {
    verify_login(hash, lr, host_id) && Config::get_trusted_devices().iter().any(|d|
        d.platform.starts_with(PREFIX) && d.hwid == lr.lite_public_key && d.id == lr.my_id)
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn remember(hash: &Hash, lr: &LoginRequest, host_id: &str) {
    if !verify_login(hash, lr, host_id) || is_trusted(hash, lr, host_id) {
        return;
    }
    let devices = Config::get_trusted_devices();
    if devices.iter().filter(|d| d.platform.starts_with(PREFIX)).count() >= 64 {
        hbb_common::log::warn!("Family trust list full; one-time approval only");
        return;
    }
    Config::add_trusted_device(hbb_common::config::TrustedDevice {
        hwid: lr.lite_public_key.clone(),
        time: hbb_common::get_time(),
        id: lr.my_id.clone(),
        name: lr.my_name.clone(),
        platform: format!("{}{}", PREFIX, lr.my_platform),
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn proof_binds_device_target_and_fresh_nonce() {
        hbb_common::sodiumoxide::init().unwrap();
        let (pk, sk) = sign::gen_keypair();
        let hash = Hash { lite_nonce: vec![1; 32].into(), ..Default::default() };
        let mut lr = LoginRequest {
            username: "host123".into(), my_id: "device123".into(),
            lite_public_key: pk.0.to_vec().into(), ..Default::default()
        };
        lr.lite_proof = sign::sign(&digest(&hash, &lr).unwrap(), &sk).into();
        assert!(verify_login(&hash, &lr, "host123"));
        assert!(!verify_login(&hash, &lr, "otherhost"));
        let new_hash = Hash { lite_nonce: vec![2; 32].into(), ..Default::default() };
        assert!(!verify_login(&new_hash, &lr, "host123"));
        let mut wrong = lr.clone();
        wrong.my_id = "otherdevice".into();
        assert!(!verify_login(&hash, &wrong, "host123"));
        wrong = lr.clone();
        wrong.lite_public_key = sign::gen_keypair().0.0.to_vec().into();
        assert!(!verify_login(&hash, &wrong, "host123"));
        wrong = lr;
        wrong.lite_proof = Default::default();
        assert!(!verify_login(&hash, &wrong, "host123"));
    }
    // 真实磁盘读写回归：同一套原生传输作业、分块、压缩、目录枚举与文件收尾。
    // 不等同于跨设备网络会话测试，后者仍须两台已授权设备验收。
    #[test]
    fn desktop_file_jobs_roundtrip() {
        use hbb_common::fs::{self as transfer, DataSource, JobType, TransferJob};
        use std::{fs, path::PathBuf};
        struct Temp(PathBuf);
        impl Drop for Temp {
            fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
        }
        let root = Temp(std::env::temp_dir().join(format!("lite-transfer-{}", uuid::Uuid::new_v4())));
        fs::create_dir_all(&root.0).unwrap();
        let source = root.0.join("发送目录");
        let target = root.0.join("接收目录");
        fs::create_dir_all(source.join("子目录")).unwrap();
        fs::create_dir_all(&target).unwrap();
        // 多个 128 KiB 传输块，包含中文文件名和二进制内容。
        let payload: Vec<u8> = (0..(3 * 1024 * 1024 + 17))
            .map(|n| ((n * 31 + n / 127) % 251) as u8).collect();
        let relative = "子目录/测试文件.bin";
        fs::write(source.join(relative), &payload).unwrap();
        let dir = transfer::read_dir(&source, true).unwrap();
        assert!(dir.entries.iter().any(|entry| entry.name == "子目录"));
        let runtime = hbb_common::tokio::runtime::Builder::new_current_thread()
            .enable_all().build().unwrap();
        runtime.block_on(async {
            for (id, from, to) in [(1, &source, &target), (2, &target, &source)] {
                if id == 2 { fs::remove_file(to.join(relative)).unwrap(); }
                let mut reader = TransferJob::new_read(
                    id, JobType::Generic, String::new(), DataSource::FilePath(from.clone()),
                    0, true, false, false).unwrap();
                let files = reader.files().clone();
                assert_eq!(files.len(), 1);
                assert_eq!(files[0].size, payload.len() as u64);
                let mut writer = TransferJob::new_write(
                    id, JobType::Generic, String::new(), DataSource::FilePath(to.clone()),
                    0, true, true, false).with_files(files).unwrap();
                loop {
                    reader.init_data_stream_for_cm().await.unwrap();
                    match reader.read().await.unwrap() {
                        Some(block) if !block.data.is_empty() => writer.write(block).await.unwrap(),
                        Some(_) => break,
                        None => break,
                    }
                }
                assert_eq!(writer.finished_size(), payload.len() as u64);
                writer.modify_time();
                drop(writer);
                let result = fs::read(to.join(relative)).unwrap();
                assert_eq!(Sha256::digest(&result), Sha256::digest(&payload));
            }
        });
    }

}
'''
