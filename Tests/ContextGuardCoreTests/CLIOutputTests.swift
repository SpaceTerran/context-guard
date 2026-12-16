#if os(macOS)
import XCTest
import ContextGuardTestSupport

/// The program answers its hooks on stdout. The tool that ran a hook can be gone by the time it
/// answers (a held Cursor stop outlives a Cursor that quits), and the answer then goes nowhere: the
/// program still ends normally rather than aborting with a crash report.
final class CLIOutputTests: XCTestCase {
    let home = TempDir()

    /// The `context-guard` program `swift test` builds next to the test bundle.
    var program: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("context-guard")
    }

    /// Runs the program with `input` on stdin and a stdout nobody reads any more.
    func runWithNoReader(_ args: [String], input: String) throws -> Process {
        let out = Pipe()
        try out.fileHandleForReading.close()
        let inPipe = Pipe()
        let p = Process()
        p.executableURL = program
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(["CONTEXT_GUARD_HOME": home.url.path]) { $1 }
        p.standardInput = inPipe
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        try inPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try inPipe.fileHandleForWriting.close()
        p.waitUntilExit()
        return p
    }

    func testAnAnswerNobodyReadsEndsTheProgramNormally() throws {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: program.path), "no context-guard next to the tests")
        for args in [["mod", "tick"], ["cursor", "hook"]] {
            let p = try runWithNoReader(args, input: "not json")
            XCTAssertEqual(p.terminationReason, .exit, "\(args) was killed (signal \(p.terminationStatus))")
            XCTAssertEqual(p.terminationStatus, 0, "\(args)")
        }
    }
}
#endif
