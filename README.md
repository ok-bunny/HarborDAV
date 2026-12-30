# HarborDAV

[English](README.en.md) · [中文官网](https://ok-bunny.github.io/HarborDAV/) · [发行版本](https://github.com/ok-bunny/HarborDAV/releases)

HarborDAV 是一款适用于 macOS 和 Windows 11 的中文 WebDAV 文件共享应用。选好文件夹后，其他设备就能通过浏览器浏览、下载文件，或通过 WebDAV 客户端挂载目录。开启写入权限后，也可以从浏览器上传整个文件夹。

## 下载

| 系统 | 适用设备 | 下载 |
| --- | --- | --- |
| Windows 11 x64 · 1.4.5 | Intel、AMD 电脑 | [x64 便携版 ZIP](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.5/HarborDAV-v1.4.5-Windows-11-x64.zip) |
| Windows 11 ARM64 · 1.4.5 | Windows on Arm、Apple 芯片上的 Parallels | [ARM64 便携版 ZIP](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.5/HarborDAV-v1.4.5-Windows-11-arm64.zip) |
| macOS · 1.4.4 | Apple 芯片 Mac，macOS 13 及以上 | [macOS ARM64 ZIP](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.4/HarborDAV-v1.4.4-macOS-arm64.zip) |

[Windows 源码目录](Windows/) · [Windows 源码 ZIP](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.5/HarborDAV-v1.4.5-Windows-source.zip) · [Windows SHA-256](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.5/SHA256SUMS.txt) · [macOS SHA-256](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.4/SHA256SUMS.txt)

**[Windows 1.4.5](https://github.com/ok-bunny/HarborDAV/releases/tag/v1.4.5)** 支持在上传期间浏览其他目录。覆盖前会检查只读文件，属性保存失败时会回滚文件操作。退出旧版并在同一 Windows 账户下运行新版即可保留已有设置。[macOS 版保持 1.4.4](https://github.com/ok-bunny/HarborDAV/releases/tag/v1.4.4)。

## 安装与首次连接

1. **Windows 11**　解压到本地文件夹，双击 `HarborDAV.exe`。已包含 .NET 运行时，程序未做代码签名。**macOS**　解压后将 `HarborDAV.app` 放入「应用程序」。Mac 版使用本机临时签名，未经过 Apple 公证。
2. 点击「选择文件夹」或把文件夹拖入主窗口。新共享默认允许可连接的设备匿名浏览和下载。若要限制访问，请先在「设置」中开启「需要登录」并填写用户名和密码。
3. 点击「启动共享」，在「概览」中复制连接地址，或点击「扫码与分享」放大二维码。同一网络下的设备可以用浏览器打开这个地址，也能用访达或 Windows 文件资源管理器连接。

## 在网页里管理文件

- **浏览与下载**　点击文件名下载或预览，点击目录名进入下一级。当前文件夹名称下方会显示可点击的路径。点最后一个目录名返回上一级，点「共享文件」回到首页。「显示隐藏文件」可以切换点号文件和带 macOS 隐藏标记的项目。浏览器会为每个共享记住该选择。
- **上传与建目录**　要允许写入，先停止共享，在「设置」里关闭「只读访问」，然后重新启动。网页会显示「上传文件」「上传文件夹」和「新建文件夹」。
- **传输整个文件夹**　将文件夹拖到网页上，或点击「上传文件夹」。上传会保留子目录结构，显示当前文件、已传字节和整体进度。遇到同名文件时可以选择覆盖或跳过。如果浏览器的文件夹选择器只返回文件，可在支持目录拖放的浏览器里拖入文件夹，以包含空目录。
- **客户端文件操作**　可写共享支持 WebDAV 的复制、移动、重命名、删除和文件锁，适合通过访达或其他 WebDAV 客户端整理文件。

## 管理多个目录

**多个独立共享**适合分开设置账号、端口或读写权限。在左侧添加文件夹，每个共享可以独立启停。端口默认从 8787 起分配，还可以选择监听某个网络接口或仅允许本机连接。

**同一地址下的附加目录**适合把多个磁盘上的资料放在一个入口。停止共享后，在「设置」的「共享目录」下点击「添加附加目录」，再为文件夹指定访问名称。附加目录沿用主共享的账号和权限。「概览」会直接列出已添加的目录和本机路径。共享运行时，点击目录旁的复制按钮，可以把直达地址粘贴到 WebDAV 客户端。

网页首页的「附加目录」是一组独立的快捷入口。下方的「主目录」只列出主目录里的文件和文件夹，数量不含快捷入口。点击入口后，页面标题会变为所选目录的名称。点击标题下的「共享文件」即可回到首页。

外置磁盘暂时离线时，网页会标记对应附加目录，其他可用目录仍可访问。磁盘重新挂载到原路径后，刷新网页即可恢复入口。

## 认证、HTTPS 与运行状态

- **认证**　每个共享都可选择 Basic 或 Digest。首次设置或更改密码后，可以点击「保存密码」，也可以直接启动，让应用保存当前输入的密码。使用 Basic 时建议启用 HTTPS，以加密传输凭据。
- **HTTPS**　可以自动生成自签名证书，或导入含证书和私钥的 PKCS #12 文件。使用自签名证书时，客户端需要信任该证书。Windows 版还支持导入 `.pfx` 文件。
- **后台运行**　关闭窗口后，已启动的共享会继续运行。通过 Mac 菜单栏或 Windows 通知区域的图标可以重新打开管理窗口、启停共享或退出程序。勾选打开应用时启动共享的选项后，下次打开应用会恢复该共享。
- **故障排查**　从「活动日志」查看最近的请求和启动错误。主目录无法读取时，请确认磁盘已挂载，并检查当前账户的访问权限。Mac 用户还可以检查「系统设置 → 隐私与安全性 → 文件与文件夹」中 HarborDAV 对相应位置的访问权限。端口被占用时，可在停止状态下修改端口。

## 从源码构建

### Windows 11

使用 .NET 10 SDK，在 `Windows` 目录运行 `build.cmd arm64` 或 `build.cmd x64`。运行 `test.cmd` 检查 WPF 界面、WebView2 交互及 WebDAV 读写。[Windows 构建说明](Windows/README.md) · [使用指南](Windows/README.txt)

### macOS

需要 macOS 和带有 Apache、APR 开发头文件的 Xcode Command Line Tools。在仓库根目录运行构建脚本。

```sh
./build.sh
```

发布包使用本机临时签名，未经过 Apple 公证。构建脚本会校验随源码分发的第三方依赖，构建当前 CPU 架构的应用并进行本机临时签名。产物为 `build/HarborDAV.app`。

在同一目录运行测试。测试使用临时文件夹和本机回环端口。

```sh
./Tests/smoke.sh
./Tests/browser.sh
```

协议测试覆盖文件操作、读写权限、认证和 HTTPS。浏览器测试用 WebKit 验证目录导航、上传、隐藏文件开关及手机尺寸的布局。

要生成用于分发的 ZIP，可运行以下命令。压缩包仅收录签名应用所需文件，使用统一的 ZIP 时间戳和文件权限。

```sh
python3 Tools/package-release.py build/HarborDAV.app dist/HarborDAV-macOS.zip
```

## 第三方组件

Windows 版使用 .NET、WPF、Kestrel 和 QRCoder。[Windows 组件许可](Windows/Licenses)

Mac 版使用 Apache HTTP Server 核心和目录索引模块，并使用 macOS 提供的 WebDAV 模块与 PCRE2 库。第三方来源、版权和许可见仓库内的上游文件。应用包也包含对应许可声明。[组件来源](Vendor/SOURCES) · [Apache HTTP Server 许可](Vendor/LICENSE-httpd) · [Apache NOTICE](Vendor/NOTICE-httpd) · [PCRE2 许可](Vendor/LICENSE-pcre2)
