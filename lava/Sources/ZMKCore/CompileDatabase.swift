/// What clangd needs told about a compile database that it cannot work
/// out itself: which compilers it may run to ask for their own include
/// folders and defines (`--query-driver`). Without it, a GCC
/// cross-compiler's system headers are clangd's host ones.
public enum CompileDatabase {
    /// The compilers the entries in `bytes` — a piece of
    /// `compile_commands.json`, usually its start — run: the first word of
    /// each `"command"`, and the first of each `"arguments"`. Unique, in the
    /// order found. A piece cut mid-entry is fine: an entry cut off is
    /// skipped.
    public static func compilers(in bytes: some Collection<UInt8>) -> [String] {
        let text = String(decoding: bytes, as: UTF8.self)
        var found: [String] = []
        for key in ["\"command\"", "\"arguments\""] {
            var rest = Substring(text)
            while let range = rest.firstRange(of: key) {
                rest = rest[range.upperBound...]
                guard let compiler = firstWord(after: rest, array: key == "\"arguments\"") else { continue }
                if !found.contains(compiler) { found.append(compiler) }
            }
        }
        return found
    }

    /// `"command": "  /usr/bin/g++ -c …"` or `"arguments": ["/usr/bin/g++", …`.
    private static func firstWord(after text: Substring, array: Bool) -> String? {
        var rest = text.drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
        guard rest.first == ":" else { return nil }
        rest = rest.dropFirst().drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
        if array {
            guard rest.first == "[" else { return nil }
            rest = rest.dropFirst().drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
        }
        guard rest.first == "\"" else { return nil }
        rest = rest.dropFirst().drop { $0 == " " }
        var word = ""
        for character in rest {
            // Ended by the string's end or a space: a word that runs into
            // the end of the piece may be cut short, and is not one.
            if character == "\"" || character == " " { return word.isEmpty ? nil : word }
            if character == "\\" { return nil }
            word.append(character)
        }
        return nil
    }

    /// clangd's arguments for a build folder and its compilers, with the
    /// user's own `--query-driver` globs after them.
    public static func clangdArguments(buildDirectory: String, compilers: [String], extraDrivers: [String] = []) -> [String] {
        var arguments = ["--compile-commands-dir=" + buildDirectory]
        let drivers = compilers.filter { $0.hasPrefix("/") } + extraDrivers
        if !drivers.isEmpty { arguments.append("--query-driver=" + drivers.joined(separator: ",")) }
        return arguments
    }
}
