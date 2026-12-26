import AppKit
import Combine
import SwiftUI

private final class StatusDropView: NSView {
    var accept: (([URL]) -> Void)?
    var showMenu: (() -> Void)?
    private var highlighted = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("HarborDAV 共享菜单")
    }
    required init?(coder: NSCoder) { nil }

    private func folders(_ sender: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        highlighted = !folders(sender).isEmpty
        needsDisplay = true
        return highlighted ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        highlighted = false
        needsDisplay = true
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let dropped = folders(sender)
        highlighted = false
        needsDisplay = true
        guard !dropped.isEmpty else { return false }
        accept?(dropped)
        return true
    }
    override func draw(_ rect: NSRect) {
        if highlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.3).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
        }
    }
    override func mouseDown(with event: NSEvent) { showMenu?() }
    override func rightMouseDown(with event: NSEvent) { showMenu?() }
    override func accessibilityPerformPress() -> Bool { showMenu?(); return true }
}

private final class HarborDelegate: NSObject, NSApplicationDelegate {
    private lazy var store = ShareStore()
    private lazy var window: NSWindow = {
        let view = NSHostingController(rootView: MainView(store: store))
        let window = NSWindow(contentViewController: view)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.title = "HarborDAV"
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 920, height: 680))
        window.contentMinSize = NSSize(width: 720, height: 510)
        window.center()
        window.setFrameAutosaveName("HarborDAV.Main")
        return window
    }()
    private var status: NSStatusItem!
    private var quickMenu: NSMenu?
    private var subscription: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = status.button {
            let overlay = StatusDropView(frame: button.bounds)
            overlay.autoresizingMask = [.width, .height]
            overlay.accept = { [weak self] urls in self?.startDropped(urls) }
            overlay.showMenu = { [weak self] in self?.showStatusMenu() }
            button.addSubview(overlay)
        }
        refreshStatus()
        subscription = store.objectWillChange
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refreshStatus() }
        store.restoreServices()
        if store.shares.isEmpty { showWindow() }
    }

    private func refreshStatus() {
        let count = store.shares.filter { store.phase($0.id) == .running }.count
        let symbol = count == 0 ? "externaldrive" : "externaldrive.connected.to.line.below"
        let title = count == 0 ? "HarborDAV · 共享已停止" : "HarborDAV · 正在运行 \(count) 个共享"
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        icon?.isTemplate = true
        status.button?.image = icon
        status.button?.toolTip = title + "\n将文件夹拖到此处以启动共享"
    }

    private func startDropped(_ urls: [URL]) {
        let ids = store.add(urls)
        guard store.errorMessage == nil else { showWindow(); return }
        let paths = Set(urls.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
        let matched = store.shares.filter { paths.contains($0.folder) }
        for share in matched where store.phase(share.id) == .stopped { store.toggle(share.id) }
        store.selection = ids.first ?? matched.first?.id
        showWindow()
    }

    @objc private func showWindow() {
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func toggleFromMenu(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        store.selection = id
        store.toggle(id)
        if store.errorMessage != nil { showWindow() }
    }

    @objc private func showStatusMenu() {
        guard let button = status.button else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let open = menu.addItem(withTitle: "打开 HarborDAV", action: #selector(showWindow), keyEquivalent: "")
        open.target = self
        if !store.shares.isEmpty {
            menu.addItem(.separator())
            for share in store.shares {
                let phase = store.phase(share.id)
                let verb: String
                switch phase {
                case .stopped: verb = "启动"
                case .running: verb = "停止"
                case .starting: verb = "正在启动"
                case .stopping: verb = "正在停止"
                }
                let item = menu.addItem(withTitle: verb + " · " + share.name, action: #selector(toggleFromMenu(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = share.id
                item.isEnabled = phase == .running || phase == .stopped
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 HarborDAV", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        quickMenu = menu
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 3), in: button)
    }

    private func installMenu() {
        let bar = NSMenu()
        let app = NSMenu(title: "HarborDAV")
        let item = NSMenuItem()
        item.submenu = app
        bar.addItem(item)
        app.addItem(withTitle: "关于 HarborDAV", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 HarborDAV", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出 HarborDAV", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "编辑")
        let editing = NSMenuItem()
        editing.submenu = edit
        bar.addItem(editing)
        for (title, action, key) in [("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        let windows = NSMenu(title: "窗口")
        let windowItem = NSMenuItem()
        windowItem.submenu = windows
        bar.addItem(windowItem)
        windows.addItem(withTitle: "显示主窗口", action: #selector(showWindow), keyEquivalent: "1").target = self
        windows.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = bar
        NSApp.windowsMenu = windows
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { store.shutdown() }
}

@main
enum HarborApp {
    static func main() {
        umask(0o077)
        let app = NSApplication.shared
        app.appearance = NSAppearance(named: .darkAqua)
        app.setActivationPolicy(.accessory)
        let delegate = HarborDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
