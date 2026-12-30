# HarborDAV

[简体中文](README.md) · [Website](https://ok-bunny.github.io/HarborDAV/en/) · [Releases](https://github.com/ok-bunny/HarborDAV/releases)

Share folders from a Mac or Windows 11 PC. Other devices on the same network can use a browser, Finder, File Explorer or a WebDAV client. The management window and browser interface are in Simplified Chinese.

## Downloads

| Platform | Hardware | Download |
| --- | --- | --- |
| Windows 11 x64 · 1.4.5 | Intel and AMD PCs | [Portable ZIP for x64](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.5/HarborDAV-v1.4.5-Windows-11-x64.zip) |
| Windows 11 ARM64 · 1.4.5 | Arm devices and Parallels on Apple silicon | [Portable ZIP for ARM64](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.5/HarborDAV-v1.4.5-Windows-11-arm64.zip) |
| macOS · 1.4.4 | Apple silicon, macOS 13 or later | [macOS ARM64 ZIP](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.4/HarborDAV-v1.4.4-macOS-arm64.zip) |

[Windows source folder](Windows/) · [Windows source ZIP](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.5/HarborDAV-v1.4.5-Windows-source.zip) · [Windows SHA-256](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.5/SHA256SUMS.txt) · [macOS SHA-256](https://github.com/ok-bunny/HarborDAV/releases/download/v1.4.4/SHA256SUMS.txt)

**[Windows 1.4.5](https://github.com/ok-bunny/HarborDAV/releases/tag/v1.4.5)** lets you browse other folders while uploading. It checks for read-only targets and rolls back file operations if saving WebDAV properties fails. Quit the old version and launch the new one under the same Windows account to retain your settings. [macOS remains at 1.4.4](https://github.com/ok-bunny/HarborDAV/releases/tag/v1.4.4).

## Start a share

1. **Windows 11** — Extract the ZIP to a local folder and launch `HarborDAV.exe`. The runtime is bundled. The executable is unsigned. **macOS** — Extract the ZIP and move `HarborDAV.app` to Applications. The Mac app is locally signed and has not been notarized by Apple.
2. Click **选择文件夹** or drag a folder into the window. New shares listen on all IPv4 interfaces and allow anonymous read access. Before starting a share, open **设置** to change its address, port, permissions, login or HTTPS settings.
3. Click **启动共享**. Copy the URL from **概览** or scan its QR code. Connect using a browser or WebDAV client.
4. Closing the window keeps active shares available. Use the menu bar on a Mac or the notification area on Windows to manage shares and quit.

## Browse and upload

- **附加目录** contains shortcuts to additional folders. **主目录** lists the main folder. Follow the path below a folder’s name to return to its parent or the home page.
- **显示隐藏文件** toggles hidden items in the browser. WebDAV clients use their own display settings.
- To upload, stop the share, turn off **只读访问** in Settings and restart the share. Select files or a whole folder, or drag items into the browser. Progress is shown for the batch. Use a WebDAV client for moves, copies, deletes and file locks.
- Enable **需要登录** to require Basic or Digest authentication. Use HTTPS to protect credentials and file contents. Both versions can generate a self-signed certificate or import a PKCS #12 identity.

## Build and test

- **Windows 11** — Install the .NET 10 SDK. In [Windows](Windows/), run `build.cmd x64` or `build.cmd arm64`. Run `test.cmd` to test WebDAV, the WPF UI and browser interactions with WebView2. [Component licenses](Windows/Licenses/)
- **macOS** — Install Xcode Command Line Tools with Apache and APR headers. Run `./build.sh` at the repository root, then `./Tests/smoke.sh` and `./Tests/browser.sh`. [Component sources and notices](Vendor/SOURCES)

The tests use temporary folders and loopback ports. User shares, credentials and certificates are stored outside the app.
