import Foundation
import Testing
import TabfoldCore
@testable import Tabfold

@MainActor @Suite("Ardia events and battery use", .timeLimit(.minutes(1)))
struct ArdiaEventsTests {
    /// Start a spare Ardia with --data-dir under /tmp, set TABFOLD_EVENT_ARDIA
    /// to that directory, then switch tabs there while this test is listening.
    /// This test never opens, moves or closes tabs.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TABFOLD_EVENT_ARDIA"] != nil))
    func liveSpareEventDelivery() async throws {
        let folder = try #require(ProcessInfo.processInfo.environment["TABFOLD_EVENT_ARDIA"])
        let url = URL(filePath: folder).resolvingSymlinksInPath().standardizedFileURL
        try #require(folder.hasPrefix("/") && (url.path.hasPrefix("/private/tmp/") || url.path.hasPrefix("/tmp/")))
        try #require(try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        let executable = try #require(Executables.installed().ardia)
        let events = ArdiaEvents { child in
            child.arguments = ["--data-dir", url.path] + ArdiaEvents.arguments
            try child.run()
        }
        defer { events.stop() }
        var received = false
        events.onChange = { received = true }
        events.follow(executable)
        try #require(events.listening)
        print("Listening for a tab change in the spare Ardia window.")
        let deadline = ContinuousClock.now + .seconds(30)
        while !received, events.listening, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(received)
        #expect(events.listening)
    }

    @Test func saverAndLowPowerModeBothReduceReads() {
        let normal = BrowserCadence(saver: false, lowPower: false)
        #expect(normal.periodic(listening: false, measuringFocus: false, waiting: false) == 15)
        for policy in [BrowserCadence(saver: true, lowPower: false), BrowserCadence(saver: false, lowPower: true)] {
            #expect(policy.coalesce > normal.coalesce)
            #expect(policy.minimum > normal.minimum)
            #expect(policy.visible > normal.visible)
            for focus in [true, false] {
                let fallback = policy.periodic(listening: false, measuringFocus: focus, waiting: false)
                let quiet = policy.periodic(listening: true, measuringFocus: focus, waiting: false)
                #expect(fallback == 30)
                #expect(quiet > fallback)
                #expect(quiet > normal.periodic(listening: true, measuringFocus: focus, waiting: false))
                #expect(policy.periodic(listening: true, measuringFocus: focus, waiting: true) == fallback)
                if focus { #expect(quiet + 12 <= 50) }
            }
        }
    }

    @Test func missingCommandBacksOffAndOmitsPrivateData() {
        var launches = 0
        let events = ArdiaEvents { child in
            launches += 1
            let args = child.arguments ?? []
            #expect(args.first == "events")
            #expect(args.contains("tab.opened"))
            #expect(args.contains("profile.switched"))
            #expect(!args.contains("--full-urls"))
            #expect(!args.contains("*"))
            #expect(child.environment?["PATH"]?.hasPrefix("/usr/bin") == true)
            throw CocoaError(.fileNoSuchFile)
        }
        let url = URL(filePath: "/sample/ardia")
        events.follow(url, uptime: 0)
        events.follow(nil, uptime: 10)
        events.follow(url, uptime: 29)
        #expect(!events.listening)
        #expect(launches == 1)
        events.follow(url, uptime: 30)
        events.follow(url, uptime: 89)
        #expect(launches == 2)
        events.follow(url, uptime: 90)
        #expect(launches == 3)
    }

    @Test func bytesAreOnlyASignalAndRepeatedCallsReuseTheSubscription() async throws {
        var signals = 0, launches = 0
        let events = ArdiaEvents { child in
            launches += 1
            child.arguments = ["-c", "printf 'untrusted payload'; exec /bin/sleep 8"]
            try child.run()
        }
        defer { events.stop() }
        events.onChange = { signals += 1 }
        let shell = URL(filePath: "/bin/sh")
        events.follow(shell)
        events.follow(shell)
        let deadline = ContinuousClock.now + .seconds(4)
        while signals == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(signals == 1)
        #expect(launches == 1)
        #expect(events.listening)
        events.follow(nil)
        #expect(!events.listening)
    }

    @Test func browserExitRestoresPollingUntilRetry() async throws {
        var launches = 0
        let events = ArdiaEvents { child in
            launches += 1
            child.arguments = []
            try child.run()
        }
        defer { events.stop() }
        let program = URL(filePath: "/usr/bin/false")
        events.follow(program)
        let deadline = ContinuousClock.now + .seconds(4)
        while events.listening, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!events.listening)
        events.follow(program)
        #expect(launches == 1)
    }

    @Test func eventsRefreshTheSampleAndRespectPauseAndSleep() async throws {
        let sample = Sample()
        let sleeper = URL(filePath: "/bin/sleep")
        let events = ArdiaEvents { child in
            child.arguments = ["20"]
            try child.run()
        }
        let app = Runtime(organizer: sample.runtime.organizer, demonstration: false, probe: sample.place,
            tools: { Executables(ardia: sleeper, codex: sleeper, schema: sleeper) }, events: events)
        defer { app.stop() }
        app.tick()
        await app.task?.value
        #expect(events.listening)
        var read = false
        await sample.browser.duringNextRead { read = true }
        for _ in 0..<100 { events.onChange?() }
        #expect(!read)
        let deadline = ContinuousClock.now + .seconds(6)
        while !read, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        await app.task?.value
        #expect(read)
        events.onChange?()
        app.toggle()
        #expect(!events.listening)
        app.toggle()
        #expect(events.listening)
        sample.place.awake = false
        app.tick()
        #expect(!events.listening)
        sample.place.awake = true
        sample.place.frontmost = false
        app.tick()
        #expect(!events.listening)
        sample.place.frontmost = true
        app.tick()
        #expect(events.listening)
        app.stop()
        #expect(!events.listening)
    }
}
