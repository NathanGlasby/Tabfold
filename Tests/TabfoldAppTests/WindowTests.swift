import AppKit
import SwiftUI
import Testing
@testable import Tabfold
import TabfoldCore

/// Takes keys like the window in use, but nobody at this Mac sees it or loses the keyboard to it.
private final class GhostWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }

    @MainActor static func open(_ runtime: Runtime) async -> GhostWindow {
        _ = NSApplication.shared
        let window = GhostWindow(contentViewController: NSHostingController(rootView: MainView(runtime: runtime)))
        _ = dress(window, for: runtime)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        window.orderBack(nil)
        window.becomeKey()
        window.giveSidebarTheKeyboard()
        await pause()
        return window
    }

    func press(_ keys: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) async {
        for key in keys {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: windowNumber, context: nil, characters: String(key),
                                                   charactersIgnoringModifiers: String(key), isARepeat: false, keyCode: code) else { continue }
                sendEvent(event)
            }
        }
        await Self.pause()
    }
    var editor: NSTextView? { firstResponder as? NSTextView }
    static func pause() async { try? await Task.sleep(for: .milliseconds(250)) }
}

@Suite("Window", .serialized, .timeLimit(.minutes(1))) @MainActor
struct WindowTests {
    @Test func findBySiteThenSwitchWithTheKeyboard() async throws {
        let sample = await Sample.withBread()
        let runtime = sample.runtime
        runtime.find()
        #expect(runtime.finding)
        let window = GhostWindow(contentViewController: NSHostingController(rootView: FindTabSheet(runtime: runtime)))
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        window.orderBack(nil)
        window.becomeKey()
        defer { window.orderOut(nil); runtime.stop() }
        await GhostWindow.pause()
        try #require(window.editor != nil)
        await window.press("breadtime")
        #expect(window.editor?.string == "breadtime")
        await window.press("\u{F701}", code: 125, [.function, .numericPad])
        await window.press("\r", code: 36)
        #expect(!runtime.finding)
        #expect(await sample.browser.space.active == "f")
    }

    @Test func theTitleNamesThePane() async throws {
        let runtime = await Sample.scene(.news).runtime
        let window = await GhostWindow.open(runtime)
        defer { window.close() }
        for pane in [Pane.overview, .activity, .settings, .privacy, .overview] {
            runtime.pane = pane
            for _ in 0..<40 where window.title != pane.rawValue { try await Task.sleep(for: .milliseconds(25)) }
            #expect(window.title == pane.rawValue, "\(pane) shows “\(window.title)”")
        }
    }

    @Test func theKeyboardStartsInTheSidebar() async throws {
        let app = await Sample.scene(.waiting).runtime
        app.pane = .settings
        let window = await GhostWindow.open(app)
        defer { window.close(); app.stop() }
        #expect(window.editor == nil)
        await window.press("\u{F700}", code: 126, [.numericPad, .function])
        #expect(app.pane == .activity)
        await window.press("x")
        #expect(app.wishes.isEmpty)
    }

    @Test func returnEndsTheWishAndKeepsIt() async throws {
        let app = await Sample.scene(.waiting).runtime
        app.pane = .settings
        let window = await GhostWindow.open(app)
        defer { window.close(); app.stop() }
        let field = try #require(window.contentView?.first(NSTextField.self, where: \.isEditable))
        window.makeFirstResponder(field)
        await GhostWindow.pause()
        #expect(app.writing)
        await window.press("Keep work apart")
        #expect(app.wishes == "Keep work apart")
        await window.press("\r", code: 36)
        #expect(window.editor == nil && !app.writing)
        #expect(app.organizer.memory.settings.preferences == "Keep work apart")
        // The next keys belong to nobody, least of all to a selected wish.
        await window.press("abc")
        #expect(app.wishes == "Keep work apart")
    }

    @Test func leavingThePaneSavesTheWish() async throws {
        let app = await Sample.scene(.waiting).runtime
        app.pane = .settings
        let window = await GhostWindow.open(app)
        defer { window.close(); app.stop() }
        let field = try #require(window.contentView?.first(NSTextField.self, where: \.isEditable))
        window.makeFirstResponder(field)
        await GhostWindow.pause()
        await window.press("Music in one group ")
        app.pane = .privacy
        for _ in 0..<20 where app.writing { await GhostWindow.pause() }
        #expect(app.organizer.memory.settings.preferences == "Music in one group")
        #expect(app.wishes == "Music in one group")
    }

    @Test func anAnswerNeverPushesTheBottomOutOfTheWindow() async throws {
        let sample = await Sample.scene(.waiting), app = sample.runtime
        await sample.luna.know([])
        app.organize()
        while let task = app.task { await task.value }
        #expect(app.news?.tone == .quiet)
        app.pane = .activity
        let window = await GhostWindow.open(app)
        defer { window.close(); app.stop() }
        window.setContentSize(window.contentMinSize)
        for pane in Pane.allCases {
            app.pane = pane
            await GhostWindow.pause()
            let split = try #require(window.contentView?.first(NSSplitView.self))
            #expect(split.convert(split.bounds, to: nil).minY >= 0, "\(pane) is \(split.bounds.height) points tall in \(window.frame.height)")
        }
    }

    @Test func shortcutsDoWhatTheySay() async throws {
        _ = NSApplication.shared
        let app = await Sample.scene(.news).runtime
        let delegate = TabfoldDelegate()
        delegate.runtime = app
        delegate.frameName = "Test \(UUID().uuidString)"
        delegate.setUpMenuBar()
        defer {
            NSApp.mainMenu = nil
            UserDefaults.standard.removeObject(forKey: "NSWindow Frame " + delegate.frameName)
            app.stop()
        }
        let edit = try #require(NSApp.mainMenu?.item(withTitle: "Edit")?.submenu), view = try #require(NSApp.mainMenu?.item(withTitle: "View")?.submenu)
        #expect(view.item(withTitle: "Organize Now")?.keyEquivalent == "\r")
        #expect(view.item(withTitle: "Refresh")?.keyEquivalent == "r")
        #expect(view.item(withTitle: "Find a Tab…")?.keyEquivalent == "f")
        // ⌘Z undoes a grouping only where the person can see it.
        let undo = try #require(edit.item(withTitle: "Undo"))
        app.pane = .activity
        #expect(app.canUndoLatest && !delegate.validateMenuItem(undo))
        let window = delegate.readyWindow()
        #expect(!delegate.validateMenuItem(undo))
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        window.orderBack(nil)
        defer { window.close() }
        for (pane, works) in [(Pane.overview, true), (.activity, true), (.settings, false), (.privacy, false)] {
            app.pane = pane
            #expect(app.canUndo)
            #expect(delegate.validateMenuItem(undo) == works, "\(pane)")
        }
        app.organize()
        #expect(!delegate.validateMenuItem(try #require(view.item(withTitle: "Organize Now"))))
        while let task = app.task { await task.value }
        // After twelve hours only the activity list still shows it.
        let later = await Sample.scene(.calm).runtime
        delegate.runtime = later
        #expect(later.canUndoLatest && later.recent == nil)
        for pane in Pane.allCases {
            later.pane = pane
            #expect(delegate.validateMenuItem(undo) == (pane == .activity), "\(pane)")
        }
        // Minimized or hidden, the window shows nothing, and neither does the shortcut anything.
        later.pane = .activity
        window.orderOut(nil)
        #expect(!delegate.validateMenuItem(undo))
        later.stop()
    }

    /// While the memory file can't be read, no setting can be saved. A pause button that does nothing would only confuse.
    @Test func theRightClickMenuOffersWhatWorks() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "tabfold-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalStore(directory: folder)
        try Data("{ broken".utf8).write(to: store.file)
        let broken = Sample(store: store).runtime, works = await Sample.scene(.news).runtime
        broken.refresh()
        while let task = broken.task { await task.value }
        let delegate = TabfoldDelegate()
        func offers(_ app: Runtime) -> [String] {
            delegate.runtime = app
            return delegate.makeQuickMenu().items.filter { $0.isEnabled && !$0.isSeparatorItem }.map(\.title)
        }
        #expect(offers(broken) == ["Open Tabfold", "Settings…", "Quit Tabfold"])
        // They take the file away in Finder. Until they know that their skipped sites went with it, nothing starts from here.
        try FileManager.default.removeItem(at: store.file)
        broken.refresh()
        while let task = broken.task { await task.value }
        #expect(offers(broken) == ["Open Tabfold", "Settings…", "Quit Tabfold"])
        #expect(delegate.makeQuickMenu().items.first?.title == "Settings and skipped sites are gone")
        broken.forgetNote()
        #expect(offers(broken) == ["Open Tabfold", "Organize Now", "Resume Automatic Grouping", "Settings…", "Quit Tabfold"])
        #expect(offers(works) == ["Open Tabfold", "Organize Now", "Undo Grouping of 4 Tabs", "Pause Automatic Grouping", "Settings…", "Quit Tabfold"])
        broken.stop()
        works.stop()
    }

    /// Turning it on shows the smile, and that would hide the dog at work.
    @Test func theThawSwitchWaitsForTheRequest() async throws {
        for (scene, works) in [(Sample.Scene.sorting, false), (.waiting, true)] {
            let app = await Sample.scene(scene).runtime
            app.pane = .settings
            let window = await GhostWindow.open(app)
            defer { window.close(); app.stop() }
            window.setContentSize(NSSize(width: 760, height: 1500))
            await GhostWindow.pause()
            let switches = (window.contentView?.all(NSSwitch.self) ?? []).map(\.isEnabled)
            #expect(switches == [works, true, true, true, true, true, true, true, works, true])
        }
    }

    @Test func aClosedWindowIsGoneAndTheNextOneTakesItsPlace() async throws {
        _ = NSApplication.shared
        let app = await Sample.scene(.waiting).runtime
        let delegate = TabfoldDelegate()
        delegate.runtime = app
        delegate.frameName = "Test \(UUID().uuidString)"
        defer {
            UserDefaults.standard.removeObject(forKey: "NSWindow Frame " + delegate.frameName)
            app.stop()
        }
        weak var first: NSWindow?
        var frame = NSRect.zero
        autoreleasepool {
            let window = delegate.readyWindow()
            #expect(delegate.readyWindow() === window)
            window.setFrame(NSRect(x: 130, y: 150, width: 720, height: 520), display: false)
            (first, frame) = (window, window.frame)
            app.writing = true
            app.wishes = "Keep work apart "
            window.close()
        }
        for _ in 0..<80 where first != nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(first == nil)
        #expect(!app.writing && app.wishes == "Keep work apart")
        let next = delegate.readyWindow()
        #expect(next.frame == frame)
        next.close()
    }

    @Test func everySwitchBelongsToItsOwnSetting() async throws {
        let app = await Sample.scene(.waiting).runtime
        defer { app.stop() }
        func flip(_ pane: Pane) async throws -> [[String]] {
            app.pane = pane
            let window = await GhostWindow.open(app)
            defer { window.close() }
            window.setContentSize(NSSize(width: 760, height: 1500))
            await GhostWindow.pause()
            var changes: [[String]] = []
            var controls = window.contentView?.all(NSSwitch.self) ?? []
            if pane == .settings {
                let profile = try #require(controls.first)
                profile.performClick(nil)
                await GhostWindow.pause()
                #expect(app.organizer.hasProfileSettings)
                app.separateSettings(false)
                await GhostWindow.pause()
                #expect(!app.organizer.hasProfileSettings)
                controls = Array((window.contentView?.all(NSSwitch.self) ?? []).dropFirst())
            }
            for control in controls {
                let before = app.organizer.memory.settings.switches
                control.performClick(nil)
                try await Task.sleep(for: .milliseconds(60))
                changes.append(app.organizer.memory.settings.switches.filter { before[$0.key] != $0.value }.map(\.key))
                control.performClick(nil)
                try await Task.sleep(for: .milliseconds(60))
                #expect(app.organizer.memory.settings.switches == before)
            }
            return changes
        }
        // The last one is the login item, which a demonstration leaves alone.
        #expect(try await flip(.settings) == [["automatic"], ["related"], ["several"], ["focus"], ["learning"], ["colors"], ["saver"], ["thaw"], []])
        #expect(try await flip(.privacy) == [["titles"]])
    }
}

private extension TabfoldCore.Settings {
    var switches: [String: Bool] {
        ["automatic": enabled, "related": checksRelated, "several": bursts, "focus": focus,
         "learning": learnCorrections, "saver": batterySaver, "colors": colorsGroups, "thaw": revealInThaw == true, "titles": shareTitles]
    }
}

extension NSView {
    func first<T: NSView>(_ type: T.Type, where fits: @escaping (T) -> Bool) -> T? {
        if let view = self as? T, fits(view) { return view }
        return subviews.lazy.compactMap { $0.first(type, where: fits) }.first
    }
    /// From top to bottom, the way they're built.
    func all<T: NSView>(_ type: T.Type) -> [T] { (self as? T).map { [$0] } ?? subviews.flatMap { $0.all(type) } }
}
