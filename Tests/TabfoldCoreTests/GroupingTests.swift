import Foundation
import Testing
@testable import TabfoldCore

@Suite("Privacy and grouping")
struct GroupingTests {
    let existing = TabGroup(id: "g", name: "Reading", members: ["t9","t10"])
    func review(_ n: Int = 4, fresh: Set<String> = ["t2","t4"], trigger: Trigger = .hourly) -> Review {
        let input = space(n, groups: [existing])
        return Review(space: input, tabs: input.tabs, fresh: fresh, trigger: trigger, shareTitles: true)
    }

    @Test func namesAndSites() {
        #expect(Privacy.site("https://www.Example.org/a?q=secret") == "example.org")
        for url in ["file:///my/data", "ardia://settings", "http://127.0.0.1:8000", "http://[::1]:80",
                    "ftp://example.org", "http://user:password@example.org/x", "http://localhost",
                    "http://nas.local/path", "http://router.home.arpa", "about:blank", "https://foo.internal"] {
            #expect(Privacy.site(url) == nil)
        }
        #expect(Privacy.trim("One two https://www.example.com/password?secret=hello token=123 abc@site.com") == "One two")
        #expect(!Review.safeName("Other"))
        #expect(!Review.safeName("Open; rm -rf"))
        #expect(!Review.safeName("Read\nthings"))
        #expect(!Review.safeName("https://example.com/abc"))
        #expect(Review.safeName("SwiftUI & Apple"))
    }

    @Test func promptUsesOnlyAllowedData() throws {
        var request = review()
        request.tabs[0].title = "Music https://example.com/full?q=secret private@example.org"
        request.tabs[0].identity = "private-digest"
        let body = String(decoding: try request.prompt(), as: UTF8.self)
        #expect(body.contains("Music"))
        #expect(body.contains("Reading"))
        for disallowed in ["\"t1\"","\"w1\"", "secret", "private@", "private-digest", "example.com/full"] {
            #expect(!body.contains(disallowed))
        }
        request.shareTitles = false
        let withoutTitles = String(decoding: try request.prompt(), as: UTF8.self)
        #expect(!withoutTitles.contains("Music"))
        #expect(!withoutTitles.contains("\"title\""))
    }

    @Test func browserFiltersUnsafeRows() throws {
        let input = """
        {"windows":[
          {"id":"little","kind":"little","spaces":[{"profile":"p","shown":true,"tabs":[]}]},
          {"id":"incognito","kind":"private","spaces":[{"profile":"p","shown":true,"tabs":[]}]},
          {"id":"regular","kind":"normal","focused":true,"spaces":[{"profile":"p","shown":true,"activeTab":"ok",
           "topApps":[{"type":"tab","id":"top"}],"pinned":[{"type":"tab","id":"pin"}],
           "tabs":[
            {"type":"tab","id":"ok","url":"https://example.org/path","pinned":false,"asleep":false},
            {"type":"tab","id":"s","url":"https://example.org","pinned":false,"asleep":true},
            {"type":"tab","id":"p","url":"https://example.org","pinned":true,"asleep":false},
            {"type":"tab","id":"z","url":"https://example.org","pinned":false,"asleep":false,"split":"view"},
            {"type":"tab","id":"q","url":"https://example.org","pinned":false,"asleep":false,"folder":"box"},
            {"type":"tab","id":"local","url":"http://router.local","pinned":false,"asleep":false},
            {"type":"group","id":"grp","name":"Books","pinned":false,"items":[{"type":"tab","id":"child"}]}
           ]}]}
        ]}
        """
        let workspace = try Workspace.decode(Data(input.utf8))
        #expect(workspace.spaces.count == 1)
        let regular = try #require(workspace.foreground)
        #expect(regular.tabs.map(\.id) == ["ok"])
        #expect(regular.destinations.map(\.name) == ["Books"])
        #expect(regular.excluding(["example.org"]).tabs.isEmpty)
    }

    @Test func onlyPermittedOperations() throws {
        let r = review()
        let plan = try r.plan(Answer(groups: [Suggestion(name: "reading", tabs: [4]), Suggestion(name: "Tools", tabs: [2,1])]))
        #expect(plan.operations == [.create(name: "Tools", tabs: ["t1","t2"], before: "t3"), .move(tabs: ["t4"], group: "g")])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plan.operations)) as! [[String: Any]]
        #expect(json[0]["pinned"] as? Bool == false)
        #expect(json[1]["group"] as? String == "g")
        #expect(json.allSatisfy { $0["url"] == nil && $0["urls"] == nil })
        #expect(plan.stillValid(in: r.space))
        var live = r.space
        live.tabs[0].identity = "changed"
        #expect(!plan.stillValid(in: live))
        live = r.space
        live.active = "t2"
        #expect(!plan.stillValid(in: live))
        live = r.space
        live.profile = "different"
        #expect(!plan.stillValid(in: live))
    }

    @Test func rejectsUnknownNumbersOverlapAndUnrelatedSuggestions() throws {
        let r = review()
        for numbers in [[0,1], [1,1], [1,5], [-1,2]] {
            #expect(throws: TabfoldError.self) { try r.plan(Answer(groups: [.init(name: "One", tabs: numbers)])) }
        }
        #expect(throws: TabfoldError.self) {
            try r.plan(Answer(groups: [.init(name: "A", tabs: [1,2]), .init(name: "B", tabs: [2,3])]))
        }
        for item in [Suggestion(name: "Old tabs", tabs: [1,3]), .init(name: "Random", tabs: [2]),
                     .init(name: "Misc", tabs: [2,3]), .init(name: "ref\ncommand", tabs: [2,4])] {
            #expect(try r.plan(Answer(groups: [item])).moves.isEmpty)
        }
    }

    @Test func noAmbiguousOrHiddenDestinations() throws {
        var r = review()
        r.space.groups.append(TabGroup(id: "g2", name: "READING", members: ["t11"]))
        #expect(try r.plan(Answer(groups: [.init(name: "Reading", tabs: [1,2])])).moves.isEmpty)
        r = review()
        r.space.groups[0].collapsed = true
        #expect(try r.plan(Answer(groups: [.init(name: "Reading", tabs: [1,2])])).moves.isEmpty)
    }

    @Test func receiptsAndUndoRespectLaterEdits() throws {
        let r = review()
        let plan = try r.plan(Answer(groups: [.init(name: "Reading", tabs: [2]), .init(name: "Work", tabs: [1,4])]))
        let after = Space(window: "w1", profile: "p1", tabs: [tab(3)], groups: [
            TabGroup(id: "g", name: "Reading", members: ["t9","t10","t2"]),
            TabGroup(id: "new", name: "Work", members: ["t1","t4"])])
        let record = try #require(plan.receipt(after: after, now: beginning))
        #expect(record.operations(in: after) == [.restore(tab: "t4", before: "g"), .restore(tab: "t2", before: "t3"),
                                                 .restore(tab: "t1", before: "t2")])
        var edited = after
        edited.groups[1].members = ["t4", "new-user-tab"]
        #expect(record.restorable(in: edited) == ["t2","t4"])
        edited.groups[1].name = "Renamed"
        #expect(record.restorable(in: edited) == ["t2"])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record.operations(in: edited))) as! [[String: Any]]
        #expect(json[0]["group"] is NSNull)
        #expect(json[0]["op"] as? String == "tab.move")
        edited.window = "other"
        #expect(record.operations(in: edited).isEmpty)
    }
}
