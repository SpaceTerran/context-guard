#if os(macOS)
import XCTest
@testable import ContextGuardCore
import ContextGuardTestSupport

final class CursorLogTests: XCTestCase {
    let dir = TempDir()

    func testConcurrentAppendsAreWholePrivateLines() throws {
        let paths = Paths(root: dir.url, claudeDir: dir.url)
        let log = CursorLog(paths: paths, id: "12345678-private")
        DispatchQueue.concurrentPerform(iterations: 200) { n in
            log.record(.waiting, reason: .inUse, count: n)
        }
        let lines = try String(contentsOf: paths.cursorLog, encoding: .utf8).split(separator: "\n")
        let counts = try lines.map { line -> Int in
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            XCTAssertEqual(obj["chat"] as? String, "12345678")
            return try XCTUnwrap(obj["count"] as? Int)
        }
        XCTAssertEqual(counts.sorted(), Array(0..<200))
        for line in lines { XCTAssertTrue(line.hasPrefix(#"{"chat":"12345678","count":"#), String(line)) }
        try checkMode(paths.cursorLog)
    }

    func testRotationReplacesOnlyOneBackupAndRepairsPermissions() throws {
        let paths = Paths(root: dir.url, claudeDir: dir.url)
        let log = CursorLog(paths: paths, id: "chat")
        let old = paths.cursorLog.appendingPathExtension("1")
        try Data("old".utf8).write(to: old)
        try Data(repeating: 32, count: CursorLog.maxBytes - 1).write(to: paths.cursorLog)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: paths.cursorLog.path)
        log.record(.confirmed)
        XCTAssertEqual(try Data(contentsOf: old).count, CursorLog.maxBytes - 1)
        XCTAssertTrue(try String(contentsOf: paths.cursorLog, encoding: .utf8).contains("confirmed"))
        try checkMode(paths.cursorLog)
        try checkMode(old)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.appendingPathExtension("1").path))
    }

    private func checkMode(_ url: URL) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
    }

    func testBusyLockAndSymlinkFailClosedWithoutHoldingUpHooks() throws {
        let paths = Paths(root: dir.url, claudeDir: dir.url)
        let lock = try XCTUnwrap(FileLock.acquire(paths.cursorLogLock, timeout: 0))
        let log = CursorLog(paths: paths, id: "chat")
        let start = Date()
        log.record(.confirmed)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.25)
        lock.release()
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.cursorLog.path))
        let other = dir.file("other")
        try Data().write(to: other)
        try FileManager.default.createSymbolicLink(at: paths.cursorLog, withDestinationURL: other)
        log.record(.confirmed)
        XCTAssertTrue(try Data(contentsOf: other).isEmpty)
    }
}

extension CursorRunnerTests {
    func testNoConversationOrWindowContentCanReachDiagnostics() throws {
        let marker = "PRIVATE_MARKER"
        try configure { c in
            c.message = marker + " save"
            c.continueMessage = marker + " continue"
        }
        var start = input(.beforeSubmitPrompt, prompt: marker + " prompt")
        start.workspace = marker + " project folder"
        start.model = marker
        var window = look()
        window.name = marker + " chat title"
        _ = runner.handle(start, look: window)
        log.append(CursorLine.prompt(marker), CursorLine.reply(marker + " reply"))
        call(.stop, tokens: 130_000)
        try answer(.yes)
        let save = try XCTUnwrap(hold())
        XCTAssertTrue(save.contains(marker))
        turnNumber += 1
        call(.beforeSubmitPrompt, prompt: save)
        log.append(CursorLine.prompt(save), CursorLine.reply(marker + " saved"))
        call(.stop, tokens: 140_000)
        try settle()
        judge.reply = .success(Line.json(["verdict": "ready", "reason": marker + " judge answer"]))
        typing.onSummarize = { [self] in call(.preCompact, trigger: marker, contextTokens: 140_000) }
        XCTAssertNil(hold(0.4))
        XCTAssertTrue(try XCTUnwrap(judge.prompts.first).contains(marker))
        XCTAssertEqual(typing.typed, [marker + " continue"])
        call(.beforeSubmitPrompt, prompt: marker)
        call(.stop, tokens: 30_000)
        let nonce = try XCTUnwrap(state?.followUp?.nonce)
        runner.typed(.failed(marker + " window text", reason: .verifyCommand), id: id, nonce: nonce)
        runner.typed(.notNow(marker + " typed text", reason: .interrupted), id: id, nonce: nonce)
        let text = try String(contentsOf: paths.cursorLog, encoding: .utf8)
        XCTAssertFalse(text.contains(marker))
        XCTAssertFalse(text.contains(nonce))
        XCTAssertFalse(text.contains(id))
        XCTAssertFalse(text.contains(dir.url.path))
        let lines = try text.split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        let events = lines.compactMap { $0["event"] as? String }
        for event in ["hookStart", "hookEnd", "asked", "sent", "confirmed", "followUpStarted", "judged",
                      "typing", "summaryStarted", "compacted", "continued", "typingFailed"] {
            XCTAssertTrue(events.contains(event), event)
        }
    }

    func testJudgeErrorAndRepeatedWaitsUseOnlyCodes() throws {
        _ = try askAndSend()
        judge.reply = .failure(CursorJudgeFailure("PRIVATE_MARKER from cursor-agent"))
        XCTAssertNil(hold(0.4))
        let text = try String(contentsOf: paths.cursorLog, encoding: .utf8)
        XCTAssertFalse(text.contains("PRIVATE_MARKER"))
        XCTAssertTrue(text.contains("judgeFailed"))
        XCTAssertEqual(text.components(separatedBy: "retryJudge").count, 2)
    }

    func testInputWaitLoggedOnceAndExplainedInStatus() throws {
        _ = try askAndSend()
        typing.reachNow = .inUse
        XCTAssertNil(hold(0.5))
        XCTAssertGreaterThan(typing.reaches, 1)
        let text = try String(contentsOf: paths.cursorLog, encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "inUse").count, 2)
        var info = SessionInfo(state: try XCTUnwrap(state), isLive: true, waiterAlive: true)
        func row() -> String { StatusText.row(info, tools: true, config: Config(), now: clock.now) }
        XCTAssertTrue(row().contains("10 seconds without keyboard or mouse input"))
        info.waiterAlive = false
        XCTAssertTrue(row().contains("hook stopped"))
    }
}
#endif
