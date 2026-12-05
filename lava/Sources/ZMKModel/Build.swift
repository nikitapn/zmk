// The model runs in LavaEditor, built for WASI (build.sh); natively there is
// nothing to run, and `swift test` tests ZMKCore.
#if os(WASI)
import LavaModelGuest
import ZMKCore

/// One `gnb` run, and what it said. Shared with the tasks that read its
/// output: the model has one thread, so they take turns at `await`.
final class Build: @unchecked Sendable {
    let mode: BuildMode
    let config: String
    let target: String?
    let command: GnbCommand
    let started = ContinuousClock.now
    var process: HostProcess?
    var output: BuildOutput
    var errors: BuildOutput
    /// nil while it runs.
    var status: Int32?
    var stopped = false
    var duration: Duration?

    init(mode: BuildMode, config: String, target: String?, command: GnbCommand) {
        self.mode = mode
        self.config = config
        self.target = target
        self.command = command
        output = BuildOutput(directory: command.directory)
        errors = BuildOutput(directory: command.directory)
    }

    var isRunning: Bool { status == nil }
    var succeeded: Bool { status == 0 }

    /// Errors first, then warnings; each once, notes left out — they belong
    /// to the error before them, which the log shows whole.
    var messages: [CompilerMessage] {
        var seen: [CompilerMessage] = []
        for message in errors.messages + output.messages where message.severity != .note && !seen.contains(message) {
            seen.append(message)
        }
        return seen.filter { $0.severity == .error } + seen.filter { $0.severity == .warning }
    }

    var elapsed: Duration { duration ?? (ContinuousClock.now - started) }

    var summary: String {
        let time = Build.format(elapsed)
        if isRunning { return "\(mode.title) of \(config) running, \(time)" }
        if stopped { return "\(mode.title) of \(config) stopped after \(time)" }
        let counts = messages.reduce(into: (errors: 0, warnings: 0)) {
            if $1.severity == .error { $0.errors += 1 } else { $0.warnings += 1 }
        }
        var parts: [String] = []
        if counts.errors > 0 { parts.append("\(counts.errors) error" + (counts.errors == 1 ? "" : "s")) }
        if counts.warnings > 0 { parts.append("\(counts.warnings) warning" + (counts.warnings == 1 ? "" : "s")) }
        let detail = parts.isEmpty ? "" : ": " + parts.joined(separator: ", ")
        return succeeded ? "\(mode.title) of \(config) succeeded in \(time)\(detail)"
            : "\(mode.title) of \(config) failed (exit \(status ?? -1)) after \(time)\(detail)"
    }

    static func format(_ duration: Duration) -> String {
        let seconds = Int(duration.components.seconds)
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60):" + (seconds % 60 < 10 ? "0" : "") + "\(seconds % 60)"
    }
}

extension ZMK {
    /// Starts a build in the background and answers at once: a build takes
    /// minutes, and a command must answer in 30 s. The Valhalla section
    /// shows how it goes; a notice says how it ended.
    static func startBuild(_ mode: BuildMode) -> InvocationResult {
        guard isValhalla else { return InvocationResult(error: "This folder is not a Valhalla tree (no .gn).") }
        guard let config else { return InvocationResult(error: "Pick a configuration first (ZMK: Set Config).") }
        if let build, build.isRunning { return InvocationResult(error: "\(build.summary). Stop it first.") }
        let command = GnbCommand(root: root, gnb: gnb, config: config, target: target, mode: mode,
                                 gnbFlags: strings("gnbFlags"), gnFlags: strings("gnFlags"))
        let build = Build(mode: mode, config: config, target: target, command: command)
        self.build = build
        Task { await run(build) }
        EditorCommands.sectionChanged(section)
        return InvocationResult(message: "\(mode.title) of \(config) started.")
    }

    static func run(_ build: Build) async {
        let command = build.command
        let line = "$ cd \(command.directory) && " + command.argv.joined(separator: " ")
        ModelHost.log(line)
        buildLog.clear()
        buildLog.appendLine(line)
        // Asked for by a command or a section's button, so the editor lets
        // it bring the panel up.
        buildLog.show()
        do {
            // gnb runs in the build folder, which a first build makes.
            let mkdir = try HostProcess.start(["mkdir", "-p", command.directory])
            _ = await mkdir.exitStatus
            let process = try HostProcess.start(command.argv, directory: command.directory, environment: environment)
            build.process = process
            Task { await tick(build) }
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await chunk in process.output {
                        build.output.append(chunk)
                        buildLog.append(chunk)
                    }
                }
                group.addTask {
                    for await chunk in process.errors {
                        build.errors.append(chunk)
                        buildLog.append(chunk)
                    }
                }
            }
            build.output.finish()
            build.errors.finish()
            build.status = await process.exitStatus
        } catch {
            ModelHost.log("Could not start \(command.argv.first ?? "gnb"): \(error)")
            buildLog.appendLine("Could not start \(command.argv.first ?? "gnb"): \(error)")
            build.status = -1
        }
        build.duration = ContinuousClock.now - build.started
        build.process = nil
        report(build)
        EditorCommands.sectionChanged(section)
        EditorCommands.decorationsChanged("marks")
        await configureClangd()
        await watchBuildFolder()
    }

    /// Redraws the build's row while it runs, for its time.
    static func tick(_ build: Build) async {
        while build.isRunning {
            try? await Task.sleep(for: .seconds(5))
            if build.isRunning { EditorCommands.sectionChanged(section, itemID: "build") }
        }
    }

    /// What the log and the notice bar say when a build ends.
    static func report(_ build: Build) {
        for line in (build.output.failures + build.errors.failures).prefix(20) { ModelHost.log(line) }
        for message in build.messages.prefix(50) {
            ModelHost.log("\(Paths.relative(message.path, to: root)):\(message.line):\(message.column): "
                          + "\(message.severity.rawValue): \(message.message)")
        }
        if !build.succeeded, build.messages.isEmpty, !build.stopped {
            // Nothing a compiler said: gn, gnb or a script failed. Its last
            // lines say why.
            for line in (build.errors.tail.isEmpty ? build.output.tail : build.errors.tail).suffix(15) {
                ModelHost.log(line)
            }
        }
        ModelHost.log(build.summary)
        buildLog.appendLine("")
        buildLog.appendLine(build.summary)
        ModelEditor.showNotice(build.summary + (build.messages.isEmpty ? "" : " — ZMK: Show Build Problems lists them."))
    }

    static func stopBuild() -> InvocationResult {
        guard let build, build.isRunning, let process = build.process else {
            return InvocationResult(message: "No build is running.")
        }
        build.stopped = true
        process.stop()
        return InvocationResult(message: "Stopping the \(build.mode.title.lowercased()) of \(build.config).")
    }

    /// The last build's errors and warnings, for the Problems panel: a
    /// command's answer is how a model puts problems there.
    static func problems() -> InvocationResult {
        guard let build, !build.isRunning else {
            return InvocationResult(message: build == nil ? "No build has run yet." : "The build is still running.")
        }
        var byFile: [String: [Diagnostic]] = [:]
        for message in build.messages {
            let line = max(0, message.line - 1)
            let column = max(0, message.column - 1)
            byFile[message.path, default: []].append(Diagnostic(
                startLine: line, startColumn: column, endLine: line, endColumn: column,
                severity: message.severity == .error ? .error : .warning, message: message.message))
        }
        return InvocationResult(diagnostics: byFile.keys.sorted().map { FileDiagnostics(path: $0, diagnostics: byFile[$0]!) },
                                message: build.summary)
    }

    /// The files the last build found something wrong in, marked in the
    /// Explorer as git marks changes: red for an error, its folders too.
    static func marks() -> [FileDecoration] {
        guard let build, !build.isRunning else { return [] }
        var byFile: [String: (errors: Int, warnings: Int)] = [:]
        for message in build.messages where message.path.hasPrefix(root + "/") {
            if message.severity == .error { byFile[message.path, default: (0, 0)].errors += 1 }
            else { byFile[message.path, default: (0, 0)].warnings += 1 }
        }
        return byFile.keys.sorted().map { path in
            let counts = byFile[path]!
            let errors = counts.errors > 0
            let total = errors ? counts.errors : counts.warnings
            return FileDecoration(path: path, tone: errors ? .error : .warning, badge: total > 9 ? "9+" : "\(total)",
                                  tooltip: [counts.errors > 0 ? "\(counts.errors) error(s)" : nil,
                                            counts.warnings > 0 ? "\(counts.warnings) warning(s)" : nil]
                                      .compactMap { $0 }.joined(separator: ", ") + " in the last build")
        }
    }

    // MARK: The Valhalla section

    static func rows(under parent: String?) -> [SectionItem] {
        guard isValhalla else {
            return [SectionItem(id: "none", label: "Not a Valhalla folder", description: "no .gn", tone: .dim)]
        }
        if parent == "build" {
            return (build?.messages ?? []).prefix(500).enumerated().map { index, message in
                SectionItem(id: "m\(index)", label: message.message,
                            description: "\(Paths.relative(message.path, to: root)):\(message.line)",
                            tooltip: "\(message.path):\(message.line):\(message.column)",
                            tone: message.severity == .error ? .error : .warning,
                            openPath: message.path.hasPrefix(root + "/") ? message.path : "",
                            openLine: message.line, openColumn: max(1, message.column))
            }
        }
        guard parent == nil else { return [] }
        let change = SectionAction(id: "set-config", title: "Change…", icon: Icons.pencil)
        var rows = [
            SectionItem(id: "config", label: "Configuration", description: config ?? "none — pick one",
                        tone: config == nil ? .warning : .normal, actions: [change]),
            SectionItem(id: "target", label: "Target", description: target ?? "default",
                        actions: [SectionAction(id: "set-target", title: "Change…", icon: Icons.pencil)]),
        ]
        var actions = [
            SectionAction(id: "build", title: "Build", icon: Icons.play),
            SectionAction(id: "clean", title: "Clean build"),
            SectionAction(id: "deep-clean", title: "Deep clean build"),
            SectionAction(id: "minimal", title: "Minimal build"),
            SectionAction(id: "problems", title: "Show build problems"),
        ]
        if let build, build.isRunning {
            actions.insert(SectionAction(id: "stop", title: "Stop", icon: Icons.stop), at: 0)
            actions.remove(at: 1)
        }
        let messages = build?.messages ?? []
        rows.append(SectionItem(
            id: "build",
            label: build.map { $0.isRunning ? "Building…" : ($0.succeeded ? "Built" : "Build failed") } ?? "Build",
            description: build?.summary ?? "not run in this session",
            tone: build.map { $0.isRunning ? .info : ($0.succeeded ? .normal : .error) } ?? .dim,
            badge: messages.isEmpty ? "" : "\(messages.count)",
            hasChildren: !messages.isEmpty, startsExpanded: build.map { !$0.succeeded } ?? false,
            actions: actions))
        return rows
    }
}

/// Lucide-style strokes in a 24-unit box.
enum Icons {
    static let play = ["M6 4l14 8-14 8z"]
    static let stop = ["M6 6h12v12H6z"]
    static let pencil = ["M17 3a2.85 2.85 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z"]
}
#endif
