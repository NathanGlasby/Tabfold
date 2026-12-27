import Foundation
import Testing
@testable import TabfoldCore

@Suite("Local activity")
struct ScheduleTests {
    @Test func presenceRequiresRecentInputInArdia() {
        #expect(present.engaged)
        #expect(!absent.engaged)
        #expect(!background.engaged)
        #expect(!Presence(frontmost: true, awake: false, inputAge: 1, sinceActivation: 4).engaged)
        #expect(!Presence(frontmost: true, awake: true, inputAge: 8, sinceActivation: 4).engaged)
        #expect(!Presence(frontmost: true, awake: true, inputAge: .infinity, sinceActivation: 9).engaged)
        #expect(!Presence(frontmost: true, awake: true, inputAge: -1, sinceActivation: 9).engaged)
        #expect(!Presence(frontmost: true, awake: true, inputAge: 46, sinceActivation: 90).engaged)
    }

    @Test func startupAndHourly() {
        var watch = Watch(space: space(2), now: beginning)
        func reason(_ n: Double) -> Trigger? {
            watch.trigger(in: space(3), settings: Settings(), now: time(n), present: true, lastAttempt: nil)
        }
        #expect(reason(99_999) == nil)
        watch.observe(space(3), now: time(200), focusedWork: false)
        #expect(watch.upcoming(in: space(3), settings: Settings(), now: time(200), lastAttempt: nil) == Upcoming(trigger: .hourly, at: time(3600)))
        #expect(reason(3599) == nil)
        #expect(reason(3600) == .hourly)
        #expect(watch.trigger(in: space(3), settings: Settings(), now: time(3600), present: false, lastAttempt: nil) == nil)
        watch.reviewed(["t1","t2","t3"], at: time(3600))
        #expect(reason(10800) == nil)
        #expect(watch.upcoming(in: space(3), settings: Settings(), now: time(10800), lastAttempt: nil) == nil)
    }

    @Test func burstRequiresFourOpenTabsAndQuietPeriod() {
        var watch = Watch(space: space(2), now: beginning)
        func reason(_ n: Double, previous: Date? = nil) -> Trigger? {
            watch.trigger(in: space(6), settings: Settings(), now: time(n), present: true, lastAttempt: previous)
        }
        watch.observe(space(5), now: time(60), focusedWork: false)
        #expect(reason(100) == nil)
        watch.observe(space(6), now: time(122), focusedWork: false)
        #expect(reason(146) == nil)
        #expect(reason(147) == .burst)
        #expect(reason(147, previous: beginning) == nil)
        #expect(reason(600, previous: beginning) == .burst)
        // Switched off, the same tabs wait for the hourly look.
        var off = Settings()
        off.bursts = false
        #expect(watch.trigger(in: space(6), settings: off, now: time(600), present: true, lastAttempt: nil) == nil)
        #expect(watch.trigger(in: space(6), settings: off, now: time(3600), present: true, lastAttempt: nil) == .hourly)
        watch.observe(space(4), now: time(604), focusedWork: false)
        #expect(reason(630) == nil)
    }

    @Test func slowOpeningsDontCountAsABurst() {
        var watch = Watch(space: space(2), now: beginning)
        for n in 3...6 { watch.observe(space(n), now: time(Double(n) * 90), focusedWork: false) }
        #expect(watch.trigger(in: space(6), settings: Settings(), now: time(600), present: true, lastAttempt: nil) == nil)
    }

    @Test func browsingOnInANewTabKeepsTheBurst() {
        var watch = Watch(space: space(1), now: beginning)
        var live = space(5)
        watch.observe(live, now: time(30), focusedWork: false)
        live.tabs[0].active = false
        live.tabs[4].active = true
        live.tabs[4].site = "somewhere-else.example"
        watch.observe(live, now: time(300), focusedWork: false)
        #expect(watch.pending["t5"] == time(300))
        #expect(watch.trigger(in: live, settings: Settings(), now: time(326), present: true, lastAttempt: nil) == .burst)
    }

    @Test func longFocusRequiresActiveWorkAndNextTab() {
        var session = FocusSession()
        var watch = Watch(space: space(2), now: beginning)
        for i in 0..<30 { session.record(active: "t1", now: time(Double(i)*20), engaged: true) }
        #expect(!session.qualifies(at: time(599)))
        session.record(active: "t1", now: time(600), engaged: true)
        #expect(session.qualifies(at: time(600)))
        session.record(active: "t3", now: time(620), engaged: true)
        #expect(session.qualifies(at: time(620)))
        watch.observe(space(3), now: time(620), focusedWork: session.qualifies(at: time(620)))
        #expect(watch.trigger(in: space(3), settings: Settings(), now: time(647), present: true, lastAttempt: nil) == .focus)
        var options = Settings()
        options.focus = false
        #expect(watch.trigger(in: space(3), settings: options, now: time(647), present: true, lastAttempt: nil) == nil)
    }

    /// Four days of real use never counted as focused, because one pause to read started the count again.
    @Test func readingPausesDontResetFocus() {
        var session = FocusSession()
        for i in 0...20 { session.record(active: "t1", now: time(Double(i)*20), engaged: true) }          // 400 s of work
        for i in 21...30 { session.record(active: "t1", now: time(Double(i)*20), engaged: false) }        // 200 s of reading
        session.record(active: "t2", now: time(620), engaged: true)                                       // a glance elsewhere
        for i in 32...41 { session.record(active: "t1", now: time(Double(i)*20), engaged: true) }
        #expect(!session.qualifies(at: time(820)))
        for i in 42...43 { session.record(active: "t1", now: time(Double(i)*20), engaged: true) }
        #expect(session.qualifies(at: time(860)))
        #expect(session.qualifies(at: time(860 + 300)))
        #expect(!session.qualifies(at: time(860 + 301)))
        #expect(!session.qualifies(at: time(800)))
        // Two moments of activity far apart say nothing about the time between them.
        var gaps = FocusSession()
        for i in 0...20 { gaps.record(active: "t1", now: time(Double(i)*200), engaged: true) }
        #expect(!gaps.qualifies(at: time(4000)))
        // A long break does start it again.
        var broken = FocusSession()
        for i in 0...25 { broken.record(active: "t1", now: time(Double(i)*20), engaged: true) }
        for i in 0...10 { broken.record(active: "t1", now: time(1000 + Double(i)*20), engaged: true) }
        #expect(!broken.qualifies(at: time(1200)))
    }

    @Test func relatedTabsGetAnEarlierLook() {
        var before = space(0)
        before.tabs = [tab(1, title: "Lisbon apartments near Alfama"), tab(2, title: "Quarterly budget")]
        before.order = ["t1", "t2"]
        func arrival(_ new: Tab, settings: Settings = Settings()) -> Upcoming? {
            var watch = Watch(space: before, now: beginning)
            var live = before
            live.tabs.append(new)
            live.order.append(new.id)
            watch.observe(live, now: time(100), focusedWork: false)
            return watch.upcoming(in: live, settings: settings, now: time(100), lastAttempt: nil)
        }
        #expect(arrival(tab(3, title: "Trams in Lisbon")) == Upcoming(trigger: .related, at: time(125)))
        #expect(arrival(tab(3, title: "Sourdough starter")) == Upcoming(trigger: .hourly, at: time(3600)))
        #expect(arrival(tab(3, site: "docs.site2.example", title: "Help"))?.trigger == .related)
        var off = Settings()
        off.checksRelated = false
        #expect(arrival(tab(3, title: "Trams in Lisbon"), settings: off)?.trigger == .hourly)
    }

    @Test func likenessIgnoresBigSitesAndFillerWords() {
        #expect(Likeness.sameSite("docs.python.org", "python.org"))
        #expect(!Likeness.sameSite("mail.google.com", "google.com"))
        #expect(!Likeness.sameSite("", ""))
        #expect(!Likeness.agree(Likeness.words("Watch this video online"), Likeness.words("Best video to watch today")))
        #expect(Likeness.agree(Likeness.words("Kayaks for beginners"), Likeness.words("Which kayak should I buy?")))
        #expect(!Likeness.agree(Likeness.words("Blue lamp"), Likeness.words("Blue wool")))
        #expect(Likeness.words("GitHub issues", site: "github.com") == ["issue"])
        let groups = [group("g", "Home gym", [tab(8, site: "rogue.example", title: "Squat rack")])]
        let live = Space(window: "w", profile: "p", tabs: [tab(1, title: "Adjustable squat stands")], groups: groups)
        #expect(live.hasLikelyMatch(for: ["t1"], among: live.tabs))
        #expect(!live.hasLikelyMatch(for: [], among: live.tabs))
    }

    @Test func ignoresReloadsAndBackgroundRedirects() {
        var changed = space(2)
        var watch = Watch(space: changed, now: beginning)
        changed.tabs[0].identity = "different"
        changed.tabs[0].title = "Inbox (123)"
        changed.tabs[1].site = "redirect.example"
        watch.observe(changed, now: time(100), focusedWork: true)
        #expect(watch.pending.isEmpty)
        changed.tabs[0].site = "new.example"
        watch.observe(changed, now: time(120), focusedWork: true)
        #expect(Set(watch.pending.keys) == ["t1"])
        #expect(!watch.afterFocus)
        #expect(watch.burstIDs.isEmpty)
    }

    @Test func ungroupedTabsStayOut() {
        var watch = Watch(space: space(2, groups: [TabGroup(id: "g", name: "Music", members: ["t3","t4"])]), now: beginning)
        watch.observe(space(4), now: time(1000), focusedWork: true)
        #expect(watch.pending.isEmpty)
        #expect(watch.protected == ["t3","t4"])
        #expect(watch.candidates(in: space(4)).count == 2)
        #expect(watch.candidates(in: space(4), manual: true).count == 4)
        var changed = space(4)
        changed.tabs[2].site = "something-new.example"
        watch.observe(changed, now: time(1010), focusedWork: false)
        #expect(watch.protected == ["t4"])
    }

    @Test func aDetourOverASettingsPageChangesNothing() {
        var watch = Watch(space: space(3, groups: [TabGroup(id: "g", name: "Music", members: ["t4"])]), now: beginning)
        let four = space(4)
        watch.observe(four, now: time(10), focusedWork: false)
        #expect(watch.protected == ["t4"])
        // Both tabs show a page without a public address for a while. They keep their place in the sidebar.
        var away = four
        away.tabs.removeAll { ["t3", "t4"].contains($0.id) }
        watch.observe(away, now: time(20), focusedWork: false)
        watch.observe(four, now: time(30), focusedWork: false)
        #expect(watch.pending.isEmpty)
        #expect(watch.protected == ["t4"])
        // A brand-new tab that starts on such a page is still new once it goes somewhere.
        var five = space(5)
        five.tabs.removeLast()
        watch.observe(five, now: time(40), focusedWork: false)
        #expect(watch.pending.isEmpty)
        watch.observe(space(5), now: time(50), focusedWork: false)
        #expect(Set(watch.pending.keys) == ["t5"])
    }

    @Test func allowingASiteAgainDoesntMakeItsTabsNew() {
        var watch = Watch(space: space(5, groups: [TabGroup(id: "g", name: "Music", members: ["t6"])]), now: beginning)
        let all = space(6)
        watch.observe(all, now: time(10), focusedWork: false)
        let sites = (1...6).map { "site\($0).example" }
        watch.observe(all.excluding(sites), now: time(20), focusedWork: false)
        #expect(all.excluding(sites).tabs.isEmpty)
        watch.observe(all, now: time(30), focusedWork: false)
        #expect(watch.pending.isEmpty)
        #expect(watch.protected == ["t6"])
    }

    @Test func aNewWindowBringsNewTabsButDraggedOnesAreOld() {
        var memory = Memory()
        var first = space(3, groups: [TabGroup(id: "g", name: "Music", members: ["t8"])])
        _ = memory.observe(first, now: beginning)
        // A window that was already there at the first look.
        var other = space(0)
        other.window = "w2"
        other.tabs = [tab(20), tab(21)]
        other.order = ["t20", "t21"]
        #expect(memory.observe(other, now: beginning).pending.isEmpty)
        // One that opened later, with three new tabs, one from the first window and one out of its group.
        var opened = space(0)
        opened.window = "w3"
        opened.tabs = [tab(30), tab(31), tab(32), tab(3), tab(8)]
        opened.order = opened.tabs.map(\.id)
        let watch = memory.observe(opened, now: time(60), opened: true)
        #expect(Set(watch.pending.keys) == ["t30", "t31", "t32"])
        #expect(watch.protected == ["t8"])
        first.tabs.removeLast()
        #expect(memory.observe(first, now: time(70)).pending.isEmpty)
    }

    /// Ardia gives its windows new names when it restarts. Tabs the person took out of a group used to lose their protection.
    @Test func aRestartKeepsWhatIsKnownAboutTheTabs() {
        var memory = Memory()
        var before = space(4, groups: [TabGroup(id: "g", name: "Music", members: ["t5", "t6"])])
        _ = memory.observe(before, now: beginning)
        // One tab leaves the group, and a new one opens.
        before = space(5, groups: [TabGroup(id: "g", name: "Music", members: ["t6"])])
        before.tabs.append(tab(7))
        before.order.append("t7")
        #expect(memory.observe(before, now: time(10)).protected == ["t5"])
        // An older window once knew that tab too. Only the latest sighting counts.
        var older = space(0)
        older.window = "w0"
        older.tabs = [tab(5)]
        older.order = ["t5"]
        memory.watches[older.key] = Watch(space: older, now: time(-9000))
        var after = before
        after.window = "w9"
        after.tabs += [tab(8), tab(6)]
        after.order += ["t8", "t6"]
        after.groups = []
        let watch = memory.observe(after, now: time(20))
        #expect(watch.protected == ["t5", "t6"])
        #expect(watch.pending == ["t7": time(10)])
        #expect(Set(watch.known.keys) == Set(after.tabs.map(\.id)))
        #expect(watch.candidates(in: after).map(\.id) == ["t1", "t2", "t3", "t4", "t7", "t8"])
    }

    /// 1.1 left sleeping tabs out, so an update must not take them for a burst of new ones.
    @Test func sleepingTabsAreNotNewAfterAnUpdate() throws {
        let old = """
        {"known":{"t1":"\(Privacy.digest("site1.example"))"},"inGroups":[],"protected":[],"pending":{},
         "lastSeen":0,"lastReview":0,"afterFocus":false,"burstIDs":[]}
        """
        var watch = try JSONDecoder().decode(Watch.self, from: Data(old.utf8))
        var live = space(6)
        for i in 1...4 { live.tabs[i].asleep = true }
        watch.observe(live, now: beginning, focusedWork: false)
        #expect(Set(watch.pending.keys) == ["t6"])
        live.tabs.append(tab(7, asleep: true))
        live.order.append("t7")
        watch.observe(live, now: time(10), focusedWork: false)
        #expect(Set(watch.pending.keys) == ["t6", "t7"])
        #expect(watch.candidates(in: live).count == 7)
    }

    @Test func settingTheClockBackDoesntHoldThingsUp() {
        var watch = Watch(space: space(2), now: time(90_000))
        watch.observe(space(3), now: time(90_000), focusedWork: false)
        watch.observe(space(3), now: beginning, focusedWork: false)
        let next = watch.upcoming(in: space(3), settings: Settings(), now: beginning, lastAttempt: time(90_000))
        #expect(next == Upcoming(trigger: .hourly, at: time(3600)))
        var memory = Memory()
        memory.retryAfter = time(90_000)
        memory.prune(at: beginning)
        #expect(memory.retryAfter == nil)
        memory.retryAfter = time(3000)
        memory.prune(at: beginning)
        #expect(memory.retryAfter == time(3000))
    }
}

@Suite("Memory")
struct MemoryTests {
    @Test func keepsNoTitlesURLsOrSites() throws {
        var memory = Memory()
        var page = space(1)
        page.tabs[0] = Tab(id: "sample-id", site: "personal.example", title: "Do not save this", identity: "secret")
        page.order = ["sample-id"]
        page.groups = [group("g", "Reading", [tab(9, site: "grouped.example", title: "Nor this")])]
        _ = memory.observe(page, now: beginning)
        _ = memory.observe(space(4), now: time(40))
        let data = try JSONEncoder().encode(memory)
        let saved = String(decoding: data, as: UTF8.self)
        for word in ["personal.example", "site2.example", "secret", "Do not save this", "https://", "grouped.example", "Nor this"] {
            #expect(!saved.contains(word))
        }
        let restored = try JSONDecoder().decode(Memory.self, from: data)
        #expect(restored.watches[page.key]?.pending.count == 4)
        memory.prune(at: time(35 * 86400))
        #expect(memory.watches.isEmpty)
    }

    /// A file written by 1.1.1, with only the things in it that 1.1.1 knew about.
    @Test func readsAFileFromTheLastVersion() throws {
        let file = """
        {"attempts":["2026-12-21T10:00:00Z"],"history":[
          {"groups":["Reading"],"id":"6F0E3B5C-0C55-4E0B-9C61-0B6E0C2C8E11","message":"Grouped 2 tabs","moved":2,"trigger":"Several new tabs","when":"2026-12-21T10:00:05Z"},
          {"groups":[],"id":"6F0E3B5C-0C55-4E0B-9C61-0B6E0C2C8E12","message":"No clear matches","moved":0,"trigger":"Hourly check","when":"2026-12-21T09:00:05Z"}],
         "lastAttempt":"2026-12-21T10:00:00Z","seeded":true,
         "settings":{"bursts":true,"enabled":true,"excluded":["bank.example"],"focus":false,"revealInThaw":true,"shareTitles":true},
         "undo":{"addedIcons":{},"key":"k","names":["Reading"],"order":["t1","t2"],"targets":{"t1":"g"},"when":"2026-12-21T10:00:05Z"},
         "watches":{"k":{"afterFocus":false,"burstIDs":[],"inGroups":["t1"],"known":{"t2":"x"},"lastReview":"2026-12-21T10:00:00Z",
           "lastSeen":"2026-12-21T10:00:00Z","pending":{},"protected":[]}}}
        """
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let store = LocalStore(directory: place)
        try Data(file.utf8).write(to: store.file)
        let memory = try store.read()
        #expect(memory.history.count == 2 && memory.history[0].trigger == .burst && memory.history[0].changes == nil)
        #expect(memory.undos.count == 1)
        #expect(memory.settings.checksRelated && !memory.settings.colorsGroups && memory.settings.preferences.isEmpty)
        #expect(!memory.settings.focus && memory.settings.revealInThaw == true && memory.settings.excluded == ["bank.example"])
        try store.save(memory)
        #expect(try store.read().history.count == 2)
        let mode = try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    /// 1.1.1 refuses the whole file over one unknown reason, so going back a version must not hit one.
    @Test func theLastVersionCanReadWhatThisOneWrites() throws {
        var memory = Memory()
        memory.record(Entry("Grouped 2 tabs", when: beginning, trigger: .related, moved: 2, groups: ["A"],
                            changes: [GroupChange(name: "A", icon: .code, count: 2, created: true)]))
        let data = try JSONEncoder().encode(memory)
        let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entry = try #require((raw["history"] as? [[String: Any]])?.first)
        #expect(["Hourly check", "Several new tabs", "After focused work", "Organize now"].contains(entry["trigger"] as? String))
        for key in ["id", "when", "message", "moved", "groups"] { #expect(entry[key] != nil) }
        #expect(try JSONDecoder().decode(Memory.self, from: data).history[0].trigger == .related)
    }

    @Test func emptyChecksShareALineAndNeverPushOutGroupings() {
        var memory = Memory()
        for i in 0..<5 { memory.record(Entry("No clear matches", when: time(Double(i) * 60), trigger: .hourly)) }
        #expect(memory.history.count == 1 && memory.history[0].times == 5)
        memory.record(Entry("Grouped 1 tab", when: time(400), trigger: .hourly, moved: 1, groups: ["A"]))
        memory.record(Entry("No clear matches", when: time(500), trigger: .hourly))
        #expect(memory.history.map(\.moved) == [0, 1, 0])
        for i in 1...(Memory.historyLimit + 50) {
            memory.record(Entry(i.isMultiple(of: 2) ? "No clear matches" : "Ardia didn’t confirm any moves.", when: time(Double(i) * 1000)))
        }
        #expect(memory.history.count == Memory.historyLimit)
        #expect(memory.history.last?.moved == 1)
    }

    /// Once the list was full of groupings, every other line used to be gone the moment it was written.
    @Test func aListFullOfGroupingsStillTakesOtherLines() {
        var memory = Memory()
        func group(_ i: Int) { memory.record(Entry("Grouped 2 tabs", when: time(Double(i) * 100), trigger: .hourly, moved: 2)) }
        for i in 1...Memory.historyLimit { group(i) }
        for i in 1...50 { memory.record(Entry("Line \(i)", when: time(1_000_000 + Double(i)))) }
        #expect(memory.history.count == Memory.historyLimit)
        #expect(memory.history.prefix { $0.moved == 0 }.map(\.message) == (31...50).reversed().map { "Line \($0)" })
        // They make room again as newer groupings come in.
        for i in 0..<30 { group(20_000 + i) }
        #expect(memory.history.count == Memory.historyLimit && memory.history.allSatisfy { $0.moved == 2 })
    }

    /// A finished plan can wait for a while, and people go on browsing meanwhile.
    @Test func aReviewOnlySettlesWhatItSaw() {
        var watch = Watch(space: space(2), now: beginning)
        watch.observe(space(3), now: time(100), focusedWork: true)
        watch.observe(space(4), now: time(200), focusedWork: true)
        let all = Set(space(4).order)
        watch.reviewed(all, at: time(150))
        #expect(watch.pending == ["t4": time(200)] && watch.lastReview == time(150))
        // It opened after focused work, so it still gets the early look that promises.
        #expect(watch.upcoming(in: space(4), settings: Settings(), now: time(300), lastAttempt: nil) == Upcoming(trigger: .focus, at: time(225)))
        watch.reviewed(all, at: time(250))
        #expect(watch.pending.isEmpty && !watch.afterFocus)
        // A plan from before that look may still go ahead after it. The hourly check doesn't start over from there.
        watch.reviewed(["t1"], at: time(150))
        #expect(watch.lastReview == time(250))
    }

    /// Several plans can wait at the same time, so each has a line of its own to take back.
    @Test func aLineCanBeTakenBack() {
        var memory = Memory()
        for i in 0..<3 { memory.record(Entry("Found a group", when: time(Double(i) * 60), trigger: .hourly), alone: true) }
        memory.record(Entry("Grouped 1 tab", when: time(400), trigger: .hourly, moved: 1))
        #expect(memory.history.allSatisfy { $0.times == nil })
        let lines = memory.history.dropFirst().map(\.id)
        for (left, line) in [(3, lines[2]), (2, lines[0]), (1, lines[1]), (1, lines[1])] {
            memory.retract(line)
            #expect(memory.history.count == left && !memory.history.contains { $0.id == line })
        }
        #expect(memory.history.map(\.message) == ["Grouped 1 tab"])
    }

    /// One click used to turn two hourly checks into "Organize Now, 3 times".
    @Test func onlyChecksForTheSameReasonShareALine() {
        var memory = Memory()
        for (i, trigger) in [Trigger.hourly, .hourly, .manual, .hourly, .related, .related].enumerated() {
            memory.record(Entry("No clear matches", when: time(Double(i) * 60), trigger: trigger))
        }
        #expect(memory.history.map(\.trigger) == [.related, .hourly, .manual, .hourly])
        #expect(memory.history.map(\.times) == [2, nil, nil, 2])
    }

    @Test func undosAreCappedAndDroppedOnceTheTabsMoveOn() {
        var memory = Memory()
        let live = space(2, groups: [group("g", "Reading", [tab(9)])])
        for i in 1...14 {
            memory.undos.insert(UndoRecord(when: time(Double(i)), key: live.key, order: ["t9"], targets: ["t9": "g"], names: ["Reading"], addedIcons: nil), at: 0)
        }
        // The README promises the last ten, for a week.
        #expect(memory.undos.count == 10)
        #expect(memory.undo?.when == time(14))
        var later = memory
        later.prune(at: time(7 * 86400))
        #expect(later.undos.count == 10)
        later.prune(at: time(7 * 86400 + 10))
        #expect(later.undos.map(\.when) == [14, 13, 12, 11, 10].map(time))
        memory.dropSpentUndos(in: [live])
        #expect(memory.undos.count == Memory.undoLimit)
        // Its window may be closed for a while, or the group is in another one by now.
        var other = live
        other.window = "w2"
        memory.dropSpentUndos(in: [])
        memory.dropSpentUndos(in: [space(2), other])
        #expect(memory.undos.count == Memory.undoLimit)
        memory.dropSpentUndos(in: [space(2)])
        #expect(memory.undos.isEmpty && memory.undo == nil)
    }
}
