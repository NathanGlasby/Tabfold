import Foundation
import Testing
@testable import TabfoldCore

@Suite("Local matches for automatic checks")
struct PerformanceLikenessTests {
    @Test func excludedAndContainerTitlesCannotBringAReviewForward() {
        let loose = [tab(1, title: "Marigold seedlings"), tab(2, title: "Hiking trails")]
        let members = [tab(3, site: "shop.garden.example", title: "Marigold care"),
                       tab(4, title: "Ceramics exhibition")]
        let live = Space(window: "w", profile: "p", tabs: loose, groups: [group("g", "Reading", members)])
        var watch = Watch(space: live, now: beginning)
        watch.pending["t1"] = beginning
        func upcoming(_ space: Space) -> Trigger? {
            watch.upcoming(in: space, settings: Settings(), now: time(30), lastAttempt: nil)?.trigger
        }
        #expect(upcoming(live) == .related)
        for filtered in [live.excluding(["garden.example"]), live.excluding([], apart: ["t3"])] {
            let member = filtered.groups[0].tabs[0]
            #expect(member.site.isEmpty)
            #expect(member.title == "Marigold care")
            #expect(!filtered.hasLikelyMatch(for: ["t1"], among: filtered.tabs))
            #expect(upcoming(filtered) == .hourly)
        }

        // Only the other member of a mixed group can still supply a hint.
        var mixed = live.excluding([], apart: ["t3"])
        mixed.tabs[0].title = "Ceramics classes"
        #expect(upcoming(mixed) == .related)
    }

    @Test func shortWordsMustMatchTheSameWaitingPage() {
        let fresh: Set<String> = ["t1", "t2"]
        var live = Space(window: "w", profile: "p", tabs: [
            tab(1, title: "Blue wool"), tab(2, title: "Desk lamp"), tab(3, title: "Blue lamp")
        ])
        #expect(!live.hasLikelyMatch(for: fresh, among: live.tabs))
        live.tabs[2].title = "Wool in blue"
        #expect(live.hasLikelyMatch(for: fresh, among: live.tabs))
        #expect(!live.hasLikelyMatch(for: fresh, among: [live.tabs[2]]))
    }

    @Test func onlyGroupsInTheRequestCanBringAReviewForward() throws {
        let other = (1...40).map { group("g\($0)", "Shelf \($0)", [tab($0 + 20)]) }
        let target = group("trip", "Galway", [tab(7, site: "rail.example")])
        var live = Space(window: "w", profile: "p", tabs: [tab(1, site: "rail.example", title: "Galway tickets")],
                         groups: other + [target])
        var watch = Watch(space: live, now: beginning)
        watch.pending["t1"] = beginning
        func next(_ space: Space, _ settings: Settings = Settings()) -> Trigger? {
            watch.upcoming(in: space, settings: settings, now: time(30), lastAttempt: nil)?.trigger
        }
        #expect(next(live) == .related)
        let review = Review(space: live, tabs: live.tabs, fresh: ["t1"], trigger: .related, shareTitles: true)
        #expect(review.available.last?.id == "trip")
        #expect(review.available.count == 40)

        var local = Settings()
        local.method = .rules
        local.siteRules = [try SiteRule(name: "Galway", sites: ["rail.example"])]
        #expect(next(live, local) == .related)

        // A destination that can't take tabs doesn't use one of the forty places.
        live.groups[40].available = false
        #expect(next(live) == .hourly)
        #expect(live.modelDestinations(for: live.tabs, fresh: ["t1"], shareTitles: true) == other)
    }
}
