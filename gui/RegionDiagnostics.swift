import Foundation

struct RegionCheck: Identifiable {
    enum Status: String {
        case verified = "已验证"
        case unchecked = "未验证"
        case unsupported = "加载失败"
        case mismatch = "不一致"
    }
    let id: String
    let status: Status
    let detail: String
    var explanation: String? = nil
}

struct RegionReading: Decodable {
    let locale: String?
    let preference: String?
    let languages: [String]?
    let timezone: String?
    let tz, lang, lcAll, posixLocale: String
    let timestamp, offset: Int

    static func decode(_ output: Data, status: Int32) throws -> Self {
        guard status == 0 else { throw AppError.message("区域探针退出码为 \(status)，本次结果无效。") }
        do { return try PropertyListDecoder().decode(Self.self, from: output) }
        catch { throw AppError.message("区域探针未返回完整结果。") }
    }

    static func run(region: RegionConfig, engine: EnginePaths) throws -> Self {
        // Use the launch path, independent of saved device fields and the selected target.
        var config = AppConfiguration(fields: [])
        config.region = region
        config.target.program = engine.directory.appendingPathComponent("region_probe").path
        return try run(plan: LaunchPlan.build(config: config, engine: engine))
    }

    static func run(plan: LaunchPlan) throws -> Self {
        let process = Process()
        process.executableURL = plan.executable
        process.arguments = plan.arguments
        process.environment = plan.environment
        process.currentDirectoryURL = plan.directory
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timeout)
        defer { timeout.cancel() }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return try decode(output, status: process.terminationStatus)
    }

    static func checks(region: RegionConfig, reading: Self?) -> [RegionCheck] {
        var config = AppConfiguration(fields: [])
        config.region = region
        let expected = config.environment
        var rows = [RegionCheck]()
        func compare(_ name: String, _ target: String?, _ value: String?, explanation: String? = nil) {
            guard let target else { return }
            guard reading != nil else {
                rows.append(RegionCheck(id: name, status: .unchecked, detail: "预期 " + target))
                return
            }
            guard let value, !value.isEmpty else {
                rows.append(RegionCheck(id: name, status: .unchecked, detail: "探针未返回值，预期 " + target))
                return
            }
            if value == target {
                rows.append(RegionCheck(id: name, status: .verified, detail: target))
            } else {
                rows.append(RegionCheck(id: name, status: .mismatch, detail: "预期 \(target)，实际 \(value)",
                                        explanation: explanation))
            }
        }
        // CoreFoundation canonicalizes UTC to GMT on macOS.
        let cfZone = expected["TZ"] == "UTC" && reading?.timezone == "GMT" ? "UTC" : reading?.timezone
        compare("时区 · CoreFoundation", expected["TZ"], cfZone)
        compare("TZ", expected["TZ"], reading?.tz)
        if let id = expected["TZ"], let zone = TimeZone(identifier: id) {
            let date = reading.map { Date(timeIntervalSince1970: TimeInterval($0.timestamp)) } ?? Date()
            compare("UTC 偏移（秒）", String(zone.secondsFromGMT(for: date)), reading.map { String($0.offset) })
        }
        let preference = reading?.preference.flatMap { $0.isEmpty ? nil : $0 } ?? "未返回"
        compare("地区格式 · CoreFoundation", expected["SPOOF_LOCALE"], reading?.locale,
                explanation: "AppleLocale 偏好值为 \(preference)。这里检查的是框架当前使用的地区，偏好值和 LANG 均不能代替这项读数。")
        compare("AppleLocale · 偏好", expected["SPOOF_LOCALE"], reading?.preference)
        compare("首选语言及顺序", expected["SPOOF_LANGUAGES"], reading?.languages?.joined(separator: ","))
        compare("LANG", expected["LANG"], reading?.lang)
        compare("LC_ALL", expected["LC_ALL"], reading?.lcAll)
        if let locale = expected["LC_ALL"], let reading, reading.posixLocale.isEmpty {
            let applied = reading.lcAll == locale
            rows.append(RegionCheck(id: "setlocale", status: applied ? .unsupported : .unchecked,
                detail: applied ? "系统无法加载 \(locale)" : "LC_ALL 与预期不符，无法判断 \(locale) 是否可用",
                explanation: applied ? "环境变量已传入，但系统未能启用该 POSIX 地区。此结果与 CoreFoundation 分开判断。" : nil))
        } else {
            compare("setlocale", expected["LC_ALL"], reading?.posixLocale)
        }
        return rows
    }
}

// Native, read-only observations. None of these values count as a test of the draft.
struct RegionReference {
    let baseline: RegionReading?
    let baselineError: String?
    let zoneFile: String

    static func read(engine: EnginePaths) -> Self {
        let plan = LaunchPlan(executable: engine.directory.appendingPathComponent("region_probe"),
                              arguments: [], environment: [:], directory: engine.directory,
                              input: nil, targetExecutable: nil)
        let file = inspectZoneFile(URL(fileURLWithPath: "/etc/localtime"))
        do {
            return Self(baseline: try RegionReading.run(plan: plan), baselineError: nil, zoneFile: file)
        } catch {
            return Self(baseline: nil, baselineError: error.localizedDescription, zoneFile: file)
        }
    }

    static func inspectZoneFile(_ url: URL) -> String {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let link = attributes[.type] as? FileAttributeType == .typeSymbolicLink
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard try file.read(upToCount: 4) == Data("TZif".utf8) else { return "未识别到 TZif 时区文件头" }
            guard link else { return "TZif 文件可读，当前为普通文件" }
            var opened = stat(), destination = stat()
            guard fstat(file.fileDescriptor, &opened) == 0,
                  stat(url.resolvingSymlinksInPath().path, &destination) == 0 else {
                return "TZif 文件可读，无法核对链接目标"
            }
            return opened.st_dev == destination.st_dev && opened.st_ino == destination.st_ino
                ? "TZif 文件可读，链接与目标的设备号和 inode 一致"
                : "链接与目标的设备号或 inode 不一致"
        } catch {
            return "读取失败，\(error.localizedDescription)"
        }
    }
}
