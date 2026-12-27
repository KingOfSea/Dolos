import Foundation

// Exercise the same controller entry points used by the SwiftUI buttons without the installed engine.
@main
struct ControllerTests {
    static var checks = 0

    static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw AppError.message("FAIL: " + message) }
        checks += 1
    }

    static func waitFor(_ message: String, until condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        try check(condition(), message)
    }

    static func testRegionDefaults(_ initial: AppConfiguration) throws {
        var config = initial
        let model = config.fields.firstIndex { $0.id == "model" }!
        try check(config.fields[model].value == "Mac15,7" && !config.fields[model].enabled, "default model stays opt-in")
        var field = config.fields[model]
        field.value = "Mac82,26"
        try check(field.editorValue.isEmpty && field.editorPlaceholder == "Mac15,7", "disabled model shows the default prompt")
        field.editorValue = ""
        try check(field.value == "Mac82,26", "disabled prompt cannot clear the stored model")
        field.enabled = true
        try check(field.editorValue == "Mac82,26", "re-enable displays the saved model")
        field.editorValue = ""
        try check(field.value.isEmpty && field.editorPlaceholder == "Mac15,7", "empty editor shows the default model")
        field.editorValue = "Mac14,3"
        field.enabled = false
        try check(field.editorValue.isEmpty && field.value == "Mac14,3", "disable preserves edited model")
        let other = config.fields.first { $0.kind != .model && !$0.enabled }!
        try check(other.editorValue == other.value && other.editorPlaceholder == "标识值", "other disabled fields keep their values")
        config.fields[model] = field
        let saved = try JSONEncoder().encode(config)
        let reloaded = try JSONDecoder().decode(AppConfiguration.self, from: saved)
        try check(reloaded.fields[model].value == "Mac14,3", "keep a saved model")

        try check(initial.security.wifi6GHz && initial.security.wifi5GHzExt, "new profiles start with both channel options checked")
        var independent = initial
        independent.security.wifiPhyModes = "a"
        independent.security.wifi5GHzExt = false
        independent.security.wifi6GHz = false
        let offData = try JSONEncoder().encode(independent)
        var old = try JSONDecoder().decode(AppConfiguration.self, from: offData)
        try check(old.security == independent.security, "saved unchecked channels and PHY mode survive reload")
        old.setRegionEnabled(true)
        old.selectRegion("SG")
        try check(old.security.wifi6GHz && old.security.wifi5GHzExt && old.security.wifiPhyModes == "a",
                  "Singapore applies both channels without changing PHY modes")
        old.selectRegion("CN")
        try check(!old.security.wifi6GHz && !old.security.wifi5GHzExt, "region choices keep their channel policy")
        old.selectRegion("JP")
        try check(!old.security.wifi6GHz && old.security.wifi5GHzExt, "individual channel presets are retained")
        old.setRegionEnabled(false)
        try check(old.security == independent.security, "disable restores manual channel and PHY settings")

        config.selectRegion("SG")
        try check(config.security == initial.security, "picker does not change Wi-Fi while disabled")
        config.setRegionEnabled(true)
        try check(config.security.wifiLocale == "APAC", "enable applies selected Locale")
        config.security.wifiLocale = "SGP"
        let oldData = try JSONEncoder().encode(config)
        config = try JSONDecoder().decode(AppConfiguration.self, from: oldData)
        try check(config.security.wifiLocale == "SGP", "loading preserves the previous three-letter value")
        config.applyRegionWiFiLocale()
        try check(config.security.wifiLocale == "APAC" && config.activeRegionPreset?.countryOfOrigin == "SGP",
                  "reset only the Wi-Fi Locale while keeping the Singapore origin code")
        let locales = ["US": "FCC", "CA": "FCC", "GB": "ETSI", "DE": "ETSI", "FR": "ETSI",
                       "CN": "APAC", "SG": "APAC", "JP": "APAC", "HK": "APAC", "KR": "APAC", "AU": "APAC", "TW": "APAC"]
        try check(Set(RegionPreset.all.map { $0.id }) == Set(locales.keys), "all presets have a Wi-Fi Locale group")
        let expectedStoreCodes = ["US":"USA", "CA":"CAN", "GB":"GBR", "DE":"DEU", "FR":"FRA",
                                  "CN":"CHN", "SG":"SGP", "JP":"JPN", "HK":"HKG", "KR":"KOR", "AU":"AUS", "TW":"TWN"]
        for preset in RegionPreset.all {
            config.selectRegion(preset.id)
            try check(config.activeRegionPreset?.storefrontCountryCode == expectedStoreCodes[preset.id],
                      "storefront preview follows selection " + preset.id)
            try check(config.environment["SPOOF_STOREFRONT_COUNTRY_CODE"] == expectedStoreCodes[preset.id],
                      "injected storefront follows selection " + preset.id)
            let file = try JSONSerialization.jsonObject(with: preset.storeKitConfiguration()) as? [String: Any]
            let settings = file?["settings"] as? [String: String]
            try check(settings?["_storefront"] == expectedStoreCodes[preset.id] && settings?["_locale"] == preset.localeID,
                      "StoreKit test settings follow selection " + preset.id)
            try check(config.security.wifiCountry == preset.id && config.security.wifiLocale == locales[preset.id],
                      "Wi-Fi preset " + preset.id)
        }
        config.security.wifiCountry = "ZZ"
        config.region.localeEnabled = true
        config.region.localeID = "en_US"
        config.region.languagesEnabled = true
        config.region.languages = ["en-US"]
        try check(config.environment["SPOOF_STOREFRONT_COUNTRY_CODE"] == "TWN" &&
                  config.environment["SPOOF_WIFI_COUNTRY_CODE"] == "ZZ",
                  "storefront follows selection rather than Wi-Fi or language overrides")
        config.setRegionEnabled(false)
        try check(config.environment["SPOOF_STOREFRONT_COUNTRY_CODE"] == nil,
                  "disabled region leaves the real storefront untouched")
        var masterOff = config
        masterOff.enabled = false
        try check(masterOff.environment["SPOOF_STOREFRONT_COUNTRY_CODE"] == nil,
                  "disabled master switch leaves the real storefront untouched")
        config.setRegionEnabled(true)
        config.setRegionEnabled(false)
        try check(config.security == initial.security, "restore empty Locale and clear backups")

        for hasSnapshot in [false, true] {
            var legacy = initial
            legacy.region.enabled = true
            legacy.security.wifiLocale = "Original"
            if hasSnapshot { legacy.security.wifiBeforeRegion = initial.security.wifi }
            let data = try JSONEncoder().encode(legacy)
            var migrated = try JSONDecoder().decode(AppConfiguration.self, from: data)
            migrated.setRegionEnabled(false)
            try check(migrated.security.wifiLocale == "Original", "legacy disable keeps original")
            migrated = legacy
            migrated.selectRegion("CN")
            migrated.selectRegion("JP")
            migrated.setRegionEnabled(false)
            try check(migrated.security.wifiLocale == "Original", "legacy switch captures Locale")
            migrated = legacy
            migrated.applyRegionWiFiLocale()
            try check(migrated.security.wifiLocale == "FCC" && migrated.security.wifi == legacy.security.wifi,
                      "applying only Locale leaves country and channels untouched")
            migrated.setRegionEnabled(false)
            try check(migrated.security.wifiLocale == "Original", "standalone reset backs up legacy Locale")
        }
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Dolos tests \(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let engine = EnginePaths(directory: root)
        let store = ConfigurationStore(url: root.appendingPathComponent("config.json"))
        func openController() -> StudioController { StudioController(engine: engine, configURL: store.url) }
        let largeProbe = "#!/bin/sh\n/usr/bin/yes padded | /usr/bin/head -n 40000\necho iokit_serial=TESTVALUE\necho iokit_mlb=BOARDTEST\necho wifi0_mac=\\<null\\>\necho wifi_local_mac=02:aa:bb:cc:dd:ee\necho getifaddrs:en7=02:00:00:00:00:07\n"
        try largeProbe.write(to: engine.probe, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: engine.probe.path)
        let controller = openController()
        try waitFor("logs larger than a pipe do not block") {
            controller.config.fields.first { $0.id == "serial" }?.realValue == "TESTVALUE"
        }
        try check(!controller.dirty, "probe values are transient")
        let board = controller.config.fields.first { $0.id == "mlb" }!
        try check(!board.enabled && controller.originalValue(for: board) == "BOARDTEST", "disabled fields still have originals")
        let wifi = controller.config.fields.first { $0.id == "wifi-mac" }!
        try check(controller.originalValue(for: wifi) == "02:aa:bb:cc:dd:ee", "skip missing probe values")
        var iface = controller.config.fields.first { $0.id == "interface" }!
        iface.interface = "en7"
        try check(controller.originalValue(for: iface) == "02:00:00:00:00:07", "read original by interface name")
        iface.interface = "en8"
        try check(controller.originalValue(for: iface) == "未提供", "do not reuse another interface value")
        let raw = try JSONEncoder().encode(controller.config)
        try check(!String(decoding: raw, as: UTF8.self).contains("BOARDTEST"), "do not persist original values")
        var legacy = try JSONSerialization.jsonObject(with: raw) as! [String: Any]
        var security = legacy["security"] as! [String: Any]
        security.removeValue(forKey: "wifi5GHzExt")
        security["wifiCountry"] = "FR"
        legacy["security"] = security
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        try legacyData.write(to: store.url)
        let previous = openController()
        try check(previous.loadFailure == nil && !previous.config.security.wifi5GHzExt && previous.config.security.wifiCountry == "FR",
                  "load earlier Wi-Fi schema without changing saved settings")
        try check(try Data(contentsOf: store.url) == legacyData, "reading a legacy file never rewrites it")
        var invalid = controller.config
        invalid.fields[1].value = "invalid"
        try store.save(invalid)
        let original = try Data(contentsOf: store.url)
        let reopened = openController()
        try check(reopened.config.fields[1].value == "invalid", "invalid value retained")
        try check(try Data(contentsOf: store.url) == original, "no silent migration on launch")
        invalid.fields[1].rule.prefix = "+"
        try check(invalid.fields[1].ruleError != nil, "reject invalid prefix before generation")

        try testRegionDefaults(controller.config)
        let standalone = WiFiSettings(country: "CA", extended5GHz: false, sixGHz: false)
        controller.config.security.wifi = standalone
        controller.config.security.wifiLocale = "Original"
        controller.config.setRegionEnabled(true)
        controller.config.selectRegion("US")
        controller.config.security.wifiCountry = "JP"
        controller.config.security.wifiLocale = "Manual"
        controller.config.security.wifi6GHz = false
        try check(controller.save(), "save manual Wi-Fi settings")
        let usStore = try Data(contentsOf: store.storeKitURL)
        let usSettings = try JSONSerialization.jsonObject(with: usStore) as? [String: Any]
        try check(controller.savedStorefrontCode == "USA" && (usSettings?["settings"] as? [String: String])?["_storefront"] == "USA",
                  "manual Wi-Fi country does not change the storefront")
        let restored = openController()
        try check(!restored.dirty && restored.config.security.wifiCountry == "JP" && !restored.config.security.wifi6GHz,
                  "relaunch preserves manual choices")
        try check(restored.config.security.wifiLocale == "Manual", "relaunch keeps manual Locale")
        restored.config.selectRegion("CN")
        try check(restored.config.security.wifiLocale == "APAC", "switch replaces manual Locale")
        restored.revert()
        try check(restored.config.activeRegionPreset?.id == "US" && !restored.dirty, "revert restores picker")
        try check(restored.config.security.wifiLocale == "Manual", "undo restores manual Locale")
        restored.config.setRegionEnabled(false)
        try check(restored.config.security.wifiLocale == "Original", "disable restores Locale across launches")
        try check(restored.config.security.wifi == standalone, "disable restores pre-region settings")
        let first = controller.history[0]
        let second = try store.saveHistory(controller.saved)
        try check(first.url != second && store.listHistory().count == 2, "same-second saves are distinct")
        try check(try fm.attributesOfItem(atPath: second.path)[.posixPermissions] as? Int == 0o600, "private history")
        controller.config.selectRegion("CN")
        try check(controller.save(), "save second region")
        let cnStore = try Data(contentsOf: store.storeKitURL)
        try check(controller.savedStorefrontCode == "CHN" && cnStore != usStore, "save updates the same StoreKit file")
        let mainFile = try Data(contentsOf: store.url)
        controller.config.selectRegion("JP")
        controller.applyHistory(first, asDraft: true)
        try check(controller.dirty && controller.config.region.presetID == "US" && controller.saved.region.presetID == "CN",
                  "history preview replaces the draft only")
        try check(try Data(contentsOf: store.url) == mainFile, "draft keeps the saved file intact")
        try check(try Data(contentsOf: store.storeKitURL) == cnStore, "history draft does not change StoreKit")
        try check(try controller.history.map { try store.loadHistory($0.name) }.contains { $0.region.presetID == "JP" },
                  "unsaved edits backed up before loading draft")
        controller.revert()
        try check(!controller.dirty && controller.config.region.presetID == "CN", "undo history draft")
        controller.applyHistory(first)
        try check(!controller.dirty && controller.config.region.presetID == "US" && controller.error == nil, "history clean state")
        try check(try store.load() == controller.saved, "history committed to disk")
        try check(try Data(contentsOf: store.storeKitURL) == usStore, "history restore updates StoreKit")
        try check(try controller.history.map { try store.loadHistory($0.name) }.contains { $0.region.presetID == "CN" },
                  "pre-restore snapshot is recoverable")
        let before = try Data(contentsOf: store.url)
        let history = root.appendingPathComponent("old-history")
        try fm.moveItem(at: store.historyDirectory, to: history)
        try Data().write(to: store.historyDirectory)
        controller.config.selectRegion("JP")
        try check(!controller.save() && controller.dirty, "history failure reported")
        try check(try Data(contentsOf: store.url) == before, "history failure leaves config alone")
        try check(try Data(contentsOf: store.storeKitURL) == usStore, "failed save leaves StoreKit alone")
        try fm.removeItem(at: store.historyDirectory)
        try fm.moveItem(at: history, to: store.historyDirectory)
        let blocked = ConfigurationStore(url: root.appendingPathComponent("blocked/config.json"))
        try fm.createDirectory(at: blocked.url, withIntermediateDirectories: true)
        var failed = false
        do { try blocked.commit(controller.config, snapshot: controller.config) } catch { failed = true }
        try check(failed && blocked.listHistory().isEmpty, "rollback snapshot on config failure")

        let isolated = StudioController(engine: engine, configURL: root.appendingPathComponent("isolated.json"), readOriginalsOnOpen: false)
        let storeFile = isolated.store.storeKitURL
        isolated.config.selectRegion("SG")
        try check(isolated.save() && !fm.fileExists(atPath: storeFile.path), "no StoreKit file when region is disabled")
        isolated.config.setRegionEnabled(true)
        isolated.config.enabled = false
        try check(isolated.save() && !fm.fileExists(atPath: storeFile.path), "master switch disables StoreKit sync")
        isolated.config.enabled = true
        isolated.config.region.localeEnabled = true
        isolated.config.region.localeID = "en_US"
        try check(isolated.save() && isolated.savedStorefrontCode == "SGP", "custom locale does not override storefront")
        let sgStore = try Data(contentsOf: storeFile)
        isolated.config.setRegionEnabled(false)
        isolated.config.selectRegion("JP")
        try check(try isolated.save() && Data(contentsOf: storeFile) == sgStore, "switching while disabled keeps last test file")
        let edited = Data("{\"products\":[{}]}".utf8)
        try edited.write(to: storeFile)
        isolated.config.setRegionEnabled(true)
        try check(try isolated.save() && !isolated.dirty && isolated.error?.contains("未更新") == true &&
                  Data(contentsOf: storeFile) == edited, "edited StoreKit files are preserved and sync failure reported")

        var onlyRegion = controller.config
        for i in onlyRegion.fields.indices { onlyRegion.fields[i].enabled = false }
        try check(onlyRegion.usesEngine && !onlyRegion.canVerify, "region is independent of device fields")
        let emptyStatus = StudioController.verificationStatus(output: "", config: onlyRegion)
        try check(!emptyStatus.hasPrefix("验证通过"), "no empty verification success")
        onlyRegion.fields[1].enabled = true
        let serial = onlyRegion.fields[1].value
        let status = StudioController.verificationStatus(output: "iokit_serial=\(serial)\niokit_serial_raw=\(serial)", config: onlyRegion)
        try check(status.hasPrefix("验证通过") && status.contains("未验证区域"), "verification states scope")

        controller.error = nil
        try controller.setProgram(URL(fileURLWithPath: "/bin/echo"))
        var item = LaunchProgram(name: "Legacy label", program: "/Applications/Example App.app", arguments: "one\n\nsecond value", directory: "/tmp")
        try check(item.displayName == "Example App", "card ignores legacy label")
        item.program = "/tmp/example.tool"
        try check(item.displayName == "example.tool", "show full executable name")
        try check(item.argumentList == ["one", "second value"], "keep spaces and ignore empty argument lines")
        try check(controller.config.target(for: item).target.directory == "/tmp", "hidden directory still used")
        try check(controller.programPID(item.id) == nil, "no PID for inactive entry")
        let firstID = controller.config.programs[0].id
        try controller.setProgram(URL(fileURLWithPath: "/bin/sh"))
        try check(controller.config.programs.map(\.program) == ["/bin/echo", "/bin/sh"], "adding a program preserves the previous target")
        try controller.setProgram(URL(fileURLWithPath: "/usr/bin/true"), replacing: firstID)
        try check(controller.config.programs.map(\.program) == ["/usr/bin/true", "/bin/sh"], "replace only requested entry")
        let entries = openController()
        entries.config.target.mode = .attach
        entries.config.target.pid = "12001"
        entries.config.target.processName = "Legacy"
        let originalTarget = entries.config.target
        try check(originalTarget.listedProcesses == [ProcessEntry(pid: "12001", name: "Legacy")],
                  "old single target displays as one row")
        let next = ProcessEntry(pid: "12002", name: "Second")
        try entries.config.target.putEntry(next)
        try check(entries.config.target.listedProcesses.map(\.name) == ["Legacy", "Second"],
                  "adding a process keeps legacy row")
        try entries.config.target.putEntry(ProcessEntry(pid: next.pid, name: "Duplicate"))
        try check(entries.config.target.listedProcesses.last == next, "duplicate PID preserves the original name")
        let unchanged = entries.config.target
        var rejected = false
        do { try entries.config.target.putEntry(next, replacing: "12001") } catch { rejected = true }
        try check(rejected && unchanged == entries.config.target, "editing to a duplicate leaves both rows intact")
        rejected = false
        do { try entries.editProcessEntry(pid: "-1") } catch { rejected = true }
        try check(rejected && unchanged == entries.config.target, "failed PID check leaves draft intact")
        let replacement = ProcessEntry(pid: "12003", name: "Edited")
        try entries.config.target.putEntry(replacement, replacing: "12002")
        try check(entries.config.target.listedProcesses == [originalTarget.listedProcesses[0], replacement],
                  "editing only changes the requested entry")
        entries.verifiedPID = "12003"
        entries.selectProcessEntry("12001")
        try check(entries.config.target.processName == "Legacy" && entries.verifiedPID.isEmpty, "switch invalidates PID check")
        try check(entries.save(), "save process rows")
        let reloaded = openController()
        try check(!reloaded.dirty && reloaded.config.target == entries.config.target && !reloaded.hasVerifiedSelection,
                  "saved process list and selection persist without verification")
        reloaded.removeProcessEntry("12001")
        try check(reloaded.config.target.pid == "12003" && reloaded.config.target.listedProcesses == [replacement],
                  "removing active entry selects remaining neighbor")
        reloaded.removeProcessEntry("12003")
        try check(reloaded.config.target.listedProcesses.isEmpty && reloaded.config.target.pid.isEmpty,
                  "removing last entry clears legacy selection")
        reloaded.revert()
        try check(reloaded.config.target == entries.config.target, "undo restores removed process rows")
        controller.config.enabled = false
        let program = LaunchProgram(name: "A", program: "/bin/sh", arguments: "-c\n/bin/sleep 0.4; echo first; exec /bin/sleep 8")
        let other = LaunchProgram(name: "B", program: "/bin/echo", arguments: "second")
        let off = LaunchProgram(program: "/missing", autoStart: false)
        controller.config.programs = [program, other, off]
        controller.config.target.program = "/invalid-legacy-target"
        let args = ["a b", "", "x\ny"]
        let plan = try TerminalLaunch.plan(config: controller.config, engine: engine, program: "/bin/echo", arguments: args)
        try check(plan.executable.path == "/bin/echo" && plan.arguments == args, "disabled terminal command is direct")
        controller.run()
        defer { controller.stopProgram(program.id) }
        try waitFor("batch uses list and reports exit") {
            controller.status.contains("已退出") && controller.logs.contains("second")
        }
        try check(controller.error == nil && controller.runLogs.count == 2, "only enabled programs launch")
        let secondLog = controller.activeLogURL
        controller.showLog(program.id)
        try waitFor("running program output is visible") { controller.logs.contains("first") }
        try check(controller.activeLogURL != secondLog && controller.status.contains("运行中"), "switch log source")
        controller.removeProgram(program.id)
        try check(controller.isProgramRunning(program.id), "removal does not stop a running program")
        controller.stop()
        try waitFor("explicit stop updates status") { controller.status.contains("已退出") && !controller.isProgramRunning(program.id) }
        controller.showLog(other.id)
        try check(controller.logs.contains("second") && controller.status.contains("已退出（0）"), "independent logs survive exit")
        print("PASS: \(checks) controller and persistence checks")
    }
}
