import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

// Select the property-wrapper form for standalone Command Line Tools builds.
private typealias ViewState<Value> = SwiftUI.State<Value>

private let harborAccent = Color(nsColor: NSColor(name: nil) { appearance in
    if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
        return NSColor(srgbRed: 0.32, green: 0.76, blue: 0.71, alpha: 1)
    }
    return NSColor(srgbRed: 0.05, green: 0.43, blue: 0.42, alpha: 1)
})

private struct Panel<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct SettingLine<Content: View>: View {
    var title: String
    var detail: String?
    @ViewBuilder var content: () -> Content

    init(_ title: String, detail: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.detail = detail
        self.content = content
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            content()
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
    }
}

private struct CodeView: View {
    let address: URL

    var body: some View {
        VStack(spacing: 12) {
            if let image = qrImage() {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 178, height: 178)
                    .padding(15)
                    .background(.white)
                    .accessibilityLabel("共享地址二维码")
            }
            Text(address.absoluteString)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
        }
        .frame(width: 224)
        .padding(18)
    }

    private func qrImage() -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(address.absoluteString.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let image = output.transformed(by: .init(scaleX: 8, y: 8))
        guard let pixels = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: pixels, size: NSSize(width: pixels.width, height: pixels.height))
    }
}

private struct ConnectionPanel: View {
    let address: URL
    let phase: SharePhase
    @ViewState private var showsCode = false
    @ViewState private var lastCopy: UUID?
    private var running: Bool { phase == .running }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("连接地址", systemImage: "link")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(running ? Color(red: 0.56, green: 0.96, blue: 0.72) : phaseColor(phase))
                        .frame(width: 6, height: 6)
                    Text(phaseName(phase)).font(.caption.weight(.semibold))
                }
                .padding(.vertical, 3).padding(.horizontal, 8)
                .background((running ? Color.white : Color.secondary).opacity(0.13), in: Capsule())
            }
            Text(verbatim: address.absoluteString)
                .font(.system(size: 19, weight: .semibold, design: .monospaced))
                .foregroundStyle(running ? Color.white : Color.primary)
                .textSelection(.enabled)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if running {
                HStack(spacing: 7) {
                    Button(action: copyAddress) {
                        Label(lastCopy == nil ? "复制地址" : "已复制", systemImage: lastCopy == nil ? "doc.on.doc" : "checkmark")
                    }
                    .help("复制连接地址")
                    Button { NSWorkspace.shared.open(address) } label: {
                        Label("浏览器打开", systemImage: "safari")
                    }
                    .help("在浏览器中打开")
                    Spacer(minLength: 0)
                    Button { showsCode.toggle() } label: { Image(systemName: "qrcode") }
                        .help("显示二维码")
                        .accessibilityLabel("显示二维码")
                        .popover(isPresented: $showsCode) { CodeView(address: address).foregroundStyle(.primary) }
                    ShareLink(item: address) { Image(systemName: "square.and.arrow.up") }
                        .help("分享连接地址")
                        .accessibilityLabel("分享连接地址")
                }
                .buttonStyle(ConnectionButtonStyle())
            }
        }
        .foregroundStyle(running ? Color.white.opacity(0.88) : Color.secondary)
        .padding(.horizontal, 17).padding(.vertical, 14)
        .background {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(running ? AnyShapeStyle(LinearGradient(colors: [
                    Color(red: 0.06, green: 0.31, blue: 0.32),
                    Color(red: 0.08, green: 0.39, blue: 0.38)
                ], startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(harborAccent.opacity(0.07)))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(harborAccent.opacity(running ? 0.12 : 0.16))
                .allowsHitTesting(false)
        }
    }

    private func copyAddress() {
        let token = UUID()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address.absoluteString, forType: .string)
        lastCopy = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if lastCopy == token { lastCopy = nil }
        }
    }
}

private struct ConnectionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .foregroundStyle(.white)
            .padding(.vertical, 5).padding(.horizontal, 9)
            .frame(minWidth: 28)
            .background(Color.white.opacity(configuration.isPressed ? 0.28 : 0.13), in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.19)) }
            .contentShape(Rectangle())
    }
}

struct MainView: View {
    @ObservedObject var store: ShareStore
    @ViewState private var isDropTarget = false
    @ViewState private var removal: Share?

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 178, idealWidth: 198, maxWidth: 224)
            Group {
                if let share = store.shares.first(where: { $0.id == store.selection }) {
                    ShareDetail(store: store, share: share)
                        .id(share.id)
                } else {
                    emptyState
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 720, minHeight: 510)
        .tint(harborAccent)
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 10)
                    .inset(by: 5)
                    .strokeBorder(harborAccent, style: StrokeStyle(lineWidth: 3, dash: [8, 5]))
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter {
                $0.isFileURL && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            guard !folders.isEmpty else { return false }
            store.add(folders)
            return true
        } isTargeted: { isDropTarget = $0 }
        .alert("无法完成操作", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .confirmationDialog("移除这个共享？", isPresented: Binding(
            get: { removal != nil },
            set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { share in
            Button("移除共享", role: .destructive) { store.remove(share.id) }
            Button("取消", role: .cancel) { }
        } message: { share in
            Text("仅移除“\(share.name)”的共享设置。文件夹及其中的文件会保留在磁盘上。")
        }
        .onAppear { store.refreshInterfaces() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refreshInterfaces()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "server.rack")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color(red: 0.05, green: 0.43, blue: 0.42).gradient, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text("HarborDAV")
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                    let count = store.shares.filter { store.phase($0.id) == .running }.count
                    Text(count > 0 ? "\(count) 个共享运行中" : "服务已停止")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 22)

            HStack {
                Text("共享文件夹")
                Spacer()
                Text("\(store.shares.count)").monospacedDigit()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 17)
            .padding(.bottom, 5)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(store.shares) { share in
                            sidebarRow(share).id(share.id)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                }
                .onChange(of: store.selection) { selection in
                    if let selection { scroll.scrollTo(selection) }
                }
            }
            .onMoveCommand { direction in
                guard let index = store.shares.firstIndex(where: { $0.id == store.selection }) else { return }
                if direction == .up && index > 0 { store.selection = store.shares[index - 1].id }
                if direction == .down && index + 1 < store.shares.count { store.selection = store.shares[index + 1].id }
            }
            Divider()
            HStack(spacing: 8) {
                Button(action: chooseFolders) {
                    Label("添加文件夹", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("o")
                Spacer()
                Button {
                    removal = store.shares.first(where: { $0.id == store.selection })
                } label: {
                    Image(systemName: "minus")
                }
                .buttonStyle(.borderless)
                .disabled(store.selection.map { store.phase($0) != .stopped } ?? true)
                .help("移除所选共享")
                .accessibilityLabel("移除所选共享")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.35))
    }

    private func sidebarRow(_ share: Share) -> some View {
        let selected = store.selection == share.id
        let phase = store.phase(share.id)
        let protocolName = share.tlsMode == .off ? "HTTP" : "HTTPS"
        return Button { store.selection = share.id } label: {
            HStack(spacing: 8) {
                Image(systemName: phase == .running ? "folder.fill" : "folder")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(selected ? harborAccent : Color.secondary)
                    .frame(width: 29, height: 29)
                    .background((selected ? harborAccent : Color.secondary).opacity(0.11),
                                in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 3) {
                    Text(share.name.isEmpty ? "未命名共享" : share.name)
                        .fontWeight(selected ? .semibold : .medium)
                        .lineLimit(1)
                    Text("\(protocolName) · \(String(share.port))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                Circle().fill(phaseColor(phase)).frame(width: 6, height: 6)
                    .help(phaseName(phase))
            }
            .padding(.horizontal, 9).padding(.vertical, 8)
            .background(selected ? harborAccent.opacity(0.13) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(share.name + "，" + phaseName(phase))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("在访达中显示") { reveal(share) }
            Divider()
            Button("移除共享…") { removal = share }
                .disabled(phase != .stopped)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(harborAccent)
                .padding(.bottom, 2)
            Text(store.shares.isEmpty ? "共享你的第一个文件夹" : "选择一个共享文件夹")
                .font(.title2.weight(.semibold))
            Text(store.shares.isEmpty ? "将文件夹拖入窗口，或从访达中选择。" : "在左侧查看连接地址和共享设置。")
                .foregroundStyle(.secondary)
            if store.shares.isEmpty {
                Button(action: chooseFolders) { Label("选择文件夹…", systemImage: "folder") }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 5)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.title = "选择要共享的文件夹"
        panel.prompt = "添加共享"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { store.add(panel.urls) }
    }
}

private func phaseName(_ phase: SharePhase) -> String {
    switch phase {
    case .stopped: return "已停止"
    case .starting: return "启动中"
    case .running: return "运行中"
    case .stopping: return "停止中"
    }
}

private func phaseColor(_ phase: SharePhase) -> Color {
    switch phase {
    case .stopped: return .secondary.opacity(0.6)
    case .starting, .stopping: return .orange
    case .running: return .green
    }
}

private func reveal(_ share: Share) {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: share.folder, isDirectory: true)])
}

private struct ShareDetail: View {
    @ObservedObject var store: ShareStore
    let share: Share
    @ViewState private var portText: String
    @ViewState private var certificate: URL?
    @ViewState private var certificatePassword = ""
    @ViewState private var isShowingLogs = false
    @ViewState private var showsMounts = false
    @ViewState private var showsSettings = false

    init(store: ShareStore, share: Share) {
        self.store = store
        self.share = share
        _portText = State(initialValue: String(share.port))
    }

    private var phase: SharePhase { store.phase(share.id) }

    private var portValid: Bool {
        guard let value = Int(portText) else { return false }
        return (1...65535).contains(value)
    }

    private var pendingCertificate: Bool {
        share.tlsMode == .imported && certificate != nil
    }

    private var password: Binding<String> {
        Binding(get: { store.passwordDraft(for: share) },
                set: { store.setPasswordDraft($0, for: share) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(harborAccent)
                    .frame(width: 38, height: 38)
                    .background(harborAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(share.name.isEmpty ? "未命名共享" : share.name)
                        .font(.system(size: 22, weight: .semibold))
                        .lineLimit(1)
                    Button { reveal(share) } label: {
                        HStack(spacing: 4) {
                            Text("在访达中显示")
                            Image(systemName: "arrow.up.right")
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("在访达中显示 " + share.folder)
                }
                Spacer(minLength: 8)
                if phase == .starting || phase == .stopping {
                    ProgressView().controlSize(.small)
                }
                Group {
                    if phase == .running || phase == .stopping {
                        Button { store.toggle(share.id) } label: { Label("停止共享", systemImage: "stop.fill") }
                            .buttonStyle(.bordered)
                    } else {
                        Button { store.toggle(share.id) } label: { Label("启动共享", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .controlSize(.regular)
                .disabled(phase == .starting || phase == .stopping || (phase == .stopped && (!portValid || pendingCertificate)))
            }
            .padding(.horizontal, 20).padding(.top, 17).padding(.bottom, 14)
            HStack {
                Picker("共享视图", selection: $showsSettings) {
                    Text("概览").tag(false)
                    Text("设置").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 145, alignment: .leading)
                Spacer()
                Button { isShowingLogs = true } label: {
                    Label("活动日志", systemImage: "list.bullet.rectangle")
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if showsSettings { settings } else { overview }
                }
                .padding(19)
                .frame(maxWidth: 850)
                .frame(maxWidth: .infinity)
            }
            .background(Color(nsColor: .underPageBackgroundColor).opacity(0.22))
        }
        .sheet(isPresented: $isShowingLogs) { logSheet }
    }

    @ViewBuilder private var overview: some View {
        ConnectionPanel(address: store.address(share), phase: phase)
        HStack(spacing: 10) {
            overviewMetric("访问权限", value: share.readOnly ? "只读访问" : "允许读写",
                           icon: share.readOnly ? "eye" : "pencil")
            overviewMetric("身份验证", value: share.authentication ? (share.digestAuth ? "Digest 登录" : "Basic 登录") : "无需登录",
                           icon: share.authentication ? "lock" : "lock.open")
        }
        directoryOptions
        let recent = store.logs(share.id).suffix(3)
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                sectionTitle("最近活动")
                Panel {
                    ForEach(Array(recent.enumerated()), id: \.offset) { entry in
                        if entry.offset > 0 { Divider().padding(.leading, 14) }
                        Text(verbatim: entry.element)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                    }
                }
            }
        }
    }

    private func overviewMetric(_ title: String, value: String, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(harborAccent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.system(size: 13, weight: .semibold))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1)) }
    }

    private var directoryOptions: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("共享目录")
            Panel {
                SettingLine("主目录") {
                    Text(share.folder)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(share.folder)
                }
                Divider()
                mountOptions
            }
        }
    }

    @ViewBuilder private var settings: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("共享设置")
            Panel {
                SettingLine("共享名称") {
                    TextField("共享名称", text: field(\.name))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 235, alignment: .trailing)
                }
                Divider()
                SettingLine("打开 App 时启动此共享") {
                    Toggle("打开 App 时启动此共享", isOn: field(\.resumeOnLaunch))
                        .labelsHidden().toggleStyle(.switch)
                }
            }
            .disabled(phase != .stopped)
        }
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("连接设置")
            Panel {
                SettingLine("监听地址") {
                    Picker("监听地址", selection: field(\.host)) {
                        Text("所有网络接口").tag("0.0.0.0")
                        Text("仅本机 · 127.0.0.1").tag("127.0.0.1")
                        ForEach(store.interfaces.filter { $0.address != "0.0.0.0" && $0.address != "127.0.0.1" }, id: \.address) { device in
                            Text("\(device.name) · \(device.address)").tag(device.address)
                        }
                        if share.host != "0.0.0.0" && share.host != "127.0.0.1" && !store.interfaces.contains(where: { $0.address == share.host }) {
                            Text("\(share.host)（当前不可用）").tag(share.host)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 235, alignment: .trailing)
                }
                Divider()
                SettingLine("端口", detail: portValid ? nil : "可用范围为 1–65535。") {
                    TextField("端口", text: $portText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 88)
                        .onChange(of: portText) { newValue in
                            if portValid, let value = Int(newValue) { field(\.port).wrappedValue = value }
                        }
                }
                Divider()
                SettingLine("HTTPS 证书") {
                    Picker("HTTPS 证书", selection: field(\.tlsMode)) {
                        Text("关闭（HTTP）").tag(TLSMode.off)
                        Text("自动生成自签名证书").tag(TLSMode.generated)
                        Text("导入 PKCS #12 证书").tag(TLSMode.imported)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 235, alignment: .trailing)
                }
                if share.tlsMode == .imported {
                    Divider()
                    importOptions
                } else if share.tlsMode == .generated {
                    Text("首次连接时，客户端可能需要手动信任自签名证书。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 15).padding(.bottom, 11)
                }
            }
            .disabled(phase != .stopped)
        }

        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("访问权限")
            Panel {
                SettingLine("只读访问", detail: share.readOnly ? "客户端可以浏览和下载文件。" : "客户端可以添加、修改和删除文件。") {
                    Toggle("只读访问", isOn: field(\.readOnly)).labelsHidden().toggleStyle(.switch)
                }
                Divider()
                SettingLine("需要登录", detail: share.authentication ? nil : "能连接到此地址的设备均可访问。") {
                    Toggle("需要登录", isOn: field(\.authentication)).labelsHidden().toggleStyle(.switch)
                }
                if share.authentication {
                    Divider()
                    SettingLine("认证方式") {
                        Picker("认证方式", selection: field(\.digestAuth)) {
                            Text("Basic").tag(false)
                            Text("Digest").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 148)
                    }
                    Divider()
                    SettingLine("用户名") {
                        TextField("用户名", text: field(\.username))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 235, alignment: .trailing)
                    }
                    Divider()
                    SettingLine("密码", detail: password.wrappedValue.isEmpty ? nil : "启动共享时会自动保存。") {
                        SecureField(share.username.isEmpty ? "先填写用户名" : (share.hasPassword ? "已设置，输入可更换" : "输入新密码"), text: password)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 170)
                            .disabled(share.username.isEmpty)
                            .onSubmit { savePassword() }
                            .id(share.username)
                        Button("保存密码", action: savePassword)
                            .disabled(password.wrappedValue.isEmpty)
                    }
                    if share.tlsMode == .off && !share.digestAuth {
                        Text("Basic 凭据在 HTTP 连接中以明文传输。可在上方启用 HTTPS。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 15).padding(.bottom, 11)
                    }
                }
            }
            .disabled(phase != .stopped)
        }

        directoryOptions
    }

    private var mountOptions: some View {
        DisclosureGroup(isExpanded: $showsMounts) {
            VStack(alignment: .leading, spacing: 9) {
                Text("附加目录使用同一端口和访问权限。填写的名称会成为连接地址中的路径。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(share.mounts) { mount in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("/").font(.body.monospaced())
                            TextField("地址中的名称", text: Binding(
                                get: { store.shares.first(where: { $0.id == share.id })?.mounts.first(where: { $0.id == mount.id })?.name ?? mount.name },
                                set: { newName in
                                    editMounts { mounts in
                                        if let index = mounts.firstIndex(where: { $0.id == mount.id }) {
                                            mounts[index].name = newName
                                        }
                                    }
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .disabled(phase != .stopped)
                            if phase == .running {
                                let url = store.address(share).appendingPathComponent(mount.name, isDirectory: true)
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                                } label: { Image(systemName: "doc.on.doc") }
                                .help("复制附加目录地址")
                                .accessibilityLabel("复制附加目录地址")
                            }
                            Button {
                                editMounts { $0.removeAll { $0.id == mount.id } }
                            } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .disabled(phase != .stopped)
                            .help("移除附加目录")
                            .accessibilityLabel("移除附加目录")
                        }
                        Text(mount.folder)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(mount.folder)
                    }
                }
                Button(action: chooseMounts) { Label("添加附加目录…", systemImage: "plus") }
                    .disabled(phase != .stopped)
            }
            .padding(.vertical, 6)
        } label: {
            Text(share.mounts.isEmpty ? "附加目录" : "附加目录（\(share.mounts.count)）")
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
    }

    private func editMounts(_ edit: (inout [Mount]) -> Void) {
        guard var current = store.shares.first(where: { $0.id == share.id }) else { return }
        edit(&current.mounts)
        store.update(current)
    }

    private func chooseMounts() {
        let panel = NSOpenPanel()
        panel.title = "选择添加到本共享的文件夹"
        panel.prompt = "添加目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        editMounts { mounts in
            for url in panel.urls {
                let base = url.lastPathComponent
                var name = base
                var suffix = 2
                while mounts.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    name = "\(base)-\(suffix)"
                    suffix += 1
                }
                mounts.append(Mount(name: name, folder: url.path))
            }
        }
    }

    private var importOptions: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: "doc.badge.gearshape")
                Text(certificate?.lastPathComponent ?? (share.hasImportedIdentity ? "已导入证书" : "尚未导入证书"))
                    .font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("选择证书…", action: chooseCertificate)
            }
            if certificate != nil {
                HStack {
                    SecureField("证书口令（如有）", text: $certificatePassword)
                        .textFieldStyle(.roundedBorder)
                    Button("导入", action: importCertificate)
                    Button("取消") { certificate = nil; certificatePassword = "" }
                }
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 10)
    }

    private var logSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(share.name)的活动日志").font(.headline)
                Spacer()
                Button("完成") { isShowingLogs = false }.keyboardShortcut(.defaultAction)
            }
            Divider()
            let logLines = store.logs(share.id)
            if logLines.isEmpty {
                Text("暂无记录。启动共享后，服务状态和访问记录会显示在这里。")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    Text(logLines.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 300, idealHeight: 380)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.headline).padding(.leading, 2)
    }

    private func field<T>(_ path: WritableKeyPath<Share, T>) -> Binding<T> {
        Binding {
            (store.shares.first { $0.id == share.id } ?? share)[keyPath: path]
        } set: { value in
            guard var current = store.shares.first(where: { $0.id == share.id }) else { return }
            current[keyPath: path] = value
            store.update(current)
        }
    }

    private func chooseCertificate() {
        let panel = NSOpenPanel()
        panel.title = "选择 PKCS #12 证书"
        panel.prompt = "选择"
        panel.allowedContentTypes = ["p12", "pfx"].compactMap { UTType(filenameExtension: $0) }
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            certificate = panel.url
            certificatePassword = ""
        }
    }

    private func importCertificate() {
        guard let certificate else { return }
        do {
            try store.importCertificate(certificate, password: certificatePassword, for: share.id)
            self.certificate = nil
            certificatePassword = ""
        } catch { store.errorMessage = error.localizedDescription }
    }

    private func savePassword() {
        let value = store.passwordDraft(for: share)
        guard !value.isEmpty else { return }
        do {
            try store.setPassword(value, for: share.id)
        } catch { store.errorMessage = error.localizedDescription }
    }
}
