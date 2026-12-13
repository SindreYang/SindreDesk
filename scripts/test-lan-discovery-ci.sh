#!/usr/bin/env bash
# 仅在 GitHub 托管 CI 跑：两套真实安装包，内部网桥，不访问用户设备。
set -euo pipefail
deb=$(realpath "$1")
scripts=$(realpath "$(dirname "$0")")
suffix="$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
net="desk-lan-net-$suffix"
image="desk-lan-image:$suffix"
a="desk-lan-viewer-$suffix"
b="desk-lan-peer-$suffix"
peer="172.30.96.22"
# 构建时写入的项目专用端口，不使用上游默认端口。
lan_port=$(sed -nE 's/^LAN_DISCOVERY_PORT = ([0-9]+)$/\1/p' "$scripts/prepare-client.py")
[[ "$lan_port" =~ ^[0-9]{1,5}$ ]] && ((lan_port >= 1024 && lan_port <= 65535))
tmp=$(mktemp -d)
cleanup() {
    local status=$?
    if ((status != 0)); then
        local out="$RUNNER_TEMP/sindredesk-lan"
        mkdir -p "$out"
        if docker exec "$a" python3 /checks/test-lan-discovery-x11.py diagnostic "$peer" >"$out/client-navigation.png"; then
            test -s "$out/client-navigation.png" || rm -f "$out/client-navigation.png"
        else
            rm -f "$out/client-navigation.png"
        fi
    fi
    docker rm -f "$a" "$b" >/dev/null 2>&1 || true
    docker network rm "$net" >/dev/null 2>&1 || true
    docker image rm "$image" >/dev/null 2>&1 || true
    rm -rf "$tmp"
}
trap cleanup EXIT

cp "$deb" "$tmp/sindre.deb"
cat >"$tmp/Dockerfile" <<'DOCKER'
FROM ubuntu:24.04
COPY sindre.deb /tmp/sindre.deb
RUN export DEBIAN_FRONTEND=noninteractive; \
    if [ -f /etc/apt/sources.list.d/ubuntu.sources ]; then sed -i 's/ [a-z]*-backports//g' /etc/apt/sources.list.d/ubuntu.sources; fi; \
    apt-get -o Acquire::Retries=3 update && \
    apt-get -o Acquire::Retries=3 install -y /tmp/sindre.deb \
      xvfb xauth openbox xdotool imagemagick tesseract-ocr-eng tesseract-ocr-chi-sim \
      fonts-noto-cjk python3 iproute2 && \
    useradd -m testdesk && rm -f /tmp/sindre.deb
USER testdesk
ENV DISPLAY=:97 GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1 XDG_CONFIG_HOME=/home/testdesk/.config
DOCKER
docker build -q --tag "$image" "$tmp" >/dev/null
docker network create --internal --subnet 172.30.96.0/24 "$net" >/dev/null

start() {
    docker run --detach --init --name "$1" --network "$net" --ip "$2" \
      --cap-drop=ALL --security-opt=no-new-privileges \
      --mount "type=bind,src=$scripts,dst=/checks,readonly" "$image" bash -ec '
        Xvfb "$DISPLAY" -screen 0 1024x768x24 -nolisten tcp &
        for i in {1..50}; do test -S /tmp/.X11-unix/X97 && break; sleep 0.2; done
        test -S /tmp/.X11-unix/X97
        openbox >/tmp/openbox.log 2>&1 &
        exec /usr/bin/sindredesk-dual
      ' >/dev/null
}

start "$b" "$peer"
start "$a" 172.30.96.21
# 原生被控端先绑定本产品 LAN 监听端口，避免把启动等待误判为发现失败。
listen() { docker exec "$b" ss -H -lun "sport = :$lan_port" | grep -q '[0-9]'; }
listener_failure() {
    printf 'Packaged peer did not bind the SindreDesk LAN discovery port %s\n' "$lan_port" >&2
    docker logs --tail 25 "$b" >&2 || true
    docker exec "$b" ss -H -lun >&2 || true
    return 1
}
for _ in {1..30}; do if listen; then break; fi; sleep 1; done
listen || listener_failure

docker exec "$a" python3 /checks/test-lan-discovery-x11.py initial "$peer"
docker network disconnect "$net" "$b"
docker exec "$a" python3 /checks/test-lan-discovery-x11.py disconnected "$peer"
docker network connect --ip "$peer" "$net" "$b"
listen || listener_failure
docker exec "$a" python3 /checks/test-lan-discovery-x11.py reconnected "$peer"
