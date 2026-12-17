import AppKit
import ApplicationServices
import ContextGuardCore
import Foundation

/// Types into a chat in the Cursor app as you would, using Cursor's own Accessibility permission (it
/// runs inside Cursor's hook). Finds the chat's prompt box by Accessibility where the chat is open on
/// this screen (its panel in the Agents window, or its tab in an editor window; Cursor's chat links
/// open only cloud agents), checks it's empty, focuses it and posts key events to Cursor alone: all
/// in one go, then the app that was in front gets focus back. A chat whose editor tab is open but
/// behind another tab is brought to the front of its group for that, and the tab you had there comes
/// back after. The Agents window shows one chat of many: any other is opened from its sidebar or its
/// Search, and what you had there comes back after. A minimized window goes back to the Dock. Never
/// types over a draft, and never while you're using the computer or the screen is locked. In the
/// Agents window a chat is known by its id; in an editor window only by its name, so there a chat
/// that shares its name with another one Cursor lists isn't typed into. A `/summarize` alone in the
/// box is an earlier try's (or one you left there to compact): it's cleared, not kept as a draft.
struct CursorAppTyping: Sendable {
    var trusted: @Sendable () -> Bool = { AXIsProcessTrusted() }
    /// You've used no keyboard or mouse for this long.
    var idleNeeded: TimeInterval = 10
    /// Seconds since your last key press, click or mouse move.
    var idle: @Sendable () -> TimeInterval = CursorAppTyping.idleSeconds
    /// The screen is locked: Cursor's windows aren't there to look at.
    var locked: @Sendable () -> Bool = CursorAppTyping.screenLocked
    /// How many other chats Cursor lists under this chat's name (nil: can't tell).
    var namesakes: @Sendable (_ id: String, _ name: String) -> Int? = { CursorAppStore().namesakes(of: $0, named: $1) }
    /// A chat's name in Cursor's store.
    var nameNow: @Sendable (_ id: String) -> String? = { CursorAppStore().chat($0)?.name }
    private let leftToYou = LeftToYou()
    /// How long Cursor gets to start summarizing after Return.
    var startWait: TimeInterval = 12

    /// Looks for the chat only when typing could start: while you're using the computer, or the screen
    /// is locked, it waits without looking.
    func reach(_ chat: CursorChatRef) -> TypingReach {
        guard trusted() else { return .noPermission }
        guard let name = name(of: chat) else { return .unnamed }
        guard !locked() else { return .locked }
        guard idle() >= idleNeeded else { return .inUse }
        switch Session(pid: chat.pid).locate(chat: name, id: chat.id, namesakes: others(chat, name)) {
        case nil: return .notShown
        case .listed? where leftToYou.value: return .notShown
        case .some: return .ready
        }
    }

    /// The chat's name now: it may have been given one, or renamed, since its last turn.
    private func name(of chat: CursorChatRef) -> String? {
        (nameNow(chat.id) ?? chat.name).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The other chats Cursor lists under this one's name, counted when asked.
    private func others(_ chat: CursorChatRef, _ name: String) -> () -> Int? {
        { namesakes(chat.id, name) }
    }

    /// Cursor's command to summarize a chat.
    static let summarize = "/summarize"

    func compact(_ chat: CursorChatRef, started: @escaping @Sendable () -> Bool,
                 continueText: @escaping @Sendable () -> String?) -> CursorTypingResult {
        drive(chat) { s in
            // In one key event: the Agents window's slash menu takes focus from the box as soon as the
            // `/` opens it, and keys typed after that go to the menu, not the box.
            guard s.type(Self.summarize) else {
                s.clearBox(typed: Self.summarize)
                return .failed("Cursor didn't take the command text", reason: .typeCommand)
            }
            guard s.boxValue() == Self.summarize else {
                s.clearBox(typed: Self.summarize)
                return .failed("the command didn't reach the prompt box", reason: .verifyCommand)
            }
            guard let offer = s.summarizeOffered() else {
                s.clearBox(typed: Self.summarize)
                return .failed("Cursor didn't offer its Summarize command", reason: .offer)
            }
            // Return picks it: in the box, or on the menu's entry where the menu holds focus.
            if case .entry(let entry) = offer { s.entry = entry }
            guard s.key(Keys.returnKey) else {
                s.clearBox(typed: Self.summarize)
                return .failed("Cursor didn't let Summarize be picked", reason: .pick)
            }
            s.entry = nil
            // Editor windows start summarizing on that Return and empty the box. The Agents window's
            // menu only completes the command ("/summarize " in the box, which has focus again):
            // Return sends it.
            switch s.afterPick(started: started) {
            case .sent:
                break
            case .completed:
                guard s.key(Keys.returnKey) else {
                    s.clearBox(typed: Self.summarize)
                    return .failed("Cursor didn't let Summarize be sent", reason: .submit)
                }
            case .unclear:
                s.clearBox(typed: Self.summarize)
                return .failed("Cursor didn't take the Summarize command", reason: .accept)
            }
            let deadline = Date().addingTimeInterval(startWait)
            while !started() {
                guard Date() < deadline else { return .failed("Cursor didn't start summarizing", reason: .summaryTimeout) }
                usleep(250_000)
            }
            guard let text = continueText().map(CursorTerminalTyping.oneLine), !text.isEmpty else { return .compacted(continued: false) }
            // Cursor holds it until the summary is done.
            usleep(300_000)
            let failure = Self.submit(text, in: s)
            return .compacted(continued: failure == nil, failure: failure)
        }
    }

    private static func submit(_ line: String, in s: Session) -> CursorReason? {
        guard s.boxValue() == "" else { return .continueBox }
        let reason: CursorReason
        if !s.type(line) { reason = .typeContinue }
        else if s.boxValue() != line { reason = .verifyContinue }
        else if !s.key(Keys.returnKey) { reason = .submitContinue }
        else { return nil }
        s.clearBox(typed: line)
        return s.interrupted ? .interrupted : reason
    }

    func send(_ chat: CursorChatRef, text: String) -> CursorTypingResult {
        drive(chat) { s in
            if let reason = Self.submit(CursorTerminalTyping.oneLine(text), in: s) {
                return .failed("the text didn't land in Cursor's prompt box", reason: reason)
            }
            return .sent
        }
    }

    // MARK: - One activation

    private func drive(_ chat: CursorChatRef, _ body: (Session) -> CursorTypingResult) -> CursorTypingResult {
        guard trusted() else { return .failed("Context Guard can't use Cursor's Accessibility permission", reason: .noPermission) }
        guard !locked() else { return .notNow("the screen is locked", reason: .locked) }
        guard idle() >= idleNeeded else { return .notNow("you're using the computer", reason: .inUse) }
        guard let name = name(of: chat) else { return .failed("the chat has no name yet", reason: .unnamed) }
        guard let cursor = NSRunningApplication(processIdentifier: chat.pid) else { return .failed("Cursor isn't running", reason: .appExited) }
        let s = Session(pid: chat.pid, idle: idle)
        guard let place = s.locate(chat: name, id: chat.id, namesakes: others(chat, name)) else { return .notNow("the chat isn't open in Cursor", reason: .notFound) }
        if case .shown(_, let box) = place {
            s.box = box
            guard Self.emptyOrLeftover(s.boxValue()) else { return .draft }
        }

        let previous = Self.frontApp()
        defer { Self.handBack(previous, from: chat.pid) }
        // These run first, last one first: the tab you had in front comes back, then a window you had
        // in the Dock goes back there, while Cursor is still in front.
        let minimized = (Session.attr(place.window, kAXMinimizedAttribute) as? Bool) == true
        defer { if minimized, s.untouched() { AXUIElementSetAttributeValue(place.window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) } }
        var tabBack: AXUIElement?
        defer { if let tabBack, s.untouched() { AXUIElementPerformAction(tabBack, kAXPressAction as CFString) } }
        Self.bringForward(cursor)
        if minimized { AXUIElementSetAttributeValue(place.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        AXUIElementPerformAction(place.window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(place.window, kAXMainAttribute as CFString, kCFBooleanTrue)
        // What you had in the Agents window comes back, before the window and Cursor do.
        var shownBefore: [String] = []
        var opened = 0
        defer { if opened > 0, s.untouched() { s.goBack(to: shownBefore, in: place.window, opened: opened) } }
        if case .listed(let window, let rows, let search) = place {
            guard s.waitForFront() else { return .failed("Cursor didn't come to the front", reason: .activate) }
            shownBefore = Session.showing(window)
            s.box = s.open(chat.id, named: name, in: window, rows: rows, search: search, opened: &opened)
            if s.box == nil {
                if s.interrupted { return .notNow("you started using the computer", reason: .interrupted) }
                guard rows.isEmpty else { return .failed("Cursor didn't show the chat when it was picked in the sidebar", reason: .sidebar) }
                leftToYou.missed()
                return .notNow("the Agents window's Search doesn't have the chat", reason: .search)
            }
            guard Self.emptyOrLeftover(s.boxValue()) else {
                leftToYou.draft()
                return .draft
            }
        }
        if case .tab(let window, let tab) = place {
            let before = Session.selectedBeside(tab)
            guard AXUIElementPerformAction(tab, kAXPressAction as CFString) == .success else {
                return .failed("Cursor didn't bring the chat's tab to the front", reason: .selectTab)
            }
            tabBack = before
            let deadline = Date().addingTimeInterval(3)
            while true {
                if case .shown(let w, let box)? = s.locate(chat: name, id: chat.id, namesakes: others(chat, name)), CFEqual(w, window) {
                    s.box = box
                    break
                }
                guard Date() < deadline else { return .failed("Cursor didn't show the chat when its tab was picked", reason: .showTab) }
                usleep(150_000)
            }
            guard Self.emptyOrLeftover(s.boxValue()) else { return .draft }
        }
        guard let box = s.box else { return .failed("the chat's prompt box wasn't found", reason: .missingBox) }
        AXUIElementSetAttributeValue(box, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let deadline = Date().addingTimeInterval(3)
        while !s.stillHere() {
            if s.interrupted { return .notNow("you started using the computer", reason: .interrupted) }
            guard Date() < deadline else { return .failed("Cursor didn't put the chat's prompt box in focus", reason: .focus) }
            usleep(150_000)
            AXUIElementSetAttributeValue(box, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
        // Looked at again now it's in front: you may have typed in it a moment ago.
        if s.boxValue() == Self.summarize { s.clearBox(typed: Self.summarize) }
        guard s.boxValue() == "" else { return .draft }
        let result = body(s)
        if s.interrupted, case .failed = result { return .notNow("you started using the computer", reason: .interrupted) }
        return result
    }

    /// Whether an element's DOM id names the chat's tab in the Agents window
    /// ("tab-project-conversations-<chat id>").
    static func isTab(of chat: String, dom: String) -> Bool {
        Paths.isValidSessionID(chat) && dom.hasPrefix("tab-") && dom.hasSuffix("-" + chat)
    }

    /// The chat whose tab in the Agents window has this DOM id (`isTab`).
    static func chat(ofTab dom: String) -> String? {
        guard dom.hasPrefix("tab-"), let kind = dom.range(of: "-conversations-") else { return nil }
        let id = String(dom[kind.upperBound...])
        return Paths.isValidSessionID(id) ? id : nil
    }

    /// The box is empty, or holds only `/summarize`: left by an earlier try that couldn't pick it (or
    /// by you, to compact), so it's cleared rather than kept as a draft.
    static func emptyOrLeftover(_ value: String?) -> Bool {
        value == "" || value == summarize
    }

    /// Whether a slash menu entry names Cursor's Summarize command: its name first (the Agents window:
    /// "summarize Summarize this conversation"), or its description in either wording ("Summarize the
    /// conversation" in editor windows, "Summarize this conversation" in newer ones).
    static func namesSummarize(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = t.hasPrefix("/") ? String(t.dropFirst()) : t
        return name == "summarize" || name.hasPrefix("summarize ") || describesSummarize(text)
    }

    /// The command's description, as Cursor's slash menus have worded it.
    static func describesSummarize(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("summarize the conversation") || t.contains("summarize this conversation")
    }

    /// The app whose window is on top of the screen. Asked of the window server each time:
    /// `NSWorkspace.frontmostApplication` only changes while the main run loop runs, which a hook
    /// process's doesn't, so it keeps naming the app that was in front when first asked.
    static func frontApp() -> NSRunningApplication? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        if let top = windows.first(where: { ($0[kCGWindowLayer as String] as? Int) == 0 }),
           let pid = top[kCGWindowOwnerPID as String] as? Int32,
           let app = NSRunningApplication(processIdentifier: pid) {
            return app
        }
        return NSWorkspace.shared.frontmostApplication
    }

    /// Back to the app that was in front, unless that was Cursor.
    static func handBack(_ previous: NSRunningApplication?, from pid: pid_t) {
        guard let previous, previous.processIdentifier != pid, !previous.isTerminated else { return }
        bringForward(previous)
    }

    /// Through Launch Services, as `open` does: a background process's `activate()` is declined. By
    /// where the app is, never by its bundle id: Grok Build and a Cursor left beside it share one, and
    /// opening that can start the copy that isn't running.
    static func bringForward(_ app: NSRunningApplication) {
        if let at = app.bundleURL,
           Command.run(URL(fileURLWithPath: "/usr/bin/open"), openArguments(at), timeout: 5)?.status == 0 { return }
        app.activate()
    }

    static func openArguments(_ app: URL) -> [String] { ["-a", app.path] }

    /// Seconds since your last key press, click or mouse move (the hardware's, not posted events).
    static func idleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// The login window covers the screen: while it does, an app's Accessibility windows aren't its
    /// windows (each reads as the app itself).
    static func screenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true
    }

    /// Where the chat is open.
    enum Place {
        /// On screen: its prompt box, and the window it's in.
        case shown(window: AXUIElement, box: AXUIElement)
        /// Its tab in an editor window, behind another tab in the same group.
        case tab(window: AXUIElement, tab: AXUIElement)
        /// The Agents window shows something else: the rows under the chat's name in its sidebar, and
        /// its Search, which has the chats the sidebar leaves out (folded away, under More, or the
        /// sidebar is hidden). Neither says which chat it opens, but the chat it opened does
        /// (`Session.showing`).
        case listed(window: AXUIElement, rows: [AXUIElement], search: AXUIElement?)

        var window: AXUIElement {
            switch self {
            case .shown(let window, _), .tab(let window, _), .listed(let window, _, _): return window
            }
        }
    }

    /// When a chat the Agents window doesn't show isn't opened in it again: its Search didn't have the
    /// chat, twice, or there was a draft in the chat's box. Finding that out again would bring Cursor
    /// to the front each time, so the chat waits for you to open it.
    final class LeftToYou: @unchecked Sendable {
        private let lock = NSLock()
        private var misses = 0
        private var drafted = false
        var value: Bool { lock.lock(); defer { lock.unlock() }; return drafted || misses >= 2 }
        func missed() { lock.lock(); misses += 1; lock.unlock() }
        func draft() { lock.lock(); drafted = true; lock.unlock() }
    }

    enum Keys {
        static let returnKey: CGKeyCode = 36
        static let delete: CGKeyCode = 51
        static let escape: CGKeyCode = 53
        static let a: CGKeyCode = 0
        static let down: CGKeyCode = 125
        static let up: CGKeyCode = 126
    }

    /// How Cursor offers Summarize once `/summarize` is typed.
    enum SummarizeOffer {
        /// Its slash menu's entry, which takes focus from the box while the menu is open in the Agents
        /// window: Return picks it there.
        case entry(AXUIElement)
        /// Its description shows and the box keeps focus (editor windows): Return in the box picks it.
        case shown
    }

    /// What Return on the Summarize entry did.
    enum Picked {
        /// Cursor took the command: summarizing began, or the box emptied (editor windows).
        case sent
        /// It's completed in the box ("/summarize "), not sent (the Agents window).
        case completed
        /// Something else: the box holds other text, or lost focus.
        case unclear
    }

    /// Cursor's Accessibility tree, and key events posted to Cursor only.
    final class Session {
        let pid: pid_t
        let app: AXUIElement
        var box: AXUIElement?
        /// The Summarize entry of the box's slash menu, while Return is due to pick it: it may hold
        /// focus in the box's place.
        var entry: AXUIElement?
        /// You touched the keyboard or mouse after typing began: it stops there.
        private(set) var interrupted = false
        /// When Context Guard last posted a key, or this began. macOS counts the first key a process
        /// posts as input (backdated a little, and seen up to a second later): only input after the
        /// last key is yours.
        private var lastKey = Date()
        private let source = CGEventSource(stateID: .privateState)
        private let idle: () -> TimeInterval

        init(pid: pid_t, idle: @escaping () -> TimeInterval = CursorAppTyping.idleSeconds) {
            self.pid = pid
            self.idle = idle
            app = AXUIElementCreateApplication(pid)
            // Electron builds its tree only for a client that asks.
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }

        /// Where the chat is open in this screen's Cursor windows: on screen, its tab in the Agents
        /// window (which carries the chat's id: the box is in the same panel), the Agents window's
        /// panel for it (a group named after it, holding the box) or its selected tab in an editor
        /// window (described "<name>, Chat Editors…"; the box is in the same editor group); or its
        /// tab behind another one. On screen comes first, then the front window. A place found by the
        /// chat's id is surely the chat; which of those found by its name is the chat is `pick`'s. A
        /// window on another desktop isn't in Cursor's windows.
        func locate(chat name: String, id: String, namesakes: () -> Int?) -> Place? {
            var shown: [Place] = []
            var behind: [Place] = []
            var exactShown: [Place] = []
            var exactBehind: [Place] = []
            var listed: Place?
            for window in windows() {
                var boxes: [AXUIElement] = []
                var groups: [AXUIElement] = []
                var tabs: [AXUIElement] = []
                var exactTabs: [AXUIElement] = []
                var agents = false
                var rows: [AXUIElement] = []
                var search: AXUIElement?
                var seen = 0
                func walk(_ e: AXUIElement, _ depth: Int) {
                    seen += 1
                    guard seen < 20_000, depth < 90 else { return }
                    let role = Self.string(e, kAXRoleAttribute)
                    let title = Self.string(e, kAXTitleAttribute), desc = Self.string(e, kAXDescriptionAttribute)
                    switch role {
                    case "AXTextArea" where Self.label(e).hasPrefix("Prompt"):
                        boxes.append(e)
                        return
                    case "AXRadioButton" where CursorAppTyping.isTab(of: id, dom: Self.string(e, "AXDOMIdentifier")):
                        if Self.selected(e) {
                            exactTabs.append(e)
                        } else {
                            exactBehind.append(.tab(window: window, tab: e))
                        }
                    case "AXGroup" where title == name || desc == name:
                        groups.append(e)
                    case "AXRadioButton" where title == name || desc == name || desc.hasPrefix(name + ", Chat Editors"):
                        if Self.selected(e) {
                            tabs.append(e)
                        } else if desc.hasPrefix(name + ", Chat Editors") {
                            behind.append(.tab(window: window, tab: e))
                        }
                    default:
                        break
                    }
                    // The transcript holds most of the window and never a prompt box.
                    if title == "Chat transcript" || desc == "Chat transcript" { return }
                    if Self.string(e, "AXDOMIdentifier") == Self.sidebar {
                        agents = true
                        rows = Self.rows(named: name, in: e)
                    }
                    // Where the sidebar's Search and Show Sidebar are while it's hidden.
                    if role == "AXButton", desc == "Show Sidebar" { agents = true }
                    if role == "AXButton", desc == "Search", search == nil { search = e }
                    for k in Self.children(e) { walk(k, depth + 1) }
                }
                walk(window, 0)
                if agents, listed == nil, !rows.isEmpty || search != nil {
                    listed = .listed(window: window, rows: rows, search: search)
                }
                guard !boxes.isEmpty else { continue }
                let chains = boxes.map { (box: $0, up: Self.ancestors($0)) }
                func holding(_ a: AXUIElement) -> [AXUIElement] {
                    chains.filter { $0.up.contains { CFEqual($0, a) } }.map(\.box)
                }
                func add(_ box: AXUIElement, to places: inout [Place]) {
                    guard !places.contains(where: { if case .shown(_, let b) = $0 { return CFEqual(b, box) }; return false }) else { return }
                    places.append(.shown(window: window, box: box))
                }
                /// The box in the nearest part enclosing a selected tab that has one.
                func box(beside tab: AXUIElement) -> AXUIElement? {
                    for a in Self.ancestors(tab).prefix(12) {
                        let inside = holding(a)
                        if inside.isEmpty { continue }
                        return inside.count == 1 ? inside[0] : nil
                    }
                    return nil
                }
                for t in exactTabs {
                    if let b = box(beside: t) { add(b, to: &exactShown) }
                }
                // A group named after the chat must hold the box itself (a tab's label is a group too).
                for g in groups {
                    let inside = holding(g)
                    if inside.count == 1 { add(inside[0], to: &shown) }
                }
                for t in tabs {
                    if let b = box(beside: t) { add(b, to: &shown) }
                }
            }
            if let exact = (exactShown + exactBehind).first { return exact }
            return Self.pick(shown + behind, namesakes: namesakes) ?? listed
        }

        /// The DOM id of the Agents window's list of chats.
        static let sidebar = "glass-sidebar"

        /// The rows of the sidebar's lists that go by `name`: toggle buttons, or plain buttons before
        /// Cursor 3.35. The lists' headings (a project's folds its list) are outside them.
        static func rows(named name: String, in sidebar: AXUIElement) -> [AXUIElement] {
            var out: [AXUIElement] = []
            func walk(_ e: AXUIElement, _ depth: Int, inList: Bool) {
                guard depth < 60 else { return }
                let role = string(e, kAXRoleAttribute)
                if inList, role == "AXCheckBox" || role == "AXButton" {
                    if string(e, kAXTitleAttribute) == name { out.append(e) }
                    return
                }
                for k in children(e) { walk(k, depth + 1, inList: inList || role == "AXList") }
            }
            walk(sidebar, 0, inList: false)
            return out
        }

        /// The ids of the chats the Agents window shows (several when it's split), by their selected tabs.
        /// Empty: something else, such as a new chat's page.
        static func showing(_ window: AXUIElement) -> [String] {
            var found: [String] = []
            var seen = 0
            func walk(_ e: AXUIElement, _ depth: Int) {
                seen += 1
                guard seen < 20_000, depth < 90 else { return }
                if string(e, kAXRoleAttribute) == "AXRadioButton" {
                    if selected(e), let id = CursorAppTyping.chat(ofTab: string(e, "AXDOMIdentifier")) { found.append(id) }
                    return
                }
                // The sidebar, the files beside the chat and the transcript: most of the window, no chat tabs.
                if string(e, "AXDOMIdentifier") == sidebar || string(e, kAXSubroleAttribute) == "AXLandmarkComplementary"
                    || string(e, kAXTitleAttribute) == "Chat transcript" || string(e, kAXDescriptionAttribute) == "Chat transcript" { return }
                for k in children(e) { walk(k, depth + 1) }
            }
            walk(window, 0)
            return found
        }

        /// The first of the places showing a chat's name, if it's surely that chat. Another chat Cursor
        /// lists under the name could be any of them, so with one there's none to type into; with none,
        /// each place is the chat (open twice). Not knowing (no list to count in), only one place is.
        static func pick<P>(_ places: [P], namesakes: () -> Int?) -> P? {
            guard let first = places.first else { return nil }
            switch namesakes() {
            case 0?: return first
            case nil: return places.count == 1 ? first : nil
            default: return nil
            }
        }

        /// Opens the chat in the Agents window, by a row of its sidebar or else its Search, and gives its
        /// prompt box. What opens is told by its tab's id: another chat by that name isn't it, and the
        /// next one is tried. `opened` counts the chats it opened, for `goBack`.
        func open(_ id: String, named name: String, in window: AXUIElement, rows: [AXUIElement], search: AXUIElement?,
                  opened: inout Int) -> AXUIElement? {
            for row in rows {
                guard untouched() else { return nil }
                let before = Self.showing(window)
                guard AXUIElementPerformAction(row, kAXPressAction as CFString) == .success else { continue }
                if let box = boxOnceOpen(id, in: window, before: before, opened: &opened) { return box }
            }
            guard let search else { return nil }
            var nth = 0
            while untouched() {
                let before = Self.showing(window)
                guard pickInSearch(name, nth: nth, in: window, button: search) else { return nil }
                if let box = boxOnceOpen(id, in: window, before: before, opened: &opened) { return box }
                nth += 1
            }
            return nil
        }

        /// The chat's prompt box, once the Agents window shows the chat. nil: it shows another chat, or
        /// nothing new came up.
        private func boxOnceOpen(_ id: String, in window: AXUIElement, before: [String], opened: inout Int) -> AXUIElement? {
            var counted = false
            let deadline = Date().addingTimeInterval(4)
            while Date() < deadline {
                let now = Self.showing(window)
                if now != before, !now.isEmpty {
                    if !counted { opened += 1 }
                    counted = true
                    guard now.contains(id) else { return nil }
                    if case .shown(let w, let box)? = locate(chat: "", id: id, namesakes: { nil }), CFEqual(w, window) { return box }
                }
                usleep(100_000)
            }
            return nil
        }

        /// Opens the Agents window's Search, types the name and picks the `nth` chat that goes by it. The
        /// Search has the keyboard itself, so it needs Cursor in front. false: there's none (and the
        /// Search is closed again).
        private func pickInSearch(_ name: String, nth: Int, in window: AXUIElement, button: AXUIElement) -> Bool {
            guard untouched(), AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { return false }
            let deadline = Date().addingTimeInterval(5)
            // The results are drawn again with each change, and for a moment nothing has the focus.
            func ready(by: Date) -> Bool {
                while !searchHasFocus() {
                    guard Date() < by else { return false }
                    usleep(50_000)
                }
                return true
            }
            func close() -> Bool {
                if ready(by: Date().addingTimeInterval(1)) { post(Keys.escape) }
                usleep(300_000)
                return false
            }
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ready(by: deadline), post(text: name, while: { ready(by: deadline) }) else { return close() }
            // The arrow keys move the focus through the results, which are looked at afresh each time.
            while Date() < deadline {
                usleep(80_000)
                guard untouched() else { return close() }
                let results = searchResults(in: window, named: name)
                guard results.typed == name, results.chats.count > nth, searchHasFocus(),
                      let focused = Self.attr(app, kAXFocusedUIElementAttribute),
                      let at = results.all.firstIndex(where: { CFEqual($0, focused) }) else { continue }
                let to = results.chats[nth]
                if at == to {
                    post(Keys.returnKey)
                    return true
                }
                post(at < to ? Keys.down : Keys.up)
            }
            return close()
        }

        /// What's in the open Search: the text typed, every result in order, and which of them are chats
        /// going by `name`.
        private func searchResults(in window: AXUIElement, named name: String) -> (typed: String, all: [AXUIElement], chats: [Int]) {
            var typed = "", all: [AXUIElement] = [], chats: [Int] = []
            func walk(_ e: AXUIElement, _ depth: Int, inSearch: Bool, inChats: Bool) {
                guard depth < 90 else { return }
                let role = Self.string(e, kAXRoleAttribute), desc = Self.string(e, kAXDescriptionAttribute)
                if inSearch, role == "AXComboBox" {
                    typed = Self.string(e, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
                    return
                }
                if inSearch, role == "AXMenuItem" {
                    if inChats, Self.string(e, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines) == name { chats.append(all.count) }
                    all.append(e)
                    return
                }
                if !inSearch, Self.string(e, "AXDOMIdentifier") == Self.sidebar || desc == "Chat transcript" { return }
                let here = inSearch || desc == Self.search
                for k in Self.children(e) { walk(k, depth + 1, inSearch: here, inChats: inChats || (here && desc == "Chats")) }
            }
            walk(window, 0, inSearch: false, inChats: false)
            return (typed, all, chats)
        }

        /// What the Agents window calls its Search once it's open.
        static let search = "Command palette"

        /// Cursor is in front and its Search has the keyboard.
        private func searchHasFocus() -> Bool {
            guard (Self.attr(app, kAXFrontmostAttribute) as? Bool) == true,
                  let focused = Self.attr(app, kAXFocusedUIElementAttribute).map({ $0 as! AXUIElement }) else { return false }
            return Self.ancestors(focused).contains { Self.string($0, kAXDescriptionAttribute) == Self.search }
        }

        /// Shows again what the Agents window showed before `opened` chats were opened in it: back that
        /// many steps, and no further than the chat it was.
        func goBack(to before: [String], in window: AXUIElement, opened: Int) {
            for _ in 0..<opened {
                let now = Self.showing(window)
                guard now != before, untouched(), let back = Self.button("Go Back", in: window),
                      AXUIElementPerformAction(back, kAXPressAction as CFString) == .success else { return }
                let deadline = Date().addingTimeInterval(2)
                while Date() < deadline, Self.showing(window) == now { usleep(100_000) }
            }
        }

        /// The first button described so.
        static func button(_ described: String, in window: AXUIElement) -> AXUIElement? {
            var seen = 0
            func walk(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
                seen += 1
                guard seen < 20_000, depth < 90 else { return nil }
                if string(e, kAXRoleAttribute) == "AXButton", string(e, kAXDescriptionAttribute) == described { return e }
                if string(e, kAXDescriptionAttribute) == "Chat transcript" { return nil }
                for k in children(e) { if let found = walk(k, depth + 1) { return found } }
                return nil
            }
            return walk(window, 0)
        }

        /// The app's windows, without the stand-ins a locked screen gives.
        func windows() -> [AXUIElement] {
            (Self.attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter { Self.string($0, kAXRoleAttribute) == "AXWindow" }
        }

        /// The tab in front of `tab`'s group, other than `tab` (its tab bar holds both).
        static func selectedBeside(_ tab: AXUIElement) -> AXUIElement? {
            for bar in ancestors(tab).prefix(3) {
                let tabs = children(bar).filter { string($0, kAXRoleAttribute) == "AXRadioButton" }
                guard tabs.count > 1 else { continue }
                return tabs.first { !CFEqual($0, tab) && selected($0) }
            }
            return nil
        }

        static func selected(_ e: AXUIElement) -> Bool { (attr(e, kAXValueAttribute) as? NSNumber)?.intValue == 1 }

        /// The box's text, trimmed (an empty box reads as a line break).
        func boxValue() -> String? {
            guard let box else { return nil }
            return Self.string(box, kAXValueAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// How the focused window offers Summarize, if it does: an entry of a slash menu that names the
        /// command, or its description somewhere outside the chat's transcript (which can quote it).
        func summarizeOffered() -> SummarizeOffer? {
            usleep(400_000)
            guard let window = Self.attr(app, kAXFocusedWindowAttribute).map({ $0 as! AXUIElement }) else { return nil }
            var seen = 0
            var shown = false
            func walk(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
                seen += 1
                guard seen < 8_000, depth < 80 else { return nil }
                if Self.string(e, kAXTitleAttribute) == "Chat transcript" || Self.string(e, kAXDescriptionAttribute) == "Chat transcript" {
                    return nil
                }
                let text = [Self.label(e), String(Self.string(e, kAXValueAttribute).prefix(400))]
                if Self.string(e, kAXRoleAttribute) == "AXMenuItem", text.contains(where: CursorAppTyping.namesSummarize) { return e }
                if text.contains(where: CursorAppTyping.describesSummarize) { shown = true }
                for k in Self.children(e) { if let found = walk(k, depth + 1) { return found } }
                return nil
            }
            if let entry = walk(window, 0) { return .entry(entry) }
            return shown ? .shown : nil
        }

        /// What Return on the Summarize entry did, once Cursor has had a moment: sent it (summarizing
        /// began, or the box emptied), or completed the command in the box, which has focus again.
        func afterPick(started: () -> Bool, wait: TimeInterval = 1.5) -> Picked {
            let deadline = Date().addingTimeInterval(wait)
            while Date() < deadline {
                if started() || boxValue() == "" { return .sent }
                usleep(100_000)
            }
            return boxValue() == CursorAppTyping.summarize && stillHere() ? .completed : .unclear
        }

        /// Types `text`, `chunk` characters per key event. Only while Cursor is in front and the box
        /// still has focus.
        @discardableResult
        func type(_ text: String, chunk: Int = 20) -> Bool {
            guard stillHere(), post(text: text, chunk: chunk) else { return false }
            usleep(300_000)
            // A slash menu the text opened may hold focus now: the box still has the text.
            return untouched() && (inFront() || menuHasFocus())
        }

        /// Posts `text` as key events, for as long as `going`.
        private func post(text: String, chunk: Int = 20, while going: () -> Bool = { true }) -> Bool {
            var units = Array(text.utf16)[...]
            while !units.isEmpty {
                guard untouched(), going() else { return false }
                let piece = Array(units.prefix(chunk))
                units = units.dropFirst(piece.count)
                for down in [true, false] {
                    guard let ev = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { return false }
                    ev.keyboardSetUnicodeString(stringLength: piece.count, unicodeString: piece)
                    ev.postToPid(pid)
                    lastKey = Date()
                    usleep(12_000)
                }
            }
            return true
        }

        /// Posts the key if it would reach the box (or the entry due to be picked): false if not.
        @discardableResult
        func key(_ code: CGKeyCode, flags: CGEventFlags = [], evenIfYouAreBack: Bool = false) -> Bool {
            guard evenIfYouAreBack ? inFront() : stillHere() else { return false }
            post(code, flags: flags)
            return true
        }

        private func post(_ code: CGKeyCode, flags: CGEventFlags = []) {
            for down in [true, false] {
                guard let ev = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
                ev.flags = flags
                ev.postToPid(pid)
                lastKey = Date()
                usleep(12_000)
            }
        }

        /// Takes back what Context Guard typed (the box was empty before it did), but only while the
        /// box holds nothing else: what you typed stays. A slash menu holding focus is closed first
        /// (Escape), which gives the box focus back.
        func clearBox(typed: String) {
            guard let v = boxValue(), !v.isEmpty, typed.hasPrefix(v) else { return }
            entry = nil
            if menuHasFocus() {
                post(Keys.escape)
                usleep(200_000)
            }
            key(Keys.a, flags: .maskCommand, evenIfYouAreBack: true)
            usleep(100_000)
            guard boxValue().map({ typed.hasPrefix($0) }) == true else { return }
            key(Keys.delete, evenIfYouAreBack: true)
            usleep(200_000)
        }

        /// Waits for Cursor to come to the front, as it was asked to.
        func waitForFront(_ wait: TimeInterval = 3) -> Bool {
            let deadline = Date().addingTimeInterval(wait)
            while (Self.attr(app, kAXFrontmostAttribute) as? Bool) != true {
                guard Date() < deadline, untouched() else { return false }
                usleep(100_000)
            }
            return true
        }

        /// Cursor is in front and the box has focus, or the Summarize entry due to be picked does. Both
        /// asked of Cursor itself.
        func inFront() -> Bool {
            guard (Self.attr(app, kAXFrontmostAttribute) as? Bool) == true, let box,
                  let focused = Self.attr(app, kAXFocusedUIElementAttribute) else { return false }
            return CFEqual(focused, box) || entry.map { CFEqual(focused, $0) } == true
        }

        /// Cursor is in front, and an entry of a menu in the box's window has focus: a slash menu the
        /// box opened (Cursor's other menus close once it loses focus, as it does to Context Guard).
        func menuHasFocus() -> Bool {
            guard (Self.attr(app, kAXFrontmostAttribute) as? Bool) == true, let box,
                  let focused = Self.attr(app, kAXFocusedUIElementAttribute).map({ $0 as! AXUIElement }),
                  Self.string(focused, kAXRoleAttribute) == "AXMenuItem",
                  let mine = Self.attr(box, kAXWindowAttribute), let its = Self.attr(focused, kAXWindowAttribute) else { return false }
            return CFEqual(mine, its)
        }

        /// Cursor is in front, the box has focus and you haven't touched anything since this began:
        /// keys go nowhere else, and never mix with yours.
        func stillHere() -> Bool {
            return untouched() && inFront()
        }

        /// You haven't touched the keyboard or mouse since this began: asked before each key, so input
        /// between two of Context Guard's keys isn't taken for its own.
        func untouched() -> Bool {
            if idle() + 0.1 < Date().timeIntervalSince(lastKey) { interrupted = true }
            return !interrupted
        }

        static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
            var v: AnyObject?
            return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
        }

        static func string(_ e: AXUIElement, _ name: String) -> String { (attr(e, name) as? String) ?? "" }

        static func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }

        /// Its parent, its parent's parent, and so on up to the window.
        static func ancestors(_ e: AXUIElement) -> [AXUIElement] {
            var out: [AXUIElement] = []
            var cur = attr(e, kAXParentAttribute).map { $0 as! AXUIElement }
            while let c = cur, out.count < 120 {
                out.append(c)
                if string(c, kAXRoleAttribute) == "AXWindow" { break }
                cur = attr(c, kAXParentAttribute).map { $0 as! AXUIElement }
            }
            return out
        }

        /// Title, description and placeholder, as one line.
        static func label(_ e: AXUIElement) -> String {
            [string(e, kAXTitleAttribute), string(e, kAXDescriptionAttribute), string(e, kAXPlaceholderValueAttribute)]
                .filter { !$0.isEmpty }.joined(separator: " | ")
        }
    }
}
