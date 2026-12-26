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
            model = StudioController(configURL: root.appendingPathComponent("config.json"), terminalIntegration: terminal)
        } else {
            model = StudioController()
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
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { finish(false, error.localizedDescription); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            do {
                try capture("fields")
                let original = model.config.fields
                model.config.target.arguments = "--example\nspace containing argument"
                guard model.save(), try model.store.load()?.fields == original else { throw AppError.message("UI save changed identities") }
                model.config.target.arguments = "discard me"
                model.revert()
                guard model.config.target.arguments == "--example\nspace containing argument" else { throw AppError.message("UI revert failed") }
                model.config.target.arguments = ""
                guard model.save() else { throw AppError.message("UI save failed") }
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
                            try capture("logs")
                            window.appearance = NSAppearance(named: .darkAqua)
                            window.setContentSize(NSSize(width: 840, height: 640))
                            model.page = "process"
                        } catch { finish(false, error.localizedDescription); return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            do {
                                try capture("process-dark-compact")
                                model.page = "terminal"
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                    do { try capture("terminal-dark-compact"); finish(true, "Native views including terminal settings rendered; save/revert and bundled probe passed.") }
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
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else { return .terminateNow }
        if controller.dirty {
            let alert = NSAlert()
            alert.messageText = "保存修改后退出？"
            alert.informativeText = "未保存的标识值、规则和进程配置将在退出后丢失。"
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
let pageColor = Color(nsColor: .windowBackgroundColor)

struct StudioView: View {
    @ObservedObject var store: StudioController
    @AppStorage("appearance") private var appearance = "system"
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                navButton("设备标识", symbol: "touchid", page: "fields")
                navButton("区域伪装", symbol: "globe", page: "region")
                navButton("系统与安全", symbol: "lock.shield", page: "security")
                navButton("进程与启动", symbol: "macwindow", page: "process")
                navButton("终端自动应用", symbol: "command", page: "terminal")
                navButton("运行日志", symbol: "terminal", page: "logs")
                navButton("配置历史", symbol: "clock.arrow.circlepath", page: "history")
                Spacer()
                appearanceMenu
                Toggle("总开关", isOn: $store.config.enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("关闭并保存后，新启动的程序直接运行。已运行的进程不会改变。")
                if !store.config.enabled {
                    Text("⚠️ 已关闭").font(.caption).foregroundStyle(.red)
                }
            }.padding(.horizontal, 24).padding(.vertical, 12)
            Divider()
            if let failure = store.loadFailure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red).padding()
                Button("在 Finder 中显示配置文件") { NSWorkspace.shared.activateFileViewerSelecting([store.store.url]) }.padding(.bottom)
            }
            Group {
                if store.page == "fields" { identityPage }
                else if store.page == "region" { regionPage }
                else if store.page == "security" { securityPage }
                else if store.page == "process" { processPage }
                else if store.page == "terminal" { terminalPage }
                else if store.page == "history" { historyPage }
                else { logsPage }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .background(pageColor)
        .onChange(of: appearance) { applyAppearance($0) }
        .onAppear { applyAppearance(appearance) }
        .alert("操作未完成", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("好", role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
        .sheet(isPresented: $store.showProcesses) { processSheet }
    }
    private var appearanceMenu: some View {
        Menu {
            Button { appearance = "light" } label: { Label("日间模式", systemImage: "sun.max") }
            Button { appearance = "dark" } label: { Label("夜间模式", systemImage: "moon") }
            Button { appearance = "system" } label: { Label("跟随系统", systemImage: "circle.lefthalf.filled") }
        } label: {
            Image(systemName: appearance == "dark" ? "moon.fill" : appearance == "light" ? "sun.max.fill" : "circle.lefthalf.filled")
                .padding(.horizontal, 8).padding(.vertical, 6)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("切换外观：日间 / 夜间 / 跟随系统")
    }
    private func applyAppearance(_ value: String) {
        switch value {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil   // 跟随系统
        }
    }
    private func navButton(_ name: String, symbol: String, page: String) -> some View {
        Button { store.page = page } label: {
            Label(name, systemImage: symbol).padding(.horizontal, 12).padding(.vertical, 7)
                .background(store.page == page ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(store.page == page ? Color.accentColor : .primary)
        }.buttonStyle(.plain).accessibilityIdentifier("nav-\(page)")
    }
    private var identityPage: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        heading("设备标识", "按规则生成，由你决定何时更新。")
                        Spacer()
                        Button { store.generate(Set(store.config.fields.filter(\.enabled).map(\.id))) } label: { Label("全部生成", systemImage: "shuffle") }
                            .help("重新生成全部启用字段；关闭的字段保持原值。")
                    }
                    retainBanner("启动时沿用上次保存的值", "只有点击生成或手动编辑，标识值才会改变。")
                    HStack {
                        Text("设备与网络标识").fontWeight(.semibold)
                        Spacer()
                        Text("关闭的字段保持目标进程原值").font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(spacing: 0) {
                        ForEach(store.config.fields.indices, id: \.self) { index in
                            fieldRow(index)
                            if index < store.config.fields.count - 1 { Divider() }
                        }
                    }.background(panelColor, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16)))
                    HStack {
                        Toggle("选择全部启用字段", isOn: Binding(get: {
                            let enabled = Set(store.config.fields.filter(\.enabled).map(\.id))
                            return !enabled.isEmpty && enabled.isSubset(of: store.selected)
                        }, set: { yes in store.selected = yes ? Set(store.config.fields.filter(\.enabled).map(\.id)) : [] }))
                        Spacer()
                        Button("生成选中项（\(store.selected.intersection(Set(store.config.fields.filter(\.enabled).map(\.id))).count)）") { store.generate(store.selected) }
                            .disabled(store.selected.intersection(Set(store.config.fields.filter(\.enabled).map(\.id))).isEmpty)
                    }.font(.caption)
                }.padding(24)
            }
            Divider()
            if let index = store.activeIndex {
                RuleInspector(store: store, index: index).id(store.activeID).frame(width: 280)
            }
        }
    }
    private func fieldRow(_ index: Int) -> some View {
        let field = store.config.fields[index]
        return HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { store.selected.contains(field.id) }, set: { value in
                if value { store.selected.insert(field.id) } else { store.selected.remove(field.id) }
            })).labelsHidden().disabled(!field.enabled).padding(.top, 3)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(field.id == "interface" ? "\(field.interface) · MAC 地址" : field.title).fontWeight(.semibold)
                    if store.saved.fields.first(where: { $0.id == field.id }) != field { Text("已修改").font(.caption2).foregroundStyle(.orange) }
                    Spacer(minLength: 4)
                    Toggle("启用", isOn: $store.config.fields[index].enabled).toggleStyle(.switch).controlSize(.mini)
                }
                Text(field.subtitle).font(.caption2).foregroundStyle(.secondary)
                TextField("标识值", text: $store.config.fields[index].value)
                    .font(.system(size: 12, design: .monospaced)).textFieldStyle(.roundedBorder)
                    .disabled(!field.enabled).accessibilityIdentifier("field-\(field.id)")
                if let real = field.realValue, !real.isEmpty, field.enabled {
                    HStack(spacing: 4) {
                        Text("原值")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(real)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                HStack {
                    Text(field.summary).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 5)
                    Button("规则") { store.activeID = field.id }
                    Button("生成") { store.activeID = field.id; store.generate([field.id]) }.disabled(!field.enabled)
                }.controlSize(.small)
                if field.enabled, let error = field.valueError { Text(error).font(.caption).foregroundStyle(.red) }
            }
        }.padding(14).background(store.activeID == field.id ? Color.accentColor.opacity(0.07) : .clear)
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
                            Text(address.value).textSelection(.enabled)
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
                Text("启用后新开终端，在项目目录中照常输入命令。已有终端需执行上方复制的生效命令。所有启用字段及详细日志开关随保存配置读取；总开关关闭或没有启用项时直接运行原程序。")
                    .font(.callout).foregroundStyle(.secondary)
                Text("只管理 zsh 中注册的命令。Finder 双击、绝对路径调用和其他 shell 不会自动经过此入口。运行中的进程不会随配置保存立即改变。")
                    .font(.caption).foregroundStyle(.secondary)
            }.textFieldStyle(.roundedBorder).padding(24).frame(maxWidth: 850, alignment: .leading)
        }.onAppear { store.refreshTerminalBindings() }
    }
    private var processPage: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heading("进程与启动", "管理多个程序，单独或批量启动。")
                    retainBanner(store.config.usesEngine ? "新启动的程序使用保存的设置" : "新启动的程序将直接运行", "每个程序独立保存路径、参数和工作目录；不修改本机其他进程。")
                    Picker("目标进程", selection: $store.config.target.mode) {
                        Text("启动新进程").tag(TargetMode.launch)
                        Text("已有进程").tag(TargetMode.attach)
                    }.pickerStyle(.segmented).accessibilityIdentifier("target-mode")
                    if store.config.target.mode == .launch {
                        group {
                            HStack {
                                Text("程序列表（\(store.config.programs.count)）").fontWeight(.semibold)
                                Spacer()
                                Button("选择程序…") { store.selectProgram() }.accessibilityIdentifier("choose-program")
                                Button("启动已启用项") { store.startAutoPrograms() }
                                    .disabled(store.config.programs.filter(\.autoStart).isEmpty)
                            }
                            if store.config.programs.isEmpty {
                                Text("点击「选择程序…」添加 .app 或可执行文件。").foregroundStyle(.secondary)
                            } else {
                                ForEach($store.config.programs) { $program in
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack {
                                            TextField("显示名称", text: $program.name)
                                            Toggle("批量启动", isOn: $program.autoStart).toggleStyle(.checkbox).disabled(program.program.isEmpty)
                                            if store.isProgramRunning(program.id) {
                                                Button("停止", role: .destructive) { store.stopProgram(program.id) }
                                            } else {
                                                Button("启动") { store.startProgram(program.id) }.disabled(program.program.isEmpty)
                                                    .buttonStyle(.borderedProminent)
                                            }
                                            Button("移除", role: .destructive) { store.removeProgram(program.id) }
                                        }
                                        HStack {
                                            Text(program.program.isEmpty ? "尚未选择程序" : program.program)
                                                .font(.caption).textSelection(.enabled).lineLimit(2)
                                            Spacer()
                                            if store.runLogs.contains(where: { $0.id == program.id }) {
                                                Button("日志") { store.showLog(program.id) }
                                            }
                                            Button("更换程序…") { store.selectProgram(replacing: program.id) }
                                                .disabled(store.isProgramRunning(program.id))
                                        }
                                        TextField("启动参数，每行一项", text: $program.arguments, axis: .vertical)
                                            .lineLimit(2...4)
                                        HStack {
                                            TextField("工作目录（可选）", text: $program.directory)
                                            Button("选择…") { store.selectedProgramID = program.id; store.selectDirectory() }
                                        }
                                    }
                                    .padding(12)
                                    .background(store.selectedProgramID == program.id ? Color.accentColor.opacity(0.08) : Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                                    .onTapGesture { store.selectedProgramID = program.id }
                                }
                            }
                            Text("「启动已启用项」会启动勾选了「批量启动」且尚未运行的程序。移除列表项不会结束进程。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        group {
                            caption("目标进程")
                            HStack {
                                TextField("PID", text: $store.config.target.pid).frame(maxWidth: 120)
                                Button("选择进程…") { store.refreshProcesses(); store.showProcesses = true }
                                Button("核对 PID") { store.confirmPID() }
                            }
                            Text(store.verifiedPID == store.config.target.pid && !store.verifiedPID.isEmpty ? "已核对当前进程" : "进程重启后 PID 会改变；每次打开应用后需重新核对。")
                                .font(.caption).foregroundStyle(.secondary)
                            caption("进程名称")
                            TextField("选择进程后自动填写", text: $store.config.target.processName)
                            caption("已安装 frida 的 Python")
                            HStack {
                                TextField("Python 可执行文件路径", text: $store.config.target.python)
                                Button("选择…") { store.selectPython() }
                            }
                            Text("附加模式使用 Frida。依赖缺失或系统拒绝连接时，具体原因会显示在运行日志中。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    macBehavior
                    group {
                        Toggle("记录详细日志", isOn: $store.config.target.verbose)
                        Text("查看字段读取与替换情况。日志保存在本机，可在「运行日志」中查看。").font(.caption).foregroundStyle(.secondary)
                    }
                }.textFieldStyle(.roundedBorder).padding(24)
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
                            detail("工作目录", selected.directory.isEmpty ? "程序所在目录" : selected.directory)
                        }
                    } else {
                        detail("目标 PID", store.config.target.pid.isEmpty ? "尚未指定" : store.config.target.pid)
                        detail("进程名称", store.config.target.processName)
                    }
                    detail("设备标识", "使用设备标识页中启用的 \(store.config.fields.filter(\.enabled).count) 个字段，不自动重新生成。")
                    detail("详细日志", store.config.target.verbose ? "开启" : "关闭")
                    Divider()
                    Text("程序列表会随配置保存。总开关关闭时直接运行原程序。").font(.caption).foregroundStyle(.secondary)
                    Text("受系统保护的程序可能拒绝注入；本应用不会修改程序签名或系统安全设置。").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }.frame(width: 280).background(panelColor)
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
    private var historyPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                heading("配置历史", "每页 10 条，双击或点击切换按钮回到指定配置。")
                Spacer()
                Button("刷新") { store.refreshHistory() }
                Button("删除全部历史", role: .destructive) { store.deleteAllHistory() }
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
                                Button("切换") { store.applyHistory(item) }
                                    .buttonStyle(.bordered).controlSize(.small)
                            }.padding(.vertical, 8).padding(.horizontal, 14)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { store.applyHistory(item) }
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
                            store.deleteHistory(names: store.selectedHistory)
                        }
                    }
                }
            }
            Text("历史文件保存在 \(store.store.historyDirectory.path)，格式为 yyyyMMddHHmmss.json。当前配置不会被记录为历史项，删除全部时同样不会删除当前配置。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(24)
        .onAppear { store.refreshHistory() }
    }
    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.dirty ? "有未保存修改" : "所有配置已保存").font(.callout)
                    Text(store.saved.savedAt.map { "上次保存 " + $0.formatted(date: .omitted, time: .shortened) } ?? "尚未保存")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("撤销修改") { store.revert() }.disabled(!store.dirty)
                Button("保存配置") { store.save() }.disabled(!store.dirty || store.loadFailure != nil)
                Button("验证设备标识") { store.run(probe: true) }
                    .disabled(store.running || store.loadFailure != nil || !store.config.canVerify)
                    .help("仅验证已启用的设备标识。区域和系统设置不在验证范围内。")
                    .accessibilityIdentifier("verify-config")
                if store.page != "terminal" && store.page != "region" && store.page != "security" {
                    if store.config.target.mode == .launch {
                        Button("保存并启动已启用项") { store.run() }
                            .buttonStyle(.borderedProminent)
                            .disabled(store.loadFailure != nil || !store.config.programs.contains { $0.autoStart && !$0.program.isEmpty })
                            .accessibilityIdentifier("run-target")
                    } else {
                        Button("保存并连接") { store.run() }
                            .buttonStyle(.borderedProminent).disabled(store.running || store.loadFailure != nil || !store.config.canVerify)
                    }
                }
            }
            Text(store.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }.padding(.horizontal, 24).padding(.vertical, 14).background(panelColor)
    }
    private var processSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("选择运行中的进程").font(.title2); Spacer(); Button("刷新") { store.refreshProcesses() } }
            Text("仅列出当前用户的进程。选择后会核对 PID 和启动时间。").foregroundStyle(.secondary)
            List(store.processes) { process in
                Button { store.chooseProcess(process) } label: {
                    HStack { Text(String(process.id)).font(.system(.body, design: .monospaced)).frame(width: 65, alignment: .leading); Text(process.name).lineLimit(1); Spacer() }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            HStack { Spacer(); Button("取消") { store.showProcesses = false }.keyboardShortcut(.cancelAction) }
        }.padding(22).frame(width: 680, height: 480)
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
        .padding(18).background(panelColor, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.15)))
}
