import AppKit
import SwiftUI
import ServiceManagement
import TabfoldCore
import Darwin

@MainActor
final class TabfoldDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var item: NSStatusItem?
    private var panel: NSWindow?
    private var popover: NSPopover?
    private var runtime: Runtime!
    private var lastImage: Glyph?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if args.contains("--gallery") {
            Task { @MainActor in await Samples.gallery() }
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

        runtime = Runtime()
        runtime.showWindow = { [weak self] pane in self?.show(pane) }
        runtime.onChange = { [weak self] in self?.updateStatus() }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.setAccessibilityLabel("Tabfold")
        setUpMenuBar()
        runtime.start()
        updateStatus()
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
        print("Login item: \(Self.loginDescription(SMAppService.mainApp.status))")
        print("Ardia running: \(probe.running), frontmost: \(probe.frontmost), awake: \(probe.sample().awake)")
        print("Menu icon: \(Glyph.brand.image().representations.count > 0 ? "ready" : "missing")")
        if probe.running {
            do {
                let browser = Ardia()
                let snapshot = try await browser.workspace()
                if let space = snapshot.visible {
                    let readiness = try await browser.readiness(space)
                    print("Regular spaces: \(snapshot.spaces.count), groups: \(space.groups.count), playback or loading: \(readiness.blocked)")
                }
            } catch { print("Ardia check: \(error.localizedDescription)"); exit(1) }
        }
        exit(tools.ardia != nil && tools.codex != nil && tools.schema != nil ? 0 : 1)
    }

    private func updateStatus() {
        guard let button = item?.button else { return }
        let icon = runtime.menuIcon
        if lastImage != icon {
            button.image = icon.image(edge: 21)
            lastImage = icon
        }
        button.toolTip = "Tabfold · " + (runtime.completion ?? runtime.headline)
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            popover?.performClose(nil)
            showQuickMenu()
            return
        }
        if let popover, popover.isShown { popover.performClose(nil); return }
        guard let button = item?.button else { return }
        runtime.refresh()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self
        let controller = NSHostingController(rootView: MenuContent(runtime: runtime))
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        self.popover = popover
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        controller.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) { popover = nil }

    private func showQuickMenu() {
        guard let button = item?.button else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, _ enabled: Bool = true) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.isEnabled = enabled
        }
        add("Open Tabfold", #selector(overview))
        add("Organize Now", #selector(organize), runtime.canRun)
        add("Undo Last Grouping", #selector(undoGrouping), runtime.organizer.canUndo && runtime.connected)
        menu.addItem(.separator())
        add(runtime.organizer.memory.settings.enabled ? "Pause Automatic Grouping" : "Resume Automatic Grouping",
            #selector(toggleGrouping), runtime.interruptible)
        add("Settings…", #selector(settings))
        menu.addItem(.separator())
        add("Quit Tabfold", #selector(quit), runtime.interruptible)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 3), in: button)
    }

    private func setUpMenuBar() {
        let bar = NSMenu()
        let main = NSMenu()
        bar.addItem(withTitle: "Tabfold", action: nil, keyEquivalent: "").submenu = main
        main.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",").target = self
        main.addItem(.separator())
        main.addItem(withTitle: "Quit Tabfold", action: #selector(quit), keyEquivalent: "q").target = self
        let edit = NSMenu(title: "Edit")
        bar.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        for (label, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: label, action: Selector(action), keyEquivalent: key)
        }
        let windowMenu = NSMenu(title: "Window")
        bar.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windowMenu
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = bar
    }

    @objc private func overview() { show(.overview) }
    @objc private func settings() { show(.settings) }
    @objc private func organize() { runtime.perform(.manual) }
    @objc private func undoGrouping() { runtime.undo() }
    @objc private func toggleGrouping() { runtime.toggle() }
    @objc private func quit() { if runtime.interruptible { NSApp.terminate(nil) } }

    private func show(_ pane: Pane) {
        popover?.performClose(nil)
        runtime.pane = pane
        runtime.refresh()
        if panel == nil {
            let window = makeWindow(runtime: runtime)
            window.center()
            window.setFrameAutosaveName("Tabfold Main Window")
            panel = window
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if runtime != nil { show(.overview) }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { runtime?.stop() }
}

@MainActor
func makeWindow(runtime: Runtime) -> NSWindow {
    let controller = NSHostingController(rootView: MainView(runtime: runtime))
    let window = NSWindow(contentViewController: controller)
    window.title = "Tabfold"
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.isReleasedWhenClosed = false
    window.toolbarStyle = .unified
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentMinSize = NSSize(width: 660, height: 460)
    window.setContentSize(NSSize(width: 720, height: 500))
    return window
}

signal(SIGPIPE, SIG_IGN)
let application = NSApplication.shared
let delegate = TabfoldDelegate()
application.setActivationPolicy(.accessory)
application.delegate = delegate
application.run()
