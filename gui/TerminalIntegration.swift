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
    /// Refresh only the engine copies used by existing terminal commands.
    /// Unlike update(), this never creates a command or edits the user's shell configuration.
    func refreshEngine(engine: EnginePaths) throws {
        let fm = FileManager.default
        let records = try bindings()
        guard !records.isEmpty else { return }
        for record in records { try validateName(record.name) }
        for file in ["dolos-run", "spoofwrap", "libspoof.dylib"] {
            guard fm.isReadableFile(atPath: engine.directory.appendingPathComponent(file).path) else { throw AppError.message("缺少终端运行文件 \(file)，请重新构建应用。") }
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw AppError.message("无法锁定终端配置。") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw AppError.message("无法锁定终端配置。") }
        for file in ["dolos-run", "spoofwrap", "libspoof.dylib"] {
            let source = engine.directory.appendingPathComponent(file)
            let destination = root.appendingPathComponent(file)
            if source.standardizedFileURL != destination.standardizedFileURL {
                try write(Data(contentsOf: source), to: destination, mode: 0o755)
            }
        }
    }
    private func validateName(_ name: String) throws {
        let reserved = ["if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac", "function", "select", "repeat", "time", "coproc", "exec", "command", "builtin", "source", "eval", "exit", "return", "cd", "export", "unset", "unalias", "unfunction", "dolos-run"]
        guard name.matches("^[A-Za-z][A-Za-z0-9_-]*$"), !reserved.contains(name) else { throw AppError.message("命令名应以英文字母开头，只包含字母、数字、下划线或连字符，且不能是 shell 保留命令。") }
    }
    private func write(_ data: Data, to url: URL, mode: Int) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".dolos-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: mode]) else { throw AppError.message("无法写入 \(url.path)") }
        guard rename(temporary.path, url.path) == 0 else { throw AppError.message("无法保存 \(url.path)：\(String(cString: strerror(errno)))") }
    }
    private func editRC(_ original: String, enabled: Bool) throws -> String {
        let starts = original.components(separatedBy: Self.begin).count - 1
        let ends = original.components(separatedBy: Self.end).count - 1
        guard starts == ends, starts <= 1 else { throw AppError.message(".zshrc 的 Dolos 管理区块不完整；原文件未修改。") }
        var result = original
        if let start = result.range(of: Self.begin), let end = result.range(of: Self.end) {
            guard start.lowerBound < end.lowerBound else { throw AppError.message(".zshrc 的 Dolos 管理区块顺序不正确。") }
            var lower = start.lowerBound
            var upper = end.upperBound
            if lower > result.startIndex && result[result.index(before: lower)] == "\n" { lower = result.index(before: lower) }
            if upper < result.endIndex && result[upper] == "\n" { upper = result.index(after: upper) }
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
            for file in ["dolos-run", "spoofwrap", "libspoof.dylib"] {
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
        let body = "# Generated by Dolos; values are read at each launch.\n" + records.map { record -> String in
            var preamble = ""
            if record.name == "codex" {
                // 清理残留的旧 codex 常驻进程，确保新进程通过 dolos-run 启动拿到 hook
                preamble = "  # 清理旧常驻进程（不受 hook 注入影响，需退出重开）\n  pkill -x \(record.name) 2>/dev/null || true\n"
            } else if record.name == "claude" {
                // 删除旧 shell 快照，强制 Claude Code 重新生成快照以捕获最新 shell 状态
                preamble = "  # 删除旧 shell 快照，强制下次生成新快照（捕获最新 shell 状态）\n  rm -f ~/.claude/shell-snapshots/*.sh 2>/dev/null\n"
            }
            return "unalias -- \(record.name) 2>/dev/null\nfunction \(record.name)() {\n\(preamble)  DOLOS_CONFIG=\(Self.quote(record.config)) \(Self.quote(runner.path)) -- \(Self.quote(record.program)) \"$@\"\n}\n"
        }.joined(separator: "\n")
        var backup: URL?
        if oldRC != nextRC && hadRC {
            let url = actualRC.deletingLastPathComponent().appendingPathComponent(actualRC.lastPathComponent + ".dolos-backup-" + UUID().uuidString)
            try write(Data(oldRC.utf8), to: url, mode: 0o600)
            backup = url
        }
        if executable != nil {
            for file in ["dolos-run", "spoofwrap", "libspoof.dylib"] {
                let source = engine.directory.appendingPathComponent(file)
                let destination = root.appendingPathComponent(file)
                if source.standardizedFileURL != destination.standardizedFileURL {
                    try write(Data(contentsOf: source), to: destination, mode: 0o755)
                }
            }
        }
        do {
            try write(Data(body.utf8), to: script, mode: 0o600)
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
    static func plan(config: AppConfiguration, engine: EnginePaths, program: String, arguments: [String]) throws -> LaunchPlan {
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
        if !config.enabled || !config.fields.contains(where: \.enabled) {
            let clean = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("SPOOF_") && !$0.key.hasPrefix("DYLD_") }
            return LaunchPlan(executable: resolved, arguments: arguments, environment: clean, directory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath), input: nil, targetExecutable: resolved)
        }
        var effective = config
        effective.target.mode = .launch
        effective.target.program = resolved.path
        effective.target.arguments = ""
        effective.target.directory = FileManager.default.currentDirectoryPath
        var result = try LaunchPlan.build(config: effective, engine: engine)
        // Keep empty arguments, newlines and shell metacharacters without reparsing.
        result.arguments = ["--", resolved.path] + arguments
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
