import Foundation
#if os(macOS)
import Darwin
#endif

/// Codes only. Never derive a code from a window label, error message or model output.
public enum CursorReason: String, Codable, Sendable {
    case unrecognized, helper, unguarded, disabled, muted, stale, unconfirmed, replaced, cutShort
    case sessionBusy, stateUnavailable, stateWrite, timeout, appExited, newTurn, archived, deleted, closed
    case betweenTurns, midTurn, auto, manual, quiet, noTranscript, noConversation, judgePending, retryJudge
    case judgeFailed, invalidVerdict, missingCLI, signedOut, judgeTimeout, judgeError
    case noPermission, unnamed, locked, inUse, typingBusy, notFound, draft, cooldown, noTerminal, summaryStop
    case activate, sidebar, search, selectTab, showTab, missingBox, focus, interrupted
    case typeCommand, verifyCommand, offer, pick, submit, accept, summaryTimeout
    case continueBox, typeContinue, verifyContinue, submitContinue, typingFailed
    case readPane, promptMissing, terminalInput, terminalReturn, compactLimit, continueLimit, judgeLimit
    case tookOver, working, needsUser, earlySummary
}

/// A line can only contain a short validated identifier, enums, numbers and a timestamp.
struct CursorLog: Sendable {
    enum Event: String, Encodable {
        case hookStart, hookEnd, holding, asked, sent, confirmed, followUpStarted, skipped
        case judging, judged, waiting, typing, typingFailed, summaryStarted, compacted, continued, gaveUp
    }

    private struct Line: Encodable {
        let time: Date
        let chat: String
        let event: Event
        let hook: CursorEvent?
        let reason: CursorReason?
        let stage: FollowUp.Stage?
        let verdict: FollowUp.Verdict?
        let count: Int?
        let seconds: Int?
    }

    static let maxBytes = 1 << 20
    let paths: Paths
    let id: String

    func record(_ event: Event, hook: CursorEvent? = nil, reason: CursorReason? = nil,
                stage: FollowUp.Stage? = nil, verdict: FollowUp.Verdict? = nil,
                count: Int? = nil, seconds: TimeInterval? = nil) {
        #if os(macOS)
        guard Paths.isValidSessionID(id) else { return }
        let line = Line(time: Date(), chat: String(id.prefix(8)), event: event, hook: hook,
                        reason: reason, stage: stage, verdict: verdict, count: count,
                        seconds: seconds.flatMap { Int(exactly: $0.rounded(.down)) })
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // The same order on every line, so the file can be read down the page.
        encoder.outputFormatting = .sortedKeys
        guard var data = try? encoder.encode(line) else { return }
        data.append(10)
        append(data)
        #endif
    }

    #if os(macOS)
    /// Shared for a single append, exclusive for rotation. Never wait for a stuck writer.
    /// After upgrading the lock, open and check the current file again in case another writer rotated.
    private func append(_ data: Data) {
        let flags = O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC | O_CREAT
        let lock = open(paths.cursorLogLock.path, flags | O_RDWR, 0o600)
        guard lock >= 0 else { return }
        defer { close(lock) }
        guard flock(lock, LOCK_SH | LOCK_NB) == 0 else { return }
        let url = paths.cursorLog
        var exclusive = false
        while true {
            let fd = open(url.path, flags | O_WRONLY | O_APPEND, 0o600)
            guard fd >= 0 else { return }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
                  info.st_uid == geteuid(), info.st_mode & 0o777 == 0o600 || fchmod(fd, 0o600) == 0 else { return }
            if info.st_size <= Self.maxBytes - data.count {
                data.withUnsafeBytes { bytes in
                    _ = Darwin.write(fd, bytes.baseAddress, bytes.count)
                }
                return
            }
            if exclusive {
                guard rename(url.path, url.appendingPathExtension("1").path) == 0 else { return }
            } else {
                guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return }
                exclusive = true
            }
        }
    }
    #endif
}

extension CursorLog {
    /// Compare committed state so repeated polls of the same obstacle stay silent.
    func changes(from old: SessionState, to s: SessionState, now: Date, watched: Bool = true, enabled: Bool = true) {
        if s.phase == .asking, old.phase != .asking { record(.asked) }
        if s.phase == .sent, s.sentNonce != old.sentNonce {
            record(.sent, reason: s.sentVia == .step ? .midTurn : .betweenTurns)
        }
        if s.confirmedAt != nil, old.confirmedAt == nil {
            record(.confirmed, seconds: s.sentAt.map { now.timeIntervalSince($0) })
        }
        if old.phase == .sent, old.confirmedAt == nil, s.phase == .queued { record(.skipped, reason: .unconfirmed) }
        if old.awaitingCompactionRecord, !s.awaitingCompactionRecord, s.lastCompaction?.postTokens != nil {
            record(.compacted, stage: s.followUp?.stage)
        }
        guard let f = s.followUp else { return }
        if f.nonce != old.followUp?.nonce {
            record(.followUpStarted, stage: f.stage, seconds: s.confirmedAt.map { now.timeIntervalSince($0) })
        }
        if let reason = s.cursorChat?.waitReason, reason != old.cursorChat?.waitReason {
            record(.waiting, reason: reason, stage: f.stage)
        }
        guard f.stage != old.followUp?.stage else { return }
        switch f.stage {
        case .failed:
            if f.continueFailures >= Compactor.maxContinueFailures {
                record(.gaveUp, reason: .continueLimit, stage: f.stage, count: f.continueFailures)
            } else if f.judgeFailures >= Compactor.maxJudgeFailures {
                record(.gaveUp, reason: .judgeLimit, stage: f.stage, count: f.judgeFailures)
            } else {
                record(.gaveUp, reason: .compactLimit, stage: f.stage, count: f.compactAttempts)
            }
        case .stopped:
            let reason: CursorReason
            if s.lastCompaction != old.lastCompaction { reason = .earlySummary }
            else if !s.guarded { reason = .unguarded }
            else if !enabled { reason = .disabled }
            else if !watched { reason = .muted }
            else { reason = .replaced }
            record(.gaveUp, reason: reason, stage: f.stage)
        case .tookOver: record(.skipped, reason: .tookOver, stage: f.stage)
        case .yours: record(.skipped, reason: s.cursorChat?.waitReason, stage: f.stage)
        default: break
        }
    }
}

extension TypingReach {
    var reason: CursorReason? {
        switch self {
        case .ready: return nil
        case .notNow, .inUse: return .inUse
        case .locked: return .locked
        case .noPermission: return .noPermission
        case .unnamed: return .unnamed
        case .notShown: return .notFound
        case .never: return .noTerminal
        }
    }
}

extension CursorRunner {
    static func waitReason(_ s: SessionState, look: SessionLook, obstacle: CursorReason?, now: Date) -> CursorReason? {
        guard let f = s.followUp, f.isActive else { return nil }
        if f.stage == .compacting { return nil }
        if !look.quiet { return .quiet }
        if f.stage == .continuing { return obstacle }
        if f.judgeAskedAt != nil { return .judgePending }
        if let next = f.nextJudgeAt, next > now { return .retryJudge }
        guard look.transcriptSize != nil else { return .noTranscript }
        guard let conversation = look.conversation, conversation.after == f.nonce, conversation.mark > 0 else {
            return .noConversation
        }
        if f.verdict == .working { return .working }
        if f.verdict == .needsUser { return .needsUser }
        if look.draft { return .draft }
        return obstacle
    }
}
