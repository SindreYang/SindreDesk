# SindreDesk

轻量远程控制工具。无需注册账号，电脑和安卓手机均可使用。

- **被控端（Host）**：允许其他已认证设备连接本机。
- **控制端（Client）**：连接其他设备。双向安装包通过标题栏切换这两种原有界面，Windows 另有仅被控安装包。
- **Server（服务器）**：仅在跨网络使用连接码时需要自行部署；客户端只需填写一次服务器 IP 或域名，公钥、ID Server 和 Relay Server 自动配置。

> 当前为开发测试版。新界面和固定密码尚需跨平台构建与真机验收；请勿将其用于未经验证的生产或无人值守场景。

## 界面预览

<table>
<tr><th>客户端（被控端）</th><th>控制端</th></tr>
<tr>
<td><img src="docs/images/host-home.svg" alt="客户端（被控端）首页：本机连接码、固定密码、局域网 IP" width="340"></td>
<td><img src="docs/images/client-home.svg" alt="控制端首页：连接、最近连接、局域网设备三个标签页" width="340"></td>
</tr>
</table>

> 以上为按当前界面源码绘制的示意图，连接码、密码、IP 和设备名均为演示数据，并非实际运行截图。

控制端使用固定的「连接 / 最近连接 / 局域网设备」三个标签页，仅当前页内容独立滚动；无需上下拖动整个首页。

## 1. 下载并安装

前往 [版本下载](https://github.com/SindreYang/SindreDesk/releases)，选择对应设备和角色。Release 只上传程序包，调试签名 APK 通过 `-test.apk` 文件名区分，包哈希见 Actions 日志。

| 平台 | 安装包 | 角色 |
| --- | --- | --- |
| Windows 10/11 x64 | SindreDesk-windows-x64.exe | 控制、被控一体 |
| Windows 10/11 x64 | SindreDeskHost-windows-x64.exe | 仅被控 |
| Linux x64 | SindreDesk-linux-x64.deb | 控制、被控一体 |
| Android ARM64 | SindreDesk-android-arm64.apk | 控制、被控一体 |

- Windows：运行对应 EXE 安装程序，默认安装至受保护的 Program Files 目录。双向与仅被控版本不可同时启动被控服务。
- Linux：执行 `sudo apt install ./SindreDesk-linux-x64.deb`，从应用菜单启动 SindreDesk 或运行 `sindredesk-dual`。兼容 Ubuntu 22.04/24.04 的依赖包名；保留随包 GCC 运行库及 Flutter AOT 完整性。
- Android：安装双向 APK，使用原有系统权限授权；`-test.apk` 表示测试签名。签名不兼容时可能需要先卸载旧版，升级前备份配置。

未提供 macOS、iOS、32 位 Android 或 ARM64 桌面版本。若该版本没有对应附件，可查看 [构建记录](https://github.com/SindreYang/SindreDesk/actions)；没有成功构建的包暂不可下载。Windows 提供 EXE 安装程序。详见 [统一安装包说明](docs/unified-client-packages.md)。

## 2. 同一局域网连接（推荐）

两台设备连接同一个可信 Wi-Fi 或有线网络，不需要服务器。

1. 在被控设备打开 **客户端（Host）**。首页显示本机连接码、固定密码和右下角的局域网 IP。
2. 如果被控设备是 Android，按页面提示开启共享并确认系统屏幕捕获授权；需要远程触摸时开启无障碍权限。
3. 在另一台设备打开 **控制端（Client）**，切换到「局域网设备」标签页，点击被控端即可连接，或在「连接」标签页输入 Host 右下角的 IP，例如 `192.168.5.10`。
4. 首次输入 Host 显示的固定密码；成功登录后默认通过原生机制保存认证凭据。以后点击「最近连接」或局域网设备即可重连，密码修改后重新输入。点击最近连接右侧的删除按钮可删除记录和凭据。局域网发现仅显示新版 SindreDesk 被控端，两端需同步升级；原版 RustDesk 不会混入列表。
5. 使用结束后退出远程会话；Host 可从连接管理窗口断开，Android 也可停止共享。

首次连接请在可信局域网内操作，连接成功后软件自动记住设备身份，无需额外输入。从旧版升级后会重新建立一次信任。首次连接不能预先确认设备身份，请勿在不可信网络使用局域网直连。如果设备更换或 IP 被分配给另一台设备，确认目标无误后，可在 Client 设置中清除局域网信任记录，再重新连接。

### 局域网兼容模式（测试）

若局域网加密握手失败，可在 Host 和 Client 的右上角设置中分别开启「局域网兼容模式」。之后仍只输入 IP 和固定密码，软件先尝试加密连接，失败后自动尝试一次非加密连接。开关默认关闭，设置后立即生效；该模式仅适用于可信私有 IPv4 局域网，不影响连接码或跨网络连接。非加密会话可能被监听或篡改，测试结束后请关闭。已知设备身份变化或密码错误不会触发降级。

<p><img src="docs/images/host-settings.svg" alt="客户端设置：服务器配置、局域网兼容模式及系统级开机自启" width="340"></p>

*客户端设置界面示意（兼容模式默认关闭）。控制端和被控端均只需填写服务器 IP 或域名。*

## 3. 不同网络连接

需要一台双方均可访问的自建 Linux x64 服务器，不使用公共服务器。

1. 下载单文件 `SindreDeskServer-linux-amd64`。
2. 在 Linux 服务器运行：

```bash
chmod +x SindreDeskServer-linux-amd64
./SindreDeskServer-linux-amd64
```

查看服务器信息和连接审计：

```bash
./SindreDeskServer-linux-amd64 info
./SindreDeskServer-linux-amd64 connections
./SindreDeskServer-linux-amd64 export --format json --since 7d --output connections.json
```

3. 确保服务器 TCP 21115、TCP/UDP 21116、TCP 21117、TCP 21120 可达。
4. Host 与 Client 分别只需填写一次服务器 IP 或域名，首次将客户端显示的完整指纹与服务器 `SindreDeskServer info` 输出核对后保存；公钥、ID Server、Relay Server 自动配置。
5. 在 Client 输入 Host 首页显示的连接码及固定密码，点击「连接设备」。

不再使用跨网络功能时，可在两端设置中清空服务器地址。服务器升级请保留原有数据目录，避免公钥改变。局域网仍可直接使用 IP。服务端支持 `SindreDeskServer info`、`connections` 和 `export --format json`。

更多服务器安装、开机自启与备份方式见 [服务器及系统服务指南](docs/deployment.md)。

## 4. 固定密码

新设备首次启动时自动生成六位随机固定密码，之后保持不变。点击密码旁的编辑图标可更换，旧密码立即失效。

旧版已设置固定密码的设备可能只显示「已设置」：这是因为旧密码只有验证值、无法恢复显示。点击编辑图标主动更换一次即可。服务尚未就绪时显示「准备中…」，不会因此覆盖旧密码。

请仅将连接码和密码交给可信人员。

## 5. 开机自启与手机权限

- Windows / Linux：进入被控页面，在右上角设置中开启系统级开机自启，并按提示完成管理员授权。安装包已提供系统服务所需文件。
- Android：系统要求屏幕捕获授权时必须在被控设备确认。锁屏、重启或系统清理后台后可能需要再次授权，不能保证无人值守。

## 6. 常见问题

| 问题 | 处理方法 |
| --- | --- |
| 找不到局域网设备 | 确认双方在同一网络；尝试手动输入 Host 的 IP |
| 显示多个网络地址 | 点击 Host 右下角 IP 查看其他地址 |
| 提示设备已变化 | 确认目标 IP 和设备；确实更换设备时，在设置中清除局域网信任记录 |
| 密码错误 | 核对 Host 当前固定密码；确认是否已被修改 |
| 黑屏或无法控制 | 检查 Host 共享状态、屏幕捕获及无障碍权限 |
| 跨网络连不上 | 确认双方填写相同服务器 IP 或域名，且 TCP 21120 Bootstrap API 可达、服务器端口可达 |
| Release 没有安装包 | 查看对应版本构建记录；成功产物才能下载 |

局域网直连仅支持私有 IPv4，使用 TCP 32118（连接）和 UDP 32119（发现）。仅在可信局域网开放，不向公网映射 Host 直连端口。

## 7. 连接失败时查看日志

Windows 安装后，应用日志使用独立应用标识，双向版为 SindreDeskDual，仅被控版为 SindreDeskHost；系统服务可能由不同账户运行。

连接失败时，将两端日志中对应时间的内容发给维护人员。日志记录程序启动、端口监听、连接阶段、身份验证和登录结果，不记录密码、私钥或协议消息正文。日志包含局域网地址，请注意保护隐私。

新版使用独立端口，Host 和 Client 必须一起更新；原版 RustDesk 不必停止。若显示「局域网端口不可用」，请检查是否有其他程序占用 TCP 32118，并重新启动 Host。

## 8. 其他资料

[版本变更](CHANGELOG.md) · [部署指南](docs/deployment.md) · [开发与发布](docs/development.md) · [架构](docs/architecture.md) · [验收记录](docs/acceptance.md)

本项目基于 [RustDesk](https://github.com/rustdesk/rustdesk) 和 [RustDesk Server](https://github.com/rustdesk/rustdesk-server)，遵循 AGPL-3.0，详见 [第三方声明](THIRD_PARTY_NOTICES.md)。
