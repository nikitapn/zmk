/// One problem a compiler reported: GCC's and clang's
/// `file:line:column: error: message`.
public struct CompilerMessage: Equatable, Sendable {
    public enum Severity: String, Sendable { case error, warning, note }

    /// Absolute, resolved against the folder the compiler ran in.
    public var path: String
    /// One-based, as the compiler writes them; column 0 when it gave none.
    public var line: Int
    public var column: Int
    public var severity: Severity
    public var message: String

    public init(path: String, line: Int, column: Int, severity: Severity, message: String) {
        self.path = path
        self.line = line
        self.column = column
        self.severity = severity
        self.message = message
    }

    /// The message on one line of a build's output, or nil when the line is
    /// not one. `fatal error` counts as an error; `note`s are kept, as they
    /// say where the error's other half is.
    public static func parse(_ line: Substring, directory: String) -> CompilerMessage? {
        // file:line[:column]: severity: message — the file may hold a colon
        // only in a Windows drive letter, which a Linux build never prints.
        let fields = line.split(separator: ":", maxSplits: 4, omittingEmptySubsequences: false)
        guard fields.count >= 4, !fields[0].isEmpty, !fields[0].contains(" "),
              let lineNumber = Int(fields[1]), lineNumber > 0 else { return nil }
        var column = 0
        var rest: ArraySlice<Substring>
        if let number = Int(fields[2]) {
            column = number
            rest = fields[3...]
        } else {
            rest = fields[2...]
        }
        let text = rest.joined(separator: ":")
        let trimmed = text.drop { $0 == " " }
        let severity: Severity
        let body: Substring
        if let tail = trimmed.dropPrefix("fatal error:") ?? trimmed.dropPrefix("error:") {
            (severity, body) = (.error, tail)
        } else if let tail = trimmed.dropPrefix("warning:") {
            (severity, body) = (.warning, tail)
        } else if let tail = trimmed.dropPrefix("note:") {
            (severity, body) = (.note, tail)
        } else {
            return nil
        }
        return CompilerMessage(path: Paths.resolve(String(fields[0]), from: directory), line: lineNumber,
                               column: column, severity: severity,
                               message: String(body.drop { $0 == " " }))
    }
}

/// A build's output, read as it comes, in pieces that split lines anywhere.
public struct BuildOutput: Sendable {
    public private(set) var messages: [CompilerMessage] = []
    /// Lines worth showing on their own: ninja's `FAILED:` and gn's
    /// `ERROR` lines.
    public private(set) var failures: [String] = []
    public private(set) var lineCount = 0
    /// The last lines, for when a build fails without a compiler message.
    public private(set) var tail: [String] = []
    private var partial: [UInt8] = []
    private let directory: String

    /// The most messages kept; a build that fails everywhere has said
    /// enough by then.
    public static let maximumMessages = 2000
    public static let tailLines = 40

    public init(directory: String) {
        self.directory = directory
    }

    public mutating func append(_ bytes: [UInt8]) {
        var start = 0
        for index in bytes.indices where bytes[index] == 10 {
            partial.append(contentsOf: bytes[start..<index])
            line(partial)
            partial.removeAll(keepingCapacity: true)
            start = index + 1
        }
        partial.append(contentsOf: bytes[start...])
    }

    /// The output ended: its last line, if it had no newline.
    public mutating func finish() {
        if !partial.isEmpty { line(partial) }
        partial.removeAll()
    }

    public var errorCount: Int { messages.count { $0.severity == .error } }
    public var warningCount: Int { messages.count { $0.severity == .warning } }

    private mutating func line(_ bytes: [UInt8]) {
        lineCount += 1
        // Colours, should a tool print them anyway.
        let text = String(decoding: bytes, as: UTF8.self).strippingEscapes()
        tail.append(text)
        if tail.count > Self.tailLines { tail.removeFirst(tail.count - Self.tailLines) }
        if text.hasPrefix("FAILED:") || text.hasPrefix("ERROR ") || text.hasPrefix("ERROR:") {
            failures.append(text)
        }
        if messages.count < Self.maximumMessages, let message = CompilerMessage.parse(Substring(text), directory: directory),
           !messages.contains(message) {
            messages.append(message)
        }
    }
}

extension Substring {
    fileprivate func dropPrefix(_ prefix: String) -> Substring? {
        hasPrefix(prefix) ? dropFirst(prefix.count) : nil
    }
}

extension String {
    /// Without ANSI escape sequences (`ESC [ … letter`).
    fileprivate func strippingEscapes() -> String {
        guard contains("\u{1B}") else { return self }
        var out = ""
        var escaping = false
        var bracket = false
        for scalar in unicodeScalars {
            if escaping {
                if !bracket, scalar == "[" { bracket = true; continue }
                if (scalar.value >= 0x40 && scalar.value <= 0x7E) { escaping = false; bracket = false }
                continue
            }
            if scalar == "\u{1B}" { escaping = true; continue }
            out.unicodeScalars.append(scalar)
        }
        return out
    }
}
