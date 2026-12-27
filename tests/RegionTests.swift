import Foundation

@main
struct RegionTests {
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    static let engine = EnginePaths(directory: root)
    static let probe = root.appendingPathComponent("region_probe").path

    static func require(_ ok: Bool, _ message: String) throws {
        if !ok { throw AppError.message(message) }
    }

    static func cli(_ arguments: [String]) throws -> RegionReading {
        try RegionReading.run(plan: LaunchPlan(executable: engine.wrapper,
            arguments: arguments + ["--", probe, "--check-proxy"], environment: LaunchPlan.cleanEnvironment,
            directory: root, input: nil, targetExecutable: nil))
    }

    static func checkLocale(_ reading: RegionReading, _ expected: String) throws {
        try require(reading.lang == expected && reading.lcAll == expected && reading.posixLocale == expected,
                    "POSIX 预期 \(expected)，得到 \(reading.lang) / \(reading.lcAll) / \(reading.posixLocale)")
    }

    static func checkLaunches() throws {
        var config = try AppConfiguration.initial(probe: probe, python: "")
        for i in config.fields.indices { config.fields[i].enabled = false }
        config.region.enabled = true
        config.region.presetID = "JP"
        config.region.timezoneEnabled = true
        config.region.localeEnabled = true
        config.region.languagesEnabled = true
        let arguments = ["--timezone", "Asia/Tokyo", "--locale", "ja_JP", "--languages", "ja-JP,en-JP"]
        let direct = try cli(arguments)
        let gui = try RegionReading.run(region: config.region, engine: engine)
        let terminal = try RegionReading.run(plan: TerminalLaunch.plan(config: config, engine: engine,
                                                                      program: probe, arguments: []))
        for reading in [direct, gui, terminal] {
            try checkLocale(reading, "ja_JP.UTF-8")
            try require(reading.timezone == "Asia/Tokyo" && reading.tz == "Asia/Tokyo" && reading.offset == 32400,
                        "东京时区与偏移不一致")
            try require(reading.preference == "ja_JP" && reading.languages == ["ja-JP", "en-JP"], "地区偏好或语言顺序不一致")
        }
        let results = RegionReading.checks(region: config.region, reading: gui)
        let cf = results.first { $0.id == "地区格式 · CoreFoundation" }
        try require(cf?.status == (gui.locale == "ja_JP" ? .verified : .mismatch), "CF 地区读取与诊断状态不一致")
        if let cf, cf.status == .mismatch { print("诊断发现 CFLocaleCopyCurrent 不一致：\(cf.detail)") }
        try require(results.count == 9 && results.allSatisfy { $0.status == .verified || $0.status == .mismatch },
                    "统计中不应包含系统范围说明或未启用项")
        try require(!RegionReading.checks(region: config.region, reading: nil).contains { $0.status == .verified },
                    "未运行探针却标记已验证")
        config.region.languages = ["en-JP", "ja-JP"]
        try require(RegionReading.checks(region: config.region, reading: gui).contains {
            $0.id == "首选语言及顺序" && $0.status == .mismatch
        }, "反序语言列表未报告不一致")
        config.region.languages = ["zh-Hant-TW", "ja-JP"]
        try checkLocale(RegionReading.run(region: config.region, engine: engine), "ja_JP.UTF-8")
        config.region.localeEnabled = false
        try checkLocale(RegionReading.run(region: config.region, engine: engine), "zh_TW.UTF-8")
        try checkLocale(cli(["--languages", "zh-Hant-TW,ja-JP"]), "zh_TW.UTF-8")
        try checkLocale(cli(["--locale", "fr-FR", "--languages", "ja-JP"]), "fr_FR.UTF-8")
        try checkLocale(cli(["--locale", "ja_JP"]), "ja_JP.UTF-8")
        config.region.languagesEnabled = false
        try checkLocale(RegionReading.run(region: config.region, engine: engine), "C")
        try checkLocale(cli(["--timezone", "UTC"]), "C")
        try checkLocale(cli([]), "C")
        config.region.timezoneID = "UTC"
        let utc = try RegionReading.run(region: config.region, engine: engine)
        try require(!RegionReading.checks(region: config.region, reading: utc).contains { $0.status == .mismatch },
                    "UTC 规范名称或偏移判断错误")
        config.region.localeEnabled = true
        config.region.localeID = "zz_ZZ"
        let unsupported = try RegionReading.run(region: config.region, engine: engine)
        try require(RegionReading.checks(region: config.region, reading: unsupported).contains {
            $0.id == "setlocale" && $0.status == .unsupported
        }, "系统无法加载的 POSIX 地区应报告不支持")
        let us = try cli(["--timezone", "America/New_York", "--locale", "en_US", "--languages", "en-US,zh-Hans-US"])
        try checkLocale(us, "en_US.UTF-8")
        try require(us.locale == "en_US" && us.preference == "en_US" && us.languages == ["en-US", "zh-Hans-US"], "美国地区及语言顺序错误")
        let date = Date(timeIntervalSince1970: TimeInterval(us.timestamp))
        try require(us.timezone == "America/New_York" && us.offset == TimeZone(identifier: "America/New_York")?.secondsFromGMT(for: date),
                    "纽约时区或夏令时偏移错误")
        print("PASS  GUI、终端、命令行的地区设置，语言优先级、顺序、独立开关与时区偏移")
    }

    // A nonzero exit, failed assertion, empty output or truncated report must all fail.
    static func validReport(_ output: String, _ status: Int32) -> Bool {
        let lines = output.split(separator: "\n")
        let passed = lines.filter { $0.hasPrefix("PASS=") }
        return status == 0 && !lines.contains { $0.hasPrefix("FAIL=") } &&
            passed.count >= 33 && lines.last == "COMPLETE=\(passed.count)" &&
            passed.contains("PASS=localtime_matches_target_device_and_inode")
    }

    static func checkFiles() throws {
        let fileProbe = root.appendingPathComponent("gui/build/region_file_probe").path
        for zone in ["Asia/Tokyo", "UTC"] {
            let process = Process(), pipe = Pipe()
            process.executableURL = engine.wrapper
            process.environment = LaunchPlan.cleanEnvironment
            process.arguments = ["--timezone", zone, "--locale", "ja_JP", "--languages", "ja-JP", "--", fileProbe]
            process.standardOutput = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            let status = process.terminationStatus
            try require(validReport(output, status), "\(zone) 文件探针失败，退出码 \(status)\n\(output)")
            try require(!validReport(output, 1) && !validReport("", 0) &&
                        !validReport("FAIL=example\n" + output, 0) &&
                        !validReport(String(output.dropLast(5)), 0), "文件探针错误报告被误判为通过")
            print("PASS  \(zone) 软链接、设备号与 inode、TZif、tzset、偏好读取及失败判定")
        }
        let valid = try PropertyListSerialization.data(fromPropertyList: [
            "timestamp": 0, "offset": 0, "lang": "C", "lcAll": "C", "posixLocale": "C", "tz": "UTC"
        ], format: .xml, options: 0)
        _ = try RegionReading.decode(valid, status: 0)
        try require((try? RegionReading.decode(valid, status: 1)) == nil, "进程非零退出却采纳了结果")
        for status: Int32 in [0, 1, 9] {
            try require((try? RegionReading.decode(Data(), status: status)) == nil, "空区域报告被误判为通过")
        }
    }

    static func checkDiagnostics() throws {
        var region = RegionConfig()
        region.enabled = true
        region.presetID = "SG"
        region.timezoneEnabled = true
        region.localeEnabled = true
        region.languagesEnabled = true
        func fixture(cf: String? = "en_US", lc: String = "zh_SG.UTF-8") -> RegionReading {
            RegionReading(locale: cf, preference: "zh_SG", languages: ["zh-Hans-SG", "en-SG"],
                          timezone: "Asia/Singapore", tz: "Asia/Singapore", lang: "zh_SG.UTF-8",
                          lcAll: lc, posixLocale: "", timestamp: 1700000000, offset: 28800)
        }
        let sg = RegionReading.checks(region: region, reading: fixture())
        try require(sg.count == 9 && sg.filter { $0.status == .verified }.count == 7, "新加坡诊断计数错误")
        try require(sg.contains { $0.status == .mismatch && $0.detail.contains("en_US") &&
                    $0.explanation?.contains("zh_SG") == true }, "缺少 CF 与偏好值的对照")
        try require(sg.contains { $0.id == "setlocale" && $0.status == .unsupported }, "未报告 POSIX 加载失败")
        let missing = RegionReading.checks(region: region, reading: fixture(cf: nil, lc: "C"))
        try require(missing.filter { $0.status == .unchecked }.count == 2 &&
                    !missing.contains { $0.status == .unsupported }, "缺失值或 LC_ALL 不符被误判")
        try require(RegionReading.checks(region: region, reading: nil).allSatisfy { $0.status == .unchecked },
                    "未运行诊断时不能报告结果")
        region.languagesEnabled = false
        region.localeEnabled = false
        let zone = RegionReading.checks(region: region, reading: fixture())
        try require(zone.count == 3 && zone.allSatisfy { $0.status == .verified }, "未启用项进入统计")

        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("zone")
        let link = dir.appendingPathComponent("localtime")
        try Data("TZif".utf8).write(to: file)
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        try require(RegionReference.inspectZoneFile(file).contains("普通文件"), "普通文件识别错误")
        try require(RegionReference.inspectZoneFile(link).contains("inode 一致"), "链接核对失败")
        try Data("junk".utf8).write(to: file)
        try require(RegionReference.inspectZoneFile(link).contains("未识别"), "错误的文件头被接受")
        try fm.removeItem(at: file)
        try require(RegionReference.inspectZoneFile(link).contains("读取失败"), "失效链接被接受")
        let absent = RegionReference.read(engine: EnginePaths(directory: dir))
        try require(absent.baseline == nil && absent.baselineError != nil, "空环境探针失败未标注")
        let native = RegionReference.read(engine: engine)
        try require(native.baseline?.lang == "" && native.baseline?.lcAll == "" &&
                    native.baseline?.tz == "", "对照探针应使用空环境")
        print("PASS  区域诊断计数、异常读数、关闭选项、文件与链接、空环境对照")
        print("本机对照  \(native.baseline?.locale ?? "未返回")  \(native.zoneFile)")
    }

    static func main() {
        do {
            try checkDiagnostics()
            if CommandLine.arguments.contains("--diagnostics-only") { return }
            try checkLaunches()
            try checkFiles()
        } catch {
            FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
