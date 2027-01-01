import Foundation
import Testing
@testable import TabfoldCore

@Suite("Unambiguous sidebar snapshots")
struct WorkspaceIdentityTests {
    private typealias Object = [String: Any]

    private func page(_ id: String, pinned: Bool = false) -> Object {
        ["type": "tab", "id": id, "pinned": pinned, "url": "https://notebook.example/\(id)"]
    }
    private func folder(_ id: String, _ members: [String]) -> Object {
        ["type": "group", "name": "Project", "id": id, "pinned": false,
         "items": members.map { page($0) }]
    }
    private func profile(_ id: String, _ rows: [Object], shown: Bool = true) -> Object {
        ["profile": id, "shown": shown, "tabs": rows]
    }
    private func window(_ id: String, _ profiles: [Object], focused: Bool = true) -> Object {
        ["id": id, "kind": "normal", "focused": focused, "spaces": profiles]
    }
    private func read(_ windows: [Object]) throws -> Workspace {
        try Workspace.decode(JSONSerialization.data(withJSONObject: ["windows": windows]))
    }

    @Test func anUnclearFrontWindowNeverRedirectsAClickToTheWindowBehindIt() {
        let behind = window("back", [profile("one", [page("blue"), page("green")])], focused: false)
        for front in [
            window("front", [profile("one", [page("red"), page("red")])]),
            window("front", [profile("one", [page("red"), folder("g", ["red"])])]),
            window("front", [profile("one", [folder("g", ["x"]), folder("g", ["y"])])]),
            window("front", [profile("one", [page("a")]), profile("one", [page("b")], shown: false)]),
            window("front", [profile("", [page("red")])]),
            window("front", []),
            window("front", [profile("one", [page("red")], shown: false)]),
            window("front", [profile("one", [page("red")]), profile("two", [page("teal")])]),
            window("front", [["profile": "one", "shown": true]]),
            ["kind": "normal", "focused": true, "spaces": []]
        ] {
            #expect(throws: TabfoldError.self) { try read([behind, front]) }
        }
    }

    @Test func onlyOneRegularWindowCanClaimTheFocus() throws {
        let front = window("front", [profile("one", [page("a")])])
        let other = window("back", [profile("two", [page("b")])])
        #expect(throws: TabfoldError.self) { try read([front, other]) }

        // With a private window in front, a manual request is explicitly
        // allowed to use the last regular window. Private data stays out.
        let back = window("back", [profile("one", [page("a")])], focused: false)
        let snapshot = try read([back, ["kind": "private", "focused": true]])
        #expect(snapshot.foreground == nil)
        #expect(snapshot.visible()?.window == "back")
    }

    @Test func aMoveCannotAddressTwoPagesUnderTheSameID() {
        let front = window("front", [profile("one", [page("a"), page("b")])])
        for duplicate in [page("b"), page("b", pinned: true), folder("g", ["b"])] {
            let back = window("back", [profile("two", [duplicate])], focused: false)
            #expect(throws: TabfoldError.self) { try read([front, back]) }
        }
    }

    @Test func theSameProfileAndGroupNamesCanAppearInOtherWindows() throws {
        let first = window("front", [profile("one", [page("pin", pinned: true), folder("g", ["a"])])])
        let second = window("back", [profile("one", [page("pin2", pinned: true), folder("g2", ["b"])])], focused: false)
        let snapshot = try read([first, second])
        #expect(snapshot.spaces.count == 2)
        #expect(snapshot.foreground?.window == "front")
        #expect(snapshot.spaces.allSatisfy { $0.tabs.isEmpty && $0.destinations.count == 1 })
    }

    @Test func idsInOtherSectionsCannotAliasAnAction() throws {
        let regular = profile("one", [page("a"), folder("g", ["b"])])
        let front = window("front", [regular])
        for back in [
            window("front", [profile("two", [page("c")])], focused: false),
            window("back", [profile("two", [folder("g", ["d"])])], focused: false),
            window("back", [profile("one", [page("$0")])], focused: false),
            window("back", [profile("one", [folder("$1", ["c"])])], focused: false)
        ] {
            #expect(throws: TabfoldError.self) { try read([front, back]) }
        }
        for item in [page("b"), folder("g", ["d"]), ["type": "folder", "items": [page("a")]]] {
            for section in ["pinned", "topApps"] {
                var other = profile("one", [])
                other[section] = [item]
                let back = window("back", [other], focused: false)
                #expect(throws: TabfoldError.self) { try read([front, back]) }
            }
        }
    }

    @Test func shownProfileMustAgreeWithTheWindowWhenSupplied() throws {
        var front = window("front", [profile("one", []), profile("two", [page("b")], shown: false)])
        front["profile"] = "two"
        #expect(throws: TabfoldError.self) { try read([front]) }
        front["profile"] = "one"
        #expect(try read([front]).foreground?.profile == "one")
        front["focused"] = nil
        #expect(throws: TabfoldError.self) { try read([front]) }
    }

    @Test func theActivePageCanBeAPinOutsideTheOrdinarySidebar() throws {
        var current = profile("one", [page("loose")])
        current["pinned"] = [page("pinned", pinned: true)]
        current["topApps"] = [["type": "folder", "id": "f", "items": [page("tile", pinned: true)]]]
        current["activeTab"] = "pinned"
        let first = window("front", [current])
        let visible = try #require(read([first]).foreground)
        #expect(visible.active == "pinned")
        #expect(visible.total == 1)
        #expect(visible.tabs.map(\.id) == ["loose"])
        #expect(visible.ungrouped == visible.tabs)

        let behind = window("back", [profile("one", []), profile("two", [])], focused: false)
        #expect(throws: TabfoldError.self) { try read([behind, first]) }
    }
}
