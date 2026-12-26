import Foundation

struct RegionCheck: Identifiable {
    enum Status: String {
        case verified = "已验证"
        case unchecked = "未验证"
        case unsupported = "不支持"
        case mismatch = "不一致"
    }
    let id: String
    let status: Status
    let detail: String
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
        func compare(_ name: String, _ target: String?, _ value: String?) {
            guard let target else {
                rows.append(RegionCheck(id: name, status: .unchecked, detail: "未开启"))
                return
            }
            guard reading != nil else {
                rows.append(RegionCheck(id: name, status: .unchecked, detail: "预期 " + target))
                return
            }
            if value == target {
                rows.append(RegionCheck(id: name, status: .verified, detail: target))
            } else {
                let actual = value.flatMap { $0.isEmpty ? nil : $0 } ?? "无返回值"
                rows.append(RegionCheck(id: name, status: .mismatch, detail: "预期 \(target)，实际 \(actual)"))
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
        compare("地区格式 · CoreFoundation", expected["SPOOF_LOCALE"], reading?.locale)
        compare("AppleLocale · 偏好", expected["SPOOF_LOCALE"], reading?.preference)
        compare("首选语言及顺序", expected["SPOOF_LANGUAGES"], reading?.languages?.joined(separator: ","))
        compare("LANG", expected["LANG"], reading?.lang)
        compare("LC_ALL", expected["LC_ALL"], reading?.lcAll)
        if let locale = expected["LC_ALL"], reading?.lcAll == locale, reading?.posixLocale == "" {
            rows.append(RegionCheck(id: "setlocale", status: .unsupported, detail: "本机无法加载 " + locale))
        } else {
            compare("setlocale", expected["LC_ALL"], reading?.posixLocale)
        }
        rows.append(RegionCheck(id: "时区文件、链接与 inode", status: .unchecked, detail: "由 make test-region 单独检查"))
        rows.append(RegionCheck(id: "清空环境后启动的进程", status: .unchecked, detail: "不在本次探针范围内"))
        rows.append(RegionCheck(id: "系统城市记录和原始偏好文件", status: .unsupported, detail: "保留系统值"))
        return rows
    }
}
