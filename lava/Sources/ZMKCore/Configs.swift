/// Valhalla's build configurations and where each builds.
public enum Configs {
    /// The configurations in a listing of `configs/`: each `<name>.yaml`,
    /// sorted.
    public static func names(inListing entries: [String]) -> [String] {
        entries.compactMap { name in
            guard name.hasSuffix(".yaml"), !name.hasPrefix(".") else { return nil }
            let config = String(name.dropLast(5))
            return config.isEmpty ? nil : config
        }.sorted()
    }

    /// Where `config` builds, as ZMK's `outputDir`: `out.<config>` in the
    /// root.
    public static func outputDirectory(root: String, config: String) -> String {
        Paths.join(root, "out." + config)
    }
}

/// What a build does, as ZMK's `BuildMode`.
public enum BuildMode: String, CaseIterable, Sendable {
    /// The selected target, or the configuration's default.
    case build
    /// Its outputs removed first (`--clean`).
    case clean
    /// The whole output folder removed first (`--deep-clean`).
    case deepClean
    /// Only the build's metadata — `project.json`, `compile_commands.json`
    /// — through the `:empty` target.
    case minimal

    public var title: String {
        switch self {
        case .build: "Build"
        case .clean: "Clean build"
        case .deepClean: "Deep clean build"
        case .minimal: "Minimal build"
        }
    }
}

/// The `gnb` command line, as ZMK's `BuilderService.getBuildCommand` makes
/// it: `gnb <config> [--clean|--deep-clean] <gnbFlags> -- <gnFlags>
/// [target]`, run in the configuration's output folder.
public struct GnbCommand: Equatable, Sendable {
    public var argv: [String]
    public var directory: String

    public init(root: String, gnb: String = "gnb", config: String, target: String?, mode: BuildMode,
                gnbFlags: [String] = [], gnFlags: [String] = []) {
        let executable = gnb.hasPrefix("/") ? gnb : Paths.join(root, gnb)
        var argv = [executable, config]
        switch mode {
        case .clean: argv.append("--clean")
        case .deepClean: argv.append("--deep-clean")
        case .build, .minimal: break
        }
        argv += gnbFlags
        argv.append("--")
        argv += gnFlags
        let chosen: String? = mode == .minimal ? ":empty" : target.flatMap { $0.isEmpty ? nil : $0 }
        if var chosen {
            // GN labels are written `//dir:name`; ninja takes `dir:name`.
            if chosen.hasPrefix("//") { chosen.removeFirst(2) }
            argv.append(chosen)
        }
        self.argv = argv
        self.directory = Configs.outputDirectory(root: root, config: config)
    }
}
