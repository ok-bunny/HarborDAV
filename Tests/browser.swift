import AppKit
import Foundation
import WebKit

struct BrowserFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
func waitUntil(_ label: String, condition: () async throws -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 15
    while ProcessInfo.processInfo.systemUptime < deadline {
        if try await condition() { return }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw BrowserFailure("Timed out: " + label)
}

@MainActor
final class Page: NSObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    private let window: NSWindow
    var pickerChoice: (urls: [URL], directory: Bool)?
    var pickerError: String?
    var confirmMessage: String?
    var confirmAnswer: (@MainActor (Bool) -> Void)?
    private var loads = 0
    private var failure: Error?

    init(javaScript: Bool, width: Int = 1000, height: Int = 750, appearance: NSAppearance.Name? = nil) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = javaScript
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        web = WKWebView(frame: rect, configuration: config)
        window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = web
        if let appearance { window.appearance = NSAppearance(named: appearance) }
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        let choice = pickerChoice
        pickerChoice = nil
        guard let choice, parameters.allowsDirectories == choice.directory else {
            pickerError = "WebKit did not request the expected file picker mode."
            completionHandler(nil)
            return
        }
        completionHandler(choice.urls)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        confirmMessage = message
        confirmAnswer = completionHandler
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loads += 1 }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failure = error }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failure = error }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failure = BrowserFailure("WebKit content process exited.") }

    func navigation(_ action: () async throws -> Void) async throws {
        let before = loads
        failure = nil
        try await action()
        try await waitUntil("WebKit navigation") {
            if let error = self.failure { throw error }
            return self.loads > before
        }
    }

    func evaluate(_ expression: String, in world: WKContentWorld? = nil) async throws -> String {
        let result: Any = try await withCheckedThrowingContinuation { continuation in
            web.evaluateJavaScript(expression, in: nil, in: world ?? .defaultClient) { result in
                continuation.resume(with: result)
            }
        }
        guard let text = result as? String else { throw BrowserFailure("Invalid JavaScript result.") }
        return text
    }

    func savePreview(_ name: String) async throws {
        guard let path = ProcessInfo.processInfo.environment["HARBORDAV_BROWSER_SHOTS"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = try await web.takeSnapshot(configuration: nil)
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw BrowserFailure("Empty web snapshot") }
        try png.write(to: folder.appendingPathComponent(name + ".png"))
    }

    func verifyBrand(scripting: Bool) async throws {
        let validHead = try await evaluate("""
            (() => {
              const base = location.origin + '/.harbordav/brand-v1/';
              const declared = (rel, file) => {
                const links = document.head.querySelectorAll('link[rel~="' + rel + '"]');
                return links.length === 1 && links[0].href === base + file;
              };
              return String(declared('icon', 'mark.ico?v=2') && declared('apple-touch-icon', 'mark.png?v=2'));
            })()
            """)
        guard validHead == "true" else { throw BrowserFailure("Expected same-origin tab and touch icons in the HTML head.") }
        guard scripting else { return }
        try await waitUntil("decoded header mark next to the brand name") {
            try await self.evaluate("""
                (() => {
                  const home = document.querySelector('.hd-brand');
                  const img = home?.querySelector('img');
                  const rect = img?.getBoundingClientRect();
                  return String(img?.complete && img.naturalWidth > 0 && rect.width >= 16 && rect.height >= 16 &&
                    img.currentSrc === location.origin + '/.harbordav/brand-v1/mark.png?v=2' &&
                    rect.right <= home.querySelector('span').getBoundingClientRect().left &&
                    home.textContent.trim() === 'HarborDAV');
                })()
                """) == "true"
        }
    }

    func expectHidden(_ show: Bool, label: String) async throws {
        try await waitUntil(label) {
            try await self.evaluate("""
                (() => {
                  const flag = document.querySelector('#hd-show-hidden');
                  const listed = [...document.querySelectorAll('table td a')].some(a => a.textContent === '.隐藏样本.txt');
                  return String(flag && !flag.disabled && flag.checked === \(show) && listed === \(show)
                    && document.querySelector('main').dataset.showHidden === '\(show ? "1" : "0")');
                })()
                """) == "true"
        }
    }

    func toggleHidden(_ show: Bool) async throws {
        _ = try await evaluate("document.querySelector('#hd-show-hidden').click(); 'clicked'")
        try await expectHidden(show, label: "hidden toggle: \(show)")
    }

    func checkPreferences(_ url: URL) async throws {
        try await expectHidden(false, label: "default hidden listing")
        let length = try await evaluate("String(history.length)")
        try await toggleHidden(true)
        guard try await evaluate("String(history.length)") == length else { throw BrowserFailure("Toggle added a history entry.") }
        let sorted = URL(string: "?C=M;O=D#files", relativeTo: url)!.absoluteURL
        try await navigation { web.load(URLRequest(url: sorted)) }
        try await expectHidden(true, label: "saved preference with a sorted deep link")
        guard try await evaluate("String(location.search.includes('C=M') && location.search.includes('O=D') && location.hash === '#files')") == "true" else {
            throw BrowserFailure("Saved preference lost sort order or fragment.")
        }
        guard try await evaluate("String([...document.querySelectorAll('table th a')].every(a => a.href.includes('showHidden=1')))") == "true" else {
            throw BrowserFailure("Sort links lost the visibility preference.")
        }
        try await click("#hd-mounts a", label: "影像 归档")
        try await expectHidden(true, label: "mounted directory preference")
        try await verifyBrand(scripting: true)
        guard try await evaluate("String([...document.querySelectorAll('table td a')].every(a => !a.href.includes('showHidden=')))") == "true" else {
            throw BrowserFailure("Visibility leaked into a file download URL.")
        }
        try await toggleHidden(false)
        try await navigation { web.goBack() }
        try await expectHidden(false, label: "updated preference on back navigation")
        try await navigation { web.goForward() }
        try await expectHidden(false, label: "updated preference on forward navigation")
        try await navigation { web.load(URLRequest(url: url)) }
    }

    func verifyRoot(_ stage: String, scripting: Bool) async throws {
        guard try await evaluate("String(!document.querySelector('.hd-crumb, a[rel=up]'))") == "true" else {
            throw BrowserFailure("\(stage): the root has an invalid parent link.")
        }
        let dark = try await evaluate("""
            (() => {
              const root = getComputedStyle(document.documentElement);
              return String(root.colorScheme === 'dark' && root.backgroundColor === 'rgb(28, 40, 55)' &&
                getComputedStyle(document.body).color === 'rgb(237, 244, 249)' &&
                document.querySelector('meta[name="theme-color"]')?.content === '#1c2837');
            })()
            """)
        guard dark == "true" else { throw BrowserFailure("\(stage): the directory lost its fixed dark theme.") }
        let links = try await evaluate("""
            Array.from(document.querySelectorAll('#hd-mounts a'), a => {
              const rect = a.getBoundingClientRect();
              return [a.textContent, decodeURIComponent(new URL(a.href).pathname), rect.width > 0 && rect.height > 0].join('|');
            }).sort().join(';')
            """)
        let expected = ["影像 归档", "工作资料"].map { "\($0)|/\($0)/|true" }.sorted().joined(separator: ";")
        guard links == expected else {
            let body = try await evaluate("document.body.innerText.slice(0, 500)")
            throw BrowserFailure("\(stage): unexpected mount navigation '\(links)' in '\(body)'")
        }
        let tools = try await evaluate("String(document.querySelectorAll('#hd-tools').length)")
        guard tools == (scripting ? "1" : "0") else { throw BrowserFailure("\(stage): toolbar count \(tools)") }
        if scripting { try await verifyShortcuts(stage, count: 2) }
    }

    func verifyShortcuts(_ stage: String, count: Int) async throws {
        guard try await evaluate("""
            (() => {
              const nav = document.querySelector('#hd-mounts');
              const section = document.querySelector('.hd-library');
              const list = section.getBoundingClientRect();
              const links = Array.from(nav.querySelectorAll('a'));
              return String(nav.getBoundingClientRect().bottom < list.top &&
                section.querySelector('h2').textContent === '主目录' &&
                links.length === \(count) && links.every(a => {
                  const box = a.getBoundingClientRect();
                  return !a.hasAttribute('aria-current') && box.bottom < list.top &&
                    box.left >= list.left && box.right <= list.right;
                }) && document.documentElement.scrollWidth <= innerWidth);
            })()
            """) == "true" else { throw BrowserFailure("\(stage): mount shortcuts must sit above the main directory.") }
    }

    func renderedPalette() async throws -> String {
        try await evaluate("""
            JSON.stringify(['body', '.hd-top', '.hd-library', '.hd-drive', '#hd-tools button'].map(selector => {
              const style = getComputedStyle(document.querySelector(selector));
              return [style.color, style.backgroundColor, style.backgroundImage];
            }))
            """)
    }

    func click(_ selector: String, label: String) async throws {
        try await navigation {
            let clicked = try await evaluate("""
                (() => {
                    const link = Array.from(document.querySelectorAll('\(selector)')).find(a => a.textContent.trim() === '\(label)');
                    if (!link) return 'missing';
                    link.click();
                    return 'clicked';
                })()
                """)
            guard clicked == "clicked" else { throw BrowserFailure("Missing link: " + label) }
        }
    }

    func verifyFile() async throws {
        try await click("#hd-mounts a", label: "影像 归档")
        guard try await evaluate("String(document.querySelectorAll('#hd-mounts').length)") == "0" else {
            throw BrowserFailure("Mount navigation leaked into a nested folder.")
        }
        try await click("table td a", label: "片单 01.txt")
        guard try await evaluate("document.body.innerText.trim()") == "browser-check-content" else {
            throw BrowserFailure("The mounted file did not open.")
        }
    }

    func checkParentNavigation(_ root: URL) async throws {
        let nested = root.appendingPathComponent("项目文档", isDirectory: true)
            .appendingPathComponent("年报 #1 +%", isDirectory: true)
        let deepLink = URL(string: "?C=M;O=D;showHidden=1", relativeTo: nested)!.absoluteURL
        try await navigation { web.load(URLRequest(url: deepLink)) }
        guard try await evaluate("""
            (() => {
              const title = document.querySelector('h1').getBoundingClientRect();
              const crumbs = document.querySelector('.hd-location h1 + .hd-crumb');
              const links = Array.from(crumbs?.querySelectorAll('a') ?? []);
              const path = crumbs?.getBoundingClientRect();
              return String(!document.querySelector('.hd-parent, .hd-top .hd-crumb') &&
                path?.top >= title.bottom && Math.abs(path.left - title.left) < 1 &&
                links.map(a => a.textContent).join('/') === '共享文件/项目文档' &&
                links[1].rel === 'up' && links[1].getBoundingClientRect().height >= 32 &&
                !document.querySelector('.hd-empty').hidden && document.documentElement.scrollWidth <= innerWidth);
            })()
            """) == "true" else { throw BrowserFailure("The path below the title is missing or clipped.") }
        try await savePreview("parent-link")
        try await click(".hd-crumb a[rel=up]", label: "项目文档")
        try await savePreview("parent-with-files")
        guard try await evaluate("""
            String(decodeURIComponent(location.pathname) === '/项目文档/' &&
                   location.search.includes('C=M') && location.search.includes('O=D') &&
                   document.querySelector('#hd-show-hidden').checked)
            """) == "true" else { throw BrowserFailure("Parent link lost its directory, sort order, or hidden preference.") }
        try await click(".hd-crumb a[rel=up]", label: "共享文件")
        try await verifyRoot("returned from nested folder", scripting: true)
        try await navigation { web.load(URLRequest(url: deepLink)) }
        try await click(".hd-crumb a", label: "共享文件")
        try await verifyRoot("jumped directly to the root", scripting: true)
        try await click("#hd-mounts a", label: "影像 归档")
        guard try await evaluate("""
            String(!document.querySelector('#hd-mounts') &&
                   document.querySelector('h1').textContent === '影像 归档' &&
                   document.querySelector('.hd-library h2').textContent !== '主目录')
            """) == "true" else { throw BrowserFailure("A mounted folder was labelled as the root.") }
        try await toggleHidden(false)
        try await click(".hd-crumb a[rel=up]", label: "共享文件")
        try await verifyRoot("returned from mount", scripting: true)
        try await expectHidden(false, label: "returned with hidden items switched off")
    }

}

@main
private enum BrowserTest {
    @MainActor
    static func check() async throws {
        let fm = FileManager.default
        let fixture = fm.temporaryDirectory.appendingPathComponent("HarborBrowser-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: fixture) }
        let state = fixture.appendingPathComponent("configuration")
        let root = fixture.appendingPathComponent("empty root")
        let media = fixture.appendingPathComponent("volume/影像")
        let parked = fixture.appendingPathComponent("unplugged")
        let docs = fixture.appendingPathComponent("工作")
        for folder in [root, media, docs] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("browser-check-content".utf8).write(to: media.appendingPathComponent("片单 01.txt"))
        let script = URL(fileURLWithPath: CommandLine.arguments[1])
        var store = ShareStore(directory: state, script: script)
        defer { store.shutdown() }
        guard let id = store.add([root]).first, var share = store.shares.first else {
            throw BrowserFailure(store.errorMessage ?? "Could not create share.")
        }
        share.host = "127.0.0.1"
        share.port = try availablePort()
        share.mounts = [Mount(name: "影像 归档", folder: media.path), Mount(name: "工作资料", folder: docs.path)]
        share.readOnly = false
        share.resumeOnLaunch = true
        store.update(share)
        let url = store.address(share)
        func ready() async throws {
            try await waitUntil("service startup") {
                if let error = store.errorMessage { throw BrowserFailure(error + "\n" + store.logs(id).joined(separator: "\n")) }
                return store.phase(id) == .running
            }
        }
        store.toggle(id)
        try await ready()
        let page = Page(javaScript: true, appearance: .aqua)
        try await page.navigation { page.web.load(URLRequest(url: url)) }
        try await page.verifyBrand(scripting: true)
        try await page.verifyRoot("first load", scripting: true)
        guard try await page.evaluate("""
            String(getComputedStyle(document.documentElement).getPropertyValue('--matte-grain')
              .includes('data:image/png;base64,'))
            """) == "true" else { throw BrowserFailure("The bundled matte texture was not loaded.") }
        for i in 1...3 {
            try await page.navigation { page.web.reload() }
            try await page.verifyRoot("reload \(i)", scripting: true)
        }
        guard try await page.evaluate("String(!document.querySelector('.hd-empty').hidden)") == "true" else {
            throw BrowserFailure("Empty folder hint is missing.")
        }
        for directory in [root, media] {
            try Data("hidden fixture".utf8).write(to: directory.appendingPathComponent(".隐藏样本.txt"))
        }
        for name in ["项目文档", "现场录音"] {
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: root.appendingPathComponent("项目文档/年报 #1 +%"),
                               withIntermediateDirectories: true)
        let longName = "家庭影像资料归档与备份说明_2026-12_StorageAndRecoveryNotesForTheArchive.md"
        for name in ["归档清单.csv", "工作笔记.md", "播放器连接说明.txt", longName] {
            try Data("HarborDAV browser fixture".utf8).write(to: root.appendingPathComponent(name))
        }
        try await page.navigation { page.web.reload() }
        try await page.savePreview("desktop")
        let mobile = Page(javaScript: true, width: 390, height: 844, appearance: .darkAqua)
        try await mobile.navigation { mobile.web.load(URLRequest(url: url)) }
        try await mobile.verifyBrand(scripting: true)
        try await mobile.verifyRoot("mobile", scripting: true)
        guard try await mobile.evaluate("String(document.documentElement.scrollWidth <= innerWidth)") == "true" else {
            throw BrowserFailure("Horizontal overflow on a phone-sized viewport.")
        }
        guard try await mobile.evaluate("String([...document.querySelectorAll('td.hd-size')].some(td => /^\\d+ B$/.test(td.textContent)))") == "true" else {
            throw BrowserFailure("Byte sizes have no unit.")
        }
        let compact = Page(javaScript: true, width: 320, height: 700, appearance: .aqua)
        try await compact.navigation { compact.web.load(URLRequest(url: url)) }
        try await compact.verifyRoot("compact layout", scripting: true)
        let fits = try await compact.evaluate("""
            (() => {
              const link = [...document.querySelectorAll('.hd-name a')].find(a => a.textContent === '\(longName)');
              if (!link) return 'false';
              const row = link.closest('tr');
              const file = link.querySelector('.hd-filename').getBoundingClientRect();
              const size = row.querySelector('.hd-size').getBoundingClientRect();
              const date = row.querySelector('.hd-date').getBoundingClientRect();
              return String(document.documentElement.scrollWidth <= innerWidth && file.width > 0 &&
                file.right <= size.left + 1 && file.bottom <= date.top + 1 &&
                decodeURIComponent(new URL(link.href).pathname.split('/').at(-1)) === link.textContent);
            })()
            """)
        guard fits == "true" else { throw BrowserFailure("Long file name or metadata overlapped on a narrow phone.") }
        try await compact.savePreview("compact")
        try await mobile.savePreview("mobile")
        try await mobile.checkParentNavigation(url)
        print("PASS parent navigation from a direct deep link, an empty folder, and a mounted folder")
        let lightPhone = Page(javaScript: true, width: 390, height: 844, appearance: .aqua)
        try await lightPhone.navigation { lightPhone.web.load(URLRequest(url: url)) }
        try await lightPhone.verifyRoot("light system appearance", scripting: true)
        let referencePalette = try await mobile.renderedPalette()
        guard try await lightPhone.renderedPalette() == referencePalette else {
            throw BrowserFailure("System appearance changed the colors of the shared page.")
        }
        try await lightPhone.savePreview("mobile-system-light")
        try await page.checkPreferences(url)
        try await page.toggleHidden(true)
        do {
            try await page.checkUploads(root: root, client: fixture.appendingPathComponent("upload source"))
        } catch {
            throw BrowserFailure(error.localizedDescription + "\n" + store.logs(id).suffix(12).joined(separator: "\n"))
        }
        try await page.expectHidden(true, label: "hidden files after upload refresh")
        try await page.verifyFile()
        print("PASS initial load, repeated reloads, browser upload, in-place refresh and mounted file navigation")
        let basic = Page(javaScript: false, appearance: .aqua)
        try await basic.navigation { basic.web.load(URLRequest(url: url)) }
        try await basic.verifyBrand(scripting: false)
        try await basic.verifyRoot("without JavaScript", scripting: false)
        try await basic.click("noscript a", label: "显示隐藏文件")
        guard try await basic.evaluate("String([...document.querySelectorAll('table td a')].some(a => a.textContent.trim() === '.隐藏样本.txt'))") == "true" else {
            throw BrowserFailure("JavaScript-disabled visibility control failed.")
        }
        try await basic.verifyFile()
        print("PASS JavaScript-disabled listing and file navigation")

        store.shutdown()
        try fm.moveItem(at: media, to: parked)
        store = ShareStore(directory: state, script: script)
        guard store.shares.first?.mounts == share.mounts else { throw BrowserFailure("Saved mounts did not round-trip.") }
        store.restoreServices()
        try await ready()
        try await page.navigation { page.web.load(URLRequest(url: url)) }
        try await page.verifyRoot("restored with offline disk", scripting: true)
        try await waitUntil("offline marker") {
            try await page.evaluate("document.querySelector('#hd-mounts')?.innerText ?? ''").contains("暂不可用")
        }
        try await page.click("#hd-mounts a", label: "工作资料")
        guard try await page.evaluate("document.querySelector('h1')?.textContent ?? ''") == "工作资料" else {
            throw BrowserFailure("Available mount stopped working while the other was offline.")
        }
        print("PASS saved configuration, restart with one mount offline and healthy sibling")
        try fm.moveItem(at: parked, to: media)
        try await page.navigation { page.web.load(URLRequest(url: url)) }
        try await page.verifyRoot("restored disk", scripting: true)
        try await page.verifyFile()
        print("PASS remounted folder without a service restart")
        store.toggle(id)
        try await waitUntil("stop before read-only check") { store.phase(id) == .stopped }
        share.readOnly = true
        store.update(share)
        store.toggle(id)
        try await ready()
        try await page.navigation { page.web.load(URLRequest(url: url)) }
        try await page.expectHidden(true, label: "read-only preference")
        try await page.click("#hd-mounts a", label: "影像 归档")
        try await page.click(".hd-crumb a[rel=up]", label: "共享文件")
        try await page.expectHidden(true, label: "returning from a read-only mount")
        guard try await page.evaluate("String(!document.querySelector('#hd-tools') && document.querySelector('.hd-permission').textContent === '只读访问')") == "true" else {
            throw BrowserFailure("Read-only share exposed write controls.")
        }
        try await page.toggleHidden(false)
        try await page.toggleHidden(true)
        store.toggle(id)
        try await waitUntil("stop before same-origin second share") { store.phase(id) == .stopped }
        let secondRoot = fixture.appendingPathComponent("another-share")
        try fm.createDirectory(at: secondRoot, withIntermediateDirectories: true)
        try Data("another fixture".utf8).write(to: secondRoot.appendingPathComponent(".隐藏样本.txt"))
        guard let secondID = store.add([secondRoot]).first,
              var second = store.shares.first(where: { $0.id == secondID }) else { throw BrowserFailure("Missing second fixture") }
        second.host = share.host
        second.port = share.port
        store.update(second)
        store.toggle(secondID)
        try await waitUntil("second share startup") {
            if let error = store.errorMessage { throw BrowserFailure(error) }
            return store.phase(secondID) == .running
        }
        try await page.navigation { page.web.load(URLRequest(url: url)) }
        try await page.expectHidden(false, label: "new share on same origin has its own preference")
        guard try await page.evaluate("String(!document.querySelector('#hd-mounts'))") == "true" else {
            throw BrowserFailure("A share without mounts showed a shortcut bar.")
        }
        store.toggle(secondID)
        try await waitUntil("stop before adding one mount") { store.phase(secondID) == .stopped }
        for name in ["文档", "照片", "视频", "音乐", "项目"] {
            try fm.createDirectory(at: secondRoot.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        second.readOnly = false
        second.mounts = [Mount(name: "archive", folder: media.path)]
        store.update(second)
        store.toggle(secondID)
        try await waitUntil("single mount startup") {
            if let error = store.errorMessage { throw BrowserFailure(error) }
            return store.phase(secondID) == .running
        }
        try await page.navigation { page.web.load(URLRequest(url: url)) }
        try await page.verifyShortcuts("single mount", count: 1)
        guard try await page.evaluate("document.querySelector('.hd-count').textContent") == "5 个文件夹" else {
            throw BrowserFailure("The main directory counted a shortcut as a regular folder.")
        }
        try await page.savePreview("single-mount")
        try await page.click("#hd-mounts a", label: "archive")
        try await page.savePreview("inside-mount")
        try await page.click(".hd-crumb a[rel=up]", label: "共享文件")
        try await page.verifyShortcuts("back from the only mount", count: 1)
        print("PASS independent shortcuts and main directory with zero, one and multiple mounts")
        print("PASS desktop and mobile layout, read-only and writable views, hidden preferences and navigation")
    }

    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await check()
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(("FAIL " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }
}
