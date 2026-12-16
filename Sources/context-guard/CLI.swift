import ContextGuardCodexLink
import ContextGuardCore
#if os(macOS)
import ContextGuardCursor
#endif
#if canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif
import Foundation

@main
struct CLI {
    #if os(Windows)
    static let stopLine = """
      context-guard codex --stop                 stop the running Codex link

    """
    #else
    static let stopLine = ""
    #endif

    #if os(macOS)
    static let hooks = "Claude Code and Cursor hooks"
    static let cursorLines = """
      context-guard cursor hook                  run as a Cursor hook, app or CLI (reads the event on stdin)
      context-guard cursor install | uninstall   add Context Guard's hooks to ~/.cursor/hooks.json, or remove them

    """
    #else
    static let hooks = "Claude Code hook"
    static let cursorLines = ""
    #endif

    static let usage = """
    context-guard: \(hooks), Codex link and control for Context Guard

      context-guard hook                         run as a Claude Code hook (reads the event on stdin)
      context-guard hook --stop                  stop the hooks waiting in the background (before an uninstall)
      context-guard codex [--only-cwd <folder>] [--verbose]
                                                 keep Codex sessions guarded (runs until stopped; one at a time)
    \(stopLine)\(cursorLines)  context-guard status [--json]              list sessions and where each one stands
      context-guard answer <session> yes|later|skip [--source popup|menu|cli]
                                                 answer a session's question (id or id prefix); from the
                                                 menu, yes is Compact Now
      context-guard watch <session> on|off       watch a session's tab, or stop watching it
      context-guard on | off                     turn Context Guard on or off
      context-guard setup [--uninstall]          add Context Guard's hooks to Claude Code's settings, or remove them
      context-guard ui                           for the Windows app: what to show, as JSON lines (until stdin closes)
      context-guard mod tick | report | turn     for the Context Guard mod (JSON on stdin and stdout)
    """

    static func main() {
        #if !os(Windows)
        signal(SIGPIPE, SIG_IGN)
        #endif
        let args = Array(CommandLine.arguments.dropFirst())
        let env = ProcessInfo.processInfo.environment
        let paths = Paths.fromEnvironment(env)
        switch args.first {
        case "hook":
            if args.dropFirst().first == "--stop" {
                guard args.count == 2 else { fail(usage) }
                stopWaiters(paths: paths)
            }
            runHook(paths: paths, env: env)
        case "codex":
            runCodexLink(paths: paths, env: env, args: Array(args.dropFirst()))
        case "cursor":
            #if os(macOS)
            runCursor(paths: paths, env: env, args: Array(args.dropFirst()))
            #else
            fail("Context Guard guards Cursor on the Mac only")
            #endif
        case "status":
            status(paths: paths, json: args.contains("--json"))
        case "answer":
            answer(paths: paths, args: Array(args.dropFirst()))
        case "watch":
            watch(paths: paths, args: Array(args.dropFirst()))
        case "mod":
            runMod(paths: paths, args: Array(args.dropFirst()))
        case "setup":
            setup(env: env, args: Array(args.dropFirst()))
        case "ui":
            guard args.count == 1 else { fail(usage) }
            UIFeed(paths: paths, env: env).run()
        case "on", "off":
            var config = Config.load(paths)
            config.setEnabled(args.first == "on", now: Date())
            do { try config.save(paths) } catch { fail("Couldn't save \(PathRules.native(paths.configFile.path)): \(error.localizedDescription)") }
            print("Context Guard is \(config.enabled ? "on" : "off").")
        case "-h", "--help", "help", nil:
            print(usage)
        default:
            fail(usage)
        }
    }

    // MARK: hook

    /// Never noisy: every failure exits 0 with nothing printed. Exit 2 only to wake a session.
    static func runHook(paths: Paths, env: [String: String]) -> Never {
        // A hook that hangs shows up as an error in every session; the configured timeout is 5 s.
        Watchdog.start(seconds: 4)
        // Always read all of stdin, or Claude Code reports a broken pipe.
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let input = HookInput.parse(data) else { exit(0) }
        // Stop can fire a moment before the final response line is written.
        if input.event == HookEvent.stop.rawValue { Thread.sleep(forTimeInterval: 0.4) }

        let runner = HookRunner(paths: paths, claudePid: HookRunner.claudePid(env), environment: env)
        switch runner.handle(input) {
        case .silent:
            exit(0)
        case .addContext(let event, let text):
            let out: [String: Any] = ["hookSpecificOutput": ["hookEventName": event, "additionalContext": text]]
            if let json = try? JSONSerialization.data(withJSONObject: out) { put(json, to: .standardOutput) }
            exit(0)
        case .wake(let text):
            put(Data(text.utf8), to: .standardError)
            exit(2)
        case .wait(let token):
            Watchdog.cancel()
            let maxDuration = env["CONTEXT_GUARD_WAITER_MAX"].flatMap(TimeInterval.init) ?? (12 * 3600 - 300)
            let poll = env["CONTEXT_GUARD_WAITER_POLL"].flatMap(TimeInterval.init) ?? 2
            let result = runner.runWaiter(sessionId: input.sessionId, token: token, maxDuration: maxDuration, poll: poll)
            if let text = result.text { put(Data(text.utf8), to: .standardError) }
            exit(result.exitCode)
        }
    }

    /// What the installers run before removing Context Guard: a waiter left running could still
    /// send the save message, and on Windows it holds the program open so it can't be deleted.
    static func stopWaiters(paths: Paths) -> Never {
        let asked = Waiters.release(paths)
        let left = Waiters.wait(for: asked, timeout: 10)
        let n = asked.count
        if n == 0 {
            print("no hook is waiting in the background")
        } else if left.isEmpty {
            print("stopped \(n) \(n == 1 ? "hook" : "hooks") waiting in the background")
        } else {
            let pids = left.map { String($0.pid) }.joined(separator: ", ")
            fail("asked \(n) \(n == 1 ? "hook" : "hooks") waiting in the background to stop, but \(left.count) still \(left.count == 1 ? "runs" : "run") (process \(pids))")
        }
        exit(0)
    }

    // MARK: cursor

    #if os(macOS)
    static func runCursor(paths: Paths, env: [String: String], args: [String]) -> Never {
        switch args {
        case ["hook"]:
            runCursorHook(paths: paths, env: env)
        case ["install"], ["uninstall"]:
            let url = CursorHookSetup.hooksFile(env)
            do {
                switch args == ["install"] ? try CursorHookSetup.install(hooks: url) : try CursorHookSetup.uninstall(hooks: url) {
                case .updated(let backup?): print("updated \(url.path) (backup: \(backup.path))")
                case .updated(nil): print("updated \(url.path)")
                case .unchanged: print(args == ["install"] ? "\(url.path) already has Context Guard's hooks" : "no Context Guard hooks in \(url.path)")
                }
            } catch {
                fail("error: \(error)")
            }
            exit(0)
        default:
            fail(usage)
        }
    }

    /// Never noisy: every failure prints `{}` and exits 0. `stop` may stay in the background until
    /// the next turn, and prints the save message (or nothing) when it ends.
    static func runCursorHook(paths: Paths, env: [String: String]) -> Never {
        // Every event but a held stop answers at once; its configured timeout is 5 s.
        Watchdog.start(seconds: 4)
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let input = CursorHookInput.parse(data) else { emit([:]) }
        let look = CursorIdentify().look(input, environment: env, hookPid: getpid())
        let runner = CursorRunner(paths: paths)
        let reply = runner.handle(input, look: look)
        guard case .hold(let token) = reply else { emit(reply.json) }
        Watchdog.cancel()
        let maxDuration = env["CONTEXT_GUARD_WAITER_MAX"].flatMap(TimeInterval.init) ?? CursorRunner.holdFor
        let poll = env["CONTEXT_GUARD_WAITER_POLL"].flatMap(TimeInterval.init) ?? 2
        let text = runner.hold(sessionId: input.conversationId, token: token, maxDuration: maxDuration, poll: poll,
                               typing: CursorTypist(environment: env), judge: CursorAutoJudge(environment: env),
                               chats: CursorAppStore())
        emit(text.map { ["followup_message": $0] } ?? [:])
    }
    #endif

    // MARK: codex

    /// The link to the Codex app server. Runs until it is told to stop (SIGTERM or SIGINT on the
    /// Mac; Ctrl+C, its console closing or `codex --stop` on Windows). A second copy (for the same
    /// Context Guard folder) waits for the first to stop, so launchd has nothing to restart.
    static func runCodexLink(paths: Paths, env: [String: String], args: [String]) -> Never {
        #if os(Windows)
        if args.first == "--stop" {
            guard args.count == 1 else { fail(usage) }
            stopCodexLink(paths: paths)
        }
        #endif
        var options = CodexLink.Options()
        var verbose = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--only-cwd":
                guard i + 1 < args.count, !args[i + 1].isEmpty else { fail(usage) }
                options.onlyCwd = args[i + 1]
                i += 1
            case "--verbose":
                verbose = true
            default:
                fail(usage)
            }
            i += 1
        }
        CodexLinkService.run(paths: paths, env: env, options: options, verbose: verbose, fail: fail)
    }

    #if os(Windows)
    /// What the installer runs before replacing or removing the link: Windows has no signals, and
    /// deleting the link's task leaves it running.
    static func stopCodexLink(paths: Paths) -> Never {
        switch CodexLinkService.stop(paths: paths) {
        case .stopped: print("stopped the Codex link")
        case .notRunning: print("no Codex link is running")
        case .stillRunning: fail("the Codex link was asked to stop but is still running")
        }
        exit(0)
    }
    #endif

    // MARK: mod

    /// The mod's calls. Reads one JSON object on stdin, prints one on stdout; never fails loudly.
    static func runMod(paths: Paths, args: [String]) -> Never {
        Watchdog.start(seconds: 10)
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let decoder = JSONDecoder()
        let runner = ModRunner(paths: paths)
        var out: [String: Any]
        switch args.first {
        case "tick":
            guard let facts = try? decoder.decode(ModFacts.self, from: data) else { emit(["action": "none"]) }
            out = runner.tick(facts).json
        case "report":
            guard let report = try? decoder.decode(ModReport.self, from: data) else { emit(["again": false]) }
            out = ["again": runner.report(report)]
        case "turn":
            guard let turn = try? decoder.decode(ModTurn.self, from: data) else { emit([:]) }
            runner.turn(turn)
            out = [:]
        default:
            fail(usage)
        }
        emit(out)
    }

    static func emit(_ obj: [String: Any]) -> Never {
        if let json = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) {
            put(json + Data("\n".utf8), to: .standardOutput)
        }
        exit(0)
    }

    /// Writes a hook's answer. The tool that ran the hook may be gone by the time it answers (a
    /// held stop outlives a Cursor that quits), and FileHandle's older `write(_:)` raises on a
    /// closed pipe, which aborts the program; this way the answer is simply lost.
    static func put(_ data: Data, to handle: FileHandle) {
        try? handle.write(contentsOf: data)
    }

    // MARK: setup

    /// The installers run this once the program is in place, and `--uninstall` before removing it.
    static func setup(env: [String: String], args: [String]) {
        guard args.isEmpty || args == ["--uninstall"] else { fail(usage) }
        let settings = HookSetup.settingsFile(env)
        let file = PathRules.native(settings.path)
        do {
            let outcome = args.isEmpty
                ? try HookSetup.install(HookSetup.program(env), settings: settings)
                : try HookSetup.uninstall(settings: settings)
            switch outcome {
            case .updated(let backup?): print("updated \(file) (backup: \(PathRules.native(backup.path)))")
            case .updated(nil): print("updated \(file)")
            case .unchanged: print(args.isEmpty ? "\(file) already has Context Guard's hooks" : "no Context Guard hooks in \(file)")
            }
        } catch {
            fail("error: \(error)")
        }
    }

    // MARK: watch

    static func watch(paths: Paths, args: [String]) {
        guard args.count == 2, args[1] == "on" || args[1] == "off" else { fail(usage) }
        let target = session(paths: paths, prefix: args[0])
        do {
            try Mute.set(args[1] == "off", for: target.state, paths)
        } catch {
            fail("Couldn't \(args[1] == "off" ? "stop watching" : "watch") \(target.title): \(error.localizedDescription)")
        }
        // A Claude Code session's mark is its tab's; a Codex session's or Cursor chat's is its own.
        let until = target.host == .claude ? "its tab closes" : "it ends"
        print(args[1] == "on" ? "Watching \(target.title) again." : "Not watching \(target.title) until \(until).")
    }

    static func session(paths: Paths, prefix: String) -> SessionInfo {
        let sessions = SessionCatalog.load(paths, registry: FileRegistry(dir: paths.registryDir))
        let matches = sessions.filter { $0.id.hasPrefix(prefix) }
        guard matches.count == 1, let target = matches.first else {
            fail(matches.isEmpty ? "No session matches \(prefix)." : "\(prefix) matches \(matches.count) sessions; use more of the id.")
        }
        return target
    }

    // MARK: status

    static func status(paths: Paths, json: Bool) {
        let config = Config.load(paths)
        let sessions = SessionCatalog.load(paths, registry: FileRegistry(dir: paths.registryDir))
        if json {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let rows = sessions.map { StatusRow($0, config: config.resolved(for: $0.state)) }
            if let data = try? encoder.encode(rows) { print(String(decoding: data, as: UTF8.self)) }
            return
        }
        #if os(macOS)
        let cursorHooks = CursorHookSetup.isInstalled()
        #else
        let cursorHooks = false  // Cursor is guarded on the Mac only.
        #endif
        for line in StatusText.lines(config: config, sessions: sessions, link: CodexLinkStatus.load(paths),
                                     cursorHooks: cursorHooks) { print(line) }
    }

    struct StatusRow: Encodable {
        var sessionId: String
        /// `claude` or `codex`.
        var tool: String
        var title: String
        var tokens: Int
        /// The session's own window (Codex).
        var window: Int?
        /// Its thresholds: Codex's are shares of its window.
        var askAt: Int
        var laterAt: Int
        var reachableNow: Bool
        /// A terminal shows it (Codex; the Codex app, for its chats), as far as the link can tell.
        var attached: Bool?
        /// The link can only watch it (Codex): nothing asks about it or goes to it.
        var onlyWatching: Bool?
        /// Cursor: `app` or `cli`. Codex: `terminal` or `app`.
        var surface: String?
        var phase: String
        var effectivePhase: String
        var guarded: Bool
        var live: Bool
        var waiterAlive: Bool
        var cycle: Int
        var sentVia: String?
        var confirmedAt: Date?
        var lastCompaction: Compaction?
        var muted: Bool
        var askTimedOut: Bool?
        var followUp: FollowUp?

        init(_ s: SessionInfo, config: Config) {
            sessionId = s.id
            tool = s.host.rawValue
            title = s.title
            tokens = s.state.tokens
            window = s.state.window
            askAt = config.askAt
            laterAt = config.laterAt
            reachableNow = s.reachableNow
            attached = s.state.codex?.attached
            onlyWatching = s.state.codex?.onlyWatching
            switch s.host {
            case .cursor: surface = s.state.cursorChat?.runsIn.rawValue
            case .codex: surface = (s.state.codex?.surface ?? .terminal).rawValue
            case .claude: surface = nil
            }
            phase = s.state.phase.rawValue
            effectivePhase = s.effectivePhase.rawValue
            guarded = s.state.guarded
            live = s.isLive
            waiterAlive = s.waiterAlive
            cycle = s.state.cycle
            sentVia = s.state.sentVia?.rawValue
            confirmedAt = s.state.confirmedAt
            lastCompaction = s.state.lastCompaction
            muted = s.muted
            askTimedOut = s.state.askTimedOut
            followUp = s.state.followUp
        }
    }

    // MARK: answer

    static func answer(paths: Paths, args: [String]) {
        var source = Answer.Source.cli
        if args.count == 4, args[2] == "--source", let named = Answer.Source(rawValue: args[3]) { source = named }
        guard args.count == 2 || args.count == 4 && args[2] == "--source" && Answer.Source(rawValue: args[3]) != nil,
              let action = Answer.Action(rawValue: args[1]) else { fail(usage) }
        let target = session(paths: paths, prefix: args[0])
        do {
            try Answer(cycle: target.state.cycle, action: action, source: source, at: Date()).save(for: target.id, paths)
        } catch {
            fail("Couldn't save the answer: \(error.localizedDescription)")
        }
        print("Answered \(action.rawValue) for \(target.title).")
    }

    static func fail(_ message: String) -> Never {
        put(Data((message + "\n").utf8), to: .standardError)
        exit(1)
    }
}

/// Ends the program after `seconds` unless cancelled first. On the Mac `SIGALRM`; on Windows, which
/// has no alarm, a thread that sleeps that long.
enum Watchdog {
    #if os(Windows)
    private final class Armed: @unchecked Sendable {
        private let lock = NSLock()
        private var value = true
        var isOn: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func off() {
            lock.lock()
            value = false
            lock.unlock()
        }
    }

    nonisolated(unsafe) private static var armed: Armed?

    static func start(seconds: UInt32) {
        let a = Armed()
        armed = a
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: TimeInterval(seconds))
            if a.isOn { _exit(0) }
        }
    }

    static func cancel() { armed?.off() }
    #else
    static func start(seconds: UInt32) {
        signal(SIGALRM) { _ in _exit(0) }
        alarm(seconds)
    }

    static func cancel() { alarm(0) }
    #endif
}
