# SindreDesk 客户端安装包（统一角色）

正式发布仅提供以下四种客户端安装包，独立服务器不计入客户端包：

| 文件名 | 角色 |
| --- | --- |
| SindreDesk-linux-x64.deb | Linux x64 控制、被控一体 |
| SindreDesk-windows-x64.exe | Windows x64 控制、被控一体 |
| SindreDesk-android-arm64.apk | Android ARM64 控制、被控一体 |
| SindreDeskHost-windows-x64.exe | Windows x64 仅被控 |

Android 测试签名构建附加 -test 后缀。Windows 安装程序当前没有 Authenticode 签名。双向应用复用原被控与控制页面，通过标题栏切换；仅被控应用不能发起连接。

Linux 使用 Ubuntu 22.04 构建、Ubuntu 22.04/24.04 安装测试，DEB 自动安装 XDO/XTest 等系统依赖，包内携带 GCC 运行库，不覆盖系统库，不修改 Flutter AOT 与引擎。安装后运行 sindredesk-dual。需要系统级自启时在已安装应用内开启，不自动开启共享。

Windows 双向与仅被控使用不同的应用标识、安装目录、配置、系统服务。两者使用相同的局域网直连端口，不能在同一设备同时启动被控服务。

现有局域网设备/IP 连接直接使用 TCP 32118，发现使用 UDP 32119；使用数字连接码时仍走上游连接协商。未实施自动将未经认证的局域网发现信息作为数字 ID 的路由依据。文件传输入口复用原生会话；桌面 SSH 隧道复用 TCP 转发窗口，将远端 localhost:22 映射至本机 loopback 端口，再使用本机 SSH 客户端连接。远端必须运行 sshd，SSH 账号认证独立于 SindreDesk 连接密码。Android 尚不提供 SSH 隧道界面。所有功能需实际双机验收，X11 测试仅覆盖安装后的本机输入注入能力，不等同于远程链路验证。
