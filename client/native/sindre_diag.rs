//! Local diagnostic logging and best-effort session audit reporting; never write protocol payloads or secrets.
use std::{
    fs::{self, OpenOptions},
    io::Write,
    net::{SocketAddr, TcpStream, ToSocketAddrs},
    path::PathBuf,
    time::Duration,
};

pub(crate) fn record(event: &'static str, address: Option<SocketAddr>, port: Option<i32>) {
    static LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let Ok(_guard) = LOCK.lock() else { return; };
    let role = if hbb_common::config::is_incoming_only() { "Host" } else { "Client" };
    let file_name = format!("SindreDesk{role}.log");
    let mut paths: Vec<PathBuf> = Vec::new();
    // Write beside the actual executable; fall back to the application log directory.
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        if let Ok(exe) = std::env::current_exe() {
            if let Some(dir) = exe.parent() { paths.push(dir.to_path_buf()); }
        }
    }
    paths.push(hbb_common::config::Config::log_path());
    let line = format!("{} pid={} role={} event={} peer={:?} port={:?}\n",
        hbb_common::chrono::Local::now().format("%Y-%m-%d %H:%M:%S%.3f"),
        std::process::id(), role, event, address, port);
    for dir in paths {
        if fs::create_dir_all(&dir).is_err() { continue; }
        let path = dir.join(&file_name);
        if fs::metadata(&path).map(|m| m.len() >= 5 * 1024 * 1024).unwrap_or(false) {
            // Preserve a bounded previous log; if rotation fails, use the fallback directory.
            let old = dir.join(format!("{file_name}.old"));
            let _ = fs::remove_file(&old);
            if fs::rename(&path, &old).is_err() { continue; }
        }
        if let Ok(mut file) = OpenOptions::new().create(true).append(true).open(path) {
            if file.write_all(line.as_bytes()).is_ok() { return; }
        }
    }
}


fn report_session(event: &'static str, peer_id: String, session_id: String) {
    let server = hbb_common::config::Config::get_option("custom-rendezvous-server");
    if server.trim().is_empty() {
        return;
    }
    let host = if server.starts_with('[') {
        let Some(end) = server.find(']') else { return; };
        server[1..end].to_owned()
    } else if let Some((host, port)) = server.rsplit_once(':') {
        if port.parse::<u16>().is_ok() { host.to_owned() } else { server.clone() }
    } else {
        server.clone()
    };
    let endpoint = if host.contains(':') {
        format!("[{host}]:21120")
    } else {
        format!("{host}:21120")
    };
    let Ok(addresses) = endpoint.to_socket_addrs() else { return; };
    let Some(address) = addresses.into_iter().next() else { return; };
    let source_id = hbb_common::config::Config::get_id();
    let body = serde_json::json!({
        "event": event,
        "source_id": source_id,
        "target_id": peer_id,
        "session_id": session_id,
        "connection_type": "unknown"
    }).to_string();
    let request = format!(
        "POST /v1/audit HTTP/1.1\r\nHost: {host}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
        body.as_bytes().len(), body
    );
    if let Ok(mut stream) = TcpStream::connect_timeout(&address, Duration::from_secs(2)) {
        let _ = stream.set_write_timeout(Some(Duration::from_secs(2)));
        let _ = stream.write_all(request.as_bytes());
    }
}

pub(crate) fn record_session(event: &'static str, peer_id: String, session_id: String) {
    record(event, None, None);
    let _ = std::thread::Builder::new()
        .name("sindredesk-audit".to_owned())
        .spawn(move || report_session(event, peer_id, session_id));
}
