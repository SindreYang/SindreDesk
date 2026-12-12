#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
bin="$root/dist/SindreDeskServer"
tmp="$(mktemp -d)"
pid=""
cleanup() {
  if [[ -n "$pid" ]]; then kill -TERM "$pid" 2>/dev/null || true; wait "$pid" || true; fi
  cat "$tmp/server.log" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT
export SINDREDESK_DATA_DIR="$tmp/state"
export SINDREDESK_RELAY=127.0.0.1:21117
start() {
  "$bin" >"$tmp/server.log" 2>&1 &
  pid=$!
  for i in $(seq 1 100); do
    kill -0 "$pid"
    if grep -q 'TCP 21115–21117、21120 已就绪' "$tmp/server.log"; then
      ss -H -lun | grep -E ':21116[[:space:]]' >/dev/null
      return 0
    fi
    sleep .25
  done
  return 1
}
stop() {
  kill -TERM "$pid"
  wait "$pid"
  pid=""
  if ss -H -ltn | grep -E ':(21115|21116|21117|21120)[[:space:]]' ||
    ss -H -lun | grep -E ':21116[[:space:]]'; then
    echo 'TCP/UDP 端口未释放' >&2; return 1
  fi
}
start
"$bin" status
key="$("$bin" key)"
[[ -n "$key" ]]
[[ "$key" == "$(cat "$SINDREDESK_DATA_DIR/id_ed25519.pub")" ]]
[[ "$(stat -c %a "$SINDREDESK_DATA_DIR/id_ed25519")" == 600 ]]
curl --fail --silent --show-error http://127.0.0.1:21120/v1/server-info > "$tmp/bootstrap.json"
python3 - "$tmp/bootstrap.json" "$key" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema_version"] == 1
assert data["name"] == "SindreDeskServer"
assert data["id_server_port"] == 21116
assert data["relay_server_port"] == 21117
assert data["public_key"] == sys.argv[2]
assert data["fingerprint"].startswith("sha256:")
assert "private_key" not in data
PY
"$bin" info --json > "$tmp/info.json"
python3 - "$tmp/info.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["name"] == "SindreDeskServer"
assert data["running"] is True
assert data["public_key"]
assert data["fingerprint"].startswith("sha256:")
assert "private_key" not in data
PY
curl --fail --silent --show-error -X POST http://127.0.0.1:21120/v1/audit \
  -H 'Content-Type: application/json' \
  -d '{"event":"session-authorized","source_id":"DEVICE_A","target_id":"DEVICE_B","session_id":"integration-1","connection_type":"unknown"}' > /dev/null
curl --fail --silent --show-error -X POST http://127.0.0.1:21120/v1/audit \
  -H 'Content-Type: application/json' \
  -d '{"event":"session-closed","source_id":"DEVICE_A","target_id":"DEVICE_B","session_id":"integration-1","connection_type":"unknown"}' > /dev/null
"$bin" export --format json > "$tmp/connections.json"
python3 - "$tmp/connections.json" <<'PY'
import json, sys
events = json.load(open(sys.argv[1], encoding="utf-8"))
assert isinstance(events, list)
assert any(e["event"] == "session-authorized" and e["source_ip"] == "127.0.0.1" for e in events)
assert any(e["event"] == "session-closed" and e["target_id"] == "DEVICE_B" for e in events)
PY
if "$bin" >"$tmp/duplicate.log" 2>&1; then
  echo '重复启动未被拒绝' >&2; exit 1
fi
grep -q '无法获取数据目录锁' "$tmp/duplicate.log"
stop
if "$bin" status; then echo '停止后错误报告在线' >&2; exit 1; fi
start
"$bin" status
[[ "$("$bin" key)" == "$key" ]]
stop
echo '服务端进程、UDP/TCP、Bootstrap API、info JSON、审计导出、重复实例、退出和密钥持久化测试通过'
