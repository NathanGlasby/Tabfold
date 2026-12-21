import AppKit
import SwiftUI
import TabfoldCore

private struct SampleBrowser: BrowserClient {
    let sample: Space
    func workspace() async throws -> Workspace { Workspace(spaces: [sample]) }
    func readiness(_ space: Space) async throws -> Readiness { Readiness() }
    func apply(_ operations: [BrowserOperation]) async throws -> Bool { false }
}

private struct Offline: Classifier {
    func suggest(_ review: Review) async throws -> Answer { Answer(groups: []) }
}

@MainActor
enum Samples {
    /// Render actual SwiftUI views offscreen with invented data. No Ardia,
    /// sign-in, login registration, user files or model calls are involved.
    static func example() async -> Runtime {
        let now = Date()
        let loose = [Tab(id: "a", site: "example.org", active: true), Tab(id: "b", site: "example.com")]
        let groups = [TabGroup(id: "videos", name: "YouTube", members: ["v1", "v2", "v3"],
                               icon: .custom(GroupIcon.video.ardiaValue)),
                      TabGroup(id: "swift", name: "SwiftUI", members: ["s1", "s2", "s3", "s4"],
                               icon: .custom(GroupIcon.code.ardiaValue))]
        let live = Space(window: "w", profile: "p", active: "a", tabs: loose, groups: groups)
        var memory = Memory()
        memory.settings.excluded = ["example.net"]
        memory.attempts = [now.addingTimeInterval(-900), now.addingTimeInterval(-3600)]
        memory.history = [
            Entry("Grouped 4 tabs", when: now.addingTimeInterval(-900), trigger: .burst, moved: 4, groups: ["SwiftUI"]),
            Entry("Grouped 3 tabs", when: now.addingTimeInterval(-3600), trigger: .hourly, moved: 3, groups: ["YouTube"])
        ]
        let old = Space(window: "w", profile: "p", tabs: groups[1].members.map { Tab(id: $0, site: "example.org") })
        let plan = try! Review(space: old, tabs: old.tabs, fresh: Set(old.order), trigger: .burst, shareTitles: true)
            .plan(Answer(groups: [.init(name: "SwiftUI", tabs: [1,2,3,4], icon: .code)]))
        memory.undo = plan.receipt(after: live, now: now)
        let organizer = Organizer(browser: SampleBrowser(sample: live), classifier: Offline(), store: nil, initial: memory)
        await organizer.check(.refresh) { Presence(frontmost: true, awake: true, inputAge: 1, sinceActivation: 50) }
        let runtime = Runtime(organizer: organizer, demonstration: true)
        runtime.connected = true
        runtime.login = true
        return runtime
    }

    static func render(to folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let runtime = await example()
        try capture(MenuContent(runtime: runtime), size: nil, to: folder.appendingPathComponent("Menu.png"))
        for pane in Pane.allCases {
            runtime.pane = pane
            try capture(MainView(runtime: runtime), size: .init(width: 716, height: 508),
                        to: folder.appendingPathComponent(pane.rawValue + ".png"))
        }
        print("Rendered menu and four window views using sample data.")
    }

    static var galleryWindows: [NSWindow] = []

    static func gallery() async {
        let runtime = await example()
        let window = makeWindow(runtime: runtime)
        window.center()
        window.orderBack(nil)
        galleryWindows.append(window)

        let host = NSHostingController(rootView: MenuContent(runtime: runtime))
        let size = host.view.fittingSize
        let menu = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.nonactivatingPanel, .borderless],
                           backing: .buffered, defer: false)
        menu.title = "Tabfold menu preview"
        menu.isReleasedWhenClosed = false
        menu.hidesOnDeactivate = false
        menu.level = .normal
        let native = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        native.material = .popover
        native.state = .active
        native.blendingMode = .behindWindow
        menu.contentView = native
        host.view.frame = native.bounds
        host.view.autoresizingMask = [.width, .height]
        native.addSubview(host.view)
        menu.center()
        menu.orderBack(nil)
        galleryWindows.append(menu)
        runtime.showWindow = { pane in runtime.pane = pane }
        print("Gallery ready")
        try? await Task.sleep(for: .seconds(110))
        exit(0)
    }

    static func capture<V: View>(_ view: V, size: NSSize?, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        let frame = NSRect(origin: .zero, size: size ?? host.fittingSize)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw TabfoldError.problem("The view has no bitmap representation.")
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw TabfoldError.problem("PNG failed.") }
        try png.write(to: url, options: .atomic)
        window.orderOut(nil)
    }
}
