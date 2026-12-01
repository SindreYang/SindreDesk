# V1 架构与验收

## 固定上游

- 客户端 RustDesk 1.4.9：6c578292e8ebbbec708b76986ba8c4bc7c509747
- 服务端 RustDesk Server OSS 1.1.16：73523b31cfd25d77dee862e6fc9f5e1fb5e485ef

## 产品

Host：首页仅显示本机连接码、临时密码、服务器连接状态和配置入口。可停止共享、断开会话。禁止发起连接。

Client：首页仅显示对方数字连接码、密码、连接按钮和配置入口。禁止启动被控服务。连接后保留远程画面、触摸/鼠标键盘、显示器切换、剪贴板与可选文件传输。

两端配置：用户只填写服务器 IP/域名；客户端从服务器 TCP 21120 的只读 Bootstrap API 获取公钥和端口，首次确认后固定公钥，自动配置 ID Server 与 Relay Server。缺少有效 Bootstrap 信息或公钥时禁止连接码模式，且不使用公共服务器。局域网模式必须经认证和加密；上游直接 IP 模式不应被视为安全实现。先验证服务器协商的 LAN P2P；离线 LAN 模式强制签名和加密，首次成功登录后固定设备公钥；首次连接不具备预先认证，限可信局域网使用。仍需实机验证及安全审查。

Server：Linux amd64 Go 单文件运行器，内嵌 hbbs/hbbr，从持久目录启动，严格要求服务端密钥校验，同一目录只允许一个实例，任一子进程退出时停止另一进程；不替代上游协议。TCP 21120 提供只读 Bootstrap API；`info` 输出运行环境、端口、数据目录、公钥指纹，`connections` 查看审计，`export --format json` 导出 JSON。审计捕获 hbbs peer 注册及 hbbr Relay 配对日志，设备 ID 通过来源 IP 最近注册记录做尽力关联，共享 NAT 可能有歧义；客户端在会话授权和关闭时向 Bootstrap API 上报双方设备 ID，服务器以 HTTP 请求来源 IP 记录公网出口地址并计算客户端报告的会话时长；事件明确标记为 client_reported，HTTP 事件没有独立签名，不能作为不可抵赖审计。当前客户端尚未可靠暴露底层 direct/relay 类型及字节计数，故连接类型为 unknown，流量不填充。Bootstrap 目前为 HTTP。首次连接弹窗显示完整指纹，必须与服务器管理员在服务端运行 `SindreDeskServer info` 得到的指纹通过可信渠道核对；未核对时首次获取仍可能遭受中间人攻击。信任后客户端固定公钥，后续变化会拒绝连接。

## 平台

Windows x64：普通用户启动；锁屏、UAC、无人值守模式需单独测试系统服务。
Linux x64：优先 X11；Wayland 遵守门户/桌面权限，按支持情况明确限制。
Android arm64-v8a：独立 applicationId；高通和联发科实机验证，遵循 MediaProjection、无障碍、前台服务授权；不得宣称无人值守必然可用。

## 发布目标（尚未产出）

v0.0.13：SindreDesk-linux-x64.deb、SindreDesk-windows-x64.exe、SindreDesk-android-arm64.apk、SindreDeskHost-windows-x64.exe、SindreDeskServer-linux-amd64。

## 验收清单

- [ ] 角色隔离：Host 不发起连接，Client 不监听被控服务；检查 UI 以外入口。
- [ ] 不配置私服时不访问 RustDesk 公共服务器。
- [ ] 正确公钥与密码连接成功；错误公钥、密码拒绝；限速和暴力破解防护。
- [ ] Windows / Linux / Android 各作为 Host 和 Client 的九种组合。
- [ ] 局域网无互联网与服务端不可用时的安全 IP 直连；抓包验证无明文会话。
- [ ] 跨网络 P2P、中继、断线重连。
- [ ] Android 授权、旋转、前后台、硬件编解码与回退，骁龙/联发科实机。
- [ ] Windows 锁屏/UAC、Linux X11/Wayland。
- [ ] Linux 服务端实际双进程启动、端口、公钥持久化、退出和重启、错误恢复。
- [ ] 许可证、对应源码与可重复构建。

局域网测试兼容模式默认关闭，需两端显式开启。仅专用私有 IPv4 直连监听接受兼容模式请求；加密握手失败后新建一次 TCP 连接并确认兼容模式，原生固定密码认证不变。跨网及中继保持强制加密。非加密数据无机密性和完整性保障。
