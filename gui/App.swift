import AppKit
import SwiftUI

final class StudioDelegate: NSObject, NSApplicationDelegate {
    var controller: StudioController?
    private var window: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let model: StudioController
        if let flag = CommandLine.arguments.firstIndex(of: "--smoke-test"), flag + 1 < CommandLine.arguments.count {
            let root = URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true)
            let terminal = TerminalIntegration(root: root.appendingPathComponent("Terminal"), rc: root.appendingPathComponent(".zshrc"))
            model = StudioController(configURL: root.appendingPathComponent("config.json"), terminalIntegration: terminal,
                                     readOriginalsOnOpen: false)
            let demo = ["uuid":"7642C803-47FE-448C-8F25-9083C084D19E",
                        "serial":"DEMO00001234", "mlb":"BOARD0000000001", "model":"Mac14,6",
                        "ecid":"0123456789ABCDEF", "hostname":"sample.local", "disk":"8741278A-50E6-4E77-9057-C3B57F222201"]
            for i in model.config.fields.indices {
                model.config.fields[i].realValue = demo[model.config.fields[i].id]
            }
        } else {
            model = StudioController()
            model.syncTerminalRuntimeOnLaunch()
            model.prepareFridaOnLaunch()
        }
        controller = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Dolos"
        window.minSize = NSSize(width: 840, height: 640)
        window.contentView = NSHostingView(rootView: StudioView(store: model))
        window.isReleasedWhenClosed = false
        if !CommandLine.arguments.contains("--smoke-test") { window.setFrameAutosaveName("DolosWindow") }
        window.center()
        self.window = window
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 Dolos", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        let saveItem = NSMenuItem(title: "保存配置", action: #selector(saveConfiguration), keyEquivalent: "s")
        saveItem.target = self
        fileMenu.addItem(saveItem)
        let revealItem = NSMenuItem(title: "在 Finder 中显示配置", action: #selector(revealConfiguration), keyEquivalent: "")
        revealItem.target = self
        fileMenu.addItem(revealItem)
        fileItem.submenu = fileMenu
        menu.addItem(fileItem)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        menu.addItem(editItem)
        NSApp.mainMenu = menu
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let flag = CommandLine.arguments.firstIndex(of: "--smoke-test"),
           CommandLine.arguments.count > flag + 1 {
            runSmokeTest(window: window, model: model, directory: URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true))
        }
    }
    @objc private func saveConfiguration() { controller?.save() }
    @objc private func revealConfiguration() { controller?.revealConfiguration() }
    private func runSmokeTest(window: NSWindow, model: StudioController, directory: URL) {
        window.appearance = NSAppearance(named: .aqua)
        func capture(_ name: String) throws {
            guard let view = window.contentView else { throw AppError.message("No content view") }
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw AppError.message("No rendering surface") }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw AppError.message("PNG encoding failed") }
            try data.write(to: directory.appendingPathComponent(name + ".png"))
        }
        func finish(_ success: Bool, _ text: String) {
            let result: [String: Any] = ["success": success, "message": text, "windowVisible": window.isVisible, "width": window.frame.width, "height": window.frame.height]
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: directory.appendingPathComponent("result.json"))
            }
            model.prepareToQuit()
            NSApp.stop(nil)
            exit(success ? 0 : 1)
        }
        func captureCompact(_ pages: ArraySlice<String>) {
            guard let page = pages.first else { finish(true, "All eight native views, call-log filtering, region artwork, save/revert and bundled probe passed."); return }
            if page == "region" {
                model.config.setRegionEnabled(true)
                model.config.selectRegion("SG")
            }
            model.page = page
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                do { try capture(page + "-dark-compact"); captureCompact(pages.dropFirst()) }
                catch { finish(false, error.localizedDescription) }
            }
        }
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { finish(false, error.localizedDescription); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            do {
                guard RegionPreset.artwork.count == RegionPreset.all.count else { throw AppError.message("地区插画不完整") }
                try capture("fields")
                let original = model.config.fields
                model.config.target.arguments = "--example\nspace containing argument"
                guard model.save(), try model.store.load()?.fields == original else { throw AppError.message("UI save changed identities") }
                model.config.target.arguments = "discard me"
                model.revert()
                guard model.config.target.arguments == "--example\nspace containing argument" else { throw AppError.message("UI revert failed") }
                model.config.target.arguments = ""
                guard model.save() else { throw AppError.message("UI save failed") }
                model.config.setRegionEnabled(true)
                model.config.selectRegion("JP")
                model.config.region.timezoneEnabled = true
                model.config.region.localeEnabled = true
                model.config.region.languagesEnabled = true
                model.page = "region"
            } catch { finish(false, error.localizedDescription); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                do {
                    try capture("region")
                    model.revert()
                    model.page = "process"
                } catch { finish(false, error.localizedDescription); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    do { try capture("process") }
                    catch { finish(false, error.localizedDescription); return }
                    for index in model.config.fields.indices { model.config.fields[index].enabled = true }
                    model.run(probe: true)
                    let deadline = Date().addingTimeInterval(15)
                    func checkResult() {
                        if model.running && Date() < deadline { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: checkResult); return }
                        guard !model.running, model.status.hasPrefix("验证通过") else { finish(false, model.status + " " + (model.error ?? "")); return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            do {
                                guard model.save() else { throw AppError.message("UI save before compact capture failed") }
                                model.refreshCallLogs()
                                model.callLogQuery = "IOPlatformUUID"
                                guard !model.filteredCallLogs.isEmpty else { throw AppError.message("Call log search did not match a fingerprint") }
                                model.callLogQuery = "definitely-no-match"
                                guard model.filteredCallLogs.isEmpty else { throw AppError.message("Call log empty search state failed") }
                                model.callLogQuery = ""
                                try capture("logs")
                                window.appearance = NSAppearance(named: .darkAqua)
                                window.setContentSize(NSSize(width: 840, height: 640))
                                model.config.target.mode = .attach
                                model.page = "process"
                            } catch { finish(false, error.localizedDescription); return }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                do {
                                    try capture("process-dark-compact")
                                    model.page = "terminal"
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                        do {
                                            try capture("terminal-dark-compact")
                                            captureCompact(["fields", "history", "security", "region", "call-logs"][...])
                                        }
                                        catch { finish(false, error.localizedDescription) }
                                    }
                                }
                                catch { finish(false, error.localizedDescription) }
                            }
                        }
                    }
                    checkResult()
                }
            }
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else { return .terminateNow }
        if controller.dirty {
            let alert = NSAlert()
            alert.messageText = "保存修改后退出？"
            alert.informativeText = "未保存的标识值、规则和启动程序配置将在退出后丢失。"
            alert.addButton(withTitle: "保存并退出")
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "放弃修改")
            switch alert.runModal() {
            case .alertFirstButtonReturn: if !controller.save() { return .terminateCancel }
            case .alertSecondButtonReturn: return .terminateCancel
            default: break
            }
        }
        controller.prepareToQuit()
        return .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct DolosApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = StudioDelegate()
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}

let panelColor = Color(nsColor: .controlBackgroundColor)
let pageColor = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 0.078, green: 0.098, blue: 0.133, alpha: 1)
        : NSColor(srgbRed: 0.968, green: 0.972, blue: 0.984, alpha: 1)
})

struct StudioView: View {
    @ObservedObject var store: StudioController
    @AppStorage("appearance") private var appearance = "system"
    @State private var argumentEditor: LaunchProgram?
    @State private var processEditor: ProcessEditorRequest?
    @State private var fieldQuery = ""
    @State private var fieldFilter = 0
    @State private var selecting = false
    @State private var hideOriginals = false
    @State private var inspecting = false
    @State private var showChanges = false
    @State private var reviewItem: ConfigurationStore.HistoryItem?
    @State private var removeNames = Set<String>()
    @Environment(\.colorScheme) private var scheme

    private static let sections = [
        ("配置", [("fields", "设备标识", "touchid"), ("region", "区域与语言", "globe"), ("security", "系统与安全", "lock.shield")]),
        ("运行", [("process", "进程与启动", "macwindow"), ("terminal", "终端自动应用", "terminal"), ("call-logs", "调用日志", "list.bullet.below.rectangle"), ("logs", "运行日志", "list.bullet.rectangle")]),
        ("管理", [("history", "配置历史", "clock.arrow.circlepath")])
    ]
    var body: some View {
        GeometryReader { size in
            HStack(spacing: 0) {
                sidebar(compact: size.size.width < 1000)
                Divider()
                VStack(spacing: 0) {
                    toolbar
                    Divider()
                    if let failure = store.loadFailure {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red).textSelection(.enabled).padding(12)
                    }
                    Group {
                        switch store.page {
                        case "fields": identityPage
                        case "region": regionPage
                        case "security": securityPage
                        case "process": processPage
                        case "terminal": terminalPage
                        case "call-logs": callLogsPage
                        case "history": historyPage
                        default: logsPage
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                        Text(store.message).lineLimit(2).help(store.message)
                        Spacer()
                        if let date = store.saved.savedAt {
                            Text("上次保存 " + date.formatted(date: .omitted, time: .shortened))
                        }
                        Divider().frame(height: 12)
                        quickActions
                    }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.vertical, 8)
                }
            }
        }
        .background(pageColor)
        .onChange(of: appearance) { applyAppearance($0) }
        .onAppear { applyAppearance(appearance) }
        .alert("操作未完成", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("好", role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
        .sheet(item: $argumentEditor) { program in
            ArgumentEditor(store: store, program: program)
        }
        .sheet(item: $processEditor) { request in
            ProcessEntryEditor(store: store, original: request.entry)
        }
        .sheet(isPresented: $inspecting) {
            if let index = store.activeIndex {
                VStack(spacing: 0) {
                    RuleInspector(store: store, index: index).id(store.activeID)
                    Divider()
                    HStack {
                        Text("应用规则后，请在主窗口保存配置。").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("完成") { inspecting = false }.keyboardShortcut(.defaultAction)
                    }.padding()
                }.frame(width: 420, height: 540)
            }
        }
        .sheet(item: $reviewItem) { item in
            SnapshotReview(store: store, item: item)
        }
        .confirmationDialog("删除所选的 \(removeNames.count) 份历史配置？",
            isPresented: Binding(get: { !removeNames.isEmpty }, set: { if !$0 { removeNames = [] } }),
            titleVisibility: .visible) {
            Button("删除", role: .destructive) { store.deleteHistory(names: removeNames) }
            Button("取消", role: .cancel) { }
        } message: { Text("此操作无法撤销，不会删除当前配置。") }
    }

    private func sidebar(compact: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                if !compact { Text("Dolos").font(.system(size: 23, weight: .bold)); Spacer() }
            }.padding(.horizontal, compact ? 0 : 10).padding(.vertical, 19)
            ForEach(Self.sections, id: \.0) { section in
                VStack(alignment: .leading, spacing: 3) {
                    if !compact {
                        Text(section.0).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.bottom, 4)
                    }
                    ForEach(section.1, id: \.0) { page in
                        let active = store.page == page.0
                        Button { store.page = page.0 } label: {
                            HStack(spacing: 10) {
                                Image(systemName: page.2).font(.system(size: 16)).frame(width: 22)
                                if !compact { Text(page.1).font(.system(size: 14, weight: active ? .semibold : .regular)) }
                            }.padding(.horizontal, 10)
                                .frame(maxWidth: .infinity, minHeight: 38, alignment: compact ? .center : .leading)
                                .foregroundStyle(active ? Color.accentColor : Color.primary.opacity(0.82))
                                .background(active ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help(page.1).accessibilityLabel(page.1).accessibilityIdentifier("nav-\(page.0)")
                    }
                }.padding(.bottom, compact ? 10 : 19)
            }
            Spacer(minLength: 0)
            Divider()
            let layout = compact ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout())
            layout {
                Text("总开关").font(compact ? .caption : .body)
                if !compact { Spacer() }
                Toggle("总开关", isOn: $store.config.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .help("关闭并保存后，新启动的程序直接运行。已运行的进程不会改变。")
            }.padding(.vertical, 12).padding(.horizontal, 6)
            layout {
                ForEach([("light","sun.max","日间"), ("dark","moon","夜间"), ("system","desktopcomputer","跟随系统")], id: \.0) { option in
                    Button { appearance = option.0 } label: {
                        Image(systemName: option.1).frame(maxWidth: .infinity, minHeight: 25)
                            .background(appearance == option.0 ? panelColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help(option.2).accessibilityLabel(option.2)
                }
            }.padding(3).background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        }.padding(.horizontal, compact ? 9 : 13).padding(.bottom, 14)
            .frame(width: compact ? 66 : 186)
            .background(scheme == .dark ? Color(red: 0.10, green: 0.12, blue: 0.16) : Color(red: 0.925, green: 0.944, blue: 0.97))
    }

    private var pendingPrograms: Int {
        store.config.programs.filter { $0.autoStart && !$0.program.isEmpty && !store.isProgramRunning($0.id) }.count
    }

    private var quickActions: some View {
        Menu("快捷操作") {
            Button("验证设备标识") { store.run(probe: true) }
                .disabled(store.running || store.loadFailure != nil || !store.config.canVerify)
            if !["terminal", "region", "security"].contains(store.page) {
                if store.config.target.mode == .launch {
                    Button("保存并启动已启用项（\(pendingPrograms)）") { store.run() }
                        .disabled(store.loadFailure != nil || pendingPrograms == 0)
                } else {
                    Button("保存配置并连接") { store.run() }
                        .disabled(!canConnect)
                }
            }
        }.menuStyle(.borderlessButton).fixedSize()
    }

    private var changeLabels: [String] {
        var changes = [String]()
        let a = store.config, b = store.saved
        if a.enabled != b.enabled { changes.append("总开关") }
        if a.fields != b.fields { changes.append("设备标识 · \(store.changedCount) 项") }
        if a.region != b.region { changes.append("区域与语言") }
        if a.security != b.security { changes.append("系统与安全") }
        if a.target != b.target || a.programs != b.programs { changes.append("进程与启动") }
        return changes
    }
    private var toolbar: some View {
        HStack(spacing: 13) {
            if let section = Self.sections.first(where: { $0.1.contains { $0.0 == store.page } }),
               let current = section.1.first(where: { $0.0 == store.page }) {
                Text(section.0).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                Text(current.1).fontWeight(.medium)
            }
            Spacer(minLength: 2)
            if !store.config.enabled { Text("已关闭").font(.caption).foregroundStyle(.orange) }
            Button { store.revealConfiguration() } label: { Label("在 Finder 中显示配置", systemImage: "folder") }
                .buttonStyle(.borderless).help(store.store.url.path).accessibilityIdentifier("reveal-config")
            Divider().frame(height: 16)
            if store.dirty {
                Button { showChanges.toggle() } label: {
                    HStack(spacing: 5) { Circle().fill(.orange).frame(width: 7, height: 7); Text("未保存的修改") }
                }.buttonStyle(.plain).popover(isPresented: $showChanges) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("待保存的修改").font(.headline)
                        ForEach(changeLabels, id: \.self) { Text($0) }
                        Divider()
                        Button("撤销全部修改") { showChanges = false; store.revert() }
                    }.padding().frame(width: 210)
                }
            } else {
                Text(store.loadFailure == nil ? "已保存" : "读取失败").foregroundStyle(.secondary)
            }
            Button("撤销") { store.revert() }.disabled(!store.dirty).help("撤销所有页面未保存的修改")
            Button("保存配置") { store.save() }.buttonStyle(.borderedProminent)
                .disabled(!store.dirty || store.loadFailure != nil).help("保存配置  ⌘S")
        }.padding(.horizontal, 20).frame(height: 54).background(panelColor)
    }

    private func applyAppearance(_ value: String) {
        switch value {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    private var identityPage: some View {
        IdentityPage(store: store, query: $fieldQuery, filter: $fieldFilter, selecting: $selecting,
                     inspecting: $inspecting, hideOriginals: $hideOriginals)
    }

    private var macBehavior: some View {
        group {
            Toggle("替换 ifconfig 输出中的 MAC", isOn: Binding(
                get: { store.config.target.ifconfigMAC ?? false },
                set: { store.config.target.ifconfigMAC = $0 }))
                .accessibilityIdentifier("ifconfig-mac")
            Text("默认关闭。开启后，仅 ifconfig 进程显示配置地址（含原来的隐私占位值）；普通程序的网络 API 仍保留占位值，不修改系统网卡。")
                .font(.caption).foregroundStyle(.secondary)
            Text("MAC 种子按网卡名稳定派生地址，保留固定前缀；单网卡配置优先。保存后下次启动使用，启动时不会重新随机。")
                .font(.caption).foregroundStyle(.secondary)
            if let addresses = try? MACAddressPolicy.assignments(config: store.config) {
                DisclosureGroup("各网卡 MAC 预览（\(addresses.count)）") {
                    ForEach(addresses) { address in
                        HStack {
                            Text(address.name).frame(width: 80, alignment: .leading)
                            VStack(alignment: .leading) {
                                if !hideOriginals {
                                    Text("原值  " + store.originalAddress(address.name)).foregroundStyle(.secondary)
                                }
                                Text("配置  " + address.value)
                            }.textSelection(.enabled)
                            Spacer()
                        }.font(.system(.caption, design: .monospaced)).padding(.vertical, 2)
                    }
                }
            } else {
                Text("当前 MAC 配置存在重复或保留地址，请更换种子、单网卡地址或缩短固定前缀。")
                    .font(.caption).foregroundStyle(.red)
            }
        }
    }
    private var regionPage: some View { RegionPage(store: store) }
    private var securityPage: some View { SecurityPage(store: store) }
    private var terminalPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heading("终端自动应用", "配置保存后，直接输入 claude 等命令；GUI 无需保持运行。")
                retainBanner("每次启动读取已保存的值", "保留终端交互、命令参数和当前目录。修改并保存配置后，下一次启动使用新值。")
                macBehavior
                group {
                    caption("终端命令名")
                    TextField("例如 claude", text: $store.terminalName)
                    caption("实际程序路径")
                    HStack {
                        TextField("例如 /opt/homebrew/bin/claude", text: $store.terminalProgram)
                        Button("选择程序…") { store.selectTerminalProgram() }
                    }
                    Text("注册到 zsh，自动备份并更新 .zshrc。终端命令会先应用已保存的设备标识。")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("保存配置并启用") { store.installTerminalBinding() }.buttonStyle(.borderedProminent)
                        Button("复制当前终端生效命令") { store.copyTerminalActivation() }.disabled(store.terminalBindings.isEmpty)
                    }
                }
                group {
                    HStack {
                        caption("已启用的命令")
                        Spacer()
                        Button("刷新终端组件") { store.refreshInstalledCommands() }
                            .disabled(store.terminalBindings.isEmpty)
                            .help("用当前版本更新已注册命令的函数和运行文件，不改动 .zshrc。")
                    }
                    if store.terminalBindings.isEmpty {
                        Text("尚未启用。填写上方命令与实际路径后，点击启用。").foregroundStyle(.secondary)
                    }
                    ForEach(store.terminalBindings) { binding in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(binding.name).fontWeight(.semibold)
                                Text(binding.program).font(.caption).textSelection(.enabled)
                            }
                            Spacer()
                            Button("编辑") { store.terminalName = binding.name; store.terminalProgram = binding.program }
                            Button("移除") { store.removeTerminalBinding(binding.name) }
                        }
                    }
                }
                Text("Dolos 启动时会同步已注册命令的运行组件。更新后请重新启动相关命令，已有进程会保留原设置。首次启用命令后，请新开终端或执行上方复制的生效命令。")
                    .font(.callout).foregroundStyle(.secondary)
                Text("只管理 zsh 中注册的命令。Finder 双击、绝对路径调用和其他 shell 不会自动经过此入口。运行中的进程不会随配置保存立即改变。")
                    .font(.caption).foregroundStyle(.secondary)
            }.textFieldStyle(.roundedBorder).padding(24).frame(maxWidth: 850, alignment: .leading)
        }.onAppear { store.refreshTerminalBindings() }
    }
    private var canConnect: Bool {
        store.hasVerifiedSelection && !store.running && store.loadFailure == nil && store.config.usesEngine && store.fridaReady
    }
    /// 0 = pending, 1 = current, 2 = complete.
    private func fridaStageState(_ stage: FridaPreparationStage) -> Int {
        switch store.fridaState {
        case .ready: return 2
        case .preparing(let progress):
            if stage.rawValue < progress.stage.rawValue { return 2 }
            return stage == progress.stage ? 1 : 0
        case .idle, .failed: return 0
        }
    }

    private var addingProgram: Bool { store.config.target.mode == .launch }

    private var processPage: some View {
        GeometryReader { area in
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Picker("目标进程", selection: $store.config.target.mode) {
                            Text("启动新进程").tag(TargetMode.launch)
                            Text("已有进程").tag(TargetMode.attach)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 218)
                            .accessibilityIdentifier("target-mode")
                        Spacer()
                        ProcessAction("plus", addingProgram ? "添加程序" : "添加进程", .primary) {
                            if addingProgram { store.selectProgram() }
                            else { processEditor = ProcessEditorRequest(entry: nil) }
                        }.accessibilityIdentifier(addingProgram ? "choose-program" : "add-process")
                    }.padding(.horizontal, 20).padding(.vertical, 16)
                    Divider()
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                if addingProgram { launchList } else { processList }
                                macBehavior
                                group {
                                    Toggle("记录详细日志", isOn: $store.config.target.verbose)
                                    Text("详细替换输出保存在「运行日志」中；设备指纹调用记录始终单独写入「调用日志」，不受此开关影响。").font(.caption).foregroundStyle(.secondary)
                                }
                            }.textFieldStyle(.roundedBorder).padding(20)
                        }
                        .id(store.config.target.mode)
                        .onChange(of: store.config.programs.map(\.id)) { ids in
                            guard addingProgram, let id = ids.last, id == store.selectedProgramID else { return }
                            withAnimation { proxy.scrollTo(id, anchor: .center) }
                        }
                        .onChange(of: store.config.target.pid) { pid in
                            guard !addingProgram, !pid.isEmpty else { return }
                            withAnimation { proxy.scrollTo(pid) }
                        }
                    }
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Label("配置摘要", systemImage: "list.clipboard").fontWeight(.semibold)
                        Text(store.config.target.mode == .launch ? "启动新进程" : "连接已有进程").font(.title3).fontWeight(.semibold)
                        if store.config.target.mode == .launch {
                            detail("已配置程序", "\(store.config.programs.count) 个")
                            detail("批量启动", "\(store.config.programs.filter(\.autoStart).count) 个")
                            detail("正在运行", "\(store.config.programs.filter { store.isProgramRunning($0.id) }.count) 个")
                            if let selected = store.config.programs.first(where: { $0.id == store.selectedProgramID }) {
                                detail("当前程序", selected.displayName)
                                detail("启动参数", selected.argumentList.isEmpty ? "无" : selected.argumentList.joined(separator: "\n"))
                            }
                        } else {
                            detail("进程条目", "\(store.config.target.listedProcesses.count) 个")
                            detail("目标 PID", store.config.target.pid.isEmpty ? "尚未指定" : store.config.target.pid)
                            if let entry = store.config.target.listedProcesses.first(where: { $0.pid == store.config.target.pid }) {
                                detail("进程名称", ProcessPresentation(entry).title)
                            }
                        }
                        detail("设备标识", "使用设备标识页中启用的 \(store.config.fields.filter(\.enabled).count) 个字段，不自动重新生成。")
                        detail("详细日志", store.config.target.verbose ? "开启" : "关闭")
                        Divider()
                        Text(addingProgram ? "程序列表会随配置保存。总开关关闭时直接运行原程序。" : "进程列表仅在本次打开期间保留。添加条目不会自动连接。").font(.caption).foregroundStyle(.secondary)
                        Text("受系统保护的程序可能拒绝注入；本应用不会修改程序签名或系统安全设置。").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
                }.frame(width: area.size.width < 850 ? 208 : 248).background(panelColor)
            }
        }
    }
    private var launchList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("程序列表").font(.headline)
                Text(String(store.config.programs.count)).foregroundStyle(.secondary)
                Spacer()
                let pending = pendingPrograms
                Text("待启动 \(pending) 项").font(.caption).foregroundStyle(.secondary)
                ProcessAction("forward.fill", (store.dirty ? "保存并批量启动 " : "批量启动 ") + "\(pending) 项") {
                    store.startAutoPrograms()
                }.disabled(pending == 0 || store.loadFailure != nil)
                    .accessibilityIdentifier("run-target")
            }
            if store.config.programs.isEmpty {
                Text("点击右上角的 ＋ 添加应用或可执行文件。").foregroundStyle(.secondary)
            }
            ForEach($store.config.programs) { $program in
                LaunchCard(store: store, program: $program) {
                    store.selectedProgramID = program.id
                    argumentEditor = program
                }.id(program.id)
            }
            Text("批量启动只运行已勾选且未启动的程序。移除卡片不会结束进程。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var processList: some View {
        let entries = store.config.target.listedProcesses
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("进程列表").font(.headline)
                Text(String(entries.count)).foregroundStyle(.secondary)
                Spacer()
                ProcessAction("checkmark.shield", "核对所选进程的 PID") { store.confirmPID() }
                    .disabled(entries.isEmpty)
                ProcessAction("link", "保存长期配置并连接所选进程", .primary) { store.run() }
                    .disabled(!canConnect).accessibilityIdentifier("run-target")
            }
            if entries.isEmpty {
                Text("点击右上角的 ＋ 选择运行中的进程或输入 PID。").foregroundStyle(.secondary)
            }
            ForEach(entries) { entry in
                ExistingProcessCard(store: store, entry: entry) {
                    processEditor = ProcessEditorRequest(entry: entry)
                }.id(entry.pid)
            }
            Text("进程列表不写入本地配置；重新打开应用或重启电脑后需重新选择并核对 PID。移除卡片不会断开连接或结束进程。")
                .font(.caption).foregroundStyle(.secondary).padding(.bottom, 6)
            group {
                caption("Frida 运行环境")
                HStack(spacing: 14) {
                    ForEach(FridaPreparationStage.allCases, id: \.rawValue) { stage in
                        let state = fridaStageState(stage)
                        HStack(spacing: 4) {
                            Image(systemName: state == 2 ? "checkmark.circle.fill" : state == 1 ? "circle.inset.filled" : "circle")
                                .foregroundStyle(state == 2 ? Color.green : state == 1 ? Color.accentColor : Color.secondary)
                            Text(stage.title).font(.caption)
                                .foregroundStyle(state == 0 ? Color.secondary : Color.primary)
                        }
                    }
                }
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(store.fridaStatus).foregroundStyle(store.fridaReady ? .primary : .secondary)
                        if !store.config.target.python.isEmpty {
                            Text(store.config.target.python).font(.caption).foregroundStyle(.secondary)
                                .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                        }
                    }
                    Spacer()
                    if !store.fridaReady && !store.fridaPreparing {
                        Button("重试自动准备") { store.prepareFridaOnLaunch() }
                    }
                    ProcessAction("folder", "自定义 Frida Python") { store.selectPython() }
                        .disabled(store.fridaPreparing)
                }
                if case .preparing(let progress) = store.fridaState, progress.stage == .download {
                    if progress.total > 0 {
                        ProgressView(value: Double(progress.downloaded), total: Double(progress.total))
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                Text("由 Dolos 自动安装和维护，无需手动配置 Python。依赖缺失或系统拒绝连接时，具体原因会显示在运行日志中。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var logsPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                heading("运行日志", store.status)
                if !store.runLogs.isEmpty {
                    Picker("会话", selection: $store.selectedLogID) {
                        ForEach(store.runLogs) { item in
                            Text(item.title).tag(Optional(item.id))
                        }
                    }.frame(maxWidth: 240)
                }
                Spacer()
                if let mode = store.selectedMode {
                    Button(mode == .attach ? "断开连接" : "停止本次进程", role: .destructive) { store.stop() }
                }
                Button("在 Finder 中显示") {
                    if let url = store.activeLogURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }.disabled(store.activeLogURL == nil)
            }
            ScrollView([.vertical, .horizontal]) {
                Text(store.logs.isEmpty ? "运行目标程序或点击「验证设备标识」后，日志会显示在这里。" : store.logs)
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading).padding(16)
            }.background(panelColor, in: RoundedRectangle(cornerRadius: 9))
            Text("内置探针只验证设备标识。程序退出码为 0 表示正常退出。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(24)
    }
    private var callLogsPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                heading("调用日志", "区分记录进程与最终调用程序，显示实际命中的 API、指纹字段和返回字段。")
                Spacer()
                DatePicker("日期", selection: $store.callLogDate, displayedComponents: .date)
                    .labelsHidden().accessibilityLabel("调用日志日期")
                Button { store.refreshCallLogs() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                Button("在 Finder 中显示") { store.revealCallLog() }
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索进程名、PID、指纹字段或返回字段", text: $store.callLogQuery)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 420)
                    .accessibilityIdentifier("call-log-search")
                if !store.callLogQuery.isEmpty {
                    Button { store.callLogQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).accessibilityLabel("清除调用日志搜索")
                }
                Spacer()
            }
            HStack {
                Text(store.callLogDate.formatted(date: .complete, time: .omitted))
                    .foregroundStyle(.secondary)
                Text(store.callLogQuery.isEmpty ? "\(store.callLogs.count) 条" : "\(store.filteredCallLogs.count) / \(store.callLogs.count) 条")
                    .font(.callout.weight(.medium))
                Spacer()
                Label("每秒自动刷新", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Table(store.filteredCallLogs) {
                TableColumn("时间") { entry in
                    Text(entry.timeText).font(.system(.callout, design: .monospaced))
                }.width(min: 92, ideal: 102, max: 118)
                TableColumn("进程") { entry in
                    Text((entry.process as NSString).lastPathComponent)
                        .lineLimit(1).truncationMode(.middle).help(entry.process)
                }.width(min: 105, ideal: 150, max: 230)
                TableColumn("最终调用程序") { entry in
                    Text((entry.caller as NSString).lastPathComponent)
                        .lineLimit(1).truncationMode(.middle).help(entry.caller)
                }.width(min: 105, ideal: 145, max: 210)
                TableColumn("PID") { entry in
                    Text(String(entry.pid)).monospacedDigit()
                }.width(min: 58, ideal: 72, max: 90)
                TableColumn("调用方法") { entry in
                    Text(entry.method).font(.system(.caption, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle).help(entry.method)
                }.width(min: 170, ideal: 245)
                TableColumn("指纹字段") { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.fingerprintTitle).font(.callout)
                        Text(entry.fingerprint).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }.help(entry.fingerprint)
                }.width(min: 130, ideal: 170)
                TableColumn("返回字段") { entry in
                    Text(entry.value.isEmpty ? "—" : entry.value)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle).help(entry.value)
                        .textSelection(.enabled)
                }.width(min: 140, ideal: 205)
            }
            .accessibilityIdentifier("call-log-table")
            .overlay {
                if store.callLogs.isEmpty {
                    Text("这一天还没有设备指纹调用记录。启动程序、运行终端命令或连接已有进程后，记录会自动显示。")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(36)
                } else if store.filteredCallLogs.isEmpty {
                    Text("没有匹配“\(store.callLogQuery)”的调用记录。")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(36)
                }
            }
            Text("只记录成功替换后的返回字段，不保存替换前的真实值。日志按天存于 \(store.store.callLogDirectory.path)，文件权限仅当前用户可读写。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(24)
        .onAppear { store.startCallLogUpdates() }
        .onDisappear { store.stopCallLogUpdates() }
    }
    private var historyPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                heading("配置历史", "每页 10 条，双击或点击比较按钮预览配置差异。")
                Spacer()
                Button("刷新") { store.refreshHistory() }
                Button("删除全部历史", role: .destructive) { removeNames = Set(store.history.map(\.name)) }
                    .disabled(store.history.isEmpty)
            }
            if store.history.isEmpty {
                Text("尚无历史配置。保存配置时会自动生成历史快照。").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.historyPageItems) { item in
                            HStack(spacing: 10) {
                                Button {
                                    if store.selectedHistory.contains(item.name) { store.selectedHistory.remove(item.name) }
                                    else { store.selectedHistory.insert(item.name) }
                                } label: {
                                    Image(systemName: store.selectedHistory.contains(item.name) ? "checkmark.square.fill" : "square")
                                }.buttonStyle(.plain)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.displayName).font(.system(.callout, design: .monospaced))
                                    Text(item.modifiedAt.formatted(date: .abbreviated, time: .standard))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("比较与切换") { reviewItem = item }
                                    .buttonStyle(.bordered).controlSize(.small)
                            }.padding(.vertical, 8).padding(.horizontal, 14)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { reviewItem = item }
                            Divider()
                        }
                    }.background(panelColor, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16)))
                }
                HStack {
                    Button { store.historyPage = max(0, store.historyPage - 1) } label: { Image(systemName: "chevron.left") }
                        .disabled(store.historyPage <= 0)
                    Text("第 \(store.historyPage + 1) / \(store.maxHistoryPage + 1) 页")
                        .font(.callout).frame(minWidth: 100)
                    Button { store.historyPage = min(store.maxHistoryPage, store.historyPage + 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(store.historyPage >= store.maxHistoryPage)
                    Spacer()
                    if !store.selectedHistory.isEmpty {
                        Button("删除选中（\(store.selectedHistory.count)）", role: .destructive) {
                            removeNames = store.selectedHistory
                        }
                    }
                }
            }
            Text("历史文件保存在 \(store.store.historyDirectory.path)，删除历史不会删除当前配置。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(24)
        .onAppear { store.refreshHistory() }
    }

}

private struct ProcessEditorRequest: Identifiable {
    let id = UUID()
    let entry: ProcessEntry?
}

private struct ProcessEntryEditor: View {
    @ObservedObject var store: StudioController
    let original: ProcessEntry?
    @Environment(\.dismiss) private var dismiss
    @State private var pid = ""
    @State private var query = ""
    @State private var failure: String?

    private var matches: [ProcessChoice] {
        if query.isEmpty { return store.processes }
        return store.processes.filter { String($0.id).contains(query) || $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(original == nil ? "添加进程" : "编辑进程").font(.title2.bold())
            Text("从列表中选择一项，或直接输入 PID。确认时会核对进程，不会自动连接。")
                .foregroundStyle(.secondary)
            HStack {
                TextField("按名称或 PID 搜索", text: $query)
                ProcessAction("arrow.clockwise", "刷新进程列表") { store.refreshProcesses() }
            }
            let results = matches
            List(results) { process in
                Button {
                    pid = String(process.id)
                    failure = nil
                } label: {
                    HStack {
                        Image(systemName: pid == String(process.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(pid == String(process.id) ? Color.accentColor : .secondary)
                        Text(String(process.id)).monospacedDigit().frame(width: 66, alignment: .leading)
                        Text((process.name as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                            .help(process.name)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.overlay {
                if results.isEmpty { Text("没有匹配的进程，可手动填写 PID。").foregroundStyle(.secondary) }
            }
            HStack {
                Text("PID")
                TextField("进程号", text: Binding(get: { pid }, set: { value in
                    if pid != value { failure = nil }
                    pid = value
                })).frame(width: 100)
                if let choice = store.processes.first(where: { String($0.id) == pid }) {
                    Text((choice.name as NSString).lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if let failure { Text(failure).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).help("放弃本次编辑")
                Button(original == nil ? "添加到列表" : "应用修改") {
                    do {
                        try store.editProcessEntry(pid: pid, replacing: original?.pid)
                        dismiss()
                    } catch { failure = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).help("核对并保存进程条目").disabled(pid.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }.padding(22).frame(width: 630, height: 470).textFieldStyle(.roundedBorder)
            .onAppear {
                pid = original?.pid ?? ""
                store.refreshProcesses()
            }
    }
}


struct RuleInspector: View {
    @ObservedObject var store: StudioController
    let index: Int
    @State private var draft: GenerationRule
    init(store: StudioController, index: Int) {
        self.store = store
        self.index = index
        _draft = State(initialValue: store.config.fields[index].rule)
    }
    private var field: IdentityField { store.config.fields[index] }
    private var proposed: IdentityField { var result = field; result.rule = draft; return result }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label("生成规则", systemImage: "slider.horizontal.3").fontWeight(.semibold)
                VStack(alignment: .leading, spacing: 5) {
                    Text(field.title).font(.title3).fontWeight(.semibold)
                    Text(field.subtitle).font(.caption).foregroundStyle(.secondary)
                }
                if field.kind == .serial || field.kind == .hostname {
                    caption("总长度（含前缀、后缀）")
                    TextField("长度", value: $draft.length, formatter: integerFormatter).textFieldStyle(.roundedBorder)
                    if field.kind == .serial {
                        caption("随机部分字符集")
                        Picker("字符集", selection: $draft.alphabet) { ForEach(Alphabet.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden()
                    } else { Text("随机部分使用小写字母和数字。").font(.caption).foregroundStyle(.secondary) }
                    HStack {
                        VStack(alignment: .leading) { caption("固定前缀"); TextField("可留空", text: $draft.prefix) }
                        VStack(alignment: .leading) { caption("固定后缀"); TextField("可留空", text: $draft.suffix) }
                    }.textFieldStyle(.roundedBorder)
                    Text("自定义测试规则，仅校验格式，不代表真实 Apple 序列号有效性。").font(.caption).foregroundStyle(.secondary)
                } else if field.kind == .mac {
                    if field.id == "interface" {
                        caption("网卡名称")
                        TextField("例如 en0", text: $store.config.fields[index].interface).textFieldStyle(.roundedBorder)
                    }
                    caption("固定字节前缀")
                    TextField("02 或 02:AA", text: $draft.prefix).textFieldStyle(.roundedBorder)
                    Text(field.id == "wifi-mac" || field.id == "bt-mac" ? "使用全局单播前缀，例如 60:3E:5F。" : "1–5 组字节，以冒号分隔。地址类型为本地管理、单播。").font(.caption).foregroundStyle(.secondary)
                } else if field.kind == .uuid {
                    detail("格式", field.summary)
                    Text("36 个字符，包含 4 个连字符。变体位为 8、9、A 或 B。").font(.caption).foregroundStyle(.secondary)
                } else if field.kind == .ecid {
                    detail("格式", field.summary)
                } else {
                    detail("格式", "Mac数字,数字")
                    Button("恢复默认机型 \(IdentityField.defaultModel)") {
                        store.config.fields[index].value = IdentityField.defaultModel
                    }.disabled(field.value == IdentityField.defaultModel)
                    Text("每个数字范围为 1–99。仅模拟格式，不保证对应已发布机型。").font(.caption).foregroundStyle(.secondary)
                }
                if let error = proposed.ruleError { Text(error).font(.caption).foregroundStyle(.red) }
                VStack(alignment: .leading, spacing: 6) {
                    caption("规则预览")
                    Text(proposed.summary).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(pageColor, in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Button("应用规则") { store.config.fields[index].rule = draft; store.message = "规则已修改，已有值保留。需要时再生成。" }
                        .disabled(draft == field.rule || proposed.ruleError != nil)
                    Button("生成此字段") {
                        guard proposed.ruleError == nil else { return }
                        store.config.fields[index].rule = draft
                        store.generate([field.id])
                    }.buttonStyle(.borderedProminent).disabled(!field.enabled || proposed.ruleError != nil)
                }
                Divider()
                Text("规则修改不会自动更新现有值。点击「应用规则」或「生成此字段」后，再保存配置。").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
        }.background(panelColor)
            .onChange(of: field.rule) { new in draft = new }
    }
    private var integerFormatter: NumberFormatter { let formatter = NumberFormatter(); formatter.numberStyle = .none; return formatter }
}

func heading(_ title: String, _ subtitle: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
        Text(title).font(.system(size: 24, weight: .bold))
        Text(subtitle).font(.callout).foregroundStyle(.secondary)
    }
}
func caption(_ title: String) -> some View { Text(title).font(.caption).foregroundStyle(.secondary) }
func detail(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        caption(title)
        Text(value.isEmpty ? "未填写" : value).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}
func retainBanner(_ title: String, _ subtitle: String) -> some View {
    HStack(spacing: 10) {
        Image(systemName: "checkmark.shield").foregroundStyle(.green)
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).fontWeight(.semibold)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
    }.padding(14).background(Color.green.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.green.opacity(0.15)))
}
func group<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 10, content: content).frame(maxWidth: .infinity, alignment: .leading)
        .padding(18).studioCard()
}


private struct IdentityPage: View {
    @ObservedObject var store: StudioController
    @Binding var query: String
    @Binding var filter: Int
    @Binding var selecting: Bool
    @Binding var inspecting: Bool
    @Binding var hideOriginals: Bool
    private var enabled: Set<String> { Set(store.config.fields.filter(\.enabled).map(\.id)) }
    private var filtered: [Int] {
        store.config.fields.indices.filter { i in
            let f = store.config.fields[i]
            return (filter == 0 || f.enabled == (filter == 1)) &&
                (query.isEmpty || [f.title, f.subtitle, f.id].contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                heading("设备标识", "原值由本机探针读取，仅供对照。关闭的字段沿用原值。")
                Spacer()
                Button { store.refreshRealValues() } label: { Label("刷新原值", systemImage: "arrow.clockwise") }
                    .disabled(store.readingOriginals)
                Button { store.run(probe: true) } label: { Label("验证设备标识", systemImage: "checkmark.seal") }
                    .disabled(store.running || store.loadFailure != nil || !store.config.canVerify)
                    .accessibilityIdentifier("verify-config")
            }
            HStack(spacing: 10) {
                Picker("筛选", selection: $filter) {
                    Text("全部 \(store.config.fields.count)").tag(0)
                    Text("已启用 \(enabled.count)").tag(1)
                    Text("未启用").tag(2)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 228)
                TextField("搜索标识或 API", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 215)
                Spacer(minLength: 0)
                Button { hideOriginals.toggle() } label: { Image(systemName: hideOriginals ? "eye.slash" : "eye") }
                    .help(hideOriginals ? "显示原值" : "隐藏原值")
                    .accessibilityLabel(hideOriginals ? "显示原值" : "隐藏原值")
                Button(selecting ? "结束选择" : "批量选择") { selecting.toggle() }
                Button("全部生成") { store.generate(enabled) }.disabled(enabled.isEmpty).help("重新生成全部启用字段，不受筛选影响")
            }
            if selecting {
                HStack {
                    Toggle("选择全部启用字段", isOn: Binding(get: {
                        !enabled.isEmpty && enabled.isSubset(of: store.selected)
                    }, set: { store.selected = $0 ? enabled : [] }))
                    Spacer()
                    let ids = store.selected.intersection(enabled)
                    Button("生成选中项（\(ids.count)）") { store.generate(ids) }.disabled(ids.isEmpty)
                }
            }
            VStack(spacing: 0) {
                HStack {
                    Text("标识字段").frame(width: 172, alignment: .leading)
                    Text(hideOriginals ? "配置值" : "原值  /  配置值")
                    Spacer()
                    Text("启用与编辑")
                }.font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 36)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if filtered.isEmpty { Text("没有匹配的标识").foregroundStyle(.secondary).padding(36) }
                        ForEach(filtered, id: \.self) { index in
                            fieldRow(index)
                            Divider()
                        }
                    }
                }
            }.studioCard()
        }.padding(22)
    }

    private func fieldRow(_ index: Int) -> some View {
        let field = store.config.fields[index]
        let symbols = ["uuid":"cpu", "serial":"barcode", "mlb":"memorychip", "model":"laptopcomputer",
                       "hostname":"desktopcomputer", "disk":"internaldrive", "mac":"network", "interface":"cable.connector",
                       "wifi-mac":"wifi", "battery":"battery.100", "kbd":"keyboard", "touchid":"touchid"]
        return HStack(spacing: 10) {
            if selecting {
                Toggle("选择 \(field.title)", isOn: Binding(get: { store.selected.contains(field.id) }, set: { value in
                    if value { store.selected.insert(field.id) } else { store.selected.remove(field.id) }
                })).labelsHidden().disabled(!field.enabled)
            }
            Button { store.activeID = field.id; inspecting = true } label: {
                HStack(spacing: 9) {
                    Image(systemName: symbols[field.id] ?? "square.stack.3d.up")
                        .foregroundStyle(field.enabled ? Color.accentColor : Color.secondary)
                        .frame(width: 32, height: 32)
                        .background(Color.accentColor.opacity(field.enabled ? 0.10 : 0.035), in: RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(field.id == "interface" ? "\(field.interface) · MAC" : field.title).fontWeight(.medium)
                        Text(field.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                }.frame(width: 170, alignment: .leading)
            }.buttonStyle(.plain).help("查看生成规则")
            VStack(alignment: .leading, spacing: 5) {
                if !hideOriginals {
                    HStack(spacing: 8) {
                        Text("原值").font(.caption)
                        Text(store.originalValue(for: field)).font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Text("配置").font(.caption).foregroundStyle(.secondary)
                    TextField("标识值", text: $store.config.fields[index].editorValue, prompt: Text(field.editorPlaceholder))
                        .font(.system(size: 12, design: .monospaced)).textFieldStyle(.roundedBorder)
                        .disabled(!field.enabled).accessibilityIdentifier("field-\(field.id)")
                }
                if field.enabled, let error = field.valueError { Text(error).font(.caption).foregroundStyle(.red) }
                if store.saved.fields.first(where: { $0.id == field.id }) != field {
                    Text("已修改").font(.caption2).foregroundStyle(.orange)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Toggle("启用 \(field.title)", isOn: $store.config.fields[index].enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
            Button { store.activeID = field.id; inspecting = true } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(.borderless).help("生成规则 · " + field.summary).accessibilityLabel("规则")
            Button { store.activeID = field.id; store.generate([field.id]) } label: { Image(systemName: "shuffle") }
                .buttonStyle(.borderless).disabled(!field.enabled).help("生成此字段").accessibilityLabel("生成")
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }
}

private struct SnapshotReview: View {
    @ObservedObject var store: StudioController
    let item: ConfigurationStore.HistoryItem
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: AppConfiguration?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("比较历史配置").font(.title2.bold())
            Text(item.modifiedAt.formatted()).foregroundStyle(.secondary)
            if let candidate = snapshot {
                let current = store.config
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 12) {
                    GridRow { Text("设置"); Text("当前草稿"); Text("历史配置") }.fontWeight(.semibold)
                    comparison("总开关", current.enabled ? "开启" : "关闭", candidate.enabled ? "开启" : "关闭")
                    comparison("区域", current.activeRegionPreset?.name ?? "关闭", candidate.activeRegionPreset?.name ?? "关闭")
                    comparison("时区", current.environment["TZ"] ?? "跟随系统", candidate.environment["TZ"] ?? "跟随系统")
                    comparison("地区格式", current.environment["SPOOF_LOCALE"] ?? "跟随系统", candidate.environment["SPOOF_LOCALE"] ?? "跟随系统")
                    comparison("语言", current.environment["SPOOF_LANGUAGES"] ?? "跟随系统", candidate.environment["SPOOF_LANGUAGES"] ?? "跟随系统")
                    comparison("程序数量", "\(current.programs.count)", "\(candidate.programs.count)")
                }
                let ids = candidate.fields.filter { f in current.fields.first(where: { $0.id == f.id }) != f }.map(\.title)
                Text(ids.isEmpty ? "设备标识无变化" : "标识变化：" + ids.joined(separator: "、"))
                if current.security != candidate.security { Text("系统与安全设置有变化") }
                if current.programs != candidate.programs || current.target != candidate.target { Text("程序列表或启动设置有变化") }
                Text("未保存的修改会先备份到历史。仅载入草稿可撤销，切换并保存会覆盖主配置。")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("仅载入草稿") { dismiss(); store.applyHistory(item, asDraft: true) }
                    .disabled(snapshot == nil || store.loadFailure != nil)
                Button("切换并保存") { dismiss(); store.applyHistory(item) }
                    .disabled(snapshot == nil || store.loadFailure != nil)
                    .buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width: 560).onAppear {
            do { snapshot = try store.store.loadHistory(item.name) }
            catch { failure = error.localizedDescription }
        }
    }

    private func comparison(_ label: String, _ old: String, _ new: String) -> some View {
        GridRow { Text(label); Text(old); Text(new).foregroundStyle(new == old ? Color.primary : Color.accentColor) }
    }
}

extension View {
    func studioCard() -> some View {
        self.background(panelColor, in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.16)))
            .shadow(color: .black.opacity(0.035), radius: 3, y: 1)
    }
}
