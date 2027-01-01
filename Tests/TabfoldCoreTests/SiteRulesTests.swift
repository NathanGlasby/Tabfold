import Foundation
import Testing
@testable import TabfoldCore

@Suite("Local site rules")
struct SiteRulesTests {
    private func weekend() throws -> SiteRule {
        try SiteRule(name: "Coast weekend", icon: .travel, sites: ["travel.example", "maps.example"])
    }

    private func window(_ sites: [String], groups: [TabGroup] = []) -> Space {
        let tabs = sites.enumerated().map { tab($0 + 1, site: $1, title: "Same title") }
        return Space(window: "w", profile: "p", tabs: tabs, groups: groups)
    }

    private func review(_ space: Space, tabs: [Tab]? = nil, fresh: Set<String>? = nil) -> Review {
        Review(space: space, tabs: tabs ?? space.tabs, fresh: fresh ?? [], trigger: fresh == nil ? .manual : .hourly,
               shareTitles: false)
    }

    private var coast: TabGroup {
        group("g", "COAST weekend", [tab(9, site: "maps.example"), tab(10, site: "travel.example")],
              icon: .custom("symbol:sun.max"))
    }

    @Test func allLocalDestinationsAreAvailableWithoutExtendingTheModelRequest() throws {
        // All 46 groups mention this site. Only local rules can reach the last one.
        let groups = (1...45).map { group("r\($0)", "Reference \($0)", [tab(100 + $0, site: "maps.example")]) }
        let s = window(["maps.example"], groups: groups + [coast])
        let request = review(s)
        #expect(request.request.existing.count == 40)
        #expect(request.available == Array(groups.prefix(40)))
        let model = request.plan(Answer(groups: [Suggestion(name: coast.name, tabs: [1])]))
        #expect(model.moves.isEmpty)
        let plan = try SiteRules([weekend()]).plan(for: request, apart: [])
        #expect(plan.moves.first?.target == coast.id)
        #expect(plan.moves.first?.ids == ["t1"])
    }

    @Test func aRuleKeepsCompanionsTogetherAcrossTheBatchBoundary() throws {
        let unmatched = try (1...70).map { try SiteRule(name: "Subject \($0)", sites: ["site\($0).example"]) }
        let rules = try SiteRules(unmatched + [weekend()])
        let window = window(["travel.example"] + unmatched.map { $0.sites[0] } + ["maps.example"])
        let batch = rules.batch(window.tabs, in: window, fresh: ["t1"], looked: [:], manual: false)
        #expect(batch.map(\.id) == ["t1", "t72"])
        #expect(rules.plan(for: review(window, tabs: batch, fresh: ["t1"]), apart: []).moves.first?.ids == ["t1", "t72"])
        let manual = rules.batch(window.tabs, in: window, fresh: [], looked: [:], manual: true)
        #expect(manual == batch)
    }

    @Test func oneRuleCannotPushAFreshCompanionOutOfItsOwnBatch() throws {
        let rules = try SiteRules([weekend()])
        let window = window(Array(repeating: "travel.example", count: 99) + ["maps.example"])
        let batch = rules.batch(window.tabs, in: window, fresh: ["t100"], looked: [:], manual: false)
        #expect(batch.count == Watch.limit)
        #expect(batch.first?.id == "t1")
        #expect(batch.last?.id == "t100")
    }

    @Test func aLocalRuleCanRecognizeDifferentSitesDuringACloudCooldown() throws {
        var settings = Settings()
        settings.siteRules = try [weekend()]
        settings.method = .rules
        let start = Space(window: "w", profile: "p", tabs: [tab(1, site: "maps.example", title: "Subway directions")])
        var watch = Watch(space: start, now: beginning)
        let second = start.adding(tab(2, site: "travel.example", title: "Hotel bookings"))
        watch.observe(second, now: time(12), focusedWork: false)
        func next(_ seconds: Double) -> Trigger? {
            watch.trigger(in: second, settings: settings, now: time(seconds), present: true,
                          lastAttempt: time(5), notBefore: time(4096))
        }
        #expect(next(36) == nil)
        #expect(next(37) == .related)
        settings.checksRelated = false
        #expect(next(37) == nil)
        #expect(next(3600) == .hourly)
        settings.method = .chatGPT
        #expect(next(3600) == nil)
    }

    @Test func onlyCanonicalHostsSurviveAnEditOrDecode() throws {
        let rule = try SiteRule(name: " Coast weekend ", icon: .travel, sites: [
            " HTTPS://WWW.Travel.Example.:443/private?token=123456#here ", "travel.example",
            "maps.example/favorites#home", "http://maps.example:8000/go"
        ])
        #expect(rule.name == "Coast weekend")
        #expect(rule.sites == ["maps.example", "travel.example"])
        let encoded = try JSONEncoder().encode(rule)
        #expect(try JSONDecoder().decode(SiteRule.self, from: encoded) == rule)
        let raw = String(decoding: encoded, as: UTF8.self)
        for part in ["private", "123456", "favorites", "#", "://", "8000"] { #expect(!raw.contains(part)) }

        let saved = #"{"id":"4411A18E-105B-48A2-93B1-5302D25E11C6","name":"Plans","icon":"maps","sites":["https://www.maps.example/private?key=abc"],"enabled":false}"#
        let decoded = try JSONDecoder().decode(SiteRule.self, from: Data(saved.utf8))
        #expect(decoded.sites == ["maps.example"] && !decoded.enabled && decoded.icon == .maps)
        let invalid = saved.replacing("www.maps.example", with: "localhost")
        #expect(throws: TabfoldError.self) { try JSONDecoder().decode(SiteRule.self, from: Data(invalid.utf8)) }
    }

    @Test func rejectsUnsafeAddressesAndNames() {
        for value in ["", "www.", "local", "https://localhost:8080", "192.168.1.1", "http://[::1]/",
                      "mail.internal", "nas.local", "file:///a", "ftp://site.example", "bad site.com", "user@example.org",
                      "https://u:p@example.org", "*.example.org", "bad..example", "-site.example", "site-.example",
                      "www.www.site.example", "https://good.example\\@other.example", "site.example:",
                      "example.org:65536", "https://%65xample.org", "//site.example", "custom.scheme://site.example"] {
            #expect(SiteRule.domain(value) == nil, "\(value)")
            #expect(throws: TabfoldError.self) { try SiteRule(name: "Plans", sites: ["safe.example", value]) }
        }
        for name in ["", "Misc", "hidden\nname", "https://example.org/a", "Name https://secret.example",
                     "private.example/path?key=abc", "mail@example.org", String(repeating: "a", count: 37)] {
            #expect(throws: TabfoldError.self) { try SiteRule(name: name, sites: ["safe.example"]) }
        }
        #expect(throws: TabfoldError.self) { try SiteRule(name: "Plans", sites: []) }
    }

    @Test func nestedLinksCannotSupplyTheHost() throws {
        for value in ["maps.example/?next=https://other.example", "maps.example:443/private file#https://elsewhere.example",
                      "http://maps.example?target=http://other.example", "https://maps.example/a/@other.example"] {
            #expect(SiteRule.domain(value) == "maps.example", "\(value)")
        }
        let rule = try SiteRule(name: "Maps", sites: ["maps.example/?next=https://other.example"])
        #expect(SiteRules([rule]).rule(for: "other.example") == nil)
        #expect(SiteRules([rule]).rule(for: "maps.example") == rule)
    }

    @Test func validationReservesSitesAndNamesButAllowsEditingByID() throws {
        let rule = try weekend()
        let edited = try SiteRule(id: rule.id, name: "Plans", sites: ["maps.example"])
        try edited.validate(against: [rule])
        let overlap = try SiteRule(name: "Other plans", sites: ["www.maps.example/path"])
        let same = try SiteRule(name: "CÓAST-weekend", sites: ["other.example"], enabled: false)
        #expect(throws: TabfoldError.self) { try rule.validate(against: [same]) }
        #expect(throws: TabfoldError.self) { try overlap.validate(against: [rule]) }
        let mail = try SiteRule(name: "Mail", sites: ["mail.work.example"])
        #expect(throws: TabfoldError.self) { try mail.validate(against: [], excluding: ["work.example"]) }
        #expect(throws: TabfoldError.self) { try mail.validate(against: [], excluding: ["mail.work.example"]) }
        try mail.validate(against: [], excluding: ["ail.work.example", "ork.example"])
        #expect(SiteRules([mail], excluding: ["WORK.Example."]).rule(for: "mail.work.example") == nil)
    }

    @Test func noFallbackAndOnlyExplicitHostsInSidebarOrder() throws {
        let sites = ["travel.example", "video.example", "maps.example", "travel.example", "video.example",
                     "map.travel.example", "map.travel.example", "nottravel.example", "travel.example.evil"]
        let request = review(window(sites))
        var rule = try weekend()
        #expect(SiteRules([]).plan(for: request, apart: []).moves.isEmpty)
        let only = SiteRules([rule]).plan(for: request, apart: [])
        #expect(only.moves == [.init(name: "Coast weekend", ids: ["t1", "t3", "t4"], target: nil, icon: .travel)])
        let video = try SiteRule(name: "Watch later", icon: .video, sites: ["video.example"])
        let both = SiteRules([video, rule]).plan(for: request, apart: [])
        #expect(both.moves.map(\.ids) == [["t1", "t3", "t4"], ["t2", "t5"]])
        #expect(SiteRules([rule, video]).plan(for: request, apart: []).moves == both.moves)
        rule.enabled = false
        #expect(SiteRules([rule]).plan(for: request, apart: []).moves.isEmpty)
    }

    @Test func conflictsInSavedDataFailClosedAndLeaveOtherRulesAlone() throws {
        let rule = try weekend()
        let safe = try SiteRule(name: "Reading", sites: ["books.example"])
        let request = review(window(["travel.example", "travel.example", "maps.example", "books.example", "books.example"]))
        let conflicts = try [
            SiteRule(name: "Different", sites: ["maps.example"]),
            SiteRule(name: "Coast-weekend", sites: ["other.example"]),
            SiteRule(id: rule.id, name: "Bad copy", sites: ["other.example"])
        ]
        for conflict in conflicts {
            for rules in [[safe, rule, conflict], [conflict, rule, safe]] {
                #expect(SiteRules(rules).plan(for: request, apart: []).ids == ["t4", "t5"])
            }
        }
    }

    @Test func requiresTwoUniqueEligibleTabsAndFreshnessPerMove() throws {
        let rules = try SiteRules([weekend(), SiteRule(name: "Books", sites: ["books.example"])])
        let s = window(["travel.example", "books.example", "travel.example", "maps.example", "books.example"])
        #expect(rules.plan(for: review(s, fresh: []), apart: []).moves.isEmpty)
        #expect(rules.plan(for: review(s, fresh: ["t5"]), apart: []).ids == ["t2", "t5"])
        #expect(rules.plan(for: review(s, fresh: ["t1"]), apart: ["t1"]).moves.isEmpty)
        #expect(rules.plan(for: review(s), apart: ["t1"], protected: ["t4"]).ids == ["t2", "t5"])
        #expect(rules.plan(for: review(s, tabs: [s.tabs[0], s.tabs[0]]), apart: []).moves.isEmpty)
        #expect(rules.plan(for: review(s, tabs: [s.tabs[0], s.tabs[3]]), apart: []).ids == ["t1", "t4"])
        #expect(rules.plan(for: review(s.excluding(["travel.example"], apart: ["t2"])), apart: []).moves.isEmpty)
        var stale = s.tabs[0]
        stale.site = "maps.example"
        #expect(rules.plan(for: review(s, tabs: [stale, s.tabs[3]]), apart: []).moves.isEmpty)
    }

    @Test func oneTabCanJoinACleanGroupAndKeepsItsNameAndCustomIcon() throws {
        let rules = try SiteRules([weekend()])
        let s = window(["maps.example"], groups: [coast])
        let plan = rules.plan(for: review(s, fresh: ["t1"]), apart: [])
        #expect(plan.moves.first?.name == coast.name)
        #expect(plan.operations == [.move(tabs: ["t1"], group: "g")])
        #expect(rules.fitted(plan, to: s, apart: [])?.moves == plan.moves)
        #expect(rules.plan(for: review(s, fresh: ["other"]), apart: []).moves.isEmpty)
        #expect(rules.plan(for: review(s), apart: ["t9"]).moves.isEmpty)
        #expect(rules.fitted(plan, to: s, apart: ["t10"]) == nil)
    }

    @Test func rejectsAmbiguousRedactedOrOnlyLooselyMatchingNamesEvenWithTwoLooseTabs() throws {
        let rules = try SiteRules([weekend()])
        let s = window(["maps.example", "travel.example"], groups: [coast])
        let plan = rules.plan(for: review(s), apart: [])
        #expect(plan.moves.first?.target == "g")
        for name in ["Coast weekend", "Coast-weekend", "Cöast weekend", "Coast weekend https://private.example"] {
            var copy = s
            copy.groups.append(group("second", name, [tab(12, site: "maps.example")]))
            #expect(rules.plan(for: review(copy), apart: []).moves.isEmpty)
            #expect(rules.fitted(plan, to: copy, apart: []) == nil)
            if name != "Coast weekend" {
                copy.groups.removeFirst()
                #expect(rules.plan(for: review(copy), apart: []).moves.isEmpty)
            }
        }
    }

    @Test func everyMemberMustBeKnownEligibleAndCoveredAtReviewAndApply() throws {
        let rules = try SiteRules([weekend()])
        let s = window(["maps.example", "maps.example"], groups: [coast])
        let plan = rules.plan(for: review(s), apart: [])
        func rejected(_ change: (inout TabGroup) -> Void) {
            var copy = s
            change(&copy.groups[0])
            #expect(rules.plan(for: review(copy), apart: []).moves.isEmpty)
            #expect(rules.fitted(plan, to: copy, apart: []) == nil)
        }
        rejected { $0.ordinary = false }
        rejected { $0.available = false }
        rejected { $0.tabs[0].split = true }
        rejected { $0.tabs[1].site = "" }
        rejected { $0.tabs[1].site = "other.example" }
        rejected { $0.tabs[1].id = "unknown" }
        rejected { $0.tabs.removeLast() }
        rejected { group in
            group.members = []
            group.tabs = []
        }
        var ambiguous = s
        ambiguous.groups.append(group("another", "Unrelated", [tab(9, site: "maps.example")]))
        #expect(rules.fitted(plan, to: ambiguous, apart: []) == nil)
        #expect(rules.fitted(plan, to: s.excluding(["travel.example"]), apart: []) == nil)
        let excluded = try SiteRules([weekend()], excluding: ["travel.example"])
        #expect(excluded.plan(for: review(s), apart: []).moves.isEmpty)
        #expect(excluded.fitted(plan, to: s, apart: []) == nil)
    }

    @Test func pinnedAndSharedDestinationsFromTheBrowserStayUntouched() throws {
        let rules = try SiteRules([weekend()])
        for flags in [#""pinned":true"#, #""pinned":false,"sharedFolder":"team""#, #""pinned":false,"parent":"outer""#] {
            let json = """
            {"windows":[{"id":"w","kind":"normal","focused":true,"spaces":[{"profile":"p","shown":true,"tabs":[
                {"id":"t1","type":"tab","url":"https://maps.example/a","pinned":false},
                {"id":"t2","type":"tab","url":"https://maps.example/b","pinned":false},
                {"id":"g","type":"group","name":"Coast weekend",\(flags),"items":[
                    {"id":"member","type":"tab","url":"https://travel.example/trip"}]}
            ]}]}]}
            """
            let s = try #require(Workspace.decode(Data(json.utf8)).foreground)
            #expect(s.tabs.count == 2 && s.groups.count == 1)
            #expect(rules.plan(for: review(s), apart: []).moves.isEmpty)
        }
    }

    @Test func allCombinationsOfFreshProtectedAndContainerTabs() throws {
        let rules = try SiteRules([weekend()])
        let ids = ["t1", "t2", "t3"]
        let subsets = (0..<8).map { mask in Set(ids.indices.filter { mask & (1 << $0) != 0 }.map { ids[$0] }) }
        for groups in [[], [coast]] {
            let s = window(["maps.example", "travel.example", "maps.example"], groups: groups)
            for fresh in subsets {
                let request = review(s, fresh: fresh)
                let plan = rules.plan(for: request, apart: [])
                for protected in subsets {
                    for apart in subsets {
                        let allowed = ids.filter { !protected.contains($0) && !apart.contains($0) }
                        let enough = allowed.count >= (groups.isEmpty ? 2 : 1)
                        let expected = enough && !fresh.isDisjoint(with: allowed) ? allowed : []
                        let initial = rules.plan(for: request, apart: apart, protected: protected)
                        let applied = rules.fitted(plan, to: s, apart: apart, protected: protected)
                        #expect(initial.moves.flatMap(\.ids) == expected)
                        #expect((applied?.moves ?? []) == initial.moves)
                    }
                }
            }
        }
    }

    @Test func unsafeDestinationDoesNotBlockASeparateValidMove() throws {
        let rules = try SiteRules([weekend(), SiteRule(name: "Books", sites: ["books.example"])])
        var s = window(["travel.example", "books.example", "books.example"], groups: [coast])
        let plan = rules.plan(for: review(s), apart: [])
        #expect(plan.moves.count == 2)
        s.groups[0].tabs[1].site = ""
        #expect(rules.plan(for: review(s), apart: []).ids == ["t2", "t3"])
        let unchanged = try #require(rules.fitted(plan, to: s, apart: []))
        #expect(unchanged.ids == ["t2", "t3"] && unchanged.before == s)
        s.tabs[1].split = true
        #expect(rules.fitted(plan, to: s, apart: []) == nil)
    }

    @Test func readingTabWaitsAndTheDelayedMoveIsCheckedAgain() throws {
        let rules = try SiteRules([weekend()])
        var s = window(["maps.example", "travel.example"], groups: [coast]).looking(at: "t1")
        s.groups[0].collapsed = true
        let parts = rules.plan(for: review(s), apart: []).split()
        #expect(parts.now?.ids == ["t2"])
        let later = try #require(parts.later)
        #expect(later.ids == ["t1"])
        s.groups[0].collapsed = false
        #expect(rules.fitted(later, to: s, apart: [])?.split().now?.ids == ["t1"])
        #expect(rules.fitted(later, to: s, apart: ["t9"]) == nil)
    }

    @Test func rechecksTheLiveWindowPagesRulesAndNewlyCreatedDestinations() throws {
        var rule = try weekend()
        let rules = SiteRules([rule])
        let s = window(["maps.example", "maps.example", "travel.example"])
        let plan = rules.plan(for: review(s, fresh: ["t3"]), apart: [])
        #expect(plan.moves.first?.target == nil && plan.ids.count == 3)
        #expect(rules.fitted(plan, to: s, apart: ["t1"])?.ids == ["t2", "t3"])
        #expect(rules.fitted(plan, to: s, apart: ["t3"]) == nil)
        #expect(rules.fitted(plan, to: s, apart: [], protected: ["t1", "t2"]) == nil)
        var live = s
        live.tabs[2].site = "other.example"
        #expect(rules.fitted(plan, to: live, apart: []) == nil)
        live = s
        live.window = "other"
        #expect(rules.fitted(plan, to: live, apart: []) == nil)
        live = s
        live.shown = false
        #expect(rules.fitted(plan, to: live, apart: []) == nil)
        live = s
        live.groups = [coast]
        #expect(rules.fitted(plan, to: live, apart: [])?.moves.first?.target == "g")
        live.groups[0].tabs[1].site = "unrelated.example"
        #expect(rules.fitted(plan, to: live, apart: []) == nil)
        rule.enabled = false
        #expect(SiteRules([rule]).fitted(plan, to: s, apart: []) == nil)
        let renamed = try SiteRule(id: rule.id, name: "Holidays", icon: rule.icon, sites: rule.sites)
        #expect(SiteRules([renamed]).fitted(plan, to: s, apart: []) == nil)
    }
}
