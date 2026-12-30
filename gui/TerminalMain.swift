import Foundation
import Darwin

@main
struct TerminalMain {
    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("dolos-run: \(error.localizedDescription)\n".utf8))
            exit(2)
        }
    }
    static func run() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let engine = EnginePaths(directory: Bundle.main.executableURL!.deletingLastPathComponent())
        let configURL = ProcessInfo.processInfo.environment["DOLOS_CONFIG"].map { URL(fileURLWithPath: $0) } ?? ConfigurationStore.standardURL
        let integration = TerminalIntegration.standard
        if args.isEmpty || args == ["--help"] {
            print("""
            dolos-run — 读取 Dolos 保存的配置，在当前终端运行程序
              dolos-run -- <程序路径或命令名> [参数...]
              dolos-run --storefront
              dolos-run --refresh-engine
              dolos-run --install <命令名> <程序绝对路径>
              dolos-run --remove <命令名>
              dolos-run --list
            每次读取已保存值，不生成或修改配置；保留终端输入输出和当前目录。
            --storefront 对照已保存地区与独立测试应用的 StoreKit 1、2 实测值。
            --refresh-engine 更新已注册命令的引擎和函数，不改绑定或 .zshrc。
            --install 为 zsh 注册命令，新开终端后直接输入该命令即可。
            总开关关闭或没有启用项时直接运行原程序。DOLOS_CONFIG 可指定配置文件。
            """)
            return
        }
        if args == ["--refresh-engine"] {
            try integration.refreshEngine(engine: engine)
            print("终端组件刷新完成。请新开终端以加载更新后的函数。")
            return
        }
        if args.first == "--install", args.count == 3 {
            let backup = try integration.update(name: args[1], program: args[2], config: configURL, engine: engine)
            print("已启用 \(args[1]) 的终端自动应用。新开终端后生效。")
            print("当前终端可执行：source \(TerminalIntegration.quote(integration.script.path))")
            if let backup { print("原 shell 配置备份：\(backup.path)") }
            return
        }
        if args.first == "--remove", args.count == 2 {
            _ = try integration.update(name: args[1], program: nil, config: configURL, engine: engine)
            print("已移除 \(args[1])。请新开终端；当前窗口可执行 unfunction \(args[1])。")
            return
        }
        if args == ["--list"] {
            for record in try integration.bindings() { print("\(record.name) → \(record.program)") }
            return
        }
        guard args == ["--storefront"] || (args.first == "--" && args.count >= 2) else { throw AppError.message("参数格式错误，请使用 dolos-run --help 查看用法。") }
        let configurationStore = ConfigurationStore(url: configURL)
        guard let config = try configurationStore.load() else { throw AppError.message("没有保存的配置，请先在 Dolos 中保存：\(configURL.path)") }
        let callLogDirectory = configurationStore.callLogDirectory
        if args == ["--storefront"] {
            let probe = engine.directory.appendingPathComponent(TerminalIntegration.storefrontExecutable)
            let plan = try TerminalLaunch.plan(config: config, engine: engine, program: probe.path, arguments: [], callLogDirectory: callLogDirectory)
            let process = Process()
            process.executableURL = plan.executable
            process.arguments = plan.arguments
            process.environment = plan.environment
            process.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
            defer { timeout.cancel() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            guard process.terminationStatus == 0, text.contains("END_STOREFRONT") else {
                throw AppError.message("StoreKit 测试应用未完成读取。")
            }
            var values: [String: String] = [:]
            for line in text.split(separator: "\n") {
                let pair = line.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
            }
            let expected = config.enabled ? config.activeRegionPreset : nil
            print("configured_region=\(expected?.id ?? "disabled")")
            print("configured_country=\(expected?.storefrontCountryCode ?? "disabled")")
            print("configured_id=\(expected?.storefrontID ?? "disabled")")
            print(text, terminator: "")
            let keys = ["storekit1_country", "storekit2_country", "storekit1_id", "storekit2_id"]
            guard keys.allSatisfy({ let value = values[$0] ?? ""; return !value.isEmpty && value != "nil" }) else {
                throw AppError.message("StoreKit 未提供完整读数，未使用系统缓存或配置补填。")
            }
            let id = values["storekit1_id"]?.components(separatedBy: "-").first
            guard values["storekit1_country"] == values["storekit2_country"], id == values["storekit2_id"] else {
                throw AppError.message("StoreKit 1 和 2 的商店地区不一致。")
            }
            if let expected {
                guard values["storekit2_country"] == expected.storefrontCountryCode, id == expected.storefrontID else {
                    throw AppError.message("StoreKit 实测与保存的地区不一致。")
                }
            }
            return
        }
        try TerminalLaunch.execute(TerminalLaunch.plan(config: config, engine: engine, program: args[1], arguments: Array(args.dropFirst(2)), callLogDirectory: callLogDirectory))
    }
}
