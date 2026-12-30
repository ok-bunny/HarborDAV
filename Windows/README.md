# HarborDAV 1.4.5 · Windows 11

Windows 版使用 WPF 管理窗口、通知区域图标和 ASP.NET Core Kestrel。网页沿用 1.4.4 的 `browser.js`、图标和磨砂纹理。Windows 和 macOS 各自保存配置。使用步骤和连接示例见 [使用说明](README.txt)。

## 1.4.5 更新

- 覆盖或删除前检查只读文件和子项，属性保存失败时回滚已执行的文件操作。允许只改变大小写的重命名。复制或覆盖文件时保留 Windows 隐藏属性。
- 上传接收期间允许列目录和其他上传。提交前重新确认目标版本、路径与锁，避免覆盖先完成的写入。
- 编辑用户名时保留旧凭据，提交新用户名与新密码时一起更新。无效的附加目录名留在输入框中，不会覆盖启动配置。共享状态文件清理失败时单独提醒。
- 减少重复的属性和设置写入，复用目录枚举信息和侧栏行，日志有变化时才重新生成文本。

沿用 1.4.4 的配置位置和 Windows 用户保护方式。在同一 Windows 账户运行新版即可读取已有设置。升级前请等待传输结束并从托盘退出旧版。

## 在 Windows 上构建

在 Windows 11 中打开项目目录，用 .NET 10 SDK 构建。可以使用系统安装的 SDK，也可将微软官方 SDK ZIP 解压到 `%LOCALAPPDATA%\HarborDAV.Build\sdk`。后一种方式只在构建脚本的进程内设置工具路径。初次构建时 NuGet 会恢复相应架构的运行库和 QRCoder。

```bat
build.cmd arm64
build.cmd x64
```

直接运行 `build.cmd` 会构建两种架构。每个 `dist\HarborDAV-v1.4.5-Windows-11-*.zip` 内包含独立的 `HarborDAV.exe`、说明和第三方许可。无需安装 .NET 运行时。更新依赖时同步检查 `Licenses` 内的声明。构建脚本不对应用进行 Authenticode 签名。

## 验证

```bat
test.cmd
```

在本机随机回环端口创建独立的临时共享，测试多目录、WebDAV 文件操作、条件写入、分段读取、文件锁、认证和 HTTPS。再通过 WPF 渲染窗口，用 WebView2 验证网页交互，预览输出到 `dist\preview`。WebView2 只用于网页测试。可传入 `arm64` 或 `x64` 指定可运行的目标。

要验证 Parallels 映射目录，运行 `bin\checks\arm64\app\HarborDAV.exe mapped "测试目录"`，最后一个参数换成可写的测试目录。测试会创建并删除一个带随机名称的子文件夹。要手动验证 Windows WebClient，可运行同一测试程序并传入 `client`，它会输出本机端口，保持测试共享 25 秒后退出。

## 运行方式

- 窗口和托盘共用同一个进程。每项共享独立监听，使用当前 Windows 用户的文件权限。关闭窗口后继续运行，从托盘菜单退出时关闭共享。
- 新共享默认监听所有 IPv4 接口、允许匿名只读访问。若要限制范围，请在启动前更改监听地址或开启认证。应用不调整防火墙、网络模式、系统证书信任或开机启动项。
- Windows 用户配置在 `%LOCALAPPDATA%\HarborDAV`。校验凭据与证书使用当前用户的 Windows 数据保护 API。活动日志只保存在内存，每项共享保留最近 200 条。
- 网页与 WebDAV 列表使用独立的隐藏文件规则。WebDAV 支持深度 0 和 1 的 PROPFIND、独占写锁及自定义属性。锁在停止共享后释放。不会跟随 Windows 重解析点，需按实际路径选择链接目标文件夹。
- 此项目不包含 macOS 的 Apache 服务组件。Windows 版使用 WPF、Windows 系统分享、Kestrel 和 QRCoder 完成对应功能。
