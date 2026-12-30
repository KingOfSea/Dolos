import AppKit
import Foundation

@main
struct StudioTests {
    static func index(_ fields: [IdentityField], id: String) throws -> Int {
        guard let index = fields.firstIndex(where: { $0.id == id }) else { throw AppError.message("missing field: \(id)") }
        return index
    }
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ label: String) throws {
        guard condition() else { throw AppError.message("FAIL: \(label)") }
        checks += 1
    }
    static func rejects(_ label: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { checks += 1; return }
        throw AppError.message("FAIL: expected rejection — \(label)")
    }
    static func main() throws {
        let engine = EnginePaths(directory: URL(fileURLWithPath: CommandLine.arguments[1]))
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("dolos-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        var config = try AppConfiguration.initial(probe: engine.probe.path, python: engine.defaultPython)
        for _ in 0..<250 {
            for index in config.fields.indices {
                try config.fields[index].generate()
                try check(config.fields[index].valueError == nil, "generated field must satisfy rules")
            }
        }
        let original = config
        try config.generate(ids: ["serial"])
        try check(config.fields[1].value != original.fields[1].value, "selected field changes")
        try check(config.fields.enumerated().allSatisfy { $0.offset == 1 || $0.element == original.fields[$0.offset] }, "unselected fields stay unchanged")
        config.fields[1].rule = GenerationRule(length: 16, prefix: "TEST", suffix: "END")
        try config.fields[1].generate()
        try check(config.fields[1].value.matches("^TEST[A-Z0-9]{9}END$"), "prefix/suffix and total length")
        var invalid = config
        invalid.fields[1].rule.length = 6
        let before = invalid
        try rejects("atomic generation rejects conflicting constraints") { try invalid.generate(ids: ["uuid", "serial"]) }
        try check(invalid == before, "failed generation must not partially change values")
        invalid = config
        let macIndex = try index(config.fields, id: "mac")
        invalid.fields[macIndex].rule.prefix = "01"
        try check(invalid.fields[macIndex].ruleError != nil, "multicast MAC rejected")
        invalid.fields[macIndex].rule.prefix = "00"
        try check(invalid.fields[macIndex].ruleError != nil, "global MAC prefix rejected")
        invalid.fields[macIndex].rule.prefix = "06:AA:BB:CC:DD"
        try invalid.fields[macIndex].generate()
        try check(invalid.fields[macIndex].valueError == nil, "five-byte prefix supported")
        invalid.fields[1].value = "wrong"
        try check(!invalid.fieldErrors.isEmpty, "manual invalid value rejected")
        let store = ConfigurationStore(url: temporary.appendingPathComponent("config.json"))
        try store.save(config)
        let loaded = try store.load()
        try check(loaded == config, "persisted values and rules survive restart")
        let permissions = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
        try check(permissions == 0o600, "private config permissions")
        let corrupt = Data("{broken".utf8)
        try corrupt.write(to: store.url)
        try rejects("malformed config rejected") { _ = try store.load() }
        let unchanged = try Data(contentsOf: store.url)
        try check(unchanged == corrupt, "malformed original is preserved")
        try store.save(config)
        var unsupported = config
        unsupported.version = 99
        try rejects("unsupported config version") { try store.save(unsupported) }

        let app = temporary.appendingPathComponent("Name With Spaces.app")
        let contents = app.appendingPathComponent("Contents")
        let executable = contents.appendingPathComponent("MacOS/DifferentExecutable")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
        let plist: [String: Any] = ["CFBundleExecutable": "DifferentExecutable", "CFBundleIdentifier": "test.dolos.fixture", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let resolved = try LaunchPlan.resolveProgram(app.path)
        try check(resolved.path == executable.path, "app uses CFBundleExecutable, not filename guesses")
        try rejects("missing executable") { _ = try LaunchPlan.resolveProgram("/no/such/program") }
        try rejects("directory is not executable file") { _ = try LaunchPlan.resolveProgram(temporary.path) }
        let argument = "literal space 'quote' $(touch SHOULD_NOT_EXIST)"
        config.target.arguments = "--flag\n" + argument
        let argumentsPlan = try LaunchPlan.build(config: config, engine: engine)
        try check(argumentsPlan.arguments.suffix(2) == ["--flag", argument], "arguments preserve spaces and shell metacharacters")
        setenv("SPOOF_HOSTNAME", "inherited-not-requested", 1)
        setenv("DYLD_FAKE_TEST", "inherited-not-requested", 1)
        let clean = try LaunchPlan.build(config: config, engine: engine)
        try check(clean.environment["SPOOF_HOSTNAME"] == nil && clean.environment["DYLD_FAKE_TEST"] == nil, "ambient injection configuration is isolated")
        unsetenv("SPOOF_HOSTNAME")
        unsetenv("DYLD_FAKE_TEST")
        config.target.arguments = ""
        config.target.directory = "/no/such/directory"
        try rejects("nonexistent working directory") { _ = try LaunchPlan.build(config: config, engine: engine) }
        config.target.directory = ""
        config.target.mode = .attach
        config.target.pid = "-1"
        try rejects("negative PID") { _ = try LaunchPlan.build(config: config, engine: engine) }
        config.target.pid = String(getpid())
        try rejects("self attach") { _ = try LaunchPlan.build(config: config, engine: engine) }
        config.target.mode = .launch
        for index in config.fields.indices { config.fields[index].enabled = true }
        let plan = try LaunchPlan.build(config: config, engine: engine, callLogDirectory: store.callLogDirectory)
        try check(plan.environment["SPOOF_CALL_LOG_DIR"] == store.callLogDirectory.path, "launch plan forwards the isolated call log directory")
        try check(plan.environment["SPOOF_CALLER"] == engine.probe.path, "launch plan preserves the final caller instead of an interpreter")
        try check(LaunchPlan.executablePath(pid: getpid())?.isEmpty == false, "PID resolves to an executable path for attach logs")
        let session = try EngineSession(plan: plan, mode: .launch, logDirectory: temporary)
        var exitCode: Int32?
        try session.start(input: nil) { code in exitCode = code }
        let deadline = Date().addingTimeInterval(15)
        while exitCode == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.03)) }
        if exitCode == nil { session.stop(); throw AppError.message("probe timed out") }
        try check(exitCode == 0, "bundled engine launches")
        let failures = StudioController.verify(output: session.readLog(), config: config)
        if !failures.isEmpty { print(session.readLog()) }
        try check(failures.isEmpty, "all eight GUI fields must reach all probe API paths: \(failures)")
        let launchedCalls = CallLogStore.load(directory: store.callLogDirectory, date: Date())
        try check(launchedCalls.contains { $0.pid == session.process.processIdentifier && $0.process == "probe" &&
                      $0.method == "IORegistryEntryCreateCFProperty" && $0.fingerprint == "IOPlatformUUID" },
                  "real launch records target PID, process, API and fingerprint")
        let configuredUUID = config.fields.first { $0.id == "uuid" }!.value
        try check(launchedCalls.contains { $0.caller == engine.probe.path && $0.value == configuredUUID },
                  "call records contain final caller and replaced return value")
        try check(launchedCalls.contains { $0.method == "gethostuuid" && $0.fingerprint == "IOPlatformUUID" },
                  "direct libc fingerprint calls are recorded")
        for query in ["probe", String(session.process.processIdentifier), "IOPlatformUUID", "硬件 UUID", configuredUUID] {
            try check(!CallLogStore.search(launchedCalls, query: query).isEmpty, "call log search matches " + query)
        }
        try check(CallLogStore.search(launchedCalls, query: "definitely-no-match").isEmpty, "call log search has an empty result state")
        try check(!session.readLog().contains("[spoof-call]") && !session.readLog().contains("[dolos]"),
                  "call events stay out of the session console while remaining in JSONL")
        try check(!session.readLog().contains("[spoof] 已注入"), "call logging does not implicitly enable sensitive verbose output")
        var macOnly = config
        for index in macOnly.fields.indices { macOnly.fields[index].enabled = macOnly.fields[index].id == "mac" }
        let seedField = macOnly.fields.first { $0.id == "mac" }!
        let configuredMAC = MACAddressPolicy.derive(seed: seedField.value, name: "en1", prefixLength: seedField.rule.prefix.split(separator: ":").count)!
        let sources = ["iokitmac_create", "iokitmac_search", "iokitmac_props"]
        let evidence = sources.map { "\($0):en1:IOMACAddress=\(configuredMAC)" }.joined(separator: "\n")
        try check(StudioController.verify(output: evidence, config: macOnly).isEmpty, "GUI verifies all three IOKit MAC paths")
        let placeholders = sources.map { "\($0):en1:IOMACAddress=02:00:00:00:00:00" }.joined(separator: "\n")
        try check(!StudioController.verify(output: placeholders, config: macOnly).isEmpty, "placeholder-only output is not proof of replacement")
        try check(!StudioController.verify(output: "getifaddrs:en1=\(configuredMAC)", config: macOnly).isEmpty, "network results cannot satisfy IOKit verification")
        try check(!StudioController.verify(output: "", config: macOnly).isEmpty, "missing IOKit properties cannot pass")
        let missing = sources.dropLast().map { "\($0):en1:IOMACAddress=\(configuredMAC)" }.joined(separator: "\n")
        try check(!StudioController.verify(output: missing, config: macOnly).isEmpty, "missing dictionary API cannot pass")
        try check(StudioController.verify(output: evidence + "\niokitmac_search:en1:local-mac-address=02:00:00:00:00:00", config: macOnly).isEmpty, "preserved placeholder may coexist with verified hardware replacement")
        let names = ["en0", "en1", "en2", "en3", "en4", "en5"]
        let assignments = try MACAddressPolicy.assignments(config: macOnly, names: names)
        try check(Set(assignments.map(\.value)).count == names.count, "interfaces have different derived addresses")
        try check(MACAddressPolicy.derive(seed: "02:11:22:33:44:55", name: "en7") == "02:5F:36:9D:BE:A4", "Swift and C share the independent derivation vector")
        var colliding = macOnly
        let en0Value = try MACAddressPolicy.assignments(config: colliding, names: ["en0"])[0].value
        let explicitIndex = colliding.fields.firstIndex { $0.id == "interface" }!
        colliding.fields[explicitIndex].enabled = true
        colliding.fields[explicitIndex].interface = "en1"
        colliding.fields[explicitIndex].value = en0Value
        try rejects("explicit address cannot collide with another derived interface") {
            _ = try MACAddressPolicy.assignments(config: colliding, names: ["en0", "en1"])
        }
        try check(config.target.ifconfigMAC == nil, "old configurations keep ifconfig opt-in disabled")
        var optedIn = config
        optedIn.target.ifconfigMAC = true
        try store.save(optedIn)
        let loadedOptIn = try store.load()
        try check(loadedOptIn?.target.ifconfigMAC == true, "ifconfig choice persists")
        var localized = config
        localized.region.enabled = true
        localized.region.presetID = "US"
        localized.region.timezoneEnabled = true
        localized.region.localeEnabled = true
        localized.region.languagesEnabled = true
        if CommandLine.arguments.count > 2 {
            let fixture = ConfigurationStore(url: URL(fileURLWithPath: CommandLine.arguments[2]))
            try fixture.save(localized)
        }
        let localizedEnvironment = localized.environment
        try check(localizedEnvironment["TZ"] == "America/New_York", "region timezone reaches POSIX child environment")
        try check(localizedEnvironment["LANG"] == "en_US.UTF-8" && localizedEnvironment["LC_ALL"] == "en_US.UTF-8", "region locale reaches POSIX child environment")
        try check(localizedEnvironment["SPOOF_TIMEZONE"] == "America/New_York" && localizedEnvironment["SPOOF_LOCALE"] == "en_US", "Foundation timezone and locale configuration reaches engine")
        try check(localizedEnvironment["SPOOF_LANGUAGES"] == "en-US,zh-Hans-US", "ordered preferred languages reach engine")
        localized.region.timezoneID = "Europe/London"
        localized.region.localeID = "en_GB"
        localized.region.languages = ["en-GB"]
        try check(localized.environment["TZ"] == "Europe/London" && localized.environment["SPOOF_LOCALE"] == "en_GB", "manual timezone and language override preset")
        localized.region.timezoneID = "Not/AZone"
        try rejects("invalid timezone rejected") { _ = try LaunchPlan.build(config: localized, engine: engine) }
        localized.region.timezoneEnabled = false
        localized.region.localeEnabled = false
        localized.region.languagesEnabled = false
        try check(localized.environment["TZ"] == nil && localized.environment["LANG"] == nil && localized.environment["SPOOF_LOCALE"] == nil, "disabled localization preserves system values")
        let legacyRegion = try JSONDecoder().decode(RegionConfig.self, from: Data(#"{"enabled":true,"presetID":"SG"}"#.utf8))
        try check(!legacyRegion.timezoneEnabled && !legacyRegion.localeEnabled && !legacyRegion.languagesEnabled, "old configurations preserve localization opt-in defaults")
        var multiple = config
        multiple.programs = [
            LaunchProgram(name: "第一个", program: engine.probe.path, arguments: "--first\nspace containing argument", directory: ""),
            LaunchProgram(name: "第二个", program: "/usr/bin/true", arguments: "", directory: "", autoStart: false)
        ]
        try store.save(multiple)
        let restoredPrograms = try store.load()?.programs
        try check(restoredPrograms == multiple.programs, "multiple programs persist independently")
        let first = multiple.target(for: multiple.programs[0])
        let second = multiple.target(for: multiple.programs[1])
        try check(first.target.program == engine.probe.path && first.target.argumentList == ["--first", "space containing argument"], "per-program arguments preserved")
        try check(second.target.program == "/usr/bin/true" && second.target.arguments.isEmpty && second.target.mode == .launch, "second launch target is independent")
        let firstPlan = try LaunchPlan.build(config: first, engine: engine)
        let secondPlan = try LaunchPlan.build(config: second, engine: engine)
        try check(firstPlan.targetExecutable?.path == engine.probe.path && secondPlan.targetExecutable?.path == "/usr/bin/true", "each list item builds its own injected launch plan")
        try check(firstPlan.environment["SPOOF_LIB"] == engine.library.path && secondPlan.environment["SPOOF_LIB"] == engine.library.path, "every program uses the same configured injection library")
        let legacyData = Data(#"{"version":1,"fields":[],"target":{"mode":"launch","program":"/usr/bin/true","arguments":"--legacy","directory":"","pid":"","processName":"","python":"","verbose":false}}"#.utf8)
        let legacy = try JSONDecoder().decode(AppConfiguration.self, from: legacyData)
        try check(legacy.programs.count == 1 && legacy.programs[0].program == "/usr/bin/true" && legacy.programs[0].arguments == "--legacy", "single-program configuration migrates to list")
        let logPermissions = try FileManager.default.attributesOfItem(atPath: session.logURL.path)[.posixPermissions] as? Int
        try check(logPermissions == 0o600, "private log permissions")
        let samples = temporary.appendingPathComponent("DateSamples")
        try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
        let today = Date(), yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for (date, process) in [(today, "today-probe"), (yesterday, "yesterday-probe")] {
            let record: [String: Any] = ["timestamp": iso.string(from: date), "pid": 123, "process": process,
                                         "method": "gethostname", "fingerprint": "kern.hostname"]
            var line = try JSONSerialization.data(withJSONObject: record)
            line.append(0x0A)
            try line.write(to: CallLogStore.fileURL(directory: samples, date: date))
        }
        let todayEntries = CallLogStore.load(directory: samples, date: today)
        let yesterdayEntries = CallLogStore.load(directory: samples, date: yesterday)
        try check(todayEntries.count == 1 && todayEntries[0].process == "today-probe", "date picker reads only today's JSONL")
        try check(yesterdayEntries.count == 1 && yesterdayEntries[0].process == "yesterday-probe", "date picker reads only yesterday's JSONL")
        try check(todayEntries[0].caller == "today-probe" && todayEntries[0].value.isEmpty,
                  "older logs without caller/value remain readable")
        print("PASS: \(checks) checks — generation, validation, atomic persistence, .app resolution, argument handling, and real bundled engine integration")
    }
}
