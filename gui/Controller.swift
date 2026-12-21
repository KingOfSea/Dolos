import AppKit
import Combine
import Foundation

struct ProcessChoice: Identifiable {
    let id: Int32
    let name: String
    let identity: String
}

final class StudioController: ObservableObject {
    @Published var config: AppConfiguration
    @Published var saved: AppConfiguration
    @Published var page = "fields"
    @Published var activeID = "serial"
    @Published var selected: Set<String> = ["serial"]
    @Published var message = ""
    @Published var error: String?
    @Published var running = false
    @Published var runningMode: TargetMode = .launch
    @Published var status = "尚未运行"
    @Published var logs = ""
    @Published var processes: [ProcessChoice] = []
    @Published var showProcesses = false
    @Published var terminalName = "claude"
    @Published var terminalProgram = "/opt/homebrew/bin/claude"
    @Published var terminalBindings: [TerminalBinding] = []
    let terminalIntegration = TerminalIntegration.standard
    @Published var loadFailure: String?
    @Published var verifiedPID = ""
    private var verifiedIdentity = ""
    private var session: EngineSession?
    private var timer: Timer?
    private var verification: AppConfiguration?
    private var runningTargetPID = ""
    let engine: EnginePaths
    @Published var selectedRegion = "US"
    @Published var selectedProgramID: UUID?
    private var sessions: [UUID: EngineSession] = [:]
    let store: ConfigurationStore
    /* ---- 配置历史 ---- */
    @Published var history: [ConfigurationStore.HistoryItem] = []
    @Published var historyPage = 0
    @Published var selectedHistory: Set<String> = []
    static let historyPageSize = 10

    init(engine: EnginePaths = .bundled) {
        self.engine = engine
        let override = ProcessInfo.processInfo.environment["DOLOS_CONFIG"]
        store = ConfigurationStore(url: override.map { URL(fileURLWithPath: $0) } ?? ConfigurationStore.standardURL)
        // Defaults are generated only when no configuration exists; load errors never overwrite disk.
        var initial: AppConfiguration
        var failure: String?
        var firstRun = false
        do {
            if var existing = try store.load() {
                /* 迁移：重新生成不再符合当前字符集规则的字段值 */
                var migrated = false
                for index in existing.fields.indices where existing.fields[index].enabled && existing.fields[index].valueError != nil {
                    try? existing.fields[index].generate()
                    migrated = true
                }
                if migrated { try store.save(existing) }
                initial = existing
            }
            else {
                initial = try AppConfiguration.initial(probe: engine.probe.path, python: engine.defaultPython)
                try store.save(initial)
                firstRun = true
            }
        } catch {
            initial = (try? AppConfiguration.initial(probe: engine.probe.path, python: engine.defaultPython)) ?? AppConfiguration(fields: [])
            failure = "配置读取失败，原文件未被覆盖：\(error.localizedDescription)\n\(store.url.path)"
        }
        for index in initial.fields.indices {
            if initial.fields[index].id == "mac" {
                initial.fields[index].title = "网卡 MAC 种子"
                initial.fields[index].subtitle = "按网卡名稳定派生 · 不共用地址"
            } else if initial.fields[index].id == "interface" {
                initial.fields[index].title = "单网卡 MAC"
                initial.fields[index].subtitle = "优先于派生值 · 如 en0"
            }
        }
        config = initial
        saved = initial
        selectedRegion = initial.region.presetID
        selectedProgramID = initial.programs.first?.id
        /* 初始化同步 SecurityConfig，使得 RegionPreset 的信道设定生效 */
        if initial.region.enabled, let preset = RegionPreset.all.first(where: { $0.id == selectedRegion }) {
            config.security.wifiCountry = preset.id
            config.security.wifi5GHzExt = preset.wifi5GHzExt
            config.security.wifi6GHz = preset.wifi6GHz
        }
        loadFailure = failure
        message = firstRun ? "首次启动：已生成并保存初始值。以后启动不会重新生成。" : "已载入上次保存的配置。"
        refreshRealValues()
        refreshHistory()
    }

    /* ---- 配置历史 ---- */
    func refreshHistory() {
        history = store.listHistory()
        selectedHistory = selectedHistory.filter { name in history.contains { $0.name == name } }
        if historyPage > maxHistoryPage { historyPage = maxHistoryPage }
    }
    var maxHistoryPage: Int { max(0, (history.count - 1) / Self.historyPageSize) }
    var historyPageItems: [ConfigurationStore.HistoryItem] {
        let start = historyPage * Self.historyPageSize
        guard start < history.count else { return [] }
        let end = min(start + Self.historyPageSize, history.count)
        return Array(history[start..<end])
    }
    /* 切换到指定历史配置（当前配置会自动被保存为历史） */
    func applyHistory(_ item: ConfigurationStore.HistoryItem) {
        do {
            var snapshot = config; snapshot.savedAt = Date()
            try store.saveHistory(snapshot)   // 保存当前配置，避免切换后丢失
            let loaded = try store.loadHistory(item.name)
            config = loaded
            saved = loaded
            selectedRegion = loaded.region.presetID
            refreshRealValues()
            refreshHistory()
            message = "已切换到历史配置 \(item.displayName)。"
        } catch { self.error = error.localizedDescription }
    }
    func deleteHistory(names: Set<String>) {
        do {
            try store.deleteHistory(names: Array(names))
            selectedHistory.subtract(names)
            refreshHistory()
            message = "已删除 \(names.count) 个历史配置。"
        } catch { self.error = error.localizedDescription }
    }
    func deleteAllHistory() {
        let all = Set(history.map(\.name))
        guard !all.isEmpty else { message = "没有历史配置可删除。"; return }
        deleteHistory(names: all)
    }

    /// 运行 probe 获取真机值，填充到各字段的 realValue。
    func refreshRealValues() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let p = Process()
            p.executableURL = self?.engine.probe
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            do { try p.run(); p.waitUntilExit() }
            catch { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
            var map: [String: String] = [:]
            for index in self?.config.fields.indices ?? 0..<0 {
                let field = self?.config.fields[index]
                guard let id = field?.id, let v = IdentityField.extractProbeValue(id: id, lines: lines) else { continue }
                map[id] = v
            }
            DispatchQueue.main.async {
                for index in self?.config.fields.indices ?? 0..<0 {
                    self?.config.fields[index].realValue = map[self?.config.fields[index].id ?? ""]
                }
            }
        }
    }
    func refreshTerminalBindings() {
        do { terminalBindings = try terminalIntegration.bindings() }
        catch { self.error = error.localizedDescription }
    }
    func selectTerminalProgram() {
        let panel = NSOpenPanel()
        panel.title = "选择终端命令的实际程序"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            do { terminalProgram = try LaunchPlan.resolveProgram(url.path).path }
            catch { self.error = error.localizedDescription }
        }
    }
    func installTerminalBinding() {
        guard save() else { return }
        do {
            _ = try terminalIntegration.update(name: terminalName, program: terminalProgram, config: store.url, engine: engine)
            refreshTerminalBindings()
            message = "已启用 \(terminalName)。新开终端后直接输入命令；之后只需保存标识，无需打开 GUI。"
        } catch { self.error = error.localizedDescription }
    }
    func removeTerminalBinding(_ name: String) {
        do {
            _ = try terminalIntegration.update(name: name, program: nil, config: store.url, engine: engine)
            refreshTerminalBindings()
            message = "已移除 \(name)。请新开终端；当前窗口可执行 unfunction \(name)。"
        } catch { self.error = error.localizedDescription }
    }
    func copyTerminalActivation() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("source " + TerminalIntegration.quote(terminalIntegration.script.path), forType: .string)
        message = "已复制生效命令，粘贴到现有终端即可。新终端自动生效。"
    }
    var dirty: Bool { config != saved }
    var activeIndex: Int? { config.fields.firstIndex { $0.id == activeID } }
    var changedCount: Int { config.fields.filter { field in saved.fields.first { $0.id == field.id } != field }.count }
    @Published var logURL: URL?
    var activeLogURL: URL? { logURL ?? session?.logURL }

    func generate(_ ids: Set<String>) {
        do {
            let count = config.fields.filter { ids.contains($0.id) && $0.enabled }.count
            try config.generate(ids: ids)
            message = "已生成 \(count) 个启用字段；保存后下次沿用。"
        } catch { self.error = error.localizedDescription }
    }
    @discardableResult func save() -> Bool {
        guard loadFailure == nil else { error = loadFailure; return false }
        if let error = config.configurationError { self.error = error; return false }
        do {
            _ = try MACAddressPolicy.assignments(config: config)
            var next = config
            next.savedAt = Date()
            try store.save(next)
            try store.saveHistory(next)
            config = next
            saved = next
            message = "配置已保存到本机，下次启动沿用这些值。"
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func revert() {
        config = saved
        verifiedPID = ""
        verifiedIdentity = ""
        message = "已恢复上次保存的配置。"
    }
    func selectProgram() {
        let panel = NSOpenPanel()
        panel.title = "选择目标程序"
        panel.message = "可以选择 .app 应用或可执行文件；选择 App 后自动识别入口程序。"
        panel.prompt = "选择程序"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let resolved = try LaunchPlan.resolveProgram(url.path)
                if let id = selectedProgramID, let index = config.programs.firstIndex(where: { $0.id == id }) {
                    config.programs[index].program = url.path
                    if config.programs[index].name.isEmpty { config.programs[index].name = resolved.deletingPathExtension().lastPathComponent }
                } else {
                    let program = LaunchProgram(name: resolved.deletingPathExtension().lastPathComponent, program: url.path)
                    config.programs.append(program)
                    selectedProgramID = program.id
                }
                message = url.pathExtension.lowercased() == "app" ? "已选择 \(url.lastPathComponent)，入口：\(resolved.lastPathComponent)" : "已选择 \(url.lastPathComponent)。"
            } catch { self.error = error.localizedDescription }
        }
    }
    func addProgram() {
        let program = LaunchProgram(name: "新程序", program: config.target.program)
        config.programs.append(program)
        selectedProgramID = program.id
    }
    func removeProgram(_ id: UUID) {
        stopProgram(id)
        config.programs.removeAll { $0.id == id }
        if selectedProgramID == id { selectedProgramID = config.programs.first?.id }
    }
    func selectDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择工作目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url, let id = selectedProgramID,
           let index = config.programs.firstIndex(where: { $0.id == id }) {
            config.programs[index].directory = url.path
        }
    }
    func isProgramRunning(_ id: UUID) -> Bool { sessions[id]?.process.isRunning == true }
    func stopProgram(_ id: UUID) {
        sessions[id]?.stop()
        sessions.removeValue(forKey: id)
    }
    func startProgram(_ id: UUID, saving: Bool = true) {
        guard config.programs.contains(where: { $0.id == id }), !isProgramRunning(id) else { return }
        do {
            if saving && !save() { return }
            guard let savedProgram = config.programs.first(where: { $0.id == id }) else { return }
            let effective = config.target(for: savedProgram)
            let plan = try LaunchPlan.build(config: effective, engine: engine)
            let directory = store.url.deletingLastPathComponent().appendingPathComponent("Logs", isDirectory: true)
            let session = try EngineSession(plan: plan, mode: .launch, logDirectory: directory)
            sessions[id] = session
            logs = session.readLog()
            logURL = session.logURL
            selectedProgramID = id
            message = "正在启动 \(savedProgram.displayName)…"
            try session.start(input: nil) { [weak self, weak session] code in
                guard let self, let session, self.sessions[id] === session else { return }
                self.sessions.removeValue(forKey: id)
                self.logs = session.readLog()
                self.logURL = session.logURL
                self.message = "\(savedProgram.displayName) 已退出（\(code)）"
            }
            status = "\(savedProgram.displayName) 运行中 · PID \(session.process.processIdentifier)"
        } catch {
            sessions.removeValue(forKey: id)
            self.error = error.localizedDescription
        }
    }
    func startAutoPrograms() {
        guard config.programs.contains(where: { $0.autoStart && !isProgramRunning($0.id) }) else { return }
        if !save() { return }
        for program in config.programs where program.autoStart && !isProgramRunning(program.id) {
            startProgram(program.id, saving: false)
        }
    }
    func selectPython() {
        let panel = NSOpenPanel()
        panel.title = "选择已安装 frida 的 Python"
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do { config.target.python = try LaunchPlan.resolveProgram(url.path).path }
            catch { self.error = error.localizedDescription }
        }
    }
    private func ps(_ arguments: [String]) -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch { return "" }
    }
    func refreshProcesses() {
        let output = ps(["-x", "-o", "pid=,comm="])
        processes = output.components(separatedBy: .newlines).compactMap { line in
            let parts = line.trimmingCharacters(in: .whitespaces).split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2, let pid = Int32(parts[0]), pid > 0, pid != getpid() else { return nil }
            return ProcessChoice(id: pid, name: String(parts[1]), identity: "")
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    func chooseProcess(_ process: ProcessChoice) {
        config.target.pid = String(process.id)
        config.target.processName = process.name
        confirmPID()
        showProcesses = false
    }
    func confirmPID() {
        guard let pid = Int32(config.target.pid), pid > 0, pid != getpid(), kill(pid, 0) == 0 else { error = "PID 无效、已退出或没有访问权限。"; return }
        let identity = ps(["-p", String(pid), "-o", "lstart=,comm="])
        guard !identity.isEmpty else { error = "无法读取该进程，请刷新后重新选择。"; return }
        verifiedPID = String(pid)
        verifiedIdentity = identity
        if config.target.processName.isEmpty { config.target.processName = ps(["-p", String(pid), "-o", "comm="]) }
        message = "已核对 PID \(pid)：\(config.target.processName)"
    }
    func run(probe: Bool = false) {
        guard !running, loadFailure == nil else { return }
        do {
            var effective = config
            if probe {
                effective.target.mode = .launch
                effective.target.program = engine.probe.path
                effective.target.arguments = ""
                effective.target.directory = ""
            } else if effective.target.mode == .attach {
                guard verifiedPID == effective.target.pid, !verifiedIdentity.isEmpty,
                      ps(["-p", verifiedPID, "-o", "lstart=,comm="]) == verifiedIdentity else {
                    throw AppError.message("请先选择运行中的进程或点击「核对 PID」。进程重启后必须重新核对。")
                }
            }
            let plan = try LaunchPlan.build(config: effective, engine: engine)
            if !probe && !save() { return }
            let directory = store.url.deletingLastPathComponent().appendingPathComponent("Logs", isDirectory: true)
            let next = try EngineSession(plan: plan, mode: effective.target.mode, logDirectory: directory)
            session = next
            verification = probe ? effective : nil
            logs = ""
            runningMode = effective.target.mode
            runningTargetPID = effective.target.pid
            status = probe ? "正在验证当前配置…" : effective.target.mode == .attach ? "正在连接目标进程…" : "正在启动目标程序…"
            running = true
            page = "logs"
            try next.start(input: plan.input) { [weak self, weak next] code in
                guard let self, let next, self.session === next else { return }
                self.logs = next.readLog()
                self.running = false
                self.timer?.invalidate()
                self.timer = nil
                if let verify = self.verification, code == 0 {
                    let failures = Self.verify(output: self.logs, config: verify)
                    self.status = failures.isEmpty ? "验证通过：所有启用字段均已生效" : "验证失败：" + failures.joined(separator: "、")
                } else {
                    self.status = code == 0 ? (next.mode == .attach ? (self.logs.contains("DETACHED: process-terminated") ? "目标进程已退出，连接已结束" : "已断开连接，目标进程继续运行") : "目标进程已退出（0）") : "运行失败 / 退出码 \(code)，请查看日志"
                }
                self.verification = nil
            }
            if effective.target.mode == .launch && !probe { status = "运行中 · PID \(next.process.processIdentifier)" }
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
                guard let self, let session = self.session else { return }
                self.logs = session.readLog()
                if self.runningMode == .attach && self.logs.contains("READY:") { self.status = "已连接 · PID \(self.runningTargetPID)" }
            }
        } catch {
            session?.stop()
            running = false
            timer?.invalidate()
            self.error = error.localizedDescription
            status = "未启动"
        }
    }
    func stop() { session?.stop(); status = runningMode == .attach ? "正在断开连接…" : "正在停止本次启动的进程…" }
    func prepareToQuit() { if session?.mode == .attach { session?.stop() }; timer?.invalidate() }
    private static func preservedMAC(_ line: String) -> Bool {
        ["02:00:00:00:00:00", "00:00:00:00:00:00", "FF:FF:FF:FF:FF:FF"].contains { line.hasSuffix("=" + $0) }
    }
    static func verify(output: String, config: AppConfiguration) -> [String] {
        let lines = output.uppercased().components(separatedBy: .newlines)
        let keys = ["uuid": ["iokit_uuid", "props_uuid", "gethostuuid"],
                         "serial": ["iokit_serial", "iokit_serial_raw"],
                         "mlb": ["iokit_mlb"],
                          "ecid": ["ecid=0x"],
                         "model": ["iokit_model", "sysctl_hw_model", "sysctl_hw_machine"],
                         "hostname": ["hostname", "sysctl_hostname"],
                         "disk": ["vol_uuid(/)"],
                         "ssd": ["ssd_serial"],
                         "battery": ["battery_serial"],
                         "coverglass": ["coverglass_serial"],
                         "panel": ["panel_serial"],
                         "als": ["als_serial"],
                         "kbd": ["kbd_serial"],
                         "touchid": ["touchid_serial"],
                         "wifi-mac": ["wifi0_mac", "wifi_local_mac"],
                         "bt-mac": ["bt0_mac", "bt_local_mac"]]
        return config.fields.filter(\.enabled).compactMap { field in
            if let expectedKeys = keys[field.id] {
                if field.id == "ecid" {
                    return lines.contains("ECID=0X" + field.value.uppercased()) ? nil : field.title
                }
                return expectedKeys.allSatisfy { lines.contains(($0 + "=" + field.value).uppercased()) } ? nil : field.title
            }
            let sources = ["IOKITMAC_CREATE:", "IOKITMAC_SEARCH:", "IOKITMAC_PROPS:"]
            let matching = lines.filter { line in sources.contains { line.hasPrefix($0) } }
            let scopedMatching = matching.filter { !$0.contains(":LOCAL-MAC-ADDRESS=") }
            if field.id == "interface" {
                let scoped = scopedMatching.filter { $0.contains(":" + field.interface.uppercased() + ":") }
                return sources.allSatisfy { source in scoped.contains { $0.hasPrefix(source) } } &&
                    scoped.allSatisfy { $0.hasSuffix("=" + field.value.uppercased()) || Self.preservedMAC($0) } &&
                    scoped.contains { $0.hasSuffix("=" + field.value.uppercased()) } ? nil : "IOKit 网卡 \(field.interface)（无可验证属性或值不匹配）"
            }
            let override = config.fields.first { $0.id == "interface" && $0.enabled }
            let defaults = scopedMatching.filter { line in override.map { !line.contains(":" + $0.interface.uppercased() + ":") } ?? true }
            func matchesDerived(_ line: String) -> Bool {
                guard let first = line.split(separator: "=", maxSplits: 1).first else { return false }
                let parts = first.split(separator: ":")
                guard parts.count == 3 else { return false }
                let name = String(parts[1]).lowercased()
                guard let value = MACAddressPolicy.derive(seed: field.value, name: name, prefixLength: field.rule.prefix.split(separator: ":").count) else { return false }
                return line.hasSuffix("=" + value)
            }
            return sources.allSatisfy { source in defaults.contains { $0.hasPrefix(source) } } &&
                defaults.contains(where: matchesDerived) &&
                defaults.allSatisfy { matchesDerived($0) || Self.preservedMAC($0) } ? nil : field.title + "（无可验证 IOKit 属性或派生值不匹配）"
        }
    }
}
