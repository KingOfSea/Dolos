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
    struct RunLog: Identifiable {
        let id: UUID
        let title: String
        let url: URL
        var status: String
        var connecting: Bool
    }
    @Published private(set) var runLogs: [RunLog] = []
    @Published var selectedLogID: UUID? {
        didSet { refreshLog() }
    }
    @Published private(set) var logs = ""
    private let utilityID = UUID() // Verification or an existing-process connection
    private var activeLog: RunLog? { runLogs.first { $0.id == selectedLogID } }
    var activeLogURL: URL? { activeLog?.url }
    var status: String { activeLog?.status ?? "尚未运行" }
    var running: Bool { sessions[utilityID] != nil }
    var selectedMode: TargetMode? { selectedLogID.flatMap { sessions[$0]?.mode } }
    @Published var processes: [ProcessChoice] = []
    @Published var terminalName = "claude"
    @Published var terminalProgram = "/opt/homebrew/bin/claude"
    @Published var terminalBindings: [TerminalBinding] = []
    let terminalIntegration: TerminalIntegration
    @Published var loadFailure: String?
    @Published var verifiedPID = ""
    private var verifiedIdentity = ""
    private var timer: Timer?
    let engine: EnginePaths
    @Published var selectedProgramID: UUID?
    @Published private var sessions: [UUID: EngineSession] = [:]
    let store: ConfigurationStore
    /* ---- 配置历史 ---- */
    @Published var history: [ConfigurationStore.HistoryItem] = []
    @Published var historyPage = 0
    @Published var selectedHistory: Set<String> = []
    static let historyPageSize = 10

    init(engine: EnginePaths = .bundled, configURL: URL? = nil, terminalIntegration: TerminalIntegration = .standard,
         readOriginalsOnOpen: Bool = true) {
        self.engine = engine
        self.terminalIntegration = terminalIntegration
        let override = ProcessInfo.processInfo.environment["DOLOS_CONFIG"]
        store = ConfigurationStore(url: configURL ?? override.map { URL(fileURLWithPath: $0) } ?? ConfigurationStore.standardURL)
        // Defaults are generated only when no configuration exists; load errors never overwrite disk.
        var initial: AppConfiguration
        var failure: String?
        var firstRun = false
        do {
            if let existing = try store.load() {
                initial = existing
            } else {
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
        selectedProgramID = initial.programs.first?.id
        loadFailure = failure
        message = firstRun ? "首次启动：已生成并保存初始值。以后启动不会重新生成。" : "已载入上次保存的配置。"
        if failure != nil { message = "配置读取失败，保存已禁用。" }
        else if let problem = initial.configurationError { message = "已保留原配置，请检查：" + problem }
        if readOriginalsOnOpen { refreshRealValues() }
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
    func applyHistory(_ item: ConfigurationStore.HistoryItem, asDraft: Bool = false) {
        guard loadFailure == nil else { error = loadFailure; return }
        do {
            var loaded = try store.loadHistory(item.name)
            var snapshot = config
            snapshot.savedAt = Date()
            if asDraft {
                if dirty {
                    try store.saveHistory(snapshot)
                    refreshHistory()
                }
                loaded.savedAt = saved.savedAt
                config = loaded
                message = "已载入历史草稿，主配置未更改。可撤销或保存。"
            } else {
                try persist(loaded, snapshot: snapshot)
                message = "已切换并保存历史配置 \(item.displayName)。"
            }
            resetSelection()
            refreshRealValues()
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

    // Original values are a read-only session snapshot, never part of saved settings.
    @Published private(set) var readingOriginals = false
    @Published private(set) var originalReadFailed = false
    private var interfaceValues: [String: String] = [:]
    private var originalRequest = UUID()

    func originalAddress(_ name: String) -> String {
        if readingOriginals { return "读取中…" }
        if originalReadFailed { return "读取失败" }
        return interfaceValues[name] ?? "未提供"
    }

    func originalValue(for field: IdentityField) -> String {
        if field.id == "mac" { return "派生种子，无单一原值" }
        if readingOriginals { return "读取中…" }
        if originalReadFailed { return "读取失败" }
        if field.id == "interface" { return originalAddress(field.interface) }
        return field.realValue ?? "未提供"
    }

    func refreshRealValues() {
        let request = UUID()
        originalRequest = request
        readingOriginals = true
        let probe = engine.probe
        let ids = config.fields.map(\.id)
        let environment = LaunchPlan.cleanEnvironment
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let p = Process()
            p.executableURL = probe
            p.environment = environment
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            var values: [String: String] = [:], interfaces: [String: String] = [:]
            do {
                try p.run()
                let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
                defer { timeout.cancel() }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus == 0 {
                    let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
                    for id in ids { values[id] = IdentityField.extractProbeValue(id: id, lines: lines) }
                    for line in lines where line.hasPrefix("getifaddrs:") {
                        let pair = line.dropFirst("getifaddrs:".count).split(separator: "=", maxSplits: 1)
                        if pair.count == 2 { interfaces[String(pair[0])] = pair[1].uppercased() }
                    }
                }
            } catch { /* Report failure in the snapshot, without affecting editing. */ }
            DispatchQueue.main.async { [values, interfaces] in
                guard let self, self.originalRequest == request else { return }
                self.interfaceValues = interfaces
                var fields = self.config.fields
                for i in fields.indices { fields[i].realValue = values[fields[i].id] }
                self.config.fields = fields
                self.originalReadFailed = values.isEmpty && interfaces.isEmpty
                self.readingOriginals = false
            }
        }
    }

    func revealConfiguration() {
        let url = store.url.standardizedFileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let folder = url.deletingLastPathComponent()
            if !NSWorkspace.shared.open(folder) { error = "无法打开配置目录：\(folder.path)" }
            else { message = "配置文件尚不存在，已打开配置目录。" }
        }
    }

    var savedStorefrontCode: String? {
        guard loadFailure == nil, saved.enabled else { return nil }
        return saved.activeRegionPreset?.storefrontCountryCode
    }

    func revealStoreKitConfiguration() {
        guard savedStorefrontCode != nil else { return }
        do {
            try store.syncStoreKit(saved)
            NSWorkspace.shared.activateFileViewerSelecting([store.storeKitURL])
        } catch { self.error = "无法生成 StoreKit 测试配置。\n" + error.localizedDescription }
    }

    func refreshTerminalBindings() {
        do { terminalBindings = try terminalIntegration.bindings() }
        catch { self.error = error.localizedDescription }
    }
    func refreshInstalledCommands() {
        do {
            try terminalIntegration.refreshEngine(engine: engine)
            message = "已更新终端组件和命令函数。请新开终端，已打开的窗口仍保留旧函数。"
        } catch { self.error = error.localizedDescription }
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

    func generate(_ ids: Set<String>) {
        do {
            let count = config.fields.filter { ids.contains($0.id) && $0.enabled }.count
            try config.generate(ids: ids)
            message = "已生成 \(count) 个启用字段；保存后下次沿用。"
        } catch { self.error = error.localizedDescription }
    }
    private func persist(_ candidate: AppConfiguration, snapshot: AppConfiguration? = nil) throws {
        if let problem = candidate.configurationError { throw AppError.message(problem) }
        _ = try MACAddressPolicy.assignments(config: candidate)
        var next = candidate
        next.savedAt = Date()
        try store.commit(next, snapshot: snapshot ?? next)
        config = next
        saved = next
        // The main configuration and history are already committed.
        do { try store.syncStoreKit(next) }
        catch { self.error = "主配置已保存，StoreKit 测试配置未更新。\n" + error.localizedDescription }
        refreshHistory()
    }
    @discardableResult func save() -> Bool {
        guard loadFailure == nil else { error = loadFailure; return false }
        do {
            try persist(config)
            message = "配置已保存到本机，下次启动沿用这些值。"
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    private func resetSelection() {
        clearVerification()
        if !config.programs.contains(where: { $0.id == selectedProgramID }) {
            selectedProgramID = config.programs.first?.id
        }
    }
    func revert() {
        var restored = saved
        for i in restored.fields.indices {
            let id = restored.fields[i].id
            restored.fields[i].realValue = config.fields.first { $0.id == id }?.realValue
        }
        config = restored
        resetSelection()
        message = "已恢复上次保存的配置。"
    }
    func selectProgram(replacing id: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.title = id == nil ? "添加程序" : "更换程序"
        panel.message = "可以选择 .app 应用或可执行文件；选择 App 后自动识别入口程序。"
        panel.prompt = id == nil ? "添加" : "更换"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try setProgram(url, replacing: id)
            } catch { self.error = error.localizedDescription }
        }
    }
    func setProgram(_ url: URL, replacing id: UUID? = nil) throws {
        let resolved = try LaunchPlan.resolveProgram(url.path)
        let name = resolved.deletingPathExtension().lastPathComponent
        if let id {
            guard let index = config.programs.firstIndex(where: { $0.id == id }), !isProgramRunning(id) else {
                throw AppError.message("请先停止该程序，或重新选择列表项。")
            }
            var item = config.programs[index]
            let oldName = (try? LaunchPlan.resolveProgram(item.program))?.deletingPathExtension().lastPathComponent
            if item.name.isEmpty || item.name == oldName { item.name = name }
            item.program = url.path
            config.programs[index] = item
            selectedProgramID = id
        } else {
            let program = LaunchProgram(name: name, program: url.path)
            config.programs.append(program)
            selectedProgramID = program.id
        }
        message = (id == nil ? "已添加 " : "已更换为 ") + url.lastPathComponent + "，保存后保留修改。"
    }
    func removeProgram(_ id: UUID) {
        if isProgramRunning(id) { message = "已从列表移除，进程仍在运行。可从运行日志停止。" }
        config.programs.removeAll { $0.id == id }
        if selectedProgramID == id { selectedProgramID = config.programs.first?.id }
    }
    func programPID(_ id: UUID) -> Int32? {
        guard let session = sessions[id], session.mode == .launch, session.process.isRunning else { return nil }
        return session.process.processIdentifier
    }
    func isProgramRunning(_ id: UUID) -> Bool { sessions[id] != nil }
    func stopProgram(_ id: UUID) {
        guard let session = sessions[id] else { return }
        session.stop()
        setStatus(id, session.mode == .attach ? "正在断开连接…" : "正在停止…")
    }
    func showLog(_ id: UUID) {
        selectedLogID = id
        page = "logs"
    }
    private func refreshLog() {
        let text = activeLogURL.map { EngineSession.readLog(at: $0) } ?? ""
        if text != logs { logs = text }
    }
    private func setStatus(_ id: UUID, _ text: String) {
        if let index = runLogs.firstIndex(where: { $0.id == id }) {
            runLogs[index].status = text
            runLogs[index].connecting = false
        }
    }
    private func launch(_ plan: LaunchPlan, id: UUID, title: String, mode: TargetMode,
                        verification: AppConfiguration? = nil) throws {
        let directory = store.url.deletingLastPathComponent().appendingPathComponent("Logs", isDirectory: true)
        let session = try EngineSession(plan: plan, mode: mode, logDirectory: directory)
        do {
            try session.start(input: plan.input) { [weak self, weak session] code in
                guard let self, let session, self.sessions[id] === session else { return }
                let result: String
                if let verification, code == 0 {
                    result = Self.verificationStatus(output: session.readLog(), config: verification)
                } else if mode == .attach && code == 0 {
                    result = session.readLog().contains("DETACHED: process-terminated") ? "目标进程已退出，连接已结束" : "已断开连接，目标进程继续运行"
                } else {
                    result = "\(title) 已退出（\(code)）"
                }
                self.sessions.removeValue(forKey: id)
                self.setStatus(id, result)
                if self.selectedLogID == id { self.refreshLog() }
                self.message = result
                if self.sessions.isEmpty { self.timer?.invalidate(); self.timer = nil }
            }
        } catch {
            session.stop()
            throw error
        }
        sessions[id] = session
        let state = verification != nil ? "正在验证设备标识…" : mode == .attach ? "正在连接…" :
            "\(title) 运行中 · PID \(session.process.processIdentifier)"
        runLogs.removeAll { $0.id == id }
        runLogs.insert(RunLog(id: id, title: title, url: session.logURL, status: state, connecting: mode == .attach), at: 0)
        selectedLogID = id
        message = state
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                if self.selectedMode != nil { self.refreshLog() }
                if let connection = self.sessions[self.utilityID], connection.mode == .attach,
                   self.runLogs.first(where: { $0.id == self.utilityID })?.connecting == true,
                   connection.readLog().contains("READY:") {
                    self.setStatus(self.utilityID, "已连接")
                }
            }
        }
    }
    func startProgram(_ id: UUID, saving: Bool = true) {
        guard let program = config.programs.first(where: { $0.id == id }), !isProgramRunning(id) else { return }
        do {
            let plan = try LaunchPlan.build(config: config.target(for: program), engine: engine)
            if saving && !save() { return }
            try launch(plan, id: id, title: program.displayName, mode: .launch)
            selectedProgramID = id
        } catch { self.error = error.localizedDescription }
    }
    func startAutoPrograms() {
        let ids = config.programs.filter { $0.autoStart && !$0.program.isEmpty && !isProgramRunning($0.id) }.map(\.id)
        guard save() else { return }
        if ids.isEmpty { message = "已保存，没有需要启动的程序。"; return }
        for id in ids { startProgram(id, saving: false) }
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
    var hasVerifiedSelection: Bool {
        !verifiedPID.isEmpty && verifiedPID == config.target.pid && !verifiedIdentity.isEmpty
    }

    private func clearVerification() {
        verifiedPID = ""
        verifiedIdentity = ""
    }

    func selectProcessEntry(_ pid: String) {
        guard pid != config.target.pid,
              let entry = config.target.listedProcesses.first(where: { $0.pid == pid }) else { return }
        clearVerification()
        config.target.selectEntry(entry)
        message = "已选择 PID \(pid)，请重新核对。"
    }

    func removeProcessEntry(_ pid: String) {
        if pid == config.target.pid { clearVerification() }
        config.target.removeEntry(pid)
        message = "已从列表移除该条目，不影响运行中的进程。"
    }

    // Validate before modifying the draft. Cancelling or a failed lookup leaves the list intact.
    func editProcessEntry(pid input: String, replacing oldPID: String? = nil) throws {
        guard let pid = Int32(input.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0,
              pid != getpid(), kill(pid, 0) == 0 else {
            throw AppError.message("PID 无效、已退出或没有访问权限。")
        }
        let key = String(pid)
        let identity = ps(["-p", key, "-o", "lstart=,comm="])
        guard !identity.isEmpty else { throw AppError.message("无法读取该进程，请刷新后重新选择。") }
        let entry = ProcessEntry(pid: key, name: ps(["-p", key, "-o", "comm="]))
        if oldPID == nil, config.target.listedProcesses.contains(where: { $0.pid == key }) {
            selectProcessEntry(key)
            clearVerification()
            message = "PID \(key) 已在列表中，已选中原条目，请核对后再连接。"
            return
        }
        try config.target.putEntry(entry, replacing: oldPID)
        verifiedPID = key
        verifiedIdentity = identity
        message = "已核对 PID \(key)：\(entry.name)"
    }

    func confirmPID() {
        clearVerification()
        do {
            try editProcessEntry(pid: config.target.pid, replacing: config.target.pid)
        } catch { self.error = error.localizedDescription }
    }
    func run(probe: Bool = false) {
        guard loadFailure == nil else { return }
        if !probe && config.target.mode == .launch { startAutoPrograms(); return }
        guard !running else { return }
        do {
            var effective = config
            if probe {
                guard config.canVerify else { throw AppError.message("验证仅检查设备标识，请开启总开关并启用至少一个设备标识。") }
                effective.target.mode = .launch
                effective.target.program = engine.probe.path
                effective.target.arguments = ""
                effective.target.directory = ""
            } else {
                guard verifiedPID == effective.target.pid, !verifiedIdentity.isEmpty,
                      ps(["-p", verifiedPID, "-o", "lstart=,comm="]) == verifiedIdentity else {
                    throw AppError.message("请先选择运行中的进程或点击「核对 PID」。进程重启后必须重新核对。")
                }
            }
            let plan = try LaunchPlan.build(config: effective, engine: engine)
            if !probe && !save() { return }
            try launch(plan, id: utilityID, title: probe ? "验证设备标识" : "连接 PID \(verifiedPID)",
                       mode: effective.target.mode, verification: probe ? effective : nil)
            page = "logs"
        } catch { self.error = error.localizedDescription }
    }
    func stop() { if let id = selectedLogID { stopProgram(id) } }
    func prepareToQuit() {
        for session in sessions.values where session.mode == .attach { session.stop() }
        timer?.invalidate()
    }
    static func verificationStatus(output: String, config: AppConfiguration) -> String {
        guard config.canVerify else { return "未验证：没有启用的设备标识。" }
        let failures = verify(output: output, config: config)
        let count = config.fields.filter(\.enabled).count
        let result = failures.isEmpty ? "验证通过：\(count) 项设备标识" : "设备标识验证失败：" + failures.joined(separator: "、")
        return result + "。未验证区域、系统与安全设置或 ifconfig 输出。"
    }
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
