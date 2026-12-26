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
              dolos-run --refresh-engine
              dolos-run --install <命令名> <程序绝对路径>
              dolos-run --remove <命令名>
              dolos-run --list
            每次读取已保存值，不生成或修改配置；保留终端输入输出和当前目录。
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
        guard args.first == "--", args.count >= 2 else { throw AppError.message("参数格式错误，请使用 dolos-run --help 查看用法。") }
        guard let config = try ConfigurationStore(url: configURL).load() else { throw AppError.message("没有保存的配置，请先在 Dolos 中保存：\(configURL.path)") }
        try TerminalLaunch.execute(TerminalLaunch.plan(config: config, engine: engine, program: args[1], arguments: Array(args.dropFirst(2))))
    }
}
