import ContextGuardCore
@testable import ContextGuardCursor
import XCTest

final class CursorAppTypingTests: XCTestCase {
    func pick(_ places: [String], namesakes: Int?) -> String? {
        CursorAppTyping.Session.pick(places, namesakes: { namesakes })
    }

    /// Grok Build is the Cursor app renamed: Settings names it as Finder and System Settings do.
    func testTheAppIsNamedAsItsBundleIs() {
        XCTAssertEqual(CursorApp.name(at: URL(fileURLWithPath: "/Applications/Grok Build.app")), "Grok Build")
        XCTAssertEqual(CursorApp.name(at: URL(fileURLWithPath: "/Users/demo/Applications/Cursor.app")), "Cursor")
        XCTAssertEqual(CursorApp.name(at: nil), "Cursor")
    }

    func testTypesOnlyWhereTheChatSurelyIs() {
        XCTAssertNil(pick([], namesakes: 0), "not open")
        XCTAssertEqual(pick(["panel"], namesakes: 0), "panel")
        XCTAssertEqual(pick(["panel", "tab"], namesakes: 0), "panel", "one chat open twice")

        XCTAssertNil(pick(["tab"], namesakes: 1), "it could be the other chat by that name")
        XCTAssertNil(pick(["panel", "tab"], namesakes: 2))

        XCTAssertEqual(pick(["panel"], namesakes: nil), "panel", "no list to count in: one place is the chat")
        XCTAssertNil(pick(["panel", "tab"], namesakes: nil), "no list to count in: two could be two chats")
    }

    func testCountsOtherChatsOnlyWhenTheChatShows() {
        var counted = 0
        XCTAssertNil(CursorAppTyping.Session.pick([String](), namesakes: { counted += 1; return 0 }))
        XCTAssertEqual(counted, 0)
    }

    func testKnowsSummarizeInEachSlashMenu() {
        XCTAssertTrue(CursorAppTyping.namesSummarize("summarize Summarize this conversation"), "the Agents window's entry")
        XCTAssertTrue(CursorAppTyping.namesSummarize("/summarize"))
        XCTAssertTrue(CursorAppTyping.namesSummarize("Summarize"))
        XCTAssertTrue(CursorAppTyping.namesSummarize("Summarize the conversation"), "an editor window's entry")
        XCTAssertFalse(CursorAppTyping.namesSummarize("summarize-pr Summarize a pull request"), "another command")
        XCTAssertFalse(CursorAppTyping.namesSummarize("review Review the changes"))

        XCTAssertTrue(CursorAppTyping.describesSummarize("Summarize the conversation"))
        XCTAssertTrue(CursorAppTyping.describesSummarize("Summarize this conversation"))
        XCTAssertFalse(CursorAppTyping.describesSummarize("Summarize"))
    }

    func testOnlyAnEmptyBoxOrALeftoverSummarizeIsTypedInto() {
        XCTAssertTrue(CursorAppTyping.emptyOrLeftover(""))
        XCTAssertTrue(CursorAppTyping.emptyOrLeftover("/summarize"), "left by an earlier try")
        XCTAssertFalse(CursorAppTyping.emptyOrLeftover("/summ"), "you may be typing it")
        XCTAssertFalse(CursorAppTyping.emptyOrLeftover("fix the tests"), "your draft")
        XCTAssertFalse(CursorAppTyping.emptyOrLeftover(nil), "no box")
    }

    func testFindsAChatsAgentsWindowTabByItsId() {
        let id = "5c100b07-c658-48df-b16c-9316422ab595"
        XCTAssertTrue(CursorAppTyping.isTab(of: id, dom: "tab-project-conversations-" + id))
        XCTAssertFalse(CursorAppTyping.isTab(of: id, dom: "tabpanel-project-conversations-" + id), "the panel is empty: the tab leads to the box")
        XCTAssertFalse(CursorAppTyping.isTab(of: id, dom: "tab-project-conversations-1" + id), "another chat's id ending the same way")
        XCTAssertFalse(CursorAppTyping.isTab(of: id, dom: "tab-editor-panel-group-stable-diff"))
        XCTAssertFalse(CursorAppTyping.isTab(of: "", dom: "tab-project-conversations-"))
    }

    /// Which chat a sidebar row or a search result opened is told by the tab that came up.
    func testTellsWhichChatTheAgentsWindowShows() {
        let id = "5c100b07-c658-48df-b16c-9316422ab595"
        XCTAssertEqual(CursorAppTyping.chat(ofTab: "tab-project-conversations-" + id), id)
        XCTAssertEqual(CursorAppTyping.chat(ofTab: "tab-project-conversations-bc-" + id), "bc-" + id, "a cloud agent's")
        XCTAssertNil(CursorAppTyping.chat(ofTab: "tab-editor-panel-group-stable-diff"))
        XCTAssertNil(CursorAppTyping.chat(ofTab: "tabpanel-project-conversations-" + id))
        XCTAssertNil(CursorAppTyping.chat(ofTab: "tab-project-conversations-"))
        XCTAssertNil(CursorAppTyping.chat(ofTab: ""))
    }

    /// Grok Build and a Cursor left beside it have one bundle id: opening by it can start the other.
    func testAnAppIsBroughtForwardByWhereItIs() {
        let app = URL(fileURLWithPath: "/Applications/Grok Build.app", isDirectory: true)
        XCTAssertEqual(CursorAppTyping.openArguments(app), ["-a", "/Applications/Grok Build.app"])
    }
}

extension CursorAppTypingTests {
    func testReachDistinguishesPermissionLockAndInputWithoutTouchingAWindow() {
        let chat = CursorChatRef(id: "chat", name: "sample", pid: 0)
        var app = CursorAppTyping()
        app.nameNow = { _ in nil }
        app.trusted = { false }
        XCTAssertEqual(app.reach(chat), .noPermission)
        app.trusted = { true }
        app.locked = { true }
        XCTAssertEqual(app.reach(chat), .locked)
        app.locked = { false }
        app.idle = { 9.9 }
        XCTAssertEqual(app.reach(chat), .inUse)
    }
}
