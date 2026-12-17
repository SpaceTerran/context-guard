import ContextGuardCore
import ContextGuardTestSupport
import XCTest
@testable import ContextGuardCodexLink

/// `context-guard codex` against an app server in memory and a real rollout file: what it sends,
/// when, and what it leaves alone.
final class CodexLinkTests: XCTestCase {
    let dir = TempDir()
    let clock = TestClock()
    let id = CodexLine.thread
    let daemon = FakeDaemon()
    let terminals = FakeTerminals([CodexTerminalProcess(pid: 4242, cwd: "/Users/demo/code", args: ["codex"])])
    var paths: Paths!
    var log: Transcript!
    var link: CodexLink!

    override func setUp() {
        paths = Paths(root: dir.file("home"), claudeDir: dir.file("claude"))
        log = Transcript(dir, name: "rollout-\(id).jsonl")
        log.append(CodexLine.meta())
        daemon.add(.init(id: id, path: log.path, cwd: "/Users/demo/code", name: "Settings screen"))
        makeLink()
    }

    func makeLink(onlyCwd: String? = nil) {
        var o = CodexLink.Options(onlyCwd: onlyCwd)
        o.inline = true
        o.judgeTimeout = 2
        let clock = self.clock
        link = CodexLink(paths: paths, connector: FakeConnector(daemon), terminals: terminals, options: o, clock: { clock.now }, log: CodexLinkLog(url: paths.codexLinkLog))
        daemon.onEvent = { [weak link] in link?.handle($0) }
    }

    var state: SessionState? { SessionState.load(id, paths) }

    func pass() throws { try link.pass(daemon, now: clock.now) }

    func configure() throws {
        var c = Config()
        c.enabledAt = clock.now.addingTimeInterval(-3_600)
        try c.save(paths)
    }

    /// The rollout untouched for a few seconds.
    func settle(_ seconds: TimeInterval = 5) throws {
        try FileManager.default.setAttributes([.modificationDate: clock.now.addingTimeInterval(-seconds)], ofItemAtPath: log.path)
    }

    func answerYes() throws {
        try Answer(cycle: state?.cycle ?? 0, action: .yes, source: .popup, at: clock.now).save(for: id, paths)
    }

    /// The prompts Context Guard queued, oldest first.
    var queued: [(text: String, clientId: String)] {
        daemon.calls("thread/queue/add").map { ($0["input"]?[0]?["text"]?.string ?? "", $0["clientUserMessageId"]?.string ?? "") }
    }

    /// At 160k you said Yes; the save message went out and Codex ran it. Returns its nonce.
    func sendTheSaveMessage() throws -> String {
        try configure()
        log.append(CodexLine.turn("Add a settings screen", reply: "Added it.", tokens: 160_000))
        try settle()
        try pass()
        XCTAssertEqual(state?.phase, .asking)
        XCTAssertTrue(queued.isEmpty, "nothing before you answer")
        try answerYes()
        try pass()
        let nonce = try XCTUnwrap(state?.sentNonce)
        XCTAssertEqual(state?.phase, .sent)
        let sent = try XCTUnwrap(queued.last)
        XCTAssertEqual(sent.text, "\(Config.defaultMessage) [\(nonce)]")
        XCTAssertEqual(sent.clientId, CodexClientID.make(nonce: nonce, kind: "save"))
        // Codex runs it as your next prompt.
        log.append(CodexLine.taskStarted(), CodexLine.prompt(sent.text, clientId: sent.clientId))
        try pass()
        XCTAssertNotNil(state?.confirmedAt)
        return nonce
    }

    /// The session saved and went idle.
    func finishSaving() throws {
        log.append(CodexLine.toolCall(), CodexLine.toolOutput("main -> main"), CodexLine.reply("Pushed and saved. Ready for compaction."),
                   CodexLine.tokens(165_000), CodexLine.taskComplete())
        daemon.setStatus(id, "idle")
        try settle()
    }

    func testFromAskingToContinue() throws {
        let nonce = try sendTheSaveMessage()
        try finishSaving()
        try pass()

        // The judge, on a throwaway thread of its own, then the compaction, in one pass.
        let judge = try XCTUnwrap(daemon.calls("thread/start").first)
        XCTAssertEqual(judge["model"]?.string, "gpt-6-luna", "the session's model when the link hasn't picked one")
        XCTAssertEqual(judge["ephemeral"]?.bool, true)
        XCTAssertEqual(judge["cwd"]?.string, link.judgeFolder.path)
        XCTAssertEqual(judge["config"]?["mcp_servers"], ["docs": ["enabled": false]])
        let question = try XCTUnwrap(daemon.calls("turn/start").first?["input"]?[0]?["text"]?.string)
        XCTAssertTrue(question.contains("Pushed and saved. Ready for compaction."))
        XCTAssertEqual(daemon.calls("thread/unsubscribe").count, 1)
        XCTAssertEqual(daemon.calls("thread/compact/start").map { $0["threadId"]?.string }, [id])
        XCTAssertEqual(state?.followUp?.stage, .compacting)
        XCTAssertEqual(state?.followUp?.note, "pushed and saved")
        let diagnostics = try String(contentsOf: paths.codexLinkLog, encoding: .utf8)
        XCTAssertTrue(diagnostics.contains("verdict=ready"))
        XCTAssertFalse(diagnostics.contains("pushed and saved"))

        try pass()
        XCTAssertEqual(daemon.calls("thread/compact/start").count, 1, "once")

        log.append(CodexLine.compactionTurn(after: 18_000))
        daemon.setStatus(id, "idle")
        try settle()
        try pass()
        XCTAssertEqual(state?.tokens, 18_000)
        XCTAssertEqual(queued.last?.text, "continue now")
        XCTAssertEqual(queued.last?.clientId, CodexClientID.make(nonce: nonce, kind: "continue"))
        XCTAssertEqual(state?.followUp?.stage, .done)
        try pass()
        XCTAssertEqual(queued.count, 2, "the save message and continue, once each")
        XCTAssertTrue(daemon.calls("thread/queue/start").isEmpty, "both started by themselves")
    }

    // MARK: - Into a running turn

    let runningTurn = "01a1c7f2-0000-7000-8000-000000000001"

    /// A long turn of yours passes 60% (160k) and you said Yes while it runs.
    func yesWhileATurnRuns() throws {
        try configure()
        log.append(CodexLine.turn("one", reply: "ok", tokens: 100_000))
        log.append(CodexLine.taskStarted(at: "2026-11-11T00:20:00.000Z"), CodexLine.prompt("Refactor the billing API"),
                   CodexLine.toolCall(), CodexLine.tokens(160_000))
        daemon.startTurn(id, turnId: runningTurn)
        try pass()
        XCTAssertEqual(state?.phase, .asking)
        try answerYes()
    }

    func testTheSaveMessageGoesIntoTheRunningTurn() throws {
        try yesWhileATurnRuns()
        try pass()
        let nonce = try XCTUnwrap(state?.sentNonce)
        let steer = try XCTUnwrap(daemon.calls("turn/steer").first)
        XCTAssertEqual(steer["threadId"]?.string, id)
        XCTAssertEqual(steer["expectedTurnId"]?.string, runningTurn)
        XCTAssertEqual(steer["clientUserMessageId"]?.string, CodexClientID.make(nonce: nonce, kind: "save"))
        let text = try XCTUnwrap(steer["input"]?[0]?["text"]?.string)
        XCTAssertEqual(text, "\(Config.defaultMessage) [\(nonce)]")
        XCTAssertTrue(queued.isEmpty, "not left for after the turn")
        XCTAssertEqual(state?.phase, .sent)
        XCTAssertEqual(state?.sentVia, .step)
        try pass()
        XCTAssertEqual(daemon.calls("turn/steer").count, 1, "once")

        // Codex takes it at its next step and saves; the turn ends, then the judge and the compaction.
        log.append(CodexLine.prompt(text, clientId: CodexClientID.make(nonce: nonce, kind: "save")))
        try pass()
        XCTAssertNotNil(state?.confirmedAt)
        try finishSaving()
        daemon.endTurn(id)
        try pass()
        XCTAssertEqual(daemon.calls("thread/start").count, 1)
        let question = try XCTUnwrap(daemon.calls("turn/start").first?["input"]?[0]?["text"]?.string)
        XCTAssertTrue(question.contains("Pushed and saved. Ready for compaction."))
        XCTAssertEqual(daemon.calls("thread/compact/start").map { $0["threadId"]?.string }, [id])
        XCTAssertEqual(state?.followUp?.nonce, nonce)
    }

    func testATurnThatEndsAsItGoesOutGetsItAsTheNextPrompt() throws {
        try yesWhileATurnRuns()
        // The turn ends between the link's look and the send.
        daemon.onCall = { [daemon, id] method, _ in
            if method == "thread/turns/list" { daemon.endTurn(id) }
        }
        try pass()
        XCTAssertTrue(daemon.calls("turn/steer").isEmpty)
        let nonce = try XCTUnwrap(state?.sentNonce)
        XCTAssertEqual(queued.map(\.clientId), [CodexClientID.make(nonce: nonce, kind: "save")])
        XCTAssertEqual(state?.phase, .sent)
    }

    func testOneTheTurnRefusesGoesInWhenItEnds() throws {
        try yesWhileATurnRuns()
        daemon.failing["turn/steer"] = .rpc(code: -32600, message: "this turn can't be steered")
        try pass()
        XCTAssertEqual(state?.phase, .queued)
        XCTAssertEqual(state?.resendCount, 0)
        XCTAssertFalse(link.currentNoSteer, "only that turn")
        try pass()
        XCTAssertEqual(daemon.calls("turn/steer").count, 1, "not into that turn again")
        XCTAssertTrue(queued.isEmpty)

        log.append(CodexLine.reply("Refactored."), CodexLine.tokens(170_000), CodexLine.taskComplete())
        daemon.endTurn(id)
        try pass()
        XCTAssertEqual(queued.count, 1, "as the next prompt")
        XCTAssertEqual(state?.phase, .sent)
    }

    func testACodexWithoutSteeringWaitsForEachTurnToEnd() throws {
        try yesWhileATurnRuns()
        daemon.failing["turn/steer"] = .rpc(code: -32600, message: "Invalid request: unknown variant `turn/steer`, expected one of …")
        try pass()
        XCTAssertTrue(link.currentNoSteer)
        XCTAssertNil(link.currentObserveOnly, "everything else still works")
        XCTAssertEqual(state?.phase, .queued)

        // A new turn: still not into it.
        log.append(CodexLine.taskComplete(), CodexLine.taskStarted(at: "2026-11-11T00:30:00.000Z"),
                   CodexLine.prompt("and the tests"), CodexLine.toolCall())
        daemon.startTurn(id, turnId: "01a1c7f2-0000-7000-8000-000000000002")
        try pass()
        XCTAssertEqual(daemon.calls("thread/turns/list").count, 1)
        XCTAssertEqual(daemon.calls("turn/steer").count, 1)

        log.append(CodexLine.taskComplete())
        daemon.endTurn(id)
        try pass()
        XCTAssertEqual(queued.count, 1, "between turns, as before")
    }

    func testAMessageOfOursLeftInTheQueueIsTakenOutFirst() throws {
        try yesWhileATurnRuns()
        let old = daemon.queueItem(id, clientId: CodexClientID.make(nonce: "cg-0000000001", kind: "save"))
        try pass()
        XCTAssertEqual(daemon.calls("thread/queue/delete").map { $0["queuedSubmissionId"]?.string }, [old])
        XCTAssertEqual(daemon.steeredInto(id).count, 1)
    }

    // MARK: - Codex holding its queue (after Esc)

    /// At 160k, you said Yes, with Codex holding its queue.
    func yesWhileCodexHoldsItsQueue() throws {
        try configure()
        log.append(CodexLine.turn("two", reply: "ok", tokens: 160_000))
        try pass()
        try answerYes()
        daemon.pause(id)
    }

    func testASaveMessageCodexHoldsIsStarted() throws {
        try yesWhileCodexHoldsItsQueue()
        try pass()
        let item = try XCTUnwrap(daemon.calls("thread/queue/add").first)
        XCTAssertEqual(state?.phase, .sent)
        let started = try XCTUnwrap(daemon.calls("thread/queue/start").first)
        XCTAssertEqual(started["threadId"]?.string, id)
        XCTAssertNotNil(started["queuedSubmissionId"]?.string, "ours by its id, nothing else")
        XCTAssertTrue(daemon.queue(id).isEmpty)
        XCTAssertEqual(item["clientUserMessageId"]?.string, CodexClientID.make(nonce: try XCTUnwrap(state?.sentNonce), kind: "save"))
    }

    func testYoursHeldAheadOfItStayFirst() throws {
        try yesWhileCodexHoldsItsQueue()
        let yours = daemon.queueYours(id)
        try pass()
        XCTAssertTrue(daemon.calls("thread/queue/start").isEmpty, "yours are yours to send")
        XCTAssertEqual(daemon.queue(id).count, 2)
        XCTAssertEqual(daemon.queue(id).first?["id"]?.string, yours)

        // Never seen: sent once more, still behind yours.
        clock.advance(31)
        try settle(40)
        try pass()
        XCTAssertEqual(state?.resendCount, 1)
        XCTAssertEqual(daemon.calls("thread/queue/add").count, 2)
        XCTAssertEqual(daemon.queue(id).map { $0["id"]?.string }.first, yours)
        XCTAssertEqual(daemon.queue(id).count, 2, "the older copy taken out")
        XCTAssertTrue(daemon.calls("thread/queue/start").isEmpty)
    }

    func testOneATurnTookIsLeftAlone() throws {
        try yesWhileCodexHoldsItsQueue()
        daemon.onCall = { [daemon, id] method, _ in
            if method == "thread/queue/list", !daemon.calls("thread/queue/add").isEmpty { daemon.setStatus(id, "active") }
        }
        try pass()
        XCTAssertTrue(daemon.calls("thread/queue/start").isEmpty, "a turn started since")
    }

    func testACodexThatCantStartItLeavesItQueued() throws {
        try yesWhileCodexHoldsItsQueue()
        daemon.failing["thread/queue/start"] = .rpc(code: -32600, message: "Invalid request: unknown variant `thread/queue/start`")
        try pass()
        XCTAssertEqual(state?.phase, .sent)
        XCTAssertNil(link.currentObserveOnly, "only that one step is missing")
        XCTAssertEqual(daemon.queue(id).count, 1)
    }

    func testAContinueMessageCodexHoldsIsStarted() throws {
        let nonce = try sendTheSaveMessage()
        try finishSaving()
        try pass()
        log.append(CodexLine.compactionTurn(after: 18_000))
        daemon.setStatus(id, "idle")
        daemon.pause(id)
        try settle()
        try pass()
        XCTAssertEqual(queued.last?.clientId, CodexClientID.make(nonce: nonce, kind: "continue"))
        XCTAssertEqual(daemon.calls("thread/queue/start").count, 1)
        XCTAssertTrue(daemon.queue(id).isEmpty)
    }

    func testATurnStartedWhileItWasJudgedHoldsTheCompaction() throws {
        _ = try sendTheSaveMessage()
        try finishSaving()
        // You type while the judge thinks.
        daemon.onCall = { [daemon, id] method, params in
            if method == "turn/start", params["threadId"]?.string != id { daemon.setStatus(id, "active") }
        }
        try pass()
        XCTAssertEqual(daemon.calls("thread/start").count, 1)
        XCTAssertTrue(daemon.calls("thread/compact/start").isEmpty, "it would have cut your turn off")
        XCTAssertEqual(state?.followUp?.stage, .checking)
        XCTAssertEqual(state?.followUp?.compactAttempts, 0)
        XCTAssertEqual(state?.codex?.status, "active", "looked at again after the judge, not as it was before")
    }

    func testATurnStartingJustBeforeTheCompactionPutsItOff() throws {
        let nonce = try sendTheSaveMessage()
        try finishSaving()
        // Your turn starts between the link's last look and the compaction: the read just before
        // compacting sees it.
        var readsAfterJudge = -1
        daemon.onCall = { [daemon, id] method, params in
            if method == "turn/start", params["threadId"]?.string != id { readsAfterJudge = 0 }
            if method == "thread/read", params["threadId"]?.string == id, readsAfterJudge >= 0 {
                readsAfterJudge += 1
                if readsAfterJudge == 2 { daemon.setStatus(id, "active") }
            }
        }
        try pass()
        XCTAssertTrue(daemon.calls("thread/compact/start").isEmpty)
        XCTAssertEqual(state?.followUp?.stage, .checking)
        XCTAssertNil(state?.followUp?.compactStartedAt)
        XCTAssertEqual(state?.followUp?.compactAttempts, 0, "not a try")

        // Your turn ends; it's judged again with what it added.
        daemon.onCall = nil
        log.append(CodexLine.taskStarted(), CodexLine.prompt("one more thing"), CodexLine.reply("Done that too."), CodexLine.taskComplete())
        daemon.setStatus(id, "idle")
        try settle()
        try pass()
        XCTAssertEqual(daemon.calls("thread/start").count, 2)
        XCTAssertTrue(try XCTUnwrap(daemon.calls("turn/start").last?["input"]?[0]?["text"]?.string).contains("Done that too."))
        XCTAssertEqual(daemon.calls("thread/compact/start").count, 1)
        XCTAssertEqual(state?.followUp?.nonce, nonce)
    }

    func testARefusedSaveMessageGoesBackToWaiting() throws {
        try configure()
        log.append(CodexLine.turn("two", reply: "ok", tokens: 160_000))
        try pass()
        try answerYes()
        daemon.failing["thread/queue/add"] = .rpc(code: -32600, message: "thread not found")
        try pass()
        XCTAssertEqual(state?.phase, .queued)
        XCTAssertEqual(state?.resendCount, 0, "a refusal isn't a lost send")
        XCTAssertNil(link.currentObserveOnly)

        daemon.failing = [:]
        try pass()
        XCTAssertEqual(state?.phase, .sent)
        XCTAssertEqual(queued.count, 2)
        XCTAssertNotEqual(queued[0].clientId, queued[1].clientId, "a new message")
    }

    func testASendThatMayHaveGoneInIsLeftAsSent() throws {
        try configure()
        log.append(CodexLine.turn("two", reply: "ok", tokens: 160_000))
        try pass()
        try answerYes()
        daemon.failing["thread/queue/add"] = .timeout("thread/queue/add")
        try pass()
        XCTAssertEqual(state?.phase, .sent, "the rollout shows whether it did")
    }

    func testACodexWithoutTheQueueIsOnlyWatched() throws {
        try configure()
        log.append(CodexLine.turn("two", reply: "ok", tokens: 160_000))
        try pass()
        try answerYes()
        daemon.failing["thread/queue/add"] = .rpc(code: -32600, message: "Invalid request: unknown variant `thread/queue/add`, expected one of …")
        try pass()
        XCTAssertEqual(link.currentObserveOnly, "this Codex has no thread/queue/add")
        XCTAssertEqual(CodexLinkStatus.load(paths)?.observeOnly, "this Codex has no thread/queue/add")
        XCTAssertEqual(state?.phase, .queued)

        daemon.failing = [:]
        try pass()
        XCTAssertEqual(queued.count, 1, "nothing more is sent")
        XCTAssertEqual(state?.phase, .queued)
        XCTAssertEqual(state?.codex?.onlyWatching, true)
        XCTAssertEqual(state?.codex?.attached, true, "the terminal still shows it")
    }

    func testAnOlderMessageOfOursStuckInTheQueueIsTakenOut() throws {
        try configure()
        log.append(CodexLine.turn("two", reply: "ok", tokens: 160_000))
        try pass()
        try answerYes()
        let yours = daemon.queueYours(id)
        let old = daemon.queueItem(id, clientId: CodexClientID.make(nonce: "cg-0000000001", kind: "save"))
        try pass()
        XCTAssertEqual(daemon.calls("thread/queue/delete").map { $0["queuedSubmissionId"]?.string }, [old])
        XCTAssertTrue(daemon.queue(id).contains { $0["id"]?.string == yours }, "yours stays")
        XCTAssertEqual(queued.count, 1)
    }

    func testNothingGoesToASessionNoTerminalShows() throws {
        try configure()
        log.append(CodexLine.turn("two", reply: "ok", tokens: 160_000))
        terminals.set([CodexTerminalProcess(pid: 4242, cwd: "/Users/demo/elsewhere", args: ["codex"])])
        try pass()
        try answerYes()
        try pass()
        XCTAssertEqual(state?.codex?.attached, false)
        XCTAssertEqual(state?.phase, .queued)
        XCTAssertTrue(queued.isEmpty)

        terminals.set([CodexTerminalProcess(pid: 4243, cwd: "/Users/demo/other", args: ["codex", "resume", id])])
        try pass()
        XCTAssertEqual(state?.phase, .sent, "a resume names it")
    }

    func testAfterNewInAResumedTerminalTheNewSessionIsTheOneShown() throws {
        // `codex resume <id>`, then `/new`: the command line still names the old session.
        let now = clock.now.timeIntervalSince1970
        terminals.set([CodexTerminalProcess(pid: 4243, cwd: "/Users/demo/code", args: ["codex", "resume", id], startedAt: now - 120)])
        daemon.add(.init(id: id, path: log.path, cwd: "/Users/demo/code", recencyAt: now - 60, createdAt: now - 86_400))
        try pass()
        XCTAssertEqual(state?.codex?.attached, true)

        let fresh = "01a1c7f0-0000-7000-8000-00000000000c"
        let r = Transcript(dir, name: "rollout-\(fresh).jsonl")
        r.append(CodexLine.meta(id: fresh))
        daemon.add(.init(id: fresh, path: r.path, cwd: "/Users/demo/code", recencyAt: now - 30, createdAt: now - 30))
        try pass()
        XCTAssertEqual(state?.codex?.attached, false, "the old session isn't shown any more")
        XCTAssertEqual(SessionState.load(fresh, paths)?.codex?.attached, true)
    }

    func testOnlyTheFolderAskedFor() throws {
        let work = dir.file("work")
        let other = dir.file("work-2")
        for d in [work.appendingPathComponent("app"), other] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        let inApp = "01a1c7f0-0000-7000-8000-00000000000a"
        let outside = "01a1c7f0-0000-7000-8000-00000000000b"
        for (thread, cwd) in [(inApp, work.appendingPathComponent("app").path), (outside, other.path)] {
            let r = Transcript(dir, name: "rollout-\(thread).jsonl")
            r.append(CodexLine.meta(id: thread, cwd: cwd))
            daemon.add(.init(id: thread, path: r.path, cwd: cwd))
        }
        makeLink(onlyCwd: work.path)
        try pass()
        XCTAssertNotNil(SessionState.load(inApp, paths), "a folder below it")
        XCTAssertNil(SessionState.load(outside, paths), "a folder whose name only starts the same")
        XCTAssertNil(state, "/Users/demo/code")
    }

    func testItsOwnAndPathlessThreadsAreLeftOut() throws {
        daemon.add(.init(id: "01a1c7f0-0000-7000-8000-0000000000e1", path: "/r/x.jsonl", cwd: "/Users/demo/code", ephemeral: true))
        daemon.add(.init(id: "01a1c7f0-0000-7000-8000-0000000000e2", path: nil, cwd: "/Users/demo/code"))
        try pass()
        XCTAssertNotNil(state)
        XCTAssertNil(SessionState.load("01a1c7f0-0000-7000-8000-0000000000e1", paths))
        XCTAssertNil(SessionState.load("01a1c7f0-0000-7000-8000-0000000000e2", paths))
    }

    func testASessionGoneFromTheAppServerClosesAfterAWhile() throws {
        try configure()
        log.append(CodexLine.turn("one", reply: "ok", tokens: 30_000))
        try pass()
        daemon.unload(id)
        try pass()
        XCTAssertEqual(state?.codex?.loaded, false)
        XCTAssertFalse(state?.ended ?? true)
        clock.advance(CodexRunner.closedAfter + 1)
        try pass()
        XCTAssertEqual(state?.ended, true)
    }

    func testWithNoTerminalAndNoAppServerItsSessionsClose() throws {
        try configure()
        log.append(CodexLine.turn("one", reply: "ok", tokens: 30_000))
        try pass()
        link.closeAbandoned()
        XCTAssertEqual(state?.codex?.loaded, false)
        clock.advance(CodexRunner.closedAfter + 1)
        link.closeAbandoned()
        XCTAssertEqual(state?.ended, true)
    }

    func testTheJudgeTurnsOffOnlyTheMCPServersItsOwnFolderHas() throws {
        // A project config in the session's folder adds a server. The judge runs elsewhere, where
        // that server doesn't exist: turning it off there makes Codex refuse the whole config.
        daemon.projectConfig["/Users/demo/code"] = ["mcp_servers": ["docs": ["command": "docs-mcp"], "project-db": ["command": "db-mcp"]]]
        _ = try sendTheSaveMessage()
        try finishSaving()
        try pass()
        let judge = try XCTUnwrap(daemon.calls("thread/start").first)
        XCTAssertEqual(judge["config"]?["mcp_servers"], ["docs": ["enabled": false]])
        XCTAssertTrue(daemon.calls("config/read").contains { $0["cwd"]?.string == link.judgeFolder.path })
    }

    func testCodexsOwnSettingsReachTheSession() throws {
        daemon.config = ["model_auto_compact_token_limit": 180_000, "model_post_turn_compact_threshold_percent": 70, "mcp_servers": .null]
        try configure()
        log.append(CodexLine.turn("one", reply: "ok", tokens: 30_000))
        try pass()
        XCTAssertEqual(state?.codex?.autoCompactAt, 180_000)
        XCTAssertEqual(state?.codex?.postTurnCompactPercent, 70)
        XCTAssertEqual(daemon.calls("config/read").first?["cwd"]?.string, "/Users/demo/code")
        try pass()
        XCTAssertEqual(daemon.calls("config/read").count, 1, "read again only after a minute")
        clock.advance(61)
        try pass()
        XCTAssertEqual(daemon.calls("config/read").count, 2)
    }

    // MARK: - The Codex app's chats

    func testAChatOpenInTheAppAndInNoTerminalIsTheAppsToDrive() throws {
        try configure()
        log.append(CodexLine.turn("two", reply: "ok", tokens: 160_000))
        link.drivers.setApp([id])
        terminals.set([CodexTerminalProcess(pid: 4242, cwd: "/Users/demo/elsewhere", args: ["codex"])])
        try pass()
        XCTAssertNil(state, "the app's connection looks at it")
        XCTAssertFalse(link.drivers.terminalHas(id))

        // A terminal resumes it: it's the terminal's, though the app shows it too.
        terminals.set([CodexTerminalProcess(pid: 4243, cwd: "/Users/demo/other", args: ["codex", "resume", id])])
        try pass()
        XCTAssertEqual(state?.codex?.attached, true)
        XCTAssertTrue(link.drivers.terminalHas(id))
    }

    func testTheAppsChatsAreItsConnectionsToClose() throws {
        try configure()
        log.append(CodexLine.turn("one", reply: "ok", tokens: 30_000))
        let clock = self.clock
        _ = CodexRunner(paths: paths, clock: { clock.now }).tick(CodexThreadLook(
            threadId: id, path: log.path, cwd: "/Users/demo/code", status: "idle", attached: true, surface: .app))
        XCTAssertEqual(state?.codex?.surface, .app)
        daemon.unload(id)
        try pass()
        XCTAssertEqual(state?.codex?.loaded, true, "not the app server's to close")
        clock.advance(CodexRunner.closedAfter + 1)
        try pass()
        link.closeAbandoned()
        XCTAssertEqual(state?.ended, false)
    }

    func testLosingTheAppServerEndsThePass() {
        daemon.failing["thread/loaded/list"] = .closed("gone")
        XCTAssertThrowsError(try pass())
    }
}

/// The link's loop: connecting, the judge model it picks, its status file, letting go.
final class CodexLinkLoopTests: XCTestCase {
    let dir = TempDir()
    let daemon = FakeDaemon()
    var paths: Paths!

    override func setUp() {
        paths = Paths(root: dir.file("home"), claudeDir: dir.file("claude"))
    }

    func running(_ connector: FakeConnector, terminals: FakeTerminals, idleDisconnect: TimeInterval = 300,
                 newServerWait: TimeInterval = 0, until done: (CodexLinkStatus?) -> Bool) -> (CodexLink, Bool) {
        var o = CodexLink.Options()
        o.pass = 0.02
        o.idleDisconnect = idleDisconnect
        o.backoff = [0.02]
        o.newServerWait = newServerWait
        let link = CodexLink(paths: paths, connector: connector, terminals: terminals, options: o)
        let ended = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            link.run()
            ended.signal()
        }
        let deadline = Date().addingTimeInterval(3)
        var reached = false
        while Date() < deadline {
            if done(CodexLinkStatus.load(paths)) {
                reached = true
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        link.stop()
        XCTAssertEqual(ended.wait(timeout: .now() + 3), .success, "stops when told")
        return (link, reached)
    }

    let codex = FakeTerminals([CodexTerminalProcess(pid: 4242, cwd: "/Users/demo/code", args: ["codex"])])

    func testItConnectsAndSaysSo() {
        let connector = FakeConnector(daemon)
        let (_, reached) = running(connector, terminals: codex) { $0?.connected == true }
        XCTAssertTrue(reached)
        let status = CodexLinkStatus.load(paths)
        XCTAssertEqual(status?.judgeModel, "gpt-6-luna", "the smallest offered, whatever the list's order")
        XCTAssertEqual(status?.serverVersion, "codex-tui/0.167.1 (Mac OS 27.2.0; arm64)")
        XCTAssertEqual(status?.connected, false, "let go when stopped")
        XCTAssertEqual(status?.stopped, true)
        XCTAssertNil(status?.lastError, "closing it isn't an error")
        XCTAssertTrue(daemon.closed)
        XCTAssertEqual(daemon.calls.first?.method, "initialize")
    }

    func testNoTerminalNoConnection() {
        let connector = FakeConnector(daemon)
        let (_, reached) = running(connector, terminals: FakeTerminals()) { $0 != nil }
        XCTAssertTrue(reached)
        XCTAssertEqual(connector.connects, 0)
        XCTAssertEqual(CodexLinkStatus.load(paths)?.connected, false)
    }

    func testNoAppServerNoConnection() {
        let connector = FakeConnector(daemon)
        connector.socketMade = nil
        let (_, reached) = running(connector, terminals: codex) { $0 != nil }
        XCTAssertTrue(reached)
        XCTAssertEqual(connector.connects, 0)
    }

    func testAHandshakeThatFailsIsTriedAgainAndSaysWhy() {
        daemon.failing["initialize"] = .rpc(code: -32600, message: "not now")
        let connector = FakeConnector(daemon)
        let (_, reached) = running(connector, terminals: codex) { _ in connector.connects >= 3 }
        XCTAssertTrue(reached)
        XCTAssertEqual(CodexLinkStatus.load(paths)?.lastError, "not now (-32600)")
        XCTAssertEqual(CodexLinkStatus.load(paths)?.connected, false)
    }

    func testItLetsGoWhenTheTerminalsAreGone() {
        let terminals = FakeTerminals(codex.terminals())
        let connector = FakeConnector(daemon)
        let (_, reached) = running(connector, terminals: terminals, idleDisconnect: 0.1) { status in
            if status?.connected == true { terminals.set([]) }
            return self.daemon.closed
        }
        XCTAssertTrue(reached, "disconnected with no Codex terminal")
        XCTAssertEqual(connector.connects, 1, "and waits for one before connecting again")
    }

    func testANewAppServerIsLeftToItsTerminalFirst() {
        // Codex names every session on a server after its first client: the terminal that started
        // the server should be that client, not the link.
        let connector = FakeConnector(daemon)
        let start = Date()
        connector.socketMade = start
        let (_, reached) = running(connector, terminals: codex, newServerWait: 0.4) { $0?.connected == true }
        XCTAssertTrue(reached)
        XCTAssertGreaterThanOrEqual(connector.connectedAt.first?.timeIntervalSince(start) ?? 0, 0.4)
    }

    func testASocketLeftBehindGivesTheNextServerNoHeadStart() {
        // Windows keeps the socket of a server that's gone through a restart. The link sees it
        // long before a terminal starts the next server, and that server is still left to its
        // terminal first.
        let connector = FakeConnector(daemon)
        connector.socketMade = Date().addingTimeInterval(-3_600)
        connector.isRefusing = true
        let start = Date()
        var serverStarted: Date?
        let (_, reached) = running(connector, terminals: codex, newServerWait: 0.4) { status in
            if serverStarted == nil, connector.refused > 0, Date().timeIntervalSince(start) > 0.6 {
                let now = Date()
                serverStarted = now
                connector.socketMade = now
                connector.isRefusing = false
            }
            return status?.connected == true
        }
        XCTAssertTrue(reached)
        guard let started = serverStarted, let connected = connector.connectedAt.first else {
            return XCTFail("no server started, or no connection")
        }
        XCTAssertGreaterThanOrEqual(connected.timeIntervalSince(started), 0.4)
    }

    func testAServerUpAWhileIsJoinedAtOnce() {
        let connector = FakeConnector(daemon)
        connector.socketMade = Date().addingTimeInterval(-3_600)
        let (_, reached) = running(connector, terminals: codex, newServerWait: 10) { $0?.connected == true }
        XCTAssertTrue(reached, "no wait for a server that's been there an hour")
    }

    func testASocketTimeAheadOfTheClockCountsFromWhenItWasSeen() {
        let connector = FakeConnector(daemon)
        let start = Date()
        connector.socketMade = start.addingTimeInterval(3_600)
        let (_, reached) = running(connector, terminals: codex, newServerWait: 0.4) { $0?.connected == true }
        XCTAssertTrue(reached)
        XCTAssertGreaterThanOrEqual(connector.connectedAt.first?.timeIntervalSince(start) ?? 0, 0.4)
    }

    func testAfterAConnectionEndsItWaitsAgain() {
        // The server may have restarted: a new one is again left to its terminal first.
        let terminals = FakeTerminals(codex.terminals())
        let connector = FakeConnector(daemon)
        let (_, reached) = running(connector, terminals: terminals, idleDisconnect: 0.1, newServerWait: 0.4) { status in
            if status?.connected == true, connector.connects == 1 { terminals.set([]) }
            if self.daemon.closed, connector.connects == 1 { terminals.set(self.codex.terminals()) }
            return connector.connects == 2
        }
        XCTAssertTrue(reached, "connected again")
        let at = connector.connectedAt
        XCTAssertGreaterThanOrEqual(at.count == 2 ? at[1].timeIntervalSince(at[0]) : 0, 0.1 + 0.4,
                                    "the idle time, then the wait")
    }

    func testStoppingSaysSoAtOnce() {
        // The process may end before run() gets back to writing: stop() itself writes.
        let link = CodexLink(paths: paths, connector: FakeConnector(daemon), terminals: codex)
        link.stop()
        let status = CodexLinkStatus.load(paths)
        XCTAssertEqual(status?.stopped, true)
        XCTAssertEqual(status?.isRunning(now: Date()), false)
    }

    func testAnEventFromAnOldConnectionIsIgnored() {
        let link = CodexLink(paths: paths, connector: FakeConnector(daemon), terminals: codex)
        let old = link.newConnection()
        _ = link.newConnection()
        link.handle(.closed("the old one ended"), from: old)
        XCTAssertFalse(link.isClosed)
        XCTAssertNil(CodexLinkStatus.load(paths)?.lastError)
    }
}
