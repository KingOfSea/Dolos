import Foundation

@main
struct TerminalTests {
    static func main() throws {
        let fm = FileManager.default
        let engine = EnginePaths(directory: URL(fileURLWithPath: CommandLine.arguments[1]))
        let temp = fm.temporaryDirectory.appendingPathComponent("dolos terminal 'test' \(UUID().uuidString)")
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let rc = temp.appendingPathComponent(".zshrc")
        let original = "# user's shell settings\nexport DOLOS_TEST_PRESERVED=yes\n"
        try original.write(to: rc, atomically: true, encoding: .utf8)
        let integration = TerminalIntegration(root: temp.appendingPathComponent("Terminal files"), rc: rc)
        let config = temp.appendingPathComponent("config.json")
        try ConfigurationStore(url: config).save(AppConfiguration.initial(probe: engine.probe.path, python: ""))
        let backup = try integration.update(name: "dolostest", program: engine.probe.path, config: config, engine: engine)
        guard let backup, try String(contentsOf: backup, encoding: .utf8) == original else { throw AppError.message("backup failed") }
        let installed = try String(contentsOf: rc, encoding: .utf8)
        guard installed.hasPrefix(original), installed.components(separatedBy: TerminalIntegration.begin).count == 2 else { throw AppError.message("rc preservation failed") }
        guard try integration.update(name: "dolostest", program: engine.probe.path, config: config, engine: engine) == nil,
              try String(contentsOf: rc, encoding: .utf8) == installed else { throw AppError.message("install not idempotent") }
        let installedEngine = temp.appendingPathComponent("Terminal files/libspoof.dylib")
        let oldEngine = try Data(contentsOf: installedEngine)
        try Data("refresh fixture".utf8).write(to: installedEngine)
        try integration.refreshEngine(engine: engine)
        guard try Data(contentsOf: installedEngine) == oldEngine,
              try String(contentsOf: rc, encoding: .utf8) == installed else { throw AppError.message("engine refresh changed the wrong files") }
        let freshRoot = temp.appendingPathComponent("Unregistered")
        try TerminalIntegration(root: freshRoot, rc: rc).refreshEngine(engine: engine)
        guard !fm.fileExists(atPath: freshRoot.path),
              try String(contentsOf: rc, encoding: .utf8) == installed else { throw AppError.message("refresh without bindings must be inert") }
        let shell = Process(), output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-f", "-c", "source \(TerminalIntegration.quote(integration.script.path)); dolostest"]
        shell.standardOutput = output
        try shell.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        shell.waitUntilExit()
        let saved = try ConfigurationStore(url: config).load()!
        guard shell.terminationStatus == 0, text.contains(saved.fields[0].value) else { throw AppError.message("quoted paths or registered command failed") }
        _ = try integration.update(name: "second", program: engine.probe.path, config: config, engine: engine)
        _ = try integration.update(name: "dolostest", program: nil, config: config, engine: engine)
        guard try integration.bindings().map(\.name) == ["second"] else { throw AppError.message("multi-command removal failed") }
        _ = try integration.update(name: "second", program: nil, config: config, engine: engine)
        guard try String(contentsOf: rc, encoding: .utf8) == original else { throw AppError.message("uninstall failed to preserve rc") }
        let destination = temp.appendingPathComponent("real-zshrc")
        try fm.moveItem(at: rc, to: destination)
        try fm.createSymbolicLink(at: rc, withDestinationURL: destination)
        _ = try integration.update(name: "dolostest", program: engine.probe.path, config: config, engine: engine)
        guard try fm.attributesOfItem(atPath: rc.path)[.type] as? FileAttributeType == .typeSymbolicLink else { throw AppError.message("dotfile symlink replaced") }
        _ = try integration.update(name: "dolostest", program: nil, config: config, engine: engine)
        guard try String(contentsOf: destination, encoding: .utf8) == original else { throw AppError.message("symlink destination not restored") }
        var rejected = false
        do { _ = try integration.update(name: "x;touch BAD", program: engine.probe.path, config: config, engine: engine) }
        catch { rejected = true }
        guard rejected else { throw AppError.message("invalid command accepted") }
        // A missing trailing newline must not join lines when the user appends settings later.
        let noNewline = "export ONE=1"
        try noNewline.write(to: destination, atomically: true, encoding: .utf8)
        for name in ["claude", "codex"] {
            try integration.update(name: name, program: "/usr/bin/true", config: config, engine: engine)
        }
        let generated = try String(contentsOf: integration.script, encoding: .utf8)
        guard !generated.contains("pkill"), !generated.contains("rm -"), !generated.contains("shell-snapshots"),
              generated.contains("function codex"), generated.contains("function claude") else {
            throw AppError.message("unexpected side effects in command scripts")
        }
        try "old script".write(to: integration.script, atomically: true, encoding: .utf8)
        let rcBefore = try Data(contentsOf: destination)
        try integration.refreshEngine(engine: engine)
        guard try String(contentsOf: integration.script, encoding: .utf8) == generated,
              try Data(contentsOf: destination) == rcBefore else { throw AppError.message("script upgrade failed") }
        try (String(decoding: rcBefore, as: UTF8.self) + "export TWO=2\n").write(to: destination, atomically: true, encoding: .utf8)
        for name in ["claude", "codex"] {
            try integration.update(name: name, program: nil, config: config, engine: engine)
        }
        guard try String(contentsOf: destination, encoding: .utf8) == "export ONE=1\nexport TWO=2\n" else {
            throw AppError.message("the two settings were joined on uninstall")
        }
        let malformed = original + TerminalIntegration.begin
        try malformed.write(to: destination, atomically: true, encoding: .utf8)
        rejected = false
        do { _ = try integration.update(name: "dolostest", program: engine.probe.path, config: config, engine: engine) }
        catch { rejected = true }
        guard rejected, try String(contentsOf: destination, encoding: .utf8) == malformed else { throw AppError.message("malformed rc was modified") }
        print("Terminal installer: backup, idempotency, literal paths, execution, multiple bindings, uninstall, symlink and rejection checks passed.")
    }
}
