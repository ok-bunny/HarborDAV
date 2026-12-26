import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

// Select the property-wrapper form for standalone Command Line Tools builds.
private typealias ViewState<Value> = SwiftUI.State<Value>

private func srgb(_ rgb: UInt32) -> Color {
    Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
          green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
}

private let harborAccent = srgb(0xaccee9)
private let harborSurface = srgb(0x223045)
private let harborSky = srgb(0x203b47)
private let harborMist = srgb(0x213046)
private let harborIris = srgb(0x30394f)

private struct MatteGrain: View {
    private static let tile = Bundle.main.url(forResource: "matte-grain", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        if let tile = Self.tile {
            Image(nsImage: tile)
                .interpolation(.none)
                .resizable(resizingMode: .tile)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }
}

private struct HarborWash: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            harborSurface
        } else {
            LinearGradient(colors: [harborSky, harborMist, harborIris],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay {
                    RadialGradient(colors: [harborMist.opacity(0.56), .clear], center: .bottomTrailing,
                                   startRadius: 0, endRadius: 350)
                }
                .overlay {
                    EllipticalGradient(stops: [
                        .init(color: .clear, location: 0.55),
                        .init(color: .white.opacity(0.025), location: 0.68),
                        .init(color: .white.opacity(0.11), location: 0.72),
                        .init(color: .white.opacity(0.035), location: 0.76),
                        .init(color: .clear, location: 0.89)
                    ], center: UnitPoint(x: 0.85, y: -0.58), endRadiusFraction: 1.28)
                }
                .overlay { MatteGrain().opacity(0.82) }
                .clipped()
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }
}

private struct FrostedSurface: View {
    var radius: CGFloat = 12
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if reduceTransparency {
                shape.fill(harborSurface)
            } else {
                shape.fill(.regularMaterial)
                shape.fill(harborSurface.opacity(0.54))
                MatteGrain().opacity(0.75).clipShape(shape)
            }
            shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.36), harborAccent.opacity(0.15)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .allowsHitTesting(false)
    }
}

private struct GlassTool: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        if reduceTransparency {
            content.background(harborSurface, in: shape)
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                content.background {
                    shape.fill(harborSurface.opacity(0.58))
                        .glassEffect(.regular.interactive(), in: shape)
                }
            } else {
                content.background(FrostedSurface(radius: 8))
            }
            #else
            content.background(FrostedSurface(radius: 8))
            #endif
        }
    }
}

private let brandImage = Bundle.main.url(forResource: "harbor-mark", withExtension: "png")
    .flatMap { NSImage(contentsOf: $0) }

private struct Panel<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FrostedSurface())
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

private enum AddressQR {
    static let context = CIContext()
    static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 16
        return cache
    }()

    static func image(for address: URL) -> NSImage? {
        let key = address.absoluteString as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(address.absoluteString.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: .init(scaleX: 8, y: 8))
        guard let pixels = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let result = NSImage(cgImage: pixels, size: NSSize(width: pixels.width, height: pixels.height))
        cache.setObject(result, forKey: key)
        return result
    }
}

private struct CopyAddressButton: View {
    let address: URL
    var accessibilityTitle = "复制连接地址"
    @ViewState private var feedback: (id: UUID, success: Bool)?

    var body: some View {
        let title = feedback.map { $0.success ? "已复制" : "复制失败" } ?? "复制地址"
        let symbol = feedback.map { $0.success ? "checkmark" : "exclamationmark.circle" } ?? "doc.on.doc"
        Button {
            let board = NSPasteboard.general
            board.clearContents()
            feedback = (UUID(), board.setString(address.absoluteString, forType: .string))
        } label: {
            Label(title, systemImage: symbol)
        }
        .accessibilityLabel(feedback == nil ? accessibilityTitle : title)
        .help(address.absoluteString)
        .onChange(of: address) { _ in feedback = nil }
        .task(id: feedback?.id) {
            guard feedback != nil else { return }
            do { try await Task.sleep(nanoseconds: 1_600_000_000) } catch { return }
            feedback = nil
        }
    }
}

private struct CodeView: View {
    let address: URL
    let image: NSImage

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: image)
                .interpolation(.none).resizable().scaledToFit()
                .frame(width: 176, height: 176)
                .padding(24).background(.white)
                .accessibilityLabel("共享地址二维码")
            Text(verbatim: address.absoluteString)
                .font(.system(.caption, design: .monospaced))
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            ShareLink(item: address) {
                Label("系统分享…", systemImage: "square.and.arrow.up")
            }
        }
        .foregroundStyle(.primary)
        .frame(width: 230).padding(16)
    }
}

private struct ConnectionPanel: View {
    let address: URL
    @ViewState private var showsCode = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Label("连接地址", systemImage: "link")
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: address.absoluteString)
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .lineLimit(1).minimumScaleFactor(0.68)
                    .help(address.absoluteString)
                HStack(spacing: 7) {
                    CopyAddressButton(address: address)
                        .buttonStyle(ConnectionButtonStyle(prominent: true))
                    Button { NSWorkspace.shared.open(address) } label: {
                        Label("浏览器打开", systemImage: "safari")
                    }
                    .help("在浏览器中打开")
                }
                .buttonStyle(ConnectionButtonStyle())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let qr = AddressQR.image(for: address) {
                Button { showsCode = true } label: {
                    VStack(spacing: 4) {
                        Image(nsImage: qr).interpolation(.none).resizable()
                            .frame(width: 64, height: 64)
                            .padding(12)
                            .background(.white, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        Text("扫码与分享").font(.caption)
                    }
                }
                .buttonStyle(.plain)
                .help("放大二维码或通过系统分享连接地址").accessibilityLabel("扫码与分享")
                .popover(isPresented: $showsCode) { CodeView(address: address, image: qr) }
            } else {
                ShareLink(item: address) { Label("分享链接", systemImage: "square.and.arrow.up") }
                    .buttonStyle(ConnectionButtonStyle())
            }
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 20).padding(.vertical, 17)
        .background {
            let plate = RoundedRectangle(cornerRadius: 14, style: .continuous)
            ZStack {
                if !reduceTransparency { plate.fill(.thinMaterial) }
                plate.fill(LinearGradient(colors: [
                    Color(red: 0.16, green: 0.31, blue: 0.38),
                    Color(red: 0.20, green: 0.30, blue: 0.44),
                    Color(red: 0.27, green: 0.33, blue: 0.47)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                .opacity(reduceTransparency ? 1 : 0.93)
                if !reduceTransparency { MatteGrain().clipShape(plate) }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.42), harborAccent.opacity(0.15)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
                .allowsHitTesting(false)
        }
    }
}

private struct ConnectionButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(prominent ? Color(white: 0.12) : .white)
            .padding(.vertical, 6).padding(.horizontal, 9)
            .frame(minWidth: 29)
            .background(Color.white.opacity(prominent ? 0.94 : 0.1), in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.16)) }
            .opacity(configuration.isPressed ? 0.72 : 1)
            .contentShape(Rectangle())
    }
}

struct MainView: View {
    @ObservedObject var store: ShareStore
    @ViewState private var isDropTarget = false
    @ViewState private var removal: Share?

    var body: some View {
        HSplitView {
            if !store.shares.isEmpty {
                sidebar.frame(minWidth: 174, idealWidth: 195, maxWidth: 218)
            }
            Group {
                if let share = store.shares.first(where: { $0.id == store.selection }) {
                    ShareDetail(store: store, share: share)
                        .id(share.id)
                } else {
                    emptyState
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(HarborWash())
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
                if let brandImage {
                    Image(nsImage: brandImage).resizable()
                        .frame(width: 35, height: 35)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "externaldrive.fill").font(.title2)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("HarborDAV")
                        .font(.system(size: 19, weight: .bold)).tracking(-0.6)
                    let count = store.shares.filter { store.phase($0.id) == .running }.count
                    if store.shares.count > 1 && count > 0 {
                        Text("\(count) 个共享运行中").font(.caption).foregroundStyle(.secondary)
                    }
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
            .padding(.bottom, 8)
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
                if let selected = store.shares.first(where: { $0.id == store.selection }),
                   store.phase(selected.id) == .stopped {
                    Button { removal = selected } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.borderless)
                    .help("移除所选共享").accessibilityLabel("移除所选共享")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
        }
        .background(harborSurface.opacity(0.33))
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
                    .frame(width: 30, height: 32)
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
            .background { if selected { FrostedSurface(radius: 10) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(share.name + "，" + phaseName(phase))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("在访达中显示") { reveal(share) }
            if phase == .stopped {
                Divider()
                Button("移除共享…") { removal = share }
            }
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
                    .keyboardShortcut("o")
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
    @FocusState private var portFocused: Bool
    @ViewState private var certificate: URL?
    @ViewState private var certificatePassword = ""
    @ViewState private var isShowingLogs = false
    @ViewState private var showsSettings = false

    private var phase: SharePhase { store.phase(share.id) }

    private var portText: Binding<String> {
        Binding(get: { store.portText(for: share) }, set: { store.setPortText($0, for: share) })
    }

    private var portValid: Bool { ShareStore.parsedPort(portText.wrappedValue) != nil }

    private var requiredSetting: String? {
        if !portValid { return "检查端口" }
        if share.tlsMode == .imported && (certificate != nil || !share.hasImportedIdentity) { return "导入证书" }
        if share.authentication && (share.username.isEmpty || (!share.hasPassword && password.wrappedValue.isEmpty)) {
            return "设置登录凭据"
        }
        return nil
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
                    .background(FrostedSurface(radius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(share.name.isEmpty ? "未命名共享" : share.name)
                        .font(.system(size: 23, weight: .bold)).tracking(-0.4)
                        .lineLimit(1).truncationMode(.middle)
                        .help(share.name)
                    HStack(spacing: 5) {
                        Circle().fill(phaseColor(phase)).frame(width: 7, height: 7)
                        Text(phaseName(phase)).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Spacer(minLength: 8)
                switch phase {
                case .starting, .stopping:
                    ProgressView().controlSize(.small)
                case .running:
                    Button { store.toggle(share.id) } label: { Label("停止共享", systemImage: "stop.fill") }
                        .buttonStyle(.bordered)
                case .stopped:
                    if let requiredSetting, !showsSettings {
                        Button(requiredSetting) { showsSettings = true }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button { store.toggle(share.id) } label: { Label("启动共享", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent)
                            .disabled(requiredSetting != nil)
                    }
                }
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
                if !store.logs(share.id).isEmpty {
                    Button { isShowingLogs = true } label: {
                        Label("活动日志", systemImage: "list.bullet.rectangle")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(harborAccent)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .modifier(GlassTool())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if showsSettings { settings } else { overview }
                }
                .padding(19)
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $isShowingLogs) { logSheet }
    }

    @ViewBuilder private var overview: some View {
        if phase == .running {
            ConnectionPanel(address: store.address(share))
        }
        Panel {
            HStack(spacing: 0) {
                overviewMetric("访问权限", value: share.readOnly ? "只读访问" : "允许读写",
                               icon: share.readOnly ? "eye" : "pencil")
                Divider().frame(height: 28)
                overviewMetric("身份验证", value: share.authentication ? (share.digestAuth ? "Digest 登录" : "Basic 登录") : "无需登录",
                               icon: share.authentication ? "lock" : "lock.open")
            }
        }
        directoryPanel(editable: false)
    }

    private func overviewMetric(_ title: String, value: String, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(harborAccent)
                .frame(width: 32, height: 32)
                .background(harborAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.system(size: 13, weight: .semibold))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    private func directoryPanel(editable: Bool) -> some View {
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
                    Button { reveal(share) } label: { Image(systemName: "arrow.up.forward.square") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("在访达中显示主目录").help("在访达中显示主目录")
                }
                if editable || !share.mounts.isEmpty {
                    Divider()
                    mountOptions(editable: editable)
                }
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
                    TextField("端口", text: portText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 88)
                        .focused($portFocused)
                        .onSubmit { store.finishPortEdit(for: share.id) }
                        .onChange(of: portFocused) { if !$0 { store.finishPortEdit(for: share.id) } }
                        .onDisappear { store.finishPortEdit(for: share.id) }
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

        directoryPanel(editable: phase == .stopped)
    }

    private func mountOptions(editable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(share.mounts.isEmpty ? "附加目录" : "附加目录（\(share.mounts.count)）")
                .accessibilityAddTraits(.isHeader)
            if editable {
                Text("名称会成为连接地址中的路径。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(share.mounts) { mount in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if editable {
                            Text("/").font(.body.monospaced())
                            TextField("地址中的名称", text: Binding(
                                get: { store.shares.first(where: { $0.id == share.id })?.mounts.first(where: { $0.id == mount.id })?.name ?? mount.name },
                                set: { name in
                                    editMounts { mounts in
                                        if let index = mounts.firstIndex(where: { $0.id == mount.id }) {
                                            mounts[index].name = name
                                        }
                                    }
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                            Button {
                                editMounts { $0.removeAll { $0.id == mount.id } }
                            } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("移除附加目录").accessibilityLabel("移除附加目录")
                        } else {
                            Text(verbatim: "/" + mount.name + "/")
                                .font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if phase == .running {
                                let url = store.address(share).appendingPathComponent(mount.name, isDirectory: true)
                                CopyAddressButton(address: url, accessibilityTitle: "复制「" + mount.name + "」的地址")
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                    Text(mount.folder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled).help(mount.folder)
                }
            }
            if editable {
                Button(action: chooseMounts) { Label("添加附加目录…", systemImage: "plus") }
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 10)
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
