import Foundation
import Testing
@testable import TabfoldCore

@Suite("Local tab search")
struct TabSearchTests {
    private func page(_ id: String, _ title: String = "", site: String = "news.example") -> Tab {
        Tab(id: id, site: site, title: title, identity: "page-\(id)")
    }

    private func index(_ current: Space, others: [Space] = [], excluding: [String] = [],
                       separate: Set<String> = []) -> TabSearch {
        let snapshot = Workspace(spaces: [current] + others)
        var readiness = [String: Readiness]()
        for space in snapshot.spaces { readiness[space.key] = Readiness(separate: separate) }
        return TabSearch(current: current, snapshot: snapshot, excluding: excluding, readiness: readiness)
    }

    @Test func onlyPublicPageFieldsInNormalWindowsAreSearchable() throws {
        let input = """
        {"windows":[
          {"kind":"private","id":"incognito","spaces":[{"profile":"p","shown":true,"tabs":[
            {"type":"tab","id":"private","pinned":false,"url":"https://private.example/"}]}]},
          {"kind":"little","id":"small","spaces":[{"profile":"p","shown":true,"tabs":[
            {"type":"tab","id":"little","pinned":false,"url":"https://little.example/"}]}]},
          {"kind":"normal","id":"w","focused":true,"spaces":[{"profile":"p","shown":true,"tabs":[
            {"type":"tab","id":"loose","pinned":false,"url":"https://www.news.example/secret?q=hidden","title":"Today's cafés"},
            {"type":"group","id":"g","pinned":false,"name":"Viagens","collapsed":true,"items":[
              {"type":"tab","id":"book","url":"https://guías.example/chapter","title":"Café São Paulo"},
              {"type":"tab","id":"local","url":"http://localhost","title":"Private note"},
              {"type":"tab","id":"split","url":"https://split.example","split":"s"}]},
            {"type":"tab","id":"pin","pinned":true,"url":"https://pinned.example/"},
            {"type":"tab","id":"file","pinned":false,"url":"file:///private/notes","title":"Private document"}
          ]}]}
        ]}
        """
        let snapshot = try Workspace.decode(Data(input.utf8))
        let current = try #require(snapshot.foreground)
        let search = TabSearch(current: current, snapshot: snapshot, excluding: [], readiness: [current.key: Readiness()])
        #expect(TabSearch.windows(in: snapshot, current: current).map(\.window) == ["w"])
        #expect(search.results(in: .allWindows).map(\.id) == ["loose", "book"])
        #expect(search.results("  VIAGENS \n guias\tＳＡＯ cafe\u{301} ").map(\.id) == ["book"])
        #expect(search.results("viagens news").isEmpty)
        #expect(search.results(String(repeating: "cafe ", count: 100) + "missing").isEmpty)
        for term in ["secret", "hidden", "chapter", "private", "split", "pinned", "page-loose"] {
            #expect(search.results(term, in: .allWindows).isEmpty)
        }
    }

    @Test func keepsSidebarOrderAndLimitsScopesToTheCurrentWindow() throws {
        let group = TabGroup(id: "g", name: "Reading", members: ["b", "a"],
                             tabs: [page("a"), page("b")], icon: .custom("symbol:book"))
        let current = Space(window: "w", profile: "p", tabs: [page("z"), page("x")], groups: [group],
                            order: ["x", "g", "z"])
        let other = Space(window: "w2", profile: "p", focused: false, tabs: [page("elsewhere")])
        let search = index(current, others: [other])
        #expect(search.results(" \t\n").map(\.id) == ["x", "b", "a", "z"])
        #expect(search.results("news", in: .allWindows).map(\.id) == ["x", "b", "a", "z", "elsewhere"])
        #expect(search.results(in: .ungrouped).map(\.id) == ["x", "z"])
        #expect(search.results(in: .group("g")).map(\.id) == ["b", "a"])
        #expect(search.results(in: .group("gone")).isEmpty)
        let first = try #require(search.results("read").first)
        #expect(first.groupName == "Reading" && first.groupID == "g")
        #expect(first.icon == .custom("symbol:book"))
        #expect(first.windowNumber == 1 && !first.isOtherWindow)
    }

    @Test func exactBeforePrefixBeforeSubstringWithStableTies() {
        let group = TabGroup(id: "g", name: "Code", members: ["topic"], tabs: [page("topic")])
        let tabs = [page("middle", "Decode"), page("host", site: "code.example"), page("first", "Code tips"),
                    page("second", "Code examples"), page("exact", "Code")]
        let search = index(Space(window: "w", profile: "p", tabs: tabs, groups: [group]))
        let expected = ["exact", "topic", "first", "second", "host", "middle"]
        #expect(search.results("code").map(\.id) == expected)
        #expect(search.results("CODÉ").map(\.id) == expected)
        // The second word matches the title of one page and just the host of the others.
        #expect(search.results("news example").map(\.id) == ["second", "middle", "first", "exact", "topic"])
    }

    @Test func groupIDsAreLocalButTabIDsMustBeUniqueAcrossWindows() {
        func window(_ id: String, focused: Bool) -> Space {
            let group = TabGroup(id: "same-group", name: "Books", members: [id, "duplicate"],
                                 tabs: [page(id), page("duplicate")])
            return Space(window: "w-\(id)", profile: "p", focused: focused, tabs: [], groups: [group])
        }
        let current = window("one", focused: true)
        let search = index(current, others: [window("two", focused: false)])
        #expect(search.results("books", in: .allWindows).map(\.id) == ["one", "two"])
        #expect(search.results(in: .group("same-group")).map(\.id) == ["one"])
        var malformed = current
        malformed.groups += current.groups
        #expect(index(malformed).results().isEmpty)
    }

    @Test func onlyCheckedWindowsOfTheSameVisibleProfile() throws {
        let origin = Space(window: "front", profile: "p", tabs: [page("old")])
        let live = Space(window: "front", profile: "p", tabs: [page("new")])
        let other = Space(window: "back", profile: "p", focused: false, tabs: [page("ok"), page("container")])
        let unknown = Space(window: "unchecked", profile: "p", focused: false, tabs: [page("unchecked")])
        let hidden = Space(window: "hidden", profile: "p", focused: false, shown: false, tabs: [page("hidden")])
        let foreign = Space(window: "different", profile: "q", focused: false, tabs: [page("foreign")])
        let snapshot = Workspace(spaces: [other, hidden, unknown, foreign, live])
        #expect(TabSearch.windows(in: snapshot, current: origin).map(\.window) == ["front", "back", "unchecked"])
        let states = [origin.key: Readiness(), other.key: Readiness(separate: ["container"]),
                      hidden.key: Readiness(), foreign.key: Readiness()]
        let search = TabSearch(current: origin, snapshot: snapshot, excluding: [], readiness: states)
        #expect(search.windowCount == 2)
        #expect(search.results().map(\.id) == ["new"])
        #expect(search.results(in: .allWindows).map(\.id) == ["new", "ok"])
        let last = try #require(search.results(in: .allWindows).last)
        #expect(last.isOtherWindow && last.spaceKey == other.key && last.windowNumber == 2)
        let unchecked = TabSearch(current: origin, snapshot: snapshot, excluding: [], readiness: [other.key: Readiness()])
        #expect(unchecked.results(in: .allWindows).isEmpty)
        #expect(unchecked.windowCount == 0)
    }

    @Test func missingOrAmbiguousOriginAndChangedProfileFailClosed() {
        let current = Space(window: "w", profile: "p", tabs: [page("a")])
        let other = Space(window: "other", profile: "p", focused: false, tabs: [page("b")])
        let foreign = Space(window: "elsewhere", profile: "q", tabs: [page("c")])
        let empty = Space(window: "w", profile: "", tabs: [page("a")])
        #expect(TabSearch.windows(in: Workspace(spaces: [other]), current: current).isEmpty)
        #expect(index(current, others: [current, other]).windowCount == 0)
        #expect(index(current, others: [foreign]).windowCount == 0)
        #expect(index(empty).windowCount == 0)
        #expect(index(current, others: [other, other]).windowCount == 1)
    }

    @Test func exclusionsAndContainersApplyToBothKindsOfTab() {
        let children = [page("member", "Member secret", site: "shop.bank.example"), page("separate", "Isolated"),
                        page("allowed", site: "notbank.example")]
        let group = TabGroup(id: "g", name: "Shop", members: children.map(\.id), tabs: children)
        let shared = TabGroup(id: "shared", name: "Team", members: ["team"], tabs: [page("team")], ordinary: false)
        let raw = Space(window: "w", profile: "p", tabs: [page("bank", site: "bank.example"), page("alone"), page("ok")],
                        groups: [group, shared])
        let excluded = ["bank.example"]
        let apart: Set<String> = ["alone", "separate"]
        for value in [raw, raw.excluding(excluded, apart: apart)] {
            let search = index(value, excluding: excluded, separate: apart)
            #expect(search.results().map(\.id) == ["ok", "allowed"])
            #expect(search.results("shop").map(\.id) == ["allowed"])
            #expect(search.results("secret").isEmpty)
            #expect(search.results("isolated").isEmpty)
        }
        #expect(index(raw, excluding: ["BANK.EXAMPLE"], separate: apart).results().map(\.id) == ["ok", "allowed"])
        #expect(raw.groups[0].tabs == children)
    }

    @Test func conflictingIDsAndMissingRecordsNeverBecomeFocusTargets() {
        let members = ["loose", "twice", "twice", "record", "absent", "safe"]
        let details = ["loose", "twice", "record", "record", "unlisted", "safe"].map { page($0) }
        let group = TabGroup(id: "g", name: "Group", members: members, tabs: details)
        let ids = ["loose", "repeated", "repeated", "position", "hidden", "fixed", "excluded", "ok"]
        let current = Space(window: "w", profile: "p", tabs: ids.map { page($0) }, groups: [group],
                            order: ["loose", "repeated", "position", "position", "hidden", "fixed", "excluded", "ok", "g"])
        var hidden = Space(window: "w2", profile: "q", focused: false, shown: false, tabs: [page("hidden")])
        hidden.fixed = [page("fixed")]
        hidden.groups = [TabGroup(id: "nested", name: "Elsewhere", members: ["excluded"])]
        #expect(index(current, others: [hidden]).results().map(\.id) == ["ok", "safe"])
    }

    @Test func revalidationRequiresTheSamePageInTheSameSpace() throws {
        let tab = page("target", "Original")
        let origin = Space(window: "w", profile: "p", tabs: [page("local")])
        let other = Space(window: "w2", profile: "p", focused: false, tabs: [tab])
        let selected = try #require(index(origin, others: [other]).results("original", in: .allWindows).first)
        var update = tab
        update.title = "Renamed"
        let group = TabGroup(id: "g", name: "Group", members: [update.id], tabs: [update])
        let grouped = Space(window: other.window, profile: "p", focused: false, tabs: [], groups: [group])
        let live = try #require(index(origin, others: [grouped]).revalidate(selected))
        #expect(live.tab.title == "Renamed" && live.groupID == "g")
        for change in ["identity", "site", "window", "profile", "hidden", "closed"] {
            var next = other
            switch change {
            case "identity": next.tabs[0].identity = "new-location"
            case "site": next.tabs[0].site = "elsewhere.example"
            case "window": next.window = "w3"
            case "profile": next.profile = "q"
            case "hidden": next.shown = false
            default: next.tabs = []
            }
            #expect(index(origin, others: [next]).revalidate(selected) == nil, "\(change)")
        }
        #expect(index(other, others: [origin]).revalidate(selected) == nil)
        #expect(index(origin, others: [other], excluding: [tab.site]).revalidate(selected) == nil)
        #expect(index(origin, others: [grouped], separate: [tab.id]).revalidate(selected) == nil)
        let collision = Space(window: "w3", profile: "q", focused: false, tabs: [tab])
        #expect(index(origin, others: [other, collision]).revalidate(selected) == nil)
    }

    @Test func thousandsOfTabsKeepTheirOrderAndStaySearchable() {
        let windows = (0..<4).map { number in
            let pages = (0..<1_000).map { position in
                page("\(number)-\(position)", "Café notes \(position)", site: "archive\(number).example")
            }
            let children = Array(pages.suffix(500))
            let group = TabGroup(id: "g\(number)", name: "Research", members: children.map(\.id), tabs: children)
            return Space(window: "w\(number)", profile: "p", focused: number == 0,
                         tabs: Array(pages.prefix(500)), groups: [group])
        }
        let search = index(windows[0], others: Array(windows.dropFirst()))
        #expect(search.results("cafe", in: .allWindows).count == 4_000)
        let grouped = search.results("research notes", in: .allWindows)
        #expect(grouped.count == 2_000)
        #expect(grouped.first?.id == "0-500")
        #expect(grouped.last?.id == "3-999")
        #expect(search.results("research archive3 cafe 999", in: .allWindows).map(\.id) == ["3-999"])
    }
}
