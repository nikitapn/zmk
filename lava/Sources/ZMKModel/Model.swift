// The model runs in LavaEditor, built for WASI (build.sh); natively there is
// nothing to run, and `swift test` tests ZMKCore.
#if os(WASI)
import LavaModelGuest
import ZMKCore

/// The model's state. A model is single-threaded (Swift for WASI has no
/// threads), so plain globals are safe: tasks interleave only at `await`.
enum ZMK {
    /// The section in ZMK's own sidebar view (the `valhalla` container).
    static let section = "build-state"
    /// Where a build's output goes, as it runs.
    static let buildLog = ModelOutput.channel("Build")

    nonisolated(unsafe) static var root = ""
    nonisolated(unsafe) static var isValhalla = false
    nonisolated(unsafe) static var build: Build?
    nonisolated(unsafe) static var buildWatch: HostWatch?
    nonisolated(unsafe) static var watchedFolder: String?
    nonisolated(unsafe) static var clangdArguments: [String]?
    nonisolated(unsafe) static var started = false
    nonisolated(unsafe) static var waitingForStart: [CheckedContinuation<Void, Never>] = []

    /// Returns once the model knows its folder and has its settings: a
    /// request that came first — the Explorer asks for the section's rows
    /// as soon as the model starts — would otherwise be answered wrong.
    static func startedUp() async {
        guard !started else { return }
        await withCheckedContinuation { waitingForStart.append($0) }
    }

    // MARK: Settings

    static var config: String? { ModelSettings.value("config").string.flatMap { $0.isEmpty ? nil : $0 } }
    static var target: String? { ModelSettings.value("target").string.flatMap { $0.isEmpty ? nil : $0 } }
    static var gnb: String { ModelSettings.value("gnb").string ?? "gnb" }
    static func strings(_ key: String) -> [String] { (try? ModelSettings.decode(key, as: [String].self)) ?? [] }

    /// `env` as ZMK reads it: a string sets a variable, null removes one.
    static var environment: [String: String?] {
        guard case .object(let fields) = ModelSettings.value("env") else { return [:] }
        var environment: [String: String?] = [:]
        for (name, value) in fields {
            switch value {
            case .null: environment[name] = .some(nil)
            case .string(let text): environment[name] = text
            case .number(let number): environment[name] = number == number.rounded() ? String(Int(number)) : String(number)
            case .bool(let flag): environment[name] = flag ? "true" : "false"
            default: continue
            }
        }
        return environment
    }

    static var buildFolder: String? { config.map { Configs.outputDirectory(root: root, config: $0) } }

    // MARK: Start

    /// Follows the settings for as long as the model runs: clangd and the
    /// build folder's watch are kept to the configuration.
    static func follow() async {
        root = ModelHost.workspaceRoot
        isValhalla = (try? await HostFiles.stat(".gn"))?.kind == .file
        let changes = ModelSettings.changes()
        await ModelSettings.ready()
        started = true
        for waiting in waitingForStart { waiting.resume() }
        waitingForStart.removeAll()
        ModelHost.log("ZMK in \(root): " + (isValhalla ? "configuration \(config ?? "none"), target \(target ?? "default")"
                                                     : "not a Valhalla folder (no .gn)"))
        guard isValhalla else {
            ModelHost.log("\(root) has no .gn: not a Valhalla folder.")
            EditorCommands.sectionChanged(section)
            return
        }
        for await changed in changes {
            if changed.contains("config") || changed.contains("queryDriver") {
                await configureClangd()
                await watchBuildFolder()
            }
            EditorCommands.sectionChanged(section)
        }
    }

    // MARK: clangd

    /// Points clangd at the configuration's build folder, and lets it ask
    /// the build's compilers — a cross GCC among them — for their headers.
    static func configureClangd() async {
        guard let folder = buildFolder else {
            if clangdArguments != nil { ModelEditor.configureServer("clangd", nil) }
            clangdArguments = nil
            return
        }
        // The start of the database names the compilers; a build uses one
        // or two, and reading 20 MB for them would be waste.
        let head = (try? await HostFiles.read(Paths.join(folder, "compile_commands.json"), offset: 0, length: 256 << 10)) ?? []
        let arguments = CompileDatabase.clangdArguments(buildDirectory: folder,
                                                       compilers: CompileDatabase.compilers(in: head),
                                                       extraDrivers: strings("queryDriver"))
        guard arguments != clangdArguments else { return }
        clangdArguments = arguments
        ModelEditor.configureServer("clangd", ServerOverlay(arguments: arguments))
        ModelHost.log("clangd: " + arguments.joined(separator: " "))
    }

    /// Watches the build folder's compile database, which a build rewrites:
    /// a new compiler in it is a new `--query-driver`.
    static func watchBuildFolder() async {
        guard let folder = buildFolder, folder != watchedFolder || buildWatch == nil else { return }
        buildWatch?.stop()
        buildWatch = nil
        watchedFolder = folder
        // A build folder not made yet is watched once a build makes it.
        guard let watch = try? HostFiles.watch([Paths.join(folder, "compile_commands.json")],
                                              latency: .milliseconds(500)) else { return }
        buildWatch = watch
        Task {
            for await _ in watch.changes { await configureClangd() }
        }
    }
}

@_cdecl("lava_start")
func start() {
    ModelHost.start { () async -> Void in
        Task { await ZMK.follow() }
        await EditorCommands.serve { invocation in
            await ZMK.answer(invocation)
        }
    }
}

extension ZMK {
    static func answer(_ invocation: EditorInvocation) async -> InvocationResult {
        await startedUp()
        switch invocation {
        case .command("set-config", _): return await chooseConfig()
        case .command("set-target", _): return await chooseTarget()
        case .command("build", _): return startBuild(.build)
        case .command("clean", _): return startBuild(.clean)
        case .command("deep-clean", _): return startBuild(.deepClean)
        case .command("minimal", _): return startBuild(.minimal)
        case .command("stop", _): return stopBuild()
        case .command("problems", _): return problems()
        case .sectionChildren(section, let parent, _): return InvocationResult(sectionItems: rows(under: parent))
        case .sectionAction(section, _, let action, _): return await sectionAction(action)
        // Asked as soon as a folder opens, which is also what starts the
        // model then — and with it clangd's configuration.
        case .decorations("marks", _): return InvocationResult(fileDecorations: marks())
        default: return InvocationResult(error: "\(invocation.commandID) is not something ZMK does.")
        }
    }

    static func sectionAction(_ action: String) async -> InvocationResult {
        switch action {
        case "set-config": await chooseConfig()
        case "set-target": await chooseTarget()
        case "build": startBuild(.build)
        case "clean": startBuild(.clean)
        case "deep-clean": startBuild(.deepClean)
        case "minimal": startBuild(.minimal)
        case "stop": stopBuild()
        case "problems": problems()
        default: InvocationResult(error: "No such action: \(action)")
        }
    }

    // MARK: Configuration and target

    static func chooseConfig() async -> InvocationResult {
        guard isValhalla else { return InvocationResult(error: "This folder is not a Valhalla tree (no .gn).") }
        let names = Configs.names(inListing: (try? await HostFiles.list("configs")) ?? [])
        guard !names.isEmpty else { return InvocationResult(error: "No configurations in \(root)/configs.") }
        let current = config
        let items = names.map { PickItem(id: $0, label: $0, description: $0 == current ? "current" : nil) }
        guard let chosen = await ModelEditor.pick(items, title: "Configuration",
                                                  placeholder: current ?? "Pick a build configuration") else {
            return InvocationResult()
        }
        guard chosen != current else { return InvocationResult(message: "Configuration: \(chosen)") }
        ModelSettings.set("config", .string(chosen), in: .folder)
        return InvocationResult(message: "Configuration: \(chosen)")
    }

    /// The targets `project.json` lists, with their kind: GN writes it into
    /// the build folder, so a configuration never built has none yet.
    static func chooseTarget() async -> InvocationResult {
        guard let folder = buildFolder, let config else {
            return InvocationResult(error: "Pick a configuration first (ZMK: Set Config).")
        }
        let projectFile = Paths.join(folder, "project.json")
        var labels: [String] = []
        var types: [String: String] = [:]
        var inTargets = false
        var label = ""
        do {
            try await HostFiles.readJSON(projectFile) { event, depth in
                switch (event, depth) {
                case (.key(let key), 1):
                    inTargets = key == "targets"
                    return inTargets ? .proceed : .skip
                case (.key(let key), 2):
                    label = key
                    labels.append(key)
                case (.key(let key), 3):
                    return key == "type" ? .collect : .skip
                case (.value(.string(let type)), 3):
                    types[label] = type
                default:
                    break
                }
                return .proceed
            }
        } catch let error as HostFileError where error.code == 2 {
            return InvocationResult(error: "\(config) has no project.json yet: run ZMK: Minimal Build first.")
        } catch {
            return InvocationResult(error: "Could not read \(projectFile): \(error)")
        }
        let current = target
        let items = [PickItem(id: "", label: "(default target)", description: current == nil ? "current" : nil)]
            + labels.sorted().map { label in
                PickItem(id: label, label: label,
                         description: [types[label], label == current ? "current" : nil].compactMap { $0 }
                            .joined(separator: " · "))
            }
        guard let chosen = await ModelEditor.pick(items, title: "Target",
                                                  placeholder: "\(labels.count) targets in \(config)") else {
            return InvocationResult()
        }
        ModelSettings.set("target", chosen.isEmpty ? nil : .string(chosen), in: .folder)
        return InvocationResult(message: "Target: \(chosen.isEmpty ? "default" : chosen)")
    }
}
#endif
