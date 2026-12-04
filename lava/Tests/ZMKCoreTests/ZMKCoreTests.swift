import XCTest
@testable import ZMKCore

final class ZMKCoreTests: XCTestCase {
    func testPathsResolveAgainstTheFolderTheCompilerRanIn() {
        XCTAssertEqual(Paths.resolve("../components/a/b.cc", from: "/v/out.cfg"), "/v/components/a/b.cc")
        XCTAssertEqual(Paths.resolve("./gen/x.h", from: "/v/out.cfg/"), "/v/out.cfg/gen/x.h")
        XCTAssertEqual(Paths.resolve("/abs/./y.cc", from: "/v"), "/abs/y.cc")
        XCTAssertEqual(Paths.relative("/v/components/a.cc", to: "/v"), "components/a.cc")
        XCTAssertEqual(Paths.relative("/elsewhere/a.cc", to: "/v"), "/elsewhere/a.cc")
    }

    func testConfigsAreTheYamlFilesSorted() {
        XCTAssertEqual(Configs.names(inListing: ["b-dev.yaml", "README.md", "a-prd.yaml", ".hidden.yaml", "sub/", ".yaml"]),
                       ["a-prd", "b-dev"])
        XCTAssertEqual(Configs.outputDirectory(root: "/v", config: "a-prd"), "/v/out.a-prd")
    }

    func testTheGnbCommandIsZMKs() {
        let build = GnbCommand(root: "/v", config: "pc-dev", target: "//components/app:app", mode: .build,
                               gnbFlags: ["-v"], gnFlags: ["-j8"])
        XCTAssertEqual(build.argv, ["/v/gnb", "pc-dev", "-v", "--", "-j8", "components/app:app"])
        XCTAssertEqual(build.directory, "/v/out.pc-dev")
        XCTAssertEqual(GnbCommand(root: "/v", config: "c", target: nil, mode: .clean).argv,
                       ["/v/gnb", "c", "--clean", "--"])
        XCTAssertEqual(GnbCommand(root: "/v", config: "c", target: "x:y", mode: .deepClean).argv,
                       ["/v/gnb", "c", "--deep-clean", "--", "x:y"])
        XCTAssertEqual(GnbCommand(root: "/v", config: "c", target: "x:y", mode: .minimal).argv,
                       ["/v/gnb", "c", "--", ":empty"], "minimal builds the empty target whatever is selected")
        XCTAssertEqual(GnbCommand(root: "/v", gnb: "gnbc", config: "c", target: "", mode: .build).argv,
                       ["/v/gnbc", "c", "--"], "an empty target is the default one")
    }

    func testCompilerMessagesAreReadFromGCCAndClangLines() {
        let directory = "/v/out.c"
        XCTAssertEqual(CompilerMessage.parse("../src/a.cc:12:5: error: 'x' was not declared in this scope", directory: directory),
                       CompilerMessage(path: "/v/src/a.cc", line: 12, column: 5, severity: .error,
                                       message: "'x' was not declared in this scope"))
        XCTAssertEqual(CompilerMessage.parse("../src/a.h:3: warning: unused: value [-Wunused]", directory: directory)?.message,
                       "unused: value [-Wunused]", "no column, and a colon in the message")
        XCTAssertEqual(CompilerMessage.parse("/abs/b.cc:1:1: fatal error: b.h: No such file or directory",
                                             directory: directory)?.severity, .error)
        XCTAssertEqual(CompilerMessage.parse("../src/a.cc:7:2: note: declared here", directory: directory)?.severity, .note)
        for line in ["[12/400] CXX obj/a.o", "FAILED: obj/a.o", "In file included from ../a.h:3:",
                     "ninja: build stopped: subcommand failed.", "../src/a.cc: In function 'int main()':",
                     "  12 | int x = y;", "ld: error: undefined symbol: foo"] {
            XCTAssertNil(CompilerMessage.parse(Substring(line), directory: directory), line)
        }
    }

    func testBuildOutputIsReadInPiecesThatSplitLines() {
        var output = BuildOutput(directory: "/v/out.c")
        let text = """
        [1/3] CXX obj/a.o
        FAILED: obj/a.o
        \u{1B}[1m../src/a.cc:2:3:\u{1B}[0m \u{1B}[31merror:\u{1B}[0m boom
        ../src/a.cc:2:3: error: boom
        ../src/b.cc:9:1: warning: careful
        ninja: build stopped
        """
        let bytes = Array(text.utf8)
        var index = 0
        while index < bytes.count {
            let end = min(bytes.count, index + 7)
            output.append(Array(bytes[index..<end]))
            index = end
        }
        output.finish()
        XCTAssertEqual(output.lineCount, 6)
        XCTAssertEqual(output.failures, ["FAILED: obj/a.o"])
        XCTAssertEqual(output.messages.map(\.message), ["boom", "careful"], "colours stripped, the repeat kept once")
        XCTAssertEqual(output.errorCount, 1)
        XCTAssertEqual(output.warningCount, 1)
        XCTAssertEqual(output.tail.last, "ninja: build stopped", "the last line, though it had no newline")
    }

    func testTheCompilersComeFromTheDatabasesStart() {
        let head = #"""
        [
          {
            "directory": "/v/out.c",
            "command": "/usr/bin/g++-10 -DX=\"1\" -c ../a.cc",
            "file": "../a.cc"
          },
          {"directory": "/v/out.c", "arguments": [ "/opt/tc/bin/mipsel-linux-gcc", "-c", "../b.c"], "file": "../b.c"},
          {"directory": "/v/out.c", "command": "/usr/bin/g++-10 -c ../c.cc", "file": "../c.cc"},
          {"directory": "/v/out.c", "command": "/usr/bin/gc
        """#
        XCTAssertEqual(CompileDatabase.compilers(in: Array(head.utf8)),
                       ["/usr/bin/g++-10", "/opt/tc/bin/mipsel-linux-gcc"],
                       "unique, and not the one cut off at the end of the piece")
        XCTAssertEqual(CompileDatabase.clangdArguments(buildDirectory: "/v/out.c", compilers: ["/usr/bin/g++-10", "g++"],
                                                       extraDrivers: ["/opt/**/bin/*-g++"]),
                       ["--compile-commands-dir=/v/out.c", "--query-driver=/usr/bin/g++-10,/opt/**/bin/*-g++"],
                       "a compiler found on PATH cannot be a driver glob")
        XCTAssertEqual(CompileDatabase.clangdArguments(buildDirectory: "/v/out.c", compilers: []),
                       ["--compile-commands-dir=/v/out.c"])
    }
}
