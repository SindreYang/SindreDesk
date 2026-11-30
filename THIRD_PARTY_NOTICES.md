# 第三方声明

SindreDesk 基于 RustDesk 1.4.9（6c578292e8ebbbec708b76986ba8c4bc7c509747）与 RustDesk Server OSS 1.1.16（73523b31cfd25d77dee862e6fc9f5e1fb5e485ef）。上游均采用 AGPL-3.0。保留原始版权声明和许可证。

对应源码：[RustDesk](https://github.com/rustdesk/rustdesk/tree/6c578292e8ebbbec708b76986ba8c4bc7c509747)、[RustDesk Server](https://github.com/rustdesk/rustdesk-server/tree/73523b31cfd25d77dee862e6fc9f5e1fb5e485ef)。本仓库提供角色修改与构建脚本。分发者须同时提供实际构建对应源码及适用的第三方许可证；仅此声明不代表完整依赖许可证清单。

Windows 自定义 Flutter Engine 来自 RustDesk Engine，当前使用可变下载入口，固定版本和校验仍是发布阻塞项。

稳定版 Windows 构建强制校验管理员配置的 WINDOWS_ENGINE_SHA256；预发行版未配置时仅记录警告。下载地址仍来自上游可变入口，哈希不匹配即拒绝构建。

0.x 开发版本与预发行版允许暂缺 Windows Engine SHA256，仅用于测试；其他稳定版仍强制校验。


Linux Host 发布包额外携带 GCC 13 的 `libstdc++.so.6` 与 `libgcc_s.so.1`。这些 GCC 运行时组件按 GPL-3.0 及 GCC Runtime Library Exception 的适用条款分发；实际安装的 `libstdc++6`、`libgcc-s1` 版权文件和 GPL-3 文本随包放在 `THIRD_PARTY_LICENSES/`。包内同时提供 `GCC_RUNTIME_SOURCE.txt`，分别记录两个运行库实际二进制包及对应源代码包名称、版本、APT 来源与 Launchpad 源码入口（正式分发前须核对可获取性）。启动脚本和 ELF 相对 RUNPATH 优先加载包内运行库，不替换系统级 C++ 运行库。
