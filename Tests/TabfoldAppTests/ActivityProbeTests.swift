import AppKit
import Testing
@testable import Tabfold

/// The rules about when Tabfold may run at all start here.
@Suite("Activity probe", .serialized, .timeLimit(.minutes(1))) @MainActor
struct ActivityProbeTests {
    @Test func aLockedMacIsNobodysMac() {
        let probe = ActivityProbe()
        var changes = 0
        probe.onChange = { changes += 1 }
        let before = probe.sample().awake
        probe.lockScreen()
        #expect(!probe.sample().awake && !probe.attended)
        probe.unlockScreen()
        #expect(probe.sample().awake == before)
        #expect(changes == 2)
    }

    @Test func sleepAndAnotherPersonInterruptButADarkScreenOnlyWaits() {
        let probe = ActivityProbe()
        var stops = 0
        probe.onInterrupt = { stops += 1 }
        probe.start()
        let before = probe.sample().awake
        // Nothing outside this process hears these.
        func post(_ name: Notification.Name) { NSWorkspace.shared.notificationCenter.post(name: name, object: nil) }
        for (gone, back, interrupts) in [(NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, false),
                                         (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, true),
                                         (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, true)] {
            stops = 0
            post(gone)
            #expect(stops == (interrupts ? 1 : 0), "\(gone.rawValue)")
            #expect(!probe.sample().awake, "\(gone.rawValue)")
            post(back)
            #expect(probe.sample().awake == before, "\(back.rawValue)")
        }
    }

    @Test func movingTheMouseDoesNotCountAsUsingTheMac() {
        #expect(ActivityProbe.input == [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel])
    }
}
