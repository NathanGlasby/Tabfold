import Foundation
import Testing
@testable import TabfoldCore

@Suite("Privacy and grouping")
struct GroupingTests {
    let existing = group("g", "Reading", [tab(9, site: "novels.example", title: "Private chapter"), tab(10, site: "novels.example")])
    func review(_ n: Int = 4, fresh: Set<String> = ["t2","t4"], trigger: Trigger = .hourly) -> Review {
        let input = space(n, groups: [existing])
        return Review(space: input, tabs: input.tabs, fresh: fresh, trigger: trigger, shareTitles: true)
    }
    func named(_ name: String, _ numbers: [Int] = [2], in groups: [TabGroup]) -> [Move] {
        var r = review()
        r.space.groups = groups
        return r.plan(Answer(groups: [.init(name: name, tabs: numbers)])).moves
    }

    @Test func namesAndSites() {
        #expect(Privacy.site("https://www.Example.org/a?q=secret") == "example.org")
        for url in ["file:///my/data", "ardia://settings", "http://127.0.0.1:8000", "http://[::1]:80",
                    "ftp://example.org", "http://user:password@example.org/x", "http://localhost",
                    "http://nas.local/path", "http://router.home.arpa", "about:blank", "https://foo.internal"] {
            #expect(Privacy.site(url) == nil)
        }
        #expect(Privacy.trim("One two https://www.example.com/password?secret=hello token=123 abc@site.com") == "One two")
    }

    /// Browsers show the address when a page has no title, often without the "https://".
    @Test func addressesAndKeysNeverPassForATitle() {
        for address in ["example.com/reset?token=abc", "shop.example.co.uk/cart", "example.com?session=1", "example.com#access_token=abc",
                        "grafana.example.com:3000/d/abc", "пример.рф/путь", "xn--e1afmkfd.xn--p1ai/x", "192.168.1.20:8080/admin", "10.0.0.7",
                        "access_token=abc", "client_secret: abc", "apiKey=abc", "APIKEY=abc", "myPassword: hunter2", "\"token\"=abc",
                        "session=abc", "sig=abc", "PIN: 4711", "{\"token\":\"abc\"}", "to\u{200B}ken=abc", "name@example.com", "48291734"] {
            #expect(["", "{"].contains(Privacy.trim(address)), "\(address)")
            #expect(Privacy.trim("Report " + address).hasPrefix("Report") && Privacy.trim("Report " + address).count <= 8, "\(address)")
        }
        for title in ["What is Node.js?", "Monkey: a short history", "Turkey: where to stay", "Design = how it works", "Chrome 130.0.6723.58 is out",
                      "Mr. Smith goes to town", "3.50/5.00 stars", "Session 4: closing remarks", "C++ vs. Rust", "👩‍💻 At work", "می‌خواهم", "Keynote"] {
            #expect(Privacy.trim(title) == title)
        }
        #expect(Privacy.trim("Do\u{00AD}nau\u{200E} \u{202B}one\ttwo\u{202C}") == "Donau one two")
    }

    @Test func newNamesAreTidiedUp() {
        for name in ["SwiftUI & Apple", "Kids’ films", "Paris: food, sights", "2027–28 budget", "C#", "C++", "Who’s on?", "🎬 Films", "👩‍💻 Work", "✈️ Lisbon trip"] {
            #expect(Review.tidyName(name) == name)
        }
        for (name, expected) in [("Open; rm -rf", "Open rm -rf"), ("Read\nthings", "Read things"), ("“Dune” | notes", "Dune notes"), ("  Garden – ", "Garden"),
                                 ("Kitchen renovation quotes and ideas for spring", "Kitchen renovation quotes and ideas"),
                                 ("Kitchen renovation quotes and ideas!", "Kitchen renovation quotes and ideas!"),
                                 ("Donaudampfschifffahrtsgesellschaftskapitän", "Donaudampfschifffahrtsgesellschaftsk"),
                                 ("Lisbon https://example.com/abc", "Lisbon")] {
            #expect(Review.tidyName(name) == expected)
        }
        for name in ["Other", "Misc.", "📦 General", "https://example.com/abc", "!!", "2026", "🎬", ""] {
            #expect(Review.tidyName(name) == nil)
        }
        // The person's own wishes decide what is a good name.
        for name in ["2026", "🎬", "Misc"] { #expect(Review.tidyName(name, wishes: "Put the rest in Misc. Years or emoji are fine.") == name) }
        #expect(Review.tidyName("Other", wishes: "Keep another list for mother") == nil)
        #expect(Review.tidyName("!!", wishes: "Emoji only") == nil)
    }

    @Test func promptUsesOnlyAllowedData() throws {
        var request = review()
        request.tabs[0].title = "Music https://example.com/full?q=secret private@example.org"
        request.tabs[0].identity = "private-digest"
        let body = String(decoding: try request.prompt(), as: UTF8.self)
        #expect(body.contains("Music"))
        #expect(body.contains(#"{"name":"Reading","sites":["novels.example"]}"#))
        // Titles inside groups stay on this Mac.
        for disallowed in ["\"t1\"","\"w1\"", "secret", "private@", "private-digest", "example.com/full", "Private chapter", "t9"] {
            #expect(!body.contains(disallowed))
        }
        request.shareTitles = false
        let withoutTitles = String(decoding: try request.prompt(), as: UTF8.self)
        #expect(!withoutTitles.contains("Music"))
        #expect(!withoutTitles.contains("\"title\""))
    }

    @Test func excludedSitesAreNeverSentNotEvenAsAHint() throws {
        let live = review().space.excluding(["novels.example", "site2.example"])
        #expect(live.tabs.map(\.id) == ["t1", "t3", "t4"])
        #expect(live.skipped.map(\.id) == ["t2"])
        let request = Review(space: live, tabs: live.tabs, fresh: [], trigger: .manual, shareTitles: true)
        let body = String(decoding: try request.prompt(), as: UTF8.self)
        #expect(!body.contains("novels.example") && !body.contains("site2.example"))
        // Even the group name can reveal what an excluded site is for.
        #expect(!body.contains("Reading"))
        #expect(live.groups[0].name == "Reading" && live.destinations.isEmpty)
        #expect(live.groups[0].tabs.count == 2)
        // A skipped site includes its subdomains, but not a site whose name merely ends the same way.
        var mail = space(0)
        mail.tabs = [tab(1, site: "example.com"), tab(2, site: "mail.example.com"), tab(3, site: "notexample.com"), tab(4, site: "example.com.br")]
        #expect(mail.excluding(["example.com"]).tabs.map(\.id) == ["t3", "t4"])
    }

    @Test func wishesGoAlongAsOneShortLine() throws {
        var request = review()
        #expect(!String(decoding: try request.prompt(), as: UTF8.self).contains("own wishes"))
        request.preferences = "Keep work\nand home apart" + String(repeating: "!", count: 400)
        let body = String(decoding: try request.prompt(), as: UTF8.self)
        #expect(body.contains("come before the advice above: Keep work and home apart!"))
        #expect(body.contains("at most 32 characters and the reply is JSON"))
        #expect(!body.contains(String(repeating: "!", count: 290)))
        var settings = Settings()
        settings.preferences = String(repeating: "a", count: 500)
        #expect(settings.preferences.count == Settings.preferenceLimit)
        settings.preferences = ""
        #expect(settings == Settings())
    }

    @Test func browserReadsTheSidebar() throws {
        let input = """
        {"windows":[
          {"id":"little","kind":"little","spaces":[{"profile":"p","shown":true,"tabs":[]}]},
          {"id":"incognito","kind":"private","focused":true,"spaces":[{"profile":"p","shown":true,"tabs":[]}]},
          {"id":"behind","kind":"normal","focused":false,"spaces":[{"profile":"p","shown":true,"tabs":[]}]},
          {"id":"regular","kind":"normal","focused":true,"spaces":[{"profile":"p","shown":true,"activeTab":"ok",
           "topApps":[{"type":"tab","id":"top"}],"pinned":[{"type":"tab","id":"pin"}],
           "tabs":[
            {"type":"tab","id":"ok","url":"https://example.org/path","pinned":false,"asleep":false},
            {"type":"tab","id":"s","url":"https://example.org","pinned":false,"asleep":true},
            {"type":"tab","id":"p","url":"https://example.org","pinned":true,"asleep":false},
            {"type":"tab","id":"z","url":"https://example.org","pinned":false,"asleep":false,"split":"view"},
            {"type":"tab","id":"q","url":"https://example.org","pinned":false,"asleep":false,"folder":"box"},
            {"type":"tab","id":"local","url":"http://router.local","pinned":false,"asleep":false},
            {"type":"group","id":"grp","name":"Books","label":"Books","pinned":false,"items":[
              {"type":"tab","id":"child","url":"https://example.org/book","title":"A book"},
              {"type":"tab","id":"half","url":"http://nas.local","title":"Notes","split":"view"}]},
            {"type":"group","id":"blank","name":"","label":"2 tabs","pinned":false,"items":[{"type":"tab","id":"c2","url":"https://example.org"}]},
            {"type":"group","id":"stuck","name":"Pinned","pinned":true,"items":[{"type":"tab","id":"c3","url":"https://example.org"}]},
            {"type":"group","id":"team","name":"Shared","pinned":false,"sharedFolder":"f","items":[{"type":"tab","id":"c4","url":"https://example.org"}]},
            {"type":"group","id":"inner","name":"Nested","pinned":false,"parent":"grp","items":[{"type":"tab","id":"c5","url":"https://example.org"}]}
           ]}]}
        ]}
        """
        let workspace = try Workspace.decode(Data(input.utf8))
        #expect(workspace.spaces.count == 2)
        let regular = try #require(workspace.foreground)
        #expect(regular.tabs.map(\.id) == ["ok", "s"])
        #expect(regular.tabs.map(\.asleep) == [false, true])
        #expect(regular.loose == 6)
        #expect(regular.destinations.map(\.name) == ["Books"])
        #expect(regular.groups.map(\.label) == ["Books", "2 tabs", "Pinned", "Shared", "Nested"])
        #expect(regular.groups.map(\.ordinary) == [true, true, false, false, false])
        #expect(regular.groups[0].tabs.map(\.site) == ["example.org", ""])
        #expect(regular.groups[0].tabs.map(\.split) == [false, true])
        #expect(regular.excluding(["example.org"]).tabs.isEmpty)
        // The menu lists every loose tab, including the ones that stay put.
        #expect(regular.ungrouped.map(\.id) == ["ok", "s", "p", "z", "q", "local"])
        #expect(regular.excluding(["example.org"]).ungrouped.map(\.id) == regular.ungrouped.map(\.id))
        #expect(regular.ungrouped.count == regular.loose)
        for reply in ["[]", "{}", "Updating Ardia…", ""] {
            #expect(throws: TabfoldError.unreachable("Ardia sent a tab list Tabfold doesn’t recognize. An update to Tabfold may be needed.")) {
                try Workspace.decode(Data(reply.utf8))
            }
        }
    }

    @Test func theLastRegularWindowStandsInWhileAnotherKindHasFocus() {
        var one = space(1), two = space(2)
        one.focused = false
        two.focused = false
        two.window = "w2"
        let both = Workspace(spaces: [one, two])
        #expect(both.foreground == nil)
        #expect(both.visible(last: two.key)?.window == "w2")
        #expect(both.visible()?.window == "w1")
        two.shown = false
        #expect(Workspace(spaces: [one, two]).visible(last: two.key)?.window == "w1")
    }

    @Test func onlyPermittedOperations() throws {
        let plan = review().plan(Answer(groups: [Suggestion(name: "reading", tabs: [4], icon: .reading),
                                                 Suggestion(name: "Tools", tabs: [2,1], icon: .tools)]))
        #expect(plan.operations == [.create(name: "Tools", tabs: ["t1","t2"], before: "t3", icon: .tools),
                                    .move(tabs: ["t4"], group: "g"), .setIcon(group: "g", icon: .reading)])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plan.operations)) as! [[String: Any]]
        #expect(json[0]["pinned"] as? Bool == false)
        #expect(json[0]["icon"] as? String == "symbol:wrench.and.screwdriver.fill")
        #expect(json[0]["color"] == nil)
        #expect(json[1]["group"] as? String == "g")
        #expect(json[2] as? [String:String] == ["op":"group.update","group":"g","icon":"symbol:book.fill"])
        #expect(json.allSatisfy { $0["url"] == nil && $0["urls"] == nil })
        let colored = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plan.operations(colored: true))) as! [[String: Any]]
        #expect(colored[0]["color"] as? String == "grey")
        #expect(colored[1]["color"] == nil && colored[2]["color"] == nil)
    }

    /// Luna takes seconds. In 1.1 any change meanwhile threw the whole answer away.
    @Test func aPlanSurvivesWhateverElseChanges() throws {
        let r = review(5, trigger: .manual)
        let plan = r.plan(Answer(groups: [.init(name: "Reading", tabs: [4]), .init(name: "Tools", tabs: [1,2,3])]))
        func fitted(_ edit: (inout Space) -> Void) -> [Move]? {
            var live = r.space
            edit(&live)
            return plan.fitted(to: live)?.moves
        }
        #expect(fitted { _ in } == plan.moves)
        #expect(fitted { $0.active = "t5"; $0.tabs.append(tab(6)); $0.order.append("t6") } == plan.moves)
        #expect(fitted { $0.tabs.removeAll { $0.id == "t2" } }?.last?.ids == ["t1", "t3"])
        #expect(fitted { $0.tabs[0].site = "elsewhere.example" }?.last?.ids == ["t2", "t3"])
        #expect(fitted { $0.tabs[0].identity = "rewritten address" } == plan.moves)
        #expect(fitted { $0.tabs[0].identity = "another page"; $0.tabs[0].title = "Another page" }?.last?.ids == ["t2", "t3"])
        #expect(fitted { $0.tabs.removeAll { ["t1", "t2"].contains($0.id) } }?.map(\.name) == ["Reading"])
        #expect(fitted { $0.groups[0].name = "Novels" }?.map(\.name) == ["Tools"])
        #expect(fitted { $0.groups[0].icon = .custom("symbol:heart") } == plan.moves)
        #expect(fitted { $0.profile = "different" } == nil)
        #expect(fitted { $0.shown = false } == nil)
        // Someone made the same group in the meantime.
        for name in ["tools", "🛠️ Tools"] {
            #expect(fitted { $0.groups.append(TabGroup(id: "g2", name: name, members: ["t12"])) }?.last?.target == "g2")
        }
        #expect(fitted { $0.tabs.removeAll { $0.id != "t5" } } == nil)
    }

    @Test func thePageInUseWaitsWhileItsGroupIsCollapsed() {
        var r = review(trigger: .manual)
        func parts(_ groups: [Suggestion]) -> (now: [[String]], later: [[String]]) {
            let parts = r.plan(Answer(groups: groups)).split()
            return (parts.now?.moves.map(\.ids) ?? [], parts.later?.moves.map(\.ids) ?? [])
        }
        r.space.groups[0].collapsed = true
        #expect(parts([.init(name: "Reading", tabs: [1,2])]) == ([["t2"]], [["t1"]]))
        #expect(parts([.init(name: "Reading", tabs: [1])]) == ([], [["t1"]]))
        // A new group opens up, so the page stays in sight there.
        #expect(parts([.init(name: "Tools", tabs: [1,3]), .init(name: "Reading", tabs: [2])]) == ([["t1", "t3"], ["t2"]], []))
        #expect(parts([]) == ([], []))
        r.space.groups[0].collapsed = false
        #expect(parts([.init(name: "Reading", tabs: [1,2])]) == ([["t1", "t2"]], []))
    }

    @Test func aTabIsInUseUntilThePersonLeavesItOrOpensItsGroup() throws {
        var r = review(trigger: .manual)
        r.space.groups[0].collapsed = true
        let live = r.space, later = try #require(r.plan(Answer(groups: [.init(name: "Reading", tabs: [1])])).split().later)
        func after(_ change: (inout Space) -> Void) -> (inUse: Bool, group: String?) {
            var space = live
            change(&space)
            return (later.isInUse(in: space), later.destination(in: space))
        }
        #expect(after { _ in } == (true, "Reading"))
        #expect(after { $0.groups[0].label = "My reading" } == (true, "My reading"))
        #expect(after { $0 = $0.looking(at: "t2") } == (false, "Reading"))
        #expect(after { $0.groups[0].collapsed = false } == (false, "Reading"))
        // On to another page: on the same site they may well go back, elsewhere the answer is worth nothing.
        #expect(after { $0.tabs[0].identity = "another page"; $0.tabs[0].title = "Another page" } == (true, nil))
        #expect(after { $0.tabs[0].site = "elsewhere.example" } == (false, nil))
        #expect(after { $0.groups[0].name = "Novels" } == (true, nil))
        #expect(after { $0.groups[0].available = false } == (false, nil))
        #expect(after { $0.groups = [] } == (false, nil))
        #expect(after { $0.tabs.removeFirst() } == (false, nil))
    }

    @Test func keepExistingIconsAndNeverShareThem() throws {
        for value: SidebarIcon in [.unknown, .custom("symbol:star.fill"), .custom("none"),
                                   .custom("symbol:square.stack.fill"), .custom("personal")] {
            var r = review()
            r.space.groups[0].icon = value
            let plan = r.plan(Answer(groups: [.init(name: "Reading", tabs: [2], icon: .reading)]))
            #expect(plan.operations == [.move(tabs: ["t2"], group: "g")])
            let data = String(decoding: try r.prompt(), as: UTF8.self)
            #expect(!data.contains("symbol:") && !data.contains("personal"))
        }
    }

    @Test func iconDefaultsAndExplicitReset() throws {
        #expect(SidebarIcon(nil) == .unknown)
        #expect(SidebarIcon(NSNull()) == .standard)
        #expect(SidebarIcon("symbol:cpu").symbol == "cpu")
        #expect(SidebarIcon("symbol:square.stack.fill").symbol == nil)
        #expect(SidebarIcon(["unrecognized"]) == .unknown)
        let reset = BrowserOperation.setIcon(group: "g", icon: nil)
        let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(reset)) as! [String: Any]
        #expect(fields["icon"] is NSNull)
        #expect(fields.count == 3)
    }

    @Test func oneBadNumberDoesntSpoilTheAnswer() {
        let r = review(trigger: .manual)
        #expect(r.plan(Answer(groups: [.init(name: "One", tabs: [0, 1, 1, 2, 9, -3])])).moves.map(\.ids) == [["t1", "t2"]])
        let shared = r.plan(Answer(groups: [.init(name: "A", tabs: [1,2]), .init(name: "B", tabs: [2,3,4])]))
        #expect(shared.moves.map(\.ids) == [["t1","t2"], ["t3","t4"]])
        let twice = r.plan(Answer(groups: [.init(name: "Kayaks", tabs: [1]), .init(name: "kayaks", tabs: [3])]))
        #expect(twice.moves.map(\.ids) == [["t1","t3"]])
        #expect(r.plan(Answer(groups: [.init(name: "Solo", tabs: [1])])).moves.isEmpty)
        let flood = (1...500).map { Suggestion(name: "Group \($0)", tabs: [1, 2]) }
        #expect(r.plan(Answer(groups: flood)).moves.count == 1)
    }

    @Test func quietRunsNeedANewTabAndAProperName() {
        for item in [Suggestion(name: "Old tabs", tabs: [1,3]), .init(name: "Random", tabs: [2]),
                     .init(name: "Misc", tabs: [2,3]), .init(name: "?!", tabs: [2,4])] {
            #expect(review().plan(Answer(groups: [item])).moves.isEmpty)
        }
        #expect(review().plan(Answer(groups: [.init(name: "Tools", tabs: [1,2])])).moves.count == 1)
    }

    @Test func aWishForEmojiNamesWorks() {
        var r = review(trigger: .manual)
        r.preferences = "Start every name with an emoji"
        let answer = Answer(groups: [.init(name: "🎸 Learning the guitar with online lessons", tabs: [1,2]), .init(name: "🧺", tabs: [3,4])])
        #expect(r.plan(answer).moves.map(\.name) == ["🎸 Learning the guitar with online", "🧺"])
    }

    /// 1.1 offered Luna these names and then turned them down as unsafe.
    @Test func existingGroupsAreRecognizedByWhateverNameTheyHave() {
        let films = TabGroup(id: "f", name: "🎬 Films", members: ["t9"])
        #expect(named("🎬 Films", in: [films]).first?.target == "f")
        #expect(named("films", in: [films]).first?.name == "🎬 Films")
        #expect(named("Kids' films", in: [TabGroup(id: "k", name: "Kids’ films", members: ["t9"])]).first?.target == "k")
        #expect(named("General", in: [TabGroup(id: "n", name: "General", members: ["t9"])]).first?.target == "n")
        #expect(named("Cafe", in: [TabGroup(id: "c", name: "Café", members: ["t9"])]).first?.target == "c")
        // The invisible half of an emoji used to turn "✈️ Lisbon trip" into a different name.
        for full in ["✈️ Lisbon trip", "❤️ Lisbon trip", "👩‍💻 Lisbon trip", "🏴‍☠️ Lisbon trip ", "Lisbon  trip"] {
            let trip = TabGroup(id: "x", name: full, members: ["t9"])
            #expect(named("Lisbon trip", in: [trip]).first?.target == "x")
            #expect(named(trip.offered, in: [trip]).first?.name == full)
        }
        #expect(named("❤", in: [TabGroup(id: "h", name: "❤️", members: ["t9"])]).first?.target == "h")
        // Long names and names with an address in them reach Luna in a shorter form, which still counts.
        for full in [String(repeating: "Long name ", count: 12), "Invoices bob@example.com", "Site example.com/start plans"] {
            let one = TabGroup(id: "l", name: full, members: ["t9"])
            #expect(one.offered.count <= 80 && !one.offered.contains("example"))
            #expect(named(one.offered, in: [one]).first?.target == "l")
        }
        let secret = TabGroup(id: "s", name: "https://example.com/only", members: ["t9"])
        #expect(space(2, groups: [secret]).destinations.isEmpty)
        let languages = [TabGroup(id: "1", name: "C", members: ["t8"]), TabGroup(id: "2", name: "C++", members: ["t9"])]
        #expect(named("C++", in: languages).first?.target == "2")
        #expect(named("C#", [2,3], in: languages).first?.target == nil)
        // Nothing but emoji only ever matches itself.
        #expect(named("🎧", in: [TabGroup(id: "e", name: "🎬", members: ["t9"])]).isEmpty)
        #expect(named("🎬", in: [TabGroup(id: "e", name: "🎬", members: ["t9"])]).first?.target == "e")
    }

    @Test func noAmbiguousDestinations() {
        let twins = [existing, TabGroup(id: "g2", name: "READING", members: ["t11"])]
        #expect(named("Reading", [1,2], in: twins).isEmpty)
        let nearly = [TabGroup(id: "a", name: "🎬 Films", members: ["t9"]), TabGroup(id: "b", name: "Films!", members: ["t11"])]
        #expect(named("Films", [1,2], in: nearly).isEmpty)
        #expect(named("Films!", [1,2], in: nearly).first?.target == "b")
        let spaced = [TabGroup(id: "a", name: "Trip", members: ["t9"]), TabGroup(id: "b", name: "Trip ", members: ["t11"])]
        #expect(space(2, groups: spaced).destinations.isEmpty && named("Trip", [1,2], in: spaced).isEmpty)
        #expect(named("Pinned", [1,2], in: [TabGroup(id: "p", name: "Pinned", members: ["t9"], available: false)]).isEmpty)
    }

    @Test func everyTopicHasAColorArdiaKnows() {
        let known: Set<String> = ["grey", "blue", "red", "yellow", "green", "pink", "purple", "cyan", "orange"]
        #expect(GroupIcon.allCases.allSatisfy { known.contains($0.color.rawValue) })
    }
}

@Suite("Undo")
struct UndoTests {
    let reading = group("g", "Reading", [tab(9), tab(10)])
    func after(_ groups: [TabGroup], loose: [Tab], order: [String]) -> Space {
        Space(window: "w1", profile: "p1", tabs: loose, groups: groups, order: order)
    }

    @Test func anUndoFromTheFirstVersionStillWorks() throws {
        let live = space(1, groups: [reading])
        let legacy = """
        {"when":0,"key":"\(live.key)","order":["t9","t1","g"],"targets":{"t9":"g"},"names":["Reading"]}
        """
        let undo = try JSONDecoder().decode(UndoRecord.self, from: Data(legacy.utf8))
        #expect(undo.addedIcons == nil)
        #expect(undo.operations(in: live) == [.restore(tab: "t9", before: "t1")])
    }

    @Test func receiptsAndUndoRespectLaterEdits() throws {
        let input = space(4, groups: [reading])
        let r = Review(space: input, tabs: input.tabs, fresh: ["t2","t4"], trigger: .hourly, shareTitles: true)
        let plan = r.plan(Answer(groups: [.init(name: "Reading", tabs: [2]), .init(name: "Work", tabs: [1,4])]))
        let work = group("new", "Work", [tab(1), tab(4)])
        let live = after([group("g", "Reading", [tab(9), tab(10), tab(2)]), work], loose: [tab(3)], order: ["new", "t3", "g"])
        let record = try #require(plan.receipt(after: live, now: beginning))
        #expect(!plan.iconsConfirmed(after: live, receipt: record))
        #expect(plan.changes(in: record) == [GroupChange(name: "Reading", icon: .collection, count: 1, created: false),
                                             GroupChange(name: "Work", icon: .collection, count: 2, created: true)])
        var styled = live
        for index in styled.groups.indices { styled.groups[index].icon = .custom(GroupIcon.collection.ardiaValue) }
        #expect(plan.iconsConfirmed(after: styled, receipt: record))
        #expect(record.operations(in: live) == [.restore(tab: "t4", before: "g"), .restore(tab: "t2", before: "t3"),
                                                .restore(tab: "t1", before: "t2")])
        var edited = live
        edited.groups[1].members = ["t4", "new-user-tab"]
        #expect(record.restorable(in: edited) == ["t2","t4"])
        // A new name is no reason to refuse.
        edited.groups[1].name = "Renamed"
        #expect(record.restorable(in: edited) == ["t2","t4"])
        edited.groups[1].ordinary = false
        #expect(record.restorable(in: edited) == ["t2"])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record.operations(in: edited))) as! [[String: Any]]
        #expect(json[0]["group"] is NSNull)
        #expect(json[0]["op"] as? String == "tab.move")
        // A tab the person has put in another group stays there.
        var regrouped = live
        regrouped.groups[0].members.append("t4")
        regrouped.groups[1].members = ["t1"]
        #expect(record.restorable(in: regrouped) == ["t1","t2"])
        // Reopened windows get a new id, but their groups keep theirs.
        edited.window = "other"
        #expect(!record.operations(in: edited).isEmpty)
        #expect(record.operations(in: space(4)).isEmpty)
    }

    @Test func halfOfASplitViewStaysWithTheOtherHalf() {
        var one = tab(1)
        one.split = true
        let live = after([group("g", "Reading", [one, tab(2), tab(9)])], loose: [], order: ["g"])
        let record = UndoRecord(when: beginning, key: live.key, order: ["t1", "t2", "g"], targets: ["t1": "g", "t2": "g"], names: ["Reading"], addedIcons: nil)
        #expect(record.restorable(in: live) == ["t2"])
    }

    /// Replays an undo on the fake sidebar, which places tabs the way Ardia does.
    func order(of record: UndoRecord, in live: Space) async -> [String] {
        let browser = FakeBrowser(live)
        #expect((try? await browser.apply(record.operations(in: live))) == true)
        return await browser.live.order
    }
    func record(_ order: [String], _ targets: [String: String], in live: Space) -> UndoRecord {
        UndoRecord(when: beginning, key: live.key, order: order, targets: targets, names: [], addedIcons: nil)
    }

    @Test func everyTabGoesBackToItsOldPlace() async {
        // The last tab had nothing behind it.
        var live = after([group("g", "Reading", [tab(9), tab(1), tab(3)])], loose: [tab(2)], order: ["g", "t2"])
        #expect(await order(of: record(["g", "t1", "t2", "t3"], ["t1": "g", "t3": "g"], in: live), in: live) == ["g", "t1", "t2", "t3"])
        // Every loose tab went into a new group, which disappears again.
        live = after([group("n", "New", [tab(1), tab(2), tab(3)])], loose: [], order: ["n"])
        #expect(await order(of: record(["t1", "t2", "t3"], ["t1": "n", "t2": "n", "t3": "n"], in: live), in: live) == ["t1", "t2", "t3"])
        // The group the tabs joined has nothing else left in it, so it can't mark a place.
        live = after([group("g", "Reading", [tab(1), tab(3)])], loose: [tab(2)], order: ["t2", "g"])
        #expect(await order(of: record(["t1", "g", "t2", "t3"], ["t1": "g", "t3": "g"], in: live), in: live) == ["t1", "t2", "t3"])
        // One of them was dragged out again and now lives at the end.
        live = after([group("n", "Trip", [tab(1), tab(3)])], loose: [tab(4), tab(5), tab(2)], order: ["n", "t4", "t5", "t2"])
        #expect(await order(of: record(["t1", "t2", "t3", "t4", "t5"], ["t1": "n", "t2": "n", "t3": "n"], in: live), in: live) == ["t1", "t3", "t4", "t5", "t2"])
        // A neighbor went to the top. The tab that used to be first is first again.
        live = after([group("n", "Trip", [tab(1), tab(4)])], loose: [tab(5), tab(2), tab(3), tab(6)], order: ["t5", "n", "t2", "t3", "t6"])
        #expect(await order(of: record(["t1", "t2", "t3", "t4", "t5", "t6"], ["t1": "n", "t4": "n"], in: live), in: live) == ["t1", "t5", "t2", "t3", "t4", "t6"])
        // The person turned the whole list around.
        live = after([group("n", "Trip", [tab(2), tab(3)])], loose: [tab(5), tab(4), tab(1)], order: ["t5", "t4", "n", "t1"])
        #expect(await order(of: record(["t1", "t2", "t3", "t4", "t5"], ["t2": "n", "t3": "n"], in: live), in: live) == ["t2", "t3", "t5", "t4", "t1"])
        // In a window where nothing is familiar, the tabs stay where their group was.
        live = after([group("n", "Trip", [tab(2), tab(3)])], loose: [tab(8), tab(9)], order: ["t8", "n", "t9"])
        #expect(await order(of: record(["t1", "t2", "t3"], ["t2": "n", "t3": "n"], in: live), in: live) == ["t8", "t2", "t3", "t9"])
        // Neighbors that closed in the meantime are passed over, and new tabs keep their place.
        live = after([group("g", "Reading", [tab(9), tab(2), tab(4)])], loose: [tab(5), tab(1)], order: ["t5", "t1", "g"])
        #expect(await order(of: record(["t1", "t2", "t3", "t4", "g"], ["t2": "g", "t4": "g"], in: live), in: live) == ["t5", "t1", "t2", "t4", "g"])
    }
}
