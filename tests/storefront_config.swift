import Foundation

// Generate an isolated, valid saved configuration for the real CLI entrypoint.
// The test invokes dolos-run, rather than inferring its environment in Python.
@main
struct StorefrontConfigurationWriter {
    static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 4,
              RegionPreset.all.contains(where: { $0.id == arguments[3] }) else {
            throw AppError.message("用法：storefront-config <Engine> <临时 config.json> <地区预设>")
        }
        let engine = EnginePaths(directory: URL(fileURLWithPath: arguments[1]))
        let store = ConfigurationStore(url: URL(fileURLWithPath: arguments[2]))
        var config = try AppConfiguration.initial(probe: engine.probe.path, python: engine.defaultPython)
        for index in config.fields.indices { config.fields[index].enabled = false }
        config.setRegionEnabled(true)
        config.selectRegion(arguments[3])
        try store.save(config)
    }
}
