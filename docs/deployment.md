# 服务器及系统服务指南

## 3. 部署 Linux x64 Server

### 3.1 下载并运行

Release 提供单文件 `SindreDeskServer-linux-amd64`，Go 可执行文件内嵌 hbbs/hbbr。无需安装 Go、Rust、Docker 或单独下载 hbbs/hbbr：

```bash
chmod +x SindreDeskServer-linux-amd64
./SindreDeskServer-linux-amd64
```

服务以前台方式运行，Ctrl+C 或 SIGTERM 停止。首次启动自动生成服务端密钥，并输出公钥、数据目录及端口就绪状态。CI Artifacts 另包含 `SindreDeskServer` 与 `SHA256SUMS`，下载后先执行 `sha256sum -c SHA256SUMS`。

### 3.2 数据和密钥

默认数据目录为当前用户配置目录下的 `sindredesk-server`（通常为 `~/.config/sindredesk-server`）。可显式指定：

```bash
export SINDREDESK_DATA_DIR="$HOME/sindredesk-data"
./SindreDeskServer-linux-amd64
```

目录必须不是符号链接，权限为 0700 或更严格。相同目录只允许一个服务端实例。另开终端、使用同一数据目录，可读取公钥：

```bash
./SindreDeskServer key
```

公钥为 32 字节 Base64 字符串。客户端只需填写服务器 IP 或域名，首次连接时，将客户端显示的完整指纹与服务端 `SindreDeskServer info` 输出通过可信渠道核对；核对后自动读取公钥并配置 ID Server/Relay Server，不需要手动复制密钥。Bootstrap 使用 HTTP，未核对指纹的首次获取仍可能遭受中间人攻击。不要分享私钥。升级时保留数据目录，否则重新生成密钥后客户端需要重新建立信任。需要备份时先停止服务，妥善保管整个目录。

### 3.3 网络端口

| 协议 | 端口 | 用途 |
| --- | --- | --- |
| TCP | 21115 | NAT 类型检测 |
| TCP / UDP | 21116 | 注册、心跳、连接协商 |
| TCP | 21117 | 中继 |
| TCP | 21120 | 客户端自动读取服务器公钥和端口信息、上报会话审计 |

服务器部署时，局域网使用服务器私有 IPv4；跨网络使用双方可访问的公网 IP 或域名，并配置防火墙、云安全组及必要端口映射。Host/Client 的无服务器局域网直连另使用 TCP 32118，设备发现使用 UDP 32119；只在可信网络的私有配置文件中开放这两个端口。公网部署不要开放 Host 的 32118 端口。上游可能监听额外 WebSocket 端口，本项目不要求对外开放这些端口。

若需要显式指定中继地址：

```bash
export SINDREDESK_RELAY=remote.example.com:21117
./SindreDeskServer-linux-amd64
```

连接审计：

```bash
./SindreDeskServer info
./SindreDeskServer info --json
./SindreDeskServer connections
./SindreDeskServer connections --json
./SindreDeskServer export --format json --since 7d --output connections.json
```

`connections.jsonl` 采用 0600 权限并按 10 MiB 轮转，保留 5 份。当前服务端直接观测 hbbs 注册和 hbbr 中继事件；中继双方设备 ID 根据来源 IP 最近一次注册记录尽力关联，共享 NAT 下可能不准确。客户端在会话授权/关闭时另行上报双方设备 ID，服务端记录 HTTP 请求来源 IP 并计算客户端报告时长。客户端事件标记为 `client_reported`，设备 ID 来自客户端且未独立签名，仅用于运维参考。当前底层 direct/relay 类型及字节数尚未可靠暴露，连接类型记为 `unknown`，不伪造流量。

可选 systemd 部署（Linux 管理员执行；先确认未运行其他实例）：

```bash
sudo useradd --system --user-group --no-create-home --shell /usr/sbin/nologin sindredesk
sudo install -d -o sindredesk -g sindredesk -m 0700 /var/lib/sindredesk
sudo install -m 0755 SindreDeskServer-linux-amd64 /usr/local/bin/SindreDeskServer
sudo install -m 0644 deploy/sindredesk-server.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now sindredesk-server
sudo systemctl status sindredesk-server
sudo journalctl -u sindredesk-server -f
sudo env SINDREDESK_DATA_DIR=/var/lib/sindredesk /usr/local/bin/SindreDeskServer info
```

服务单元随仓库提供；已有用户时跳过 useradd。systemd 在异常退出时重启，密钥保留在 /var/lib/sindredesk。手动运行可用同一数据目录执行 `./SindreDeskServer status` 查询进程锁与 TCP 端口状态；这不是协议认证检查。


### 电脑被控端系统级开机自启

电脑 Host 采用原生永久密码认证。首次启动自动生成固定密码，使用原生验证值及本机私钥派生密钥的加密显示缓存。旧版已设置密码无法恢复显示，可主动更换。

Windows：使用 EXE 安装程序安装到系统保护目录。双向版 SindreDeskDual、仅被控版 SindreDeskHost 分别管理系统服务。固定密码就绪后在被控页面的设置中启用开机自启；不从用户可写目录注册高权限服务。

Linux（systemd 桌面环境）：使用 `sudo apt install ./SindreDesk-linux-x64.deb` 安装双向版本，安装目录为 `/usr/lib/sindredesk-dual`，启动命令为 `sindredesk-dual`，服务为 `sindredesk-dual.service`。DEB 安装 X11/XDO 等依赖，随包 GCC 运行库不覆盖系统库。固定密码就绪后在被控页面的设置中开启系统级自启；不以 root 运行 GUI。详见 [统一安装包说明](unified-client-packages.md)。

注意：Windows 仅被控版保留原有身份及配置迁移逻辑；双向版采用独立应用身份，首次安装需重新核对连接码、固定密码和服务器配置。Linux 旧 Host 需停止原服务，避免占用 TCP 32118。首次连接应在可信局域网进行，设备信任、远程输入与系统服务仍需真机验收。


局域网兼容模式仅用于可信网络内临时排查，两端都需要在设置开启；默认关闭。开启后加密握手失败允许非加密直连，仍要求固定密码。测试后关闭，不用于跨网连接。



