import Foundation
import TabfoldCore
import Testing
@testable import Tabfold

@Suite("Choosing from long lists")
struct TabFilterTests {
    private func page(_ id: String, _ path: String, _ title: String = "", site: String = "book.example") -> Tab {
        Tab(id: id, site: site, title: title, identity: Privacy.digest("https://\(site)/\(path)"))
    }

    @Test func aFilterCanMatchBothTitleAndSiteWithoutChangingHiddenSelections() {
        let tabs = [page("1", "a", "Café guide"), page("2", "b", "Café receipts", site: "travel.example"),
                    page("3", "c", "Lisbon"), page("4", "d", "Open cafés")]
        let list = PickList(tabs: tabs, query: "  cafe  BOOK   ", included: ["2", "4"])
        #expect(list.visible.map(\.id) == ["1", "4"])
        #expect(list.hiddenCount == 1 && !list.allChecked && list.canToggle)
        let selected = list.toggled(["2", "4"])
        #expect(selected == ["1", "2", "4"])
        let again = PickList(tabs: tabs, query: "book cafe", included: selected)
        #expect(again.allChecked && again.toggled(selected) == ["2"])
        let none = PickList(tabs: tabs, query: "missing", included: selected)
        #expect(!none.canToggle && none.toggled(selected) == selected && none.hiddenCount == 3)
        let restored = PickList(tabs: tabs, query: " ", included: selected)
        #expect(restored.hiddenCount == 0 && restored.visible == tabs)
    }

    @Test func bulkSelectionCannotSilentlyExceedTheMoveLimit() {
        let tabs = (0..<Watch.limit).map { page("t\($0)", "\($0)", "Popular pages") } + [page("extra", "extra")]
        let exact = PickList(tabs: tabs, query: "popular", included: [])
        #expect(exact.canToggle && exact.toggled([]).count == Watch.limit)
        let overflow = PickList(tabs: tabs, query: "popular", included: ["extra"])
        #expect(!overflow.canToggle && overflow.toggled(["extra"]) == ["extra"])
        #expect(!PickList(tabs: tabs, query: "", included: []).canToggle)
    }

    @Test func duplicatesNeedAnExactAddressInTheSameSearchableProfile() {
        let first = Space(window: "first", profile: "work", tabs: [
            page("a", "plan", "Notes"), page("b", "travel", "Lisbon"), page("c", "plan?different", "Notes"),
            page("hidden", "missing"), page("work", "private"),
            Tab(id: "d", site: "mock.example"), Tab(id: "e", site: "mock.example")
        ])
        let other = Space(window: "other", profile: "work", focused: false, tabs: [
            page("f", "travel", "Another title"), page("g", "plan", "Working notes"),
            page("i", "missing"), page("j", "plan", "Notes in container")
        ])
        let personal = Space(window: "personal", profile: "personal", focused: false, tabs: [page("p", "private")])
        let index = TabSearch(current: first, snapshot: Workspace(spaces: [first, other, personal]), excluding: [],
                              readiness: [first.key: Readiness(), other.key: Readiness(separate: ["j"], missing: ["i"]),
                                          personal.key: Readiness()])
        let duplicates = DuplicatePages(index)
        #expect(!duplicates.isEmpty)
        #expect(duplicates.matches(in: index.results(in: .allWindows)).map(\.id) == ["a", "g", "b", "f"])
        #expect(duplicates.matches(in: index.results("lisbon", in: .allWindows)).map(\.id) == ["b"])
        let restricted = TabSearch(current: first, snapshot: Workspace(spaces: [first, other]), excluding: ["book.example"],
                                   readiness: [first.key: Readiness(), other.key: Readiness()])
        #expect(DuplicatePages(restricted).isEmpty)
    }
}
