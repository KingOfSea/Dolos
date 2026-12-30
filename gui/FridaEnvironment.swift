import Foundation

enum FridaPreparationStage: Int, CaseIterable, Equatable {
    case python
    case environment
    case download
    case install
    case verify

    var title: String {
        switch self {
        case .python: return "检测 Python"
        case .environment: return "创建环境"
        case .download: return "下载 Frida"
        case .install: return "安装 Frida"
        case .verify: return "验证安装"
        }
    }
}

struct FridaPreparationProgress: Equatable {
    var stage: FridaPreparationStage
    var downloaded: Int64 = 0
    var total: Int64 = 0

    init(stage: FridaPreparationStage, downloaded: Int64 = 0, total: Int64 = 0) {
        self.stage = stage
        self.downloaded = downloaded
        self.total = total
    }
}

/// Dolos owns this environment independently from the source tree and app bundle.
struct FridaEnvironment {
    let root: URL
    let python: URL
    private let installer: URL
    private let basePythonCandidates: [String]

    init(configURL: URL, engine: EnginePaths) {
        root = configURL.deletingLastPathComponent().appendingPathComponent("Frida", isDirectory: true)
        python = root.appendingPathComponent("venv/bin/python3")
        installer = engine.directory.appendingPathComponent("frida_install.py")
        let hint = (try? String(contentsOf: engine.directory.appendingPathComponent("python-path.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        basePythonCandidates = ([hint, "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            .compactMap { $0 }.filter { !$0.isEmpty })
    }

    func version(python path: String) throws -> String {
        let output = try Self.run(URL(fileURLWithPath: path), [
            "-c", "import frida; print(frida.__version__)"
        ])
        let version = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty else { throw AppError.message("Frida 已安装，但无法读取版本。") }
        return version
    }

    /// Build in a staging directory so a download failure never damages a working environment.
    func prepare(progress: @escaping (FridaPreparationProgress) -> Void = { _ in }) throws -> String {
        if let installed = try? version(python: python.path) { return installed }
        let fm = FileManager.default
        progress(FridaPreparationProgress(stage: .python))
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let base = basePythonCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            throw AppError.message("未找到 Python 3，无法创建 Frida 环境。请安装 Python 3 后点击重试。")
        }
        guard fm.fileExists(atPath: installer.path) else {
            throw AppError.message("缺少 Frida 安装组件，请重新安装 Dolos。")
        }
        let staging = root.appendingPathComponent(".venv-\(UUID().uuidString)", isDirectory: true)
        let stagingPython = staging.appendingPathComponent("bin/python3")
        let environment = root.appendingPathComponent("venv", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        do {
            progress(FridaPreparationProgress(stage: .environment))
            _ = try Self.run(URL(fileURLWithPath: base), ["-m", "venv", staging.path])
            _ = try Self.run(stagingPython, [installer.path, staging.appendingPathComponent("download").path]) { line in
                let parts = line.split(separator: " ")
                if line == "DOLOS_STEP install" {
                    progress(FridaPreparationProgress(stage: .install))
                } else if line == "DOLOS_STEP download" {
                    progress(FridaPreparationProgress(stage: .download))
                } else if parts.count == 3, parts[0] == "DOLOS_PROGRESS",
                          let downloaded = Int64(parts[1]), let total = Int64(parts[2]) {
                    progress(FridaPreparationProgress(stage: .download, downloaded: downloaded, total: total))
                }
            }
            progress(FridaPreparationProgress(stage: .verify))
            let installed = try version(python: stagingPython.path)
            if fm.fileExists(atPath: environment.path) { try fm.removeItem(at: environment) }
            try fm.moveItem(at: staging, to: environment)
            return installed
        } catch {
            throw AppError.message("自动安装 Frida 失败：\(error.localizedDescription)")
        }
    }

    @discardableResult
    private static func run(_ executable: URL, _ arguments: [String], onLine: ((String) -> Void)? = nil) throws -> String {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw AppError.message("Python 不存在或不可执行：\(executable.path)")
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        var environment = ProcessInfo.processInfo.environment
        environment["PIP_DISABLE_PIP_VERSION_CHECK"] = "1"
        environment["PYTHONUNBUFFERED"] = "1"
        process.environment = environment
        try process.run()
        var data = Data()
        var pending = Data()
        func consume(_ line: String) { onLine?(line) }
        while true {
            let chunk = pipe.fileHandleForReading.readData(ofLength: 4096)
            if chunk.isEmpty { break }
            data.append(chunk)
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 0x0A) {
                consume(String(decoding: pending.prefix(newline), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines))
                pending = Data(pending.dropFirst(newline + 1))
            }
        }
        if !pending.isEmpty { consume(String(decoding: pending, as: UTF8.self)) }
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            let visible = output.components(separatedBy: .newlines).filter { !$0.hasPrefix("DOLOS_") }.joined(separator: "\n")
            let detail = visible.isEmpty ? "进程退出码 \(process.terminationStatus)" : String(visible.suffix(3000))
            throw AppError.message(detail)
        }
        return output
    }
}
