import Foundation
import Darwin

struct TerminalBinding: Codable, Identifiable {
    var name: String
    var program: String
    var config: String
    var id: String { name }
}

struct TerminalIntegration {
    let root: URL
    let rc: URL
    static var standard: TerminalIntegration {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let rcHome = ProcessInfo.processInfo.environment["ZDOTDIR"].map { URL(fileURLWithPath: $0) } ?? home
        return TerminalIntegration(root: home.appendingPathComponent("Library/Application Support/dolos/Terminal"), rc: rcHome.appendingPathComponent(".zshrc"))
    }
    var script: URL { root.appendingPathComponent("commands.zsh") }
    var manifest: URL { root.appendingPathComponent("bindings.json") }
    var runner: URL { root.appendingPathComponent("dolos-run") }
    static let begin = "# >>> dolos terminal integration >>>"
    static let end = "# <<< dolos terminal integration <<<"
    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    func bindings() throws -> [TerminalBinding] {
        guard FileManager.default.fileExists(atPath: manifest.path) else { return [] }
        return try JSONDecoder().decode([TerminalBinding].self, from: Data(contentsOf: manifest))
    }
    static let storefrontExecutable = "StorefrontProbe.app/Contents/MacOS/StorefrontProbe"
    static let runtimeFiles = [
        "libspoof.dylib", "spoofwrap", storefrontExecutable,
        "StorefrontProbe.app/Contents/Info.plist",
        "StorefrontProbe.app/Contents/_CodeSignature/CodeResources", "dolos-run"
    ]
    static func runtimeMode(_ file: String) -> Int {
        file.hasSuffix("Info.plist") || file.hasSuffix("CodeResources") ? 0o644 : 0o755
    }

    /// Only an explicit refresh regenerates the shell functions. On launch, keep
    /// existing bindings and shell files intact and sync just the bundled runtime.
    @discardableResult
    func refreshEngine(engine: EnginePaths, onLaunch: Bool = false) throws -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: manifest.path) else { return false }
        let lock = open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw AppError.message("无法锁定终端配置。") }
        defer { close(lock) }
        guard flock(lock, onLaunch ? LOCK_EX | LOCK_NB : LOCK_EX) == 0 else {
            throw AppError.message("终端配置正被占用，请稍后重试。")
        }
        let records = try bindings()
        guard !records.isEmpty else { return false }
        for record in records { try validateName(record.name) }

        // Read the complete set before replacing anything. A missing bundle
        // resource must never leave an older installation half upgraded.
        var changes: [(url: URL, data: Data, mode: Int, old: Data?, oldMode: Int)] = []
        func prepare(_ url: URL, _ data: Data, mode: Int) throws {
            let exists = fm.fileExists(atPath: url.path)
            let old = exists ? try Data(contentsOf: url) : nil
            let oldMode = exists ? try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int ?? mode : mode
            if old != data || oldMode != mode {
                changes.append((url, data, mode, old, oldMode))
            }
        }
        for file in Self.runtimeFiles {
            let source = engine.directory.appendingPathComponent(file)
            let destination = root.appendingPathComponent(file)
            if source.standardizedFileURL != destination.standardizedFileURL {
                let data = try Data(contentsOf: source)
                guard !data.isEmpty else { throw AppError.message("终端运行文件 \(file) 为空。") }
                try prepare(destination, data, mode: Self.runtimeMode(file))
            }
        }
        if !onLaunch { try prepare(script, commandScript(records), mode: 0o600) }
        for (index, change) in changes.enumerated() {
            do {
                try write(change.data, to: change.url, mode: change.mode)
            } catch {
                for previous in changes.prefix(index).reversed() {
                    if let old = previous.old {
                        try write(old, to: previous.url, mode: previous.oldMode)
                    } else {
                        try fm.removeItem(at: previous.url)
                    }
                }
                throw error
            }
        }
        return !changes.isEmpty
    }
    private func validateName(_ name: String) throws {
        let reserved = ["if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac", "function", "select", "repeat", "time", "coproc", "exec", "command", "builtin", "source", "eval", "exit", "return", "cd", "export", "unset", "unalias", "unfunction", "dolos-run"]
        guard name.matches("^[A-Za-z][A-Za-z0-9_-]*$"), !reserved.contains(name) else { throw AppError.message("命令名应以英文字母开头，只包含字母、数字、下划线或连字符，且不能是 shell 保留命令。") }
    }
    private func write(_ data: Data, to url: URL, mode: Int) throws {
        let parent = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let temporary = parent.appendingPathComponent(".dolos-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: mode]) else { throw AppError.message("无法写入 \(url.path)") }
        guard rename(temporary.path, url.path) == 0 else { throw AppError.message("无法保存 \(url.path)：\(String(cString: strerror(errno)))") }
    }
    private func commandScript(_ records: [TerminalBinding]) -> Data {
        let functions = records.map { record in
            """
            unalias -- \(record.name) 2>/dev/null || true
            function \(record.name)() {
              DOLOS_CONFIG=\(Self.quote(record.config)) \(Self.quote(runner.path)) -- \(Self.quote(record.program)) "$@"
            }
            """
        }
        return Data((["# Generated by Dolos"] + functions + [""]).joined(separator: "\n").utf8)
    }
    private func editRC(_ original: String, enabled: Bool) throws -> String {
        let starts = original.components(separatedBy: Self.begin).count - 1
        let ends = original.components(separatedBy: Self.end).count - 1
        guard starts == ends, starts <= 1 else { throw AppError.message(".zshrc 的 Dolos 管理区块不完整；原文件未修改。") }
        var result = original
        if let start = result.range(of: Self.begin), let end = result.range(of: Self.end) {
            guard start.lowerBound < end.lowerBound else { throw AppError.message(".zshrc 的 Dolos 管理区块顺序不正确。") }
            guard (start.lowerBound == result.startIndex || result[result.index(before: start.lowerBound)].isNewline),
                  start.upperBound < result.endIndex, result[start.upperBound].isNewline,
                  result[result.index(before: end.lowerBound)].isNewline,
                  end.upperBound == result.endIndex || result[end.upperBound].isNewline else {
                throw AppError.message("管理标记必须独占一行，原文件未修改。")
            }
            let upper = end.upperBound == result.endIndex ? result.endIndex : result.index(after: end.upperBound)
            var lower = start.lowerBound
            // Remove the separator we appended, unless the two neighbours need it.
            if lower > result.startIndex {
                let separator = result.index(before: lower)
                if upper == result.endIndex || separator == result.startIndex || result[result.index(before: separator)].isNewline {
                    lower = separator
                }
            }
            result.removeSubrange(lower..<upper)
        }
        if enabled {
            result += "\n\(Self.begin)\n[[ -r \(Self.quote(script.path)) ]] && source \(Self.quote(script.path))\n\(Self.end)\n"
        }
        return result
    }
    // Add a managed source block, without exporting DYLD variables to the whole shell.
    @discardableResult func update(name: String, program: String?, config: URL, engine: EnginePaths) throws -> URL? {
        try validateName(name)
        let fm = FileManager.default
        let executable = try program.map { try LaunchPlan.resolveProgram($0).path }
        if executable != nil {
            guard let saved = try ConfigurationStore(url: config).load() else { throw AppError.message("请先在 GUI 中保存配置。") }
            if let error = saved.configurationError { throw AppError.message(error) }
            for file in Self.runtimeFiles {
                guard fm.isReadableFile(atPath: engine.directory.appendingPathComponent(file).path) else { throw AppError.message("缺少终端运行文件 \(file)，请重新构建应用。") }
            }
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw AppError.message("无法锁定终端配置。") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw AppError.message("无法锁定终端配置。") }
        var records = try bindings().filter { $0.name != name }
        if let executable { records.append(TerminalBinding(name: name, program: executable, config: config.path)) }
        records.sort { $0.name < $1.name }
        for record in records { try validateName(record.name) }
        // Keep a symlinked dotfile intact and edit its destination.
        let actualRC = rc.resolvingSymlinksInPath()
        let hadRC = fm.fileExists(atPath: actualRC.path)
        let oldRC = hadRC ? try String(contentsOf: actualRC, encoding: .utf8) : ""
        let nextRC = try editRC(oldRC, enabled: !records.isEmpty)
        let rcMode = hadRC ? (try fm.attributesOfItem(atPath: actualRC.path)[.posixPermissions] as? Int ?? 0o600) : 0o600
        let oldScript = fm.fileExists(atPath: script.path) ? try Data(contentsOf: script) : nil
        let oldManifest = fm.fileExists(atPath: manifest.path) ? try Data(contentsOf: manifest) : nil
        let body = commandScript(records)
        var backup: URL?
        if oldRC != nextRC && hadRC {
            let url = actualRC.deletingLastPathComponent().appendingPathComponent(actualRC.lastPathComponent + ".dolos-backup-" + UUID().uuidString)
            try write(Data(oldRC.utf8), to: url, mode: 0o600)
            backup = url
        }
        if executable != nil {
            for file in Self.runtimeFiles {
                let source = engine.directory.appendingPathComponent(file)
                let destination = root.appendingPathComponent(file)
                if source.standardizedFileURL != destination.standardizedFileURL {
                    try write(Data(contentsOf: source), to: destination, mode: Self.runtimeMode(file))
                }
            }
        }
        do {
            try write(body, to: script, mode: 0o600)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try write(encoder.encode(records), to: manifest, mode: 0o600)
            if oldRC != nextRC {
                try fm.createDirectory(at: actualRC.deletingLastPathComponent(), withIntermediateDirectories: true)
                try write(Data(nextRC.utf8), to: actualRC, mode: rcMode)
            }
        } catch {
            if let oldScript { try? write(oldScript, to: script, mode: 0o600) } else { try? fm.removeItem(at: script) }
            if let oldManifest { try? write(oldManifest, to: manifest, mode: 0o600) } else { try? fm.removeItem(at: manifest) }
            throw error
        }
        return backup
    }
}

struct TerminalLaunch {
    static func plan(config: AppConfiguration, engine: EnginePaths, program: String, arguments: [String],
                     callLogDirectory: URL? = nil) throws -> LaunchPlan {
        try config.validateStructure()
        if let error = config.configurationError { throw AppError.message(error) }
        let resolved: URL
        if program.contains("/") {
            resolved = try LaunchPlan.resolveProgram(URL(fileURLWithPath: (program as NSString).expandingTildeInPath).path)
        } else {
            let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin").components(separatedBy: ":")
            guard let match = paths.map({ URL(fileURLWithPath: $0.isEmpty ? FileManager.default.currentDirectoryPath : $0).appendingPathComponent(program).path }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw AppError.message("找不到程序：\(program)") }
            resolved = try LaunchPlan.resolveProgram(match)
        }
        var effective = config
        effective.target.mode = .launch
        effective.target.program = resolved.path
        effective.target.arguments = ""
        effective.target.directory = FileManager.default.currentDirectoryPath
        var result = try LaunchPlan.build(config: effective, engine: engine, callLogDirectory: callLogDirectory)
        // Keep empty arguments, newlines and shell metacharacters without reparsing.
        result.arguments = (effective.usesEngine ? ["--", resolved.path] : []) + arguments
        return result
    }
    static func execute(_ plan: LaunchPlan) throws -> Never {
        let args = ([plan.executable.path] + plan.arguments).map { strdup($0) } + [nil]
        let env = plan.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { args.forEach { free($0) }; env.forEach { free($0) } }
        args.withUnsafeBufferPointer { argv in
            env.withUnsafeBufferPointer { envp in
                _ = execve(plan.executable.path, argv.baseAddress!, envp.baseAddress!)
            }
        }
        throw AppError.message("无法启动 \(plan.executable.path)：\(String(cString: strerror(errno)))")
    }
}
