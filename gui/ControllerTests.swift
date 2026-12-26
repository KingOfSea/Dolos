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

        let standalone = WiFiSettings(country: "CA", extended5GHz: false, sixGHz: false)
        controller.config.security.wifi = standalone
        controller.config.setRegionEnabled(true)
        controller.config.selectRegion("US")
        controller.config.security.wifiCountry = "JP"
        controller.config.security.wifi6GHz = false
        try check(controller.save(), "save manual Wi-Fi settings")
        let restored = openController()
        try check(!restored.dirty && restored.config.security.wifiCountry == "JP" && !restored.config.security.wifi6GHz,
                  "relaunch preserves manual choices")
        restored.config.selectRegion("CN")
        restored.revert()
        try check(restored.config.activeRegionPreset?.id == "US" && !restored.dirty, "revert restores picker")
        restored.config.setRegionEnabled(false)
        try check(restored.config.security.wifi == standalone, "disable restores pre-region settings")
        let first = controller.history[0]
        let second = try store.saveHistory(controller.saved)
        try check(first.url != second && store.listHistory().count == 2, "same-second saves are distinct")
        try check(try fm.attributesOfItem(atPath: second.path)[.posixPermissions] as? Int == 0o600, "private history")
        controller.config.selectRegion("CN")
        try check(controller.save(), "save second region")
        let mainFile = try Data(contentsOf: store.url)
        controller.config.selectRegion("JP")
        controller.applyHistory(first, asDraft: true)
        try check(controller.dirty && controller.config.region.presetID == "US" && controller.saved.region.presetID == "CN",
                  "history preview replaces the draft only")
        try check(try Data(contentsOf: store.url) == mainFile, "draft keeps the saved file intact")
        try check(try controller.history.map { try store.loadHistory($0.name) }.contains { $0.region.presetID == "JP" },
                  "unsaved edits backed up before loading draft")
        controller.revert()
        try check(!controller.dirty && controller.config.region.presetID == "CN", "undo history draft")
        controller.applyHistory(first)
        try check(!controller.dirty && controller.config.region.presetID == "US" && controller.error == nil, "history clean state")
        try check(try store.load() == controller.saved, "history committed to disk")
        try check(try controller.history.map { try store.loadHistory($0.name) }.contains { $0.region.presetID == "CN" },
                  "pre-restore snapshot is recoverable")
        let before = try Data(contentsOf: store.url)
        let history = root.appendingPathComponent("old-history")
        try fm.moveItem(at: store.historyDirectory, to: history)
        try Data().write(to: store.historyDirectory)
        controller.config.selectRegion("JP")
        try check(!controller.save() && controller.dirty, "history failure reported")
        try check(try Data(contentsOf: store.url) == before, "history failure leaves config alone")
        try fm.removeItem(at: store.historyDirectory)
        try fm.moveItem(at: history, to: store.historyDirectory)
        let blocked = ConfigurationStore(url: root.appendingPathComponent("blocked/config.json"))
        try fm.createDirectory(at: blocked.url, withIntermediateDirectories: true)
        var failed = false
        do { try blocked.commit(controller.config, snapshot: controller.config) } catch { failed = true }
        try check(failed && blocked.listHistory().isEmpty, "rollback snapshot on config failure")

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
        do { try entries.editProcessEntry(pid: "-1", name: "Invalid") } catch { rejected = true }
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
