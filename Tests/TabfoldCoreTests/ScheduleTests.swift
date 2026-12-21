import Foundation
import Testing
@testable import TabfoldCore

let beginning = Date(timeIntervalSince1970: 1_800_000_000)
func time(_ seconds: Double) -> Date { beginning.addingTimeInterval(seconds) }
func tab(_ number: Int, site: String? = nil, active: Bool = false) -> Tab {
    Tab(id: "t\(number)", site: site ?? "site\(number).example", title: "Page \(number)", active: active)
}
func space(_ count: Int, groups: [TabGroup] = []) -> Space {
    Space(window: "w1", profile: "p1", active: "t1",
          tabs: (0..<count).map { tab($0+1, active: $0 == 0) }, groups: groups)
}
let present = Presence(frontmost: true, awake: true, inputAge: 2, sinceActivation: 100)
let absent = Presence(frontmost: true, awake: true, inputAge: 600, sinceActivation: 800)
let background = Presence(frontmost: false, awake: true, inputAge: 1, sinceActivation: 50)

@Suite("Local activity and memory")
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
        #expect(reason(3599) == nil)
        #expect(reason(3600) == .hourly)
        #expect(watch.trigger(in: space(3), settings: Settings(), now: time(3600), present: false, lastAttempt: nil) == nil)
        watch.reviewed(["t1","t2","t3"], at: time(3600))
        #expect(reason(10800) == nil)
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
        watch.observe(space(4), now: time(604), focusedWork: false)
        #expect(reason(630) == nil)
    }

    @Test func slowOpeningsDontCountAsABurst() {
        var watch = Watch(space: space(2), now: beginning)
        for n in 3...6 { watch.observe(space(n), now: time(Double(n) * 90), focusedWork: false) }
        #expect(watch.trigger(in: space(6), settings: Settings(), now: time(600), present: true, lastAttempt: nil) == nil)
    }

    @Test func longFocusRequiresActiveWorkAndNextTab() {
        var session = FocusSession()
        var watch = Watch(space: space(2), now: beginning)
        for i in 0...30 {
            session.record(active: "t1", now: time(Double(i)*20), engaged: true)
        }
        #expect(session.qualifies(at: time(600)))
        session.record(active: "t3", now: time(620), engaged: true)
        #expect(session.qualifies(at: time(620)))
        watch.observe(space(3), now: time(620), focusedWork: session.qualifies(at: time(620)))
        #expect(watch.trigger(in: space(3), settings: Settings(), now: time(647), present: true, lastAttempt: nil) == .focus)
        var options = Settings()
        options.focus = false
        #expect(watch.trigger(in: space(3), settings: options, now: time(647), present: true, lastAttempt: nil) == nil)
        session.record(active: "t3", now: time(648), engaged: false)
        #expect(!session.qualifies(at: time(649)))
        session.record(active: "t1", now: time(1000), engaged: true)
        session.record(active: "t1", now: time(2000), engaged: true)
        #expect(!session.qualifies(at: time(2000)))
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

    @Test func memoryKeepsNoTitlesURLsOrSites() throws {
        var memory = Memory()
        var page = space(1)
        page.tabs[0] = Tab(id: "sample-id", site: "personal.example", title: "Do not save this", identity: "secret")
        _ = memory.observe(page, now: beginning)
        _ = memory.observe(space(4), now: time(40))
        let data = try JSONEncoder().encode(memory)
        let saved = String(decoding: data, as: UTF8.self)
        for word in ["personal.example", "site2.example", "secret", "Do not save this", "https://"] {
            #expect(!saved.contains(word))
        }
        let restored = try JSONDecoder().decode(Memory.self, from: data)
        #expect(restored.watches[page.key]?.pending.count == 4)
        memory.prune(at: time(35 * 86400))
        #expect(memory.watches.isEmpty)
    }
}
