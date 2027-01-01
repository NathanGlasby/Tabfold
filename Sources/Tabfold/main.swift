import AppKit
import SwiftUI
import ServiceManagement
import TabfoldCore
import Darwin

@MainActor
final class TabfoldDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate, NSMenuItemValidation {
    /// The standalone demo and the regular app use the very same binary.
    /// Choose the sample environment before starting any live services.
    static func usesSamples(bundleID: String?, arguments: [String]) -> Bool {
        bundleID == "app.tabfold.macos.demo" || arguments.contains("--demo")
    }
    private let demo = TabfoldDelegate.usesSamples(bundleID: Bundle.main.bundleIdentifier, arguments: CommandLine.arguments)
    private var item: NSStatusItem?
    private var panel: NSWindow?
    private var popover: NSPopover?
    private var popoverClosed = -Double.infinity
    private var outsideClicks: Any?
    private lazy var probe = ActivityProbe()
    var runtime: Runtime!
    private var worn: Runtime.Look?
    private var looks: Task<Void, Never>?
    private var quickMenu: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        // These paths never construct a live Runtime, even if Tabfold is already running.
        if args.contains("--verify-demo") {
            Task { @MainActor in
                do {
                    try await Samples.verify()
                    print(demo ? "Launch mode: sample tabs" : "Launch mode: regular app")
                    print("Sample Preview, Undo, Pick Tabs, Find and site rules passed.")
                    exit(0)
                } catch {
                    print("Sample check failed: \(error.localizedDescription)")
                    exit(1)
                }
            }
            return
        }
        if demo {
            Task { @MainActor [self] in
                let sample = await Sample.interactiveDemo()
                runtime = sample.runtime
                runtime.showWindow = { [weak self] pane in self?.show(pane) }
                runtime.onScreen = { [weak self] in self?.windowShown == true }
                setUpMenuBar()
                runtime.start()
                show(.overview)
            }
            return
        }
        if let flag = args.firstIndex(of: "--gallery") {
            Task { @MainActor in await Samples.gallery(Array(args[(flag + 1)...])) }
            return
        }
        if let flag = args.firstIndex(of: "--render-samples"), args.indices.contains(flag + 1) {
            Task { @MainActor in
                do {
                    try await Samples.render(to: URL(filePath: args[flag + 1], directoryHint: .isDirectory))
                    exit(0)
                } catch {
                    print("Preview failed: \(error)")
                    exit(1)
                }
            }
            return
        }
        if args.contains("--diagnose") {
            Task { @MainActor in await diagnostics() }
            return
        }
        if args.contains("--enable-login") {
            let service = SMAppService.mainApp
            do {
                if service.status != .enabled && service.status != .requiresApproval { try service.register() }
                print("Login item: \(Self.loginDescription(service.status))")
                exit(service.status == .enabled ? 0 : 1)
            } catch {
                print("Login item: \((error as NSError).domain) \((error as NSError).code) \(error.localizedDescription)")
                exit(1)
            }
        }
        if let id = Bundle.main.bundleIdentifier,
           let existing = NSRunningApplication.runningApplications(withBundleIdentifier: id)
               .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            existing.activate(options: [])
            NSApp.terminate(nil)
            return
        }

        runtime = Runtime(probe: probe)
        runtime.showWindow = { [weak self] pane in self?.show(pane) }
        runtime.closeMenu = { [weak self] in self?.popover?.performClose(nil) }
        runtime.onScreen = { [weak self] in self?.popover?.isShown == true || self?.windowShown == true }
        runtime.onAnswer = { [weak self] in self?.answer() }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        // Never change this one later. On macOS 27.2 a tooltip that changes stays on screen.
        item.button?.toolTip = "Tabfold"
        setUpMenuBar()
        runtime.start()
        wear(runtime.look)
        // The icon changes the moment its reason does, such as a model starting to think.
        looks = Task { [weak self, runtime = runtime!] in
            for await look in Observations({ runtime.look }) { self?.wear(look) }
        }
        if args.contains("--show") { show(.overview) }
    }

    private static func loginDescription(_ status: SMAppService.Status) -> String {
        switch status {
        case .enabled: "enabled"
        case .requiresApproval: "requires approval"
        case .notFound: "not found"
        case .notRegistered: "not registered"
        @unknown default: "unknown"
        }
    }

    private func diagnostics() async {
        let tools = Executables.installed()
        let probe = ActivityProbe()
        print("Ardia CLI: \(tools.ardia != nil), Codex CLI: \(tools.codex != nil), schema: \(tools.schema != nil)")
        print("Models on offer: \(await Codex().models().count), Apple Intelligence: \(AppleIntelligence.state)")
        print("Login item: \(Self.loginDescription(SMAppService.mainApp.status))")
        print("Ardia running: \(probe.running), frontmost: \(probe.frontmost), awake: \(probe.sample().awake)")
        print("Menu icon: \(Glyph.brand.image().representations.count > 0 ? "ready" : "missing")")
        if probe.running {
            do {
                let browser = Ardia()
                let snapshot = try await browser.workspace()
                if let space = snapshot.visible() {
                    let readiness = try await browser.readiness(space)
                    let hold = readiness.block.map { "\($0)" } ?? "none"
                    print("Regular spaces: \(snapshot.spaces.count), groups: \(space.groups.count), loose tabs Tabfold may move: \(space.tabs.count), on hold: \(hold)")
                }
            } catch { print("Ardia check: \(error.localizedDescription)"); exit(1) }
        }
        exit(tools.ardia != nil && tools.codex != nil && tools.schema != nil ? 0 : 1)
    }

    // MARK: Menu bar item

    private func wear(_ look: Runtime.Look) {
        guard let button = item?.button, look != worn else { return }
        if look.icon != worn?.icon { button.image = look.icon.image(edge: 21) }
        button.setAccessibilityLabel(look.words)
        worn = look
    }

    @objc private func clicked() {
        // VoiceOver and the keyboard press the icon without an event of their own. The last one may be minutes old.
        let event = NSApp.currentEvent.flatMap { ProcessInfo.processInfo.systemUptime - $0.timestamp < 1 ? $0 : nil }
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popover?.performClose(nil)
            showQuickMenu()
            return
        }
        if let popover, popover.isShown { popover.performClose(nil); return }
        if event?.type == .leftMouseUp {
            // Pressing the button already closed the open menu. Letting go shouldn't open it again.
            let pressed = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
            guard ProcessInfo.processInfo.systemUptime - popoverClosed > pressed + 0.05 else { return }
        }
        openPopover()
    }

    /// Takes the keyboard when the person opened it. When it appears by itself with an answer, they
    /// may be typing somewhere else by now.
    private func openPopover(focused: Bool = true) {
        guard let button = item?.button, popover?.isShown != true else { return }
        runtime.refresh()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // The menu bar can be dark over a dark wallpaper while the rest of the Mac is light.
        popover.appearance = NSApp.effectiveAppearance
        popover.delegate = self
        let room = button.window?.screen?.visibleFrame.height ?? 800
        let controller = NSHostingController(rootView: MenuContent(runtime: runtime, room: room))
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        self.popover = popover
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if focused {
            controller.view.window?.makeKey()
        } else {
            outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                self?.popover?.performClose(nil)
            }
        }
    }

    func popoverWillClose(_ notification: Notification) {
        popoverClosed = ProcessInfo.processInfo.systemUptime
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
    }

    func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === popover else { return }
        popover = nil
        if !windowShown { runtime.forgetNote() }
    }

    /// Something the person asked for is done.
    private func answer() {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: runtime.answer, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        if runtime.answerNeedsMenu { openPopover(focused: false) }
    }

    /// An open menu can't change anymore, so a short look at the tabs comes first.
    private func showQuickMenu() {
        guard quickMenu == nil else { return }
        quickMenu = Task {
            await runtime.catchUp()
            quickMenu = nil
            // Opened straight from here, the menu would hold up everything else Tabfold does until it closes.
            RunLoop.main.perform { MainActor.assumeIsolated { self.popUpQuickMenu() } }
        }
    }

    private func popUpQuickMenu() {
        guard let button = item?.button else { return }
        makeQuickMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 3), in: button)
    }

    func makeQuickMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector?, _ enabled: Bool = true) -> NSMenuItem {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.isEnabled = enabled
            return entry
        }
        let status = runtime.status
        add(status.headline, nil, false).subtitle = status.detail
        menu.addItem(.separator())
        _ = add("Open Tabfold", #selector(overview))
        // Skipped sites are a promise. If they got lost, nothing starts from here until the person has seen that in the menu or the window.
        let aware = !runtime.organizer.lost
        _ = add("Organize Now", #selector(organize), runtime.canOrganize && aware)
        add(runtime.undoTitle, #selector(undoGrouping(_:)), runtime.canUndoLatest).representedObject = runtime.organizer.latest?.entry
        menu.addItem(.separator())
        _ = add(runtime.organizer.memory.settings.enabled ? "Pause Automatic Grouping" : "Resume Automatic Grouping",
                #selector(toggleGrouping), !runtime.organizer.settingsLocked && aware)
        _ = add("Settings…", #selector(settings))
        menu.addItem(.separator())
        _ = add("Quit Tabfold", #selector(NSApplication.terminate(_:))).target = NSApp
        return menu
    }

    // MARK: Keyboard

    /// Tabfold has no menu bar of its own on screen, but its shortcuts come from here.
    func setUpMenuBar() {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [(title: String, action: Selector, key: String, flags: NSEvent.ModifierFlags)]) -> NSMenu {
            let menu = NSMenu(title: title)
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            for item in items {
                let entry = menu.addItem(withTitle: item.title, action: item.action, keyEquivalent: item.key)
                entry.keyEquivalentModifierMask = item.flags
                if responds(to: item.action) { entry.target = self }
            }
            return menu
        }
        _ = menu("Tabfold", [
            ("Settings…", #selector(settings), ",", .command),
            ("Hide Tabfold", #selector(NSApplication.hide(_:)), "h", .command),
            ("Quit Tabfold", #selector(NSApplication.terminate(_:)), "q", .command)])
        _ = menu("Edit", [
            ("Undo", #selector(undoAnything), "z", .command),
            ("Redo", Selector(("redo:")), "z", [.command, .shift]),
            ("Cut", #selector(NSText.cut(_:)), "x", .command),
            ("Copy", #selector(NSText.copy(_:)), "c", .command),
            ("Paste", #selector(NSText.paste(_:)), "v", .command),
            ("Select All", #selector(NSText.selectAll(_:)), "a", .command)])
        let view = menu("View", [
            ("Find a Tab…", #selector(findTab), "f", .command),
            ("Refresh", #selector(refresh), "r", .command),
            ("Organize Now", #selector(organize), "\r", .command),
            ("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])])
        for (index, pane) in Pane.allCases.enumerated() {
            let entry = view.addItem(withTitle: pane.rawValue, action: #selector(choosePane(_:)), keyEquivalent: "\(index + 1)")
            entry.target = self
            entry.tag = index
        }
        _ = menu("Window", [
            ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", .command),
            ("Close Window", #selector(NSWindow.performClose(_:)), "w", .command)])
        NSApp.mainMenu = bar
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(organize): runtime.canOrganize
        case #selector(findTab): runtime.canFind && panel?.attachedSheet == nil
        case #selector(undoAnything): typing?.canUndo ?? (showsGrouping && runtime.canUndoLatest)
        default: true
        }
    }

    /// The undo history of the text being edited, if there is one. Then ⌘Z is about that text and never about tabs.
    private var typing: UndoManager? {
        (NSApp.keyWindow?.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0.undoManager : nil }
    }
    /// Where nobody sees the grouping, nobody expects ⌘Z to undo it, least of all after changing a setting.
    private var showsGrouping: Bool {
        if popover?.isShown == true { return runtime.recent != nil }
        guard panel?.isVisible == true else { return false }
        return runtime.pane == .activity || (runtime.pane == .overview && runtime.recent != nil)
    }

    @objc private func undoAnything() {
        if let typing { typing.undo() } else if showsGrouping { runtime.undo() }
    }
    @objc private func overview() { show(.overview) }
    @objc private func settings() { show(.settings) }
    @objc private func choosePane(_ sender: NSMenuItem) { show(Pane.allCases[sender.tag]) }
    @objc private func organize() { runtime.organize() }
    @objc private func findTab() { runtime.find() }
    @objc private func undoGrouping(_ sender: NSMenuItem) { runtime.undo(sender.representedObject as? UUID) }
    @objc private func toggleGrouping() { runtime.toggle() }
    @objc private func refresh() { runtime.refresh() }

    // MARK: Window

    private var windowShown: Bool { panel.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false }

    private func show(_ pane: Pane) {
        popover?.performClose(nil)
        runtime.pane = pane
        runtime.refresh()
        let window = readyWindow()
        NSApp.activate(ignoringOtherApps: true)
        let opening = !window.isVisible
        window.makeKeyAndOrderFront(nil)
        if opening { window.giveSidebarTheKeyboard() }
    }

    /// The open window, or a new one where the last one was.
    func readyWindow() -> NSWindow {
        if let panel { return panel }
        let window = makeWindow(runtime: runtime)
        window.delegate = self
        window.center()
        if !demo { window.setFrameAutosaveName(frameName) }
        panel = window
        return window
    }
    var frameName = "Tabfold Main Window"

    /// Tabfold runs all day. A window it kept after closing would go on drawing every change for nobody.
    private func dropClosedWindow() {
        guard let panel, !panel.isVisible, !panel.isMiniaturized else { return }
        // The next window can only take over this name once nobody has it.
        panel.setFrameAutosaveName("")
        self.panel = nil
        runtime.writing = false
    }

    /// Something may have changed elsewhere, such as the login item in System Settings.
    func windowDidBecomeKey(_ notification: Notification) { runtime.refresh() }
    func windowDidResignKey(_ notification: Notification) { runtime.saveWishes() }

    func windowWillClose(_ notification: Notification) {
        runtime.windowWillClose()
        if demo { NSApp.terminate(nil); return }
        if popover == nil { runtime.forgetNote() }
        RunLoop.main.perform { MainActor.assumeIsolated { self.dropClosedWindow() } }
        // Without a window, Tabfold would hold on to the keyboard until the next click somewhere else.
        guard NSApp.isActive, let previous = probe.previous, !previous.isTerminated else { return }
        NSApp.yieldActivation(to: previous)
        previous.activate(from: .current)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if runtime != nil { show(.overview) }
        return true
    }

    // MARK: Quitting

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let runtime, runtime.organizer.phase.moving else { return .terminateNow }
        Task {
            await runtime.settleBeforeQuitting()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { runtime?.stop() }
}

extension NSView {
    func first<T: NSView>(_ type: T.Type) -> T? { self as? T ?? subviews.lazy.compactMap { $0.first(type) }.first }
}

extension NSWindow {
    /// A window that opens gives the keyboard to its first text field, so a stray key would end up in the wishes.
    /// In the sidebar, the arrow keys go through the panes instead.
    func giveSidebarTheKeyboard() { makeFirstResponder(contentView?.first(NSOutlineView.self)) }
}

@MainActor
func makeWindow(runtime: Runtime) -> NSWindow {
    dress(NSWindow(contentViewController: NSHostingController(rootView: MainView(runtime: runtime))), for: runtime)
}

@MainActor
func dress(_ window: NSWindow, for runtime: Runtime) -> NSWindow {
    // SwiftUI changes the title along with the pane but leaves the first one to the window.
    window.title = runtime.pane.rawValue
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.isReleasedWhenClosed = false
    window.toolbarStyle = .unified
    window.contentMinSize = NSSize(width: 660, height: 460)
    window.setContentSize(NSSize(width: 740, height: 580))
    return window
}

signal(SIGPIPE, SIG_IGN)
let application = NSApplication.shared
let delegate = TabfoldDelegate()
application.setActivationPolicy(.accessory)
application.delegate = delegate
application.run()
