import AppKit
import SwiftUI
import TabfoldCore

// A make-believe browser with invented tabs. The real engine runs on it, so the pictures and the app tests
// show what Tabfold really does. Ardia, Codex, the login item and saved files stay out of it.

actor SampleBrowser: BrowserClient {
    private(set) var space: Space
    private var duringRead: (@MainActor @Sendable () -> Void)?
    private var state = Readiness()
    private var delay: Duration?
    private var readingTime: Duration?
    private var silence = 0
    private var silenceAfterMove = 0

    init(_ space: Space) { self.space = space }

    func open(_ tabs: [TabfoldCore.Tab]) {
        space.tabs += tabs
        space.order += tabs.map(\.id)
        space.total += tabs.count
    }
    func change(_ edit: @Sendable (inout Space) -> Void) { edit(&space) }
    /// The page in front is in the way, or other tabs are loading or playing sound.
    func hold(for reason: Readiness.Block? = nil, busy: Set<String> = []) { state = Readiness(reason, unavailable: busy) }
    func takeTime(_ duration: Duration) { delay = duration }
    func readSlowly(_ duration: Duration?) { readingTime = duration }
    func duringNextRead(_ action: @escaping @MainActor @Sendable () -> Void) { duringRead = action }
    /// Doesn't answer the next few times it's asked for its tabs, right away or once it has moved some.
    func miss(_ reads: Int, afterMoving: Bool = false) {
        if afterMoving { silenceAfterMove = reads } else { silence = reads }
    }

    func workspace() async throws -> Workspace {
        if let action = duringRead {
            duringRead = nil
            await action()
        }
        if let readingTime { try await Task.sleep(for: readingTime) }
        if silence > 0 {
            silence -= 1
            throw TabfoldError.unreachable("No answer")
        }
        return Workspace(spaces: [space])
    }
    func readiness(_ space: Space) -> Readiness { state }

    func focus(_ tab: String) -> Bool {
        guard space.tabs.contains(where: { $0.id == tab }) || space.memberIDs.contains(tab) else { return false }
        space.active = tab
        for index in space.tabs.indices { space.tabs[index].active = space.tabs[index].id == tab }
        for group in space.groups.indices {
            for index in space.groups[group].tabs.indices {
                space.groups[group].tabs[index].active = space.groups[group].tabs[index].id == tab
            }
        }
        return true
    }

    func apply(_ operations: [BrowserOperation]) async -> Bool {
        if let delay { try? await Task.sleep(for: delay) }
        silence = silenceAfterMove
        silenceAfterMove = 0
        return operations.allSatisfy { perform($0) }
    }

    private func perform(_ operation: BrowserOperation) -> Bool {
        switch operation {
        case .create(let name, let ids, let before, let icon, _):
            let id = "group " + name
            let group = TabGroup(id: id, name: name, members: ids, tabs: take(ids), icon: .custom(icon.ardiaValue))
            let at = before.flatMap { space.order.firstIndex(of: $0) } ?? space.order.endIndex
            let later = Set(space.order[at...])
            space.groups.insert(group, at: space.groups.firstIndex { later.contains($0.id) } ?? space.groups.endIndex)
            space.order.insert(id, at: at)
        case .move(let ids, let group):
            guard let index = space.groups.firstIndex(where: { $0.id == group }) else { return false }
            space.groups[index].members += ids
            space.groups[index].tabs += take(ids)
        case .setIcon(let group, let icon):
            guard let index = space.groups.firstIndex(where: { $0.id == group }) else { return false }
            space.groups[index].icon = icon.map { .custom($0.ardiaValue) } ?? .standard
        case .restore(let id, let before, let after):
            guard let index = space.groups.firstIndex(where: { $0.members.contains(id) }),
                  let tab = space.groups[index].tabs.first(where: { $0.id == id }) else { return false }
            let home = space.groups[index].id
            if let anchor = before ?? after, !space.order.contains(anchor) { return false }
            let at = before.flatMap { space.order.firstIndex(of: $0) }
                ?? space.order.firstIndex(of: after ?? home).map { $0 + 1 } ?? space.order.endIndex
            let later = Set(space.order[at...])
            space.groups[index].members.removeAll { $0 == id }
            space.groups[index].tabs.removeAll { $0.id == id }
            space.tabs.insert(tab, at: space.tabs.firstIndex { later.contains($0.id) } ?? space.tabs.endIndex)
            space.order.insert(id, at: at)
            if space.groups[index].members.isEmpty {
                let empty = space.groups.remove(at: index).id
                space.order.removeAll { $0 == empty }
            }
        }
        return true
    }

    private func take(_ ids: [String]) -> [TabfoldCore.Tab] {
        let taken = space.tabs.filter { ids.contains($0.id) }
        space.tabs.removeAll { ids.contains($0.id) }
        space.order.removeAll(where: ids.contains)
        return taken
    }
}

/// Answers with the groups it was given, looked up by tab title.
actor SampleModel: Classifier {
    typealias Topic = (name: String, icon: GroupIcon, titles: [String])
    private var topics: [Topic]
    private var failure: TabfoldError?
    /// The only one that fails. Without a name, they all do.
    private var broken: Model?
    private var signedIn = true
    private var endless = false
    private var whenAsked: (@MainActor @Sendable () async -> Void)?

    init(_ topics: [Topic]) { self.topics = topics }
    func know(_ topics: [Topic], whenAsked: (@MainActor @Sendable () async -> Void)? = nil) {
        self.topics = topics
        self.whenAsked = whenAsked
    }
    /// A limit ends by itself. If Codex is signed out, the person has to do something about it.
    func fail(_ error: TabfoldError?, only model: Model? = nil, signedIn: Bool = false) {
        failure = error
        broken = model
        self.signedIn = signedIn || error == nil
    }
    func thinkForever() { endless = true }
    func ready(_ model: Model) -> Bool { signedIn }

    func suggest(_ review: Review, by model: Model, patience: TimeInterval) async throws -> Answer {
        await whenAsked?()
        while endless { try await Task.sleep(for: .seconds(60)) }
        if let failure, broken == nil || broken == model { throw failure }
        return Answer(groups: topics.compactMap { topic in
            let numbers = review.tabs.enumerated().filter { topic.titles.contains($0.element.title) }.map { $0.offset + 1 }
            return numbers.isEmpty ? nil : Suggestion(name: topic.name, tabs: numbers, icon: topic.icon)
        })
    }
}

@MainActor
final class SamplePlace: Surroundings {
    var onChange: (() -> Void)?
    var onInterrupt: (() -> Void)?
    var running = true
    var frontmost = true
    var attended = true
    var awake = true
    func start() {}
    func sample() -> Presence { Presence(frontmost: frontmost, awake: awake, inputAge: 1, sinceActivation: 60) }
}

@MainActor
final class Sample {
    /// What can be going on: a grouping with new tabs since, nothing at all, tabs that wait for their first look,
    /// A model at work, a plan that waits for the person or for the page they're reading, a pause, a problem,
    /// no browser, and a Mac without Codex.
    enum Scene: String, CaseIterable { case news, calm, waiting, sorting, ready, reading, paused, trouble, closed, setup }

    let browser: SampleBrowser
    let luna: SampleModel
    let place = SamplePlace()
    let runtime: Runtime
    let clock = SampleClock()

    /// Tells the engine a time in the past, so a scene can have a history.
    @MainActor final class SampleClock {
        var minutesAgo = 0.0
        var now: Date { Date().addingTimeInterval(-60 * minutesAgo) }
    }

    private static let guitar = [
        TabfoldCore.Tab(id: "a", site: "strings.example", title: "Fingerpicking patterns for beginners"),
        TabfoldCore.Tab(id: "b", site: "strings.example", title: "Capo chart for every key"),
        TabfoldCore.Tab(id: "c", site: "luthier.example", title: "Best strings for a small guitar")]
    private static let room = TabfoldCore.Tab(id: "d", site: "stays.example", title: "Quiet rooms near Graça, Lisbon")
    private static let bread = [
        TabfoldCore.Tab(id: "e", site: "breadtime.example", title: "Sourdough starter, day five"),
        TabfoldCore.Tab(id: "f", site: "breadtime.example", title: "Proofing times by temperature")]

    init(thaw: Thaw = Thaw(installed: { true }, reveal: { _ in nil }), demonstration: Bool = true, codex: Bool = true, store: LocalStore? = nil) {
        let trip = [TabfoldCore.Tab(id: "l1", site: "trams.example", title: "Tram 28: route, stops and times"),
                    TabfoldCore.Tab(id: "l2", site: "alfama-eats.example", title: "Where to eat in Alfama"),
                    TabfoldCore.Tab(id: "l3", site: "airport.example", title: "From the airport to the city centre")]
        let swift = [TabfoldCore.Tab(id: "s1", site: "swift-docs.example", title: "ScrollView | Documentation"),
                     TabfoldCore.Tab(id: "s2", site: "swift-docs.example", title: "Layout protocol explained"),
                     TabfoldCore.Tab(id: "s3", site: "buildnotes.example", title: "Bar marks in Swift Charts"),
                     TabfoldCore.Tab(id: "s4", site: "forum.example", title: "Animating a size change")]
        let weather = TabfoldCore.Tab(id: "w", site: "forecast.example", title: "Weather for the weekend", active: true)
        var space = Space(window: "sample", profile: "sample", active: "w", tabs: [weather], groups: [
            TabGroup(id: "trip", name: "Lisbon trip", members: trip.map(\.id), tabs: trip, icon: .custom(GroupIcon.travel.ardiaValue)),
            TabGroup(id: "swift", name: "SwiftUI", members: swift.map(\.id), tabs: swift, icon: .custom(GroupIcon.code.ardiaValue))])
        space.fixed = [TabfoldCore.Tab(id: "n", site: "", title: "Notes for Monday")]
        space.order.insert("n", at: 0)
        space.total += 1

        browser = SampleBrowser(space)
        luna = SampleModel([("Guitar practice", .music, Self.guitar.map(\.title)), ("Lisbon trip", .travel, [Self.room.title])])
        let organizer = Organizer(browser: browser, classifier: luna, store: store, initial: Self.past(), now: { [clock] in clock.now })
        let here = URL(filePath: "/")
        runtime = Runtime(organizer: organizer, demonstration: demonstration, thaw: thaw, probe: place,
                          tools: { Executables(ardia: here, codex: codex ? here : nil, schema: here) },
                          catalog: { ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"].map { Model($0) } }, apple: { .ready })
        runtime.login = true
    }

    private static func past() -> Memory {
        var memory = Memory()
        memory.settings.excluded = ["bank.example"]
        let days: [(ago: Int, hour: Double, trigger: Trigger, changes: [GroupChange])] = [
            (6, 10.2, .hourly, [.init(name: "Bike repair", icon: .tools, count: 3, created: true)]),
            (5, 9.6, .related, [.init(name: "SwiftUI", icon: .code, count: 2, created: true)]),
            (5, 16.4, .burst, [.init(name: "Desk lamps", icon: .shopping, count: 4, created: true)]),
            (3, 11.1, .related, [.init(name: "SwiftUI", icon: .code, count: 1, created: false)]),
            (2, 14.7, .burst, [.init(name: "Lisbon trip", icon: .travel, count: 3, created: true),
                               .init(name: "Desk lamps", icon: .shopping, count: 2, created: false)]),
            (1, 19.3, .hourly, []), (1, 20.5, .hourly, []),
            (1, 21.6, .focus, [.init(name: "SwiftUI", icon: .code, count: 1, created: false)])]
        for item in days {
            guard let day = Calendar.current.date(byAdding: .day, value: -item.ago, to: Calendar.current.startOfDay(for: Date())) else { continue }
            let when = day.addingTimeInterval(item.hour * 3600), count = item.changes.reduce(0) { $0 + $1.count }
            memory.attempts.append(when)
            memory.record(Entry(count == 0 ? "No clear matches" : "Grouped \(counted(count, "tab"))", when: when,
                                trigger: item.trigger, moved: count, groups: item.changes.map(\.name), changes: item.changes))
        }
        return memory
    }

    /// Lets the engine live through a scene and stops at its most interesting moment.
    func play(_ scene: Scene) async {
        let engine = runtime.organizer
        let presence: @MainActor () -> Presence = { [place] in place.sample() }
        // Tabs only count as new if they open after the first look.
        func opened(_ tabs: [TabfoldCore.Tab], minutesAgo: Double) async {
            clock.minutesAgo = minutesAgo + 5
            await engine.check(.refresh, presence: presence)
            clock.minutesAgo = minutesAgo
            await browser.open(tabs)
            await engine.check(.refresh, presence: presence)
        }
        // Four tabs open one after the other, and a minute later they get a place.
        func grouping(minutesAgo: Double) async {
            await opened(Self.guitar + [Self.room], minutesAgo: minutesAgo + 1)
            clock.minutesAgo = minutesAgo
            await engine.check(.automatic, presence: presence)
        }
        switch scene {
        case .news:
            await grouping(minutesAgo: 7)
            clock.minutesAgo = 2
            await browser.open(Self.bread)
        case .calm:
            await grouping(minutesAgo: 14 * 60)
        case .ready:
            await grouping(minutesAgo: 24)
            clock.minutesAgo = 3
            await browser.open(Self.bread)
            await engine.check(.refresh, presence: presence)
            clock.minutesAgo = 2
            await luna.know([("Sourdough", .food, Self.bread.map(\.title))]) { [place] in place.frontmost = false }
            await engine.check(.automatic, presence: presence)
        case .reading:
            var room = Self.room
            room.active = true
            await browser.change { [id = room.id] space in
                space.groups[0].collapsed = true
                space.tabs[0].active = false
                space.active = id
            }
            await opened(Self.guitar + [room], minutesAgo: 1)
            await engine.check(.manual, presence: presence)
        case .paused:
            await opened(Self.guitar + Self.bread, minutesAgo: 1)
            await luna.know([])
            await engine.check(.manual, presence: presence)
            engine.configure { $0.enabled = false }
        case .trouble:
            await opened(Self.guitar + Self.bread, minutesAgo: 1)
            await luna.fail(.codex("Codex is signed out. Run “codex login” in Terminal.", wait: 600))
            await engine.check(.manual, presence: presence)
        case .closed:
            place.running = false
        case .waiting, .sorting, .setup:
            await opened(Self.guitar + Self.bread, minutesAgo: 1)
        }
        clock.minutesAgo = 0
        runtime.refresh()
        await runtime.task?.value
        if runtime.completion != nil {
            // The smile lasts twenty seconds. A picture should show the usual icon.
            runtime.showCompletion(for: .zero)
            await runtime.resetIcon?.value
        }
        if scene == .sorting {
            await luna.thinkForever()
            runtime.organize()
            while engine.phase != .thinking { await Task.yield() }
        }
    }

    static func scene(_ scene: Scene) async -> Sample {
        let sample = Sample(codex: scene != .setup)
        await sample.play(scene)
        return sample
    }

    static func withBread() async -> Sample {
        let sample = await scene(.news)
        await sample.luna.know([("Sourdough", .food, bread.map(\.title))])
        return sample
    }

    static func interactiveDemo() async -> Sample {
        let sample = await scene(.news)
        // Keep automatic grouping enabled and leave the examples for Preview
        // even after a long read. Include a second topic and a repeated page
        // so the selection and search tools work as they do on a busy day.
        sample.place.frontmost = false
        let garden = [
            TabfoldCore.Tab(id: "g1", site: "garden.example", title: "Growing tomatoes in pots"),
            TabfoldCore.Tab(id: "g2", site: "seeds.example", title: "Cherry tomato varieties"),
            TabfoldCore.Tab(id: "g3", site: "plants.example", title: "When to plant tomatoes on a balcony")
        ]
        let calendar = Privacy.digest("https://pottery.example/calendar")
        await sample.browser.open(garden + [
            TabfoldCore.Tab(id: "k1", site: "pottery.example", title: "Ceramics studio calendar", identity: calendar),
            TabfoldCore.Tab(id: "j", site: "radio.example", title: "Last night’s jazz show"),
            TabfoldCore.Tab(id: "m", site: "walks.example", title: "Coastal footpath map"),
            TabfoldCore.Tab(id: "k2", site: "pottery.example", title: "Ceramics studio calendar", identity: calendar)
        ])
        await sample.luna.know([("Sourdough", .food, bread.map(\.title)), ("Tomatoes", .nature, garden.map(\.title))])
        sample.runtime.refresh()
        await sample.runtime.task?.value
        return sample
    }
}

/// Looks like the window in use while it stays behind the person's own windows.
private final class SampleWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    /// A tall window may reach past the edge of the screen. A picture still shows all of it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
enum Samples {
    /// A packaged build can exercise the real organizer and view actions without
    /// consulting Ardia, opening Codex, reading memory.json or changing login items.
    static func verify() async throws {
        let sample = await Sample.interactiveDemo()
        let runtime = sample.runtime, organizer = runtime.organizer
        defer { runtime.stop() }
        guard runtime.demonstration, !runtime.probe.sample().engaged else {
            throw TabfoldError.problem("The demo needs an idle sample browser.")
        }
        let before = await sample.browser.space
        let attempts = organizer.memory.attempts.count
        runtime.choose(.preview)
        await runtime.task?.value
        guard let draft = organizer.draft, draft.sections.count == 2,
              let bread = draft.sections.first(where: { $0.name == "Sourdough" }),
              await sample.browser.space.order == before.order else { throw TabfoldError.problem("Preview changed the sample.") }
        var choice = draft.selection
        choice.included = Set(bread.tabs.map(\.id))
        choice.names[bread.id] = "Weekend bread"
        runtime.apply(choice)
        await runtime.task?.value
        guard await sample.browser.space.groups.last?.name == "Weekend bread",
              await sample.browser.space.groups.count == before.groups.count + 1,
              organizer.memory.attempts.count == attempts + 1 else { throw TabfoldError.problem("Preview didn’t reuse its answer.") }
        runtime.undo()
        await runtime.task?.value
        guard await sample.browser.space.order == before.order else { throw TabfoldError.problem("Undo changed the original order.") }
        runtime.find()
        let search = try await organizer.searchIndex()
        guard Set(DuplicatePages(search).matches(in: search.results(in: .allWindows)).map(\.id)) == ["k1", "k2"]
        else { throw TabfoldError.problem("Couldn’t identify the two copies of the sample calendar.") }
        guard let hit = search.results("proofing").first, await runtime.switchTo(hit) else {
            throw TabfoldError.problem("Couldn’t find the sample tab.")
        }
        runtime.choose(.pick)
        await runtime.task?.value
        guard let picking = organizer.draft, let tabs = picking.sections.first?.tabs, tabs.count > 8 else {
            throw TabfoldError.problem("Couldn’t pick tabs.")
        }
        var picked = picking.selection
        picked.included = PickList(tabs: tabs, query: "breadtime", included: []).toggled([])
        guard picked.included == ["e", "f"] else { throw TabfoldError.problem("Filtering picked the wrong sample tabs.") }
        picked.names[0] = "Baking"
        runtime.apply(picked)
        await runtime.task?.value
        guard await sample.browser.space.groups.last?.name == "Baking" else { throw TabfoldError.problem("Pick Tabs failed.") }
        runtime.undo()
        await runtime.task?.value
        let rule = try SiteRule(name: "Sourdough", icon: .food, sites: ["breadtime.example"])
        runtime.edit { $0.method = .rules; $0.siteRules = [rule] }
        runtime.organize()
        await runtime.task?.value
        guard await sample.browser.space.groups.last?.name == "Sourdough", organizer.memory.attempts.count == attempts + 1
        else { throw TabfoldError.problem("Site rules failed.") }
    }

    /// Draws every scene of the menu and every pane of the window, in light and dark, without opening a window.
    /// Glass only appears in real windows, so use the gallery to judge that.
    static func render(to folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (look, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let appearance = NSAppearance(named: name)!
            try capture(MarkLegend().padding(12).frame(width: 560, height: 84), size: nil, appearance, to: folder.appending(path: "marks-\(look).png"))
            for scene in Sample.Scene.allCases {
                let runtime = await Sample.scene(scene).runtime
                try capture(MenuContent(runtime: runtime, open: scene == .news ? [SidebarRows.loose] : []), size: nil,
                            appearance, to: folder.appending(path: "menu-\(scene.rawValue)-\(look).png"))
                guard scene == .news else { continue }
                for pane in Pane.allCases {
                    runtime.pane = pane
                    try capture(MainView(runtime: runtime), size: .init(width: 740, height: 580),
                                appearance, to: folder.appending(path: "window-\(pane.rawValue.lowercased())-\(look).png"))
                }
            }
            let sample = await Sample.interactiveDemo()
            let runtime = sample.runtime
            for action in [GroupingAction.preview, .pick] {
                runtime.choose(action)
                await runtime.task?.value
                guard let draft = runtime.organizer.draft else { throw TabfoldError.problem("No sample selection.") }
                let kind = draft.picking ? "pick" : "preview"
                try capture(GroupingSheet(runtime: runtime, draft: draft), size: nil, appearance,
                            to: folder.appending(path: "\(kind)-\(look).png"))
                runtime.organizer.cancelDraft()
            }
            let rule = try SiteRule(name: "Lisbon trip", icon: .travel, sites: ["trams.example", "stays.example"])
            try capture(SiteRuleSheet(runtime: runtime, rule: rule), size: nil, appearance, to: folder.appending(path: "rule-\(look).png"))
            runtime.edit { $0.method = .rules; $0.siteRules = [rule] }
            runtime.pane = .settings
            try capture(MainView(runtime: runtime), size: .init(width: 740, height: 580), appearance,
                        to: folder.appending(path: "rules-\(look).png"))
        }
        print("Rendered the menu and the window using sample data.")
    }

    /// Keeps the gallery's windows and what they show alive.
    private static var gallery: [Any] = []

    /// Opens the menu and the window with sample data, behind everything else, and prints their window numbers.
    /// Arguments: scenes (one menu each), panes (one window each), preview, pick, find,
    /// light or dark, and tall to see a whole pane.
    static func gallery(_ arguments: [String]) async {
        if let look = arguments.first(where: { ["light", "dark"].contains($0) }) {
            NSApp.appearance = NSAppearance(named: look == "light" ? .aqua : .darkAqua)
        }
        let panes = Pane.allCases.filter { arguments.contains($0.rawValue.lowercased()) }
        let scenes = Sample.Scene.allCases.filter { arguments.contains($0.rawValue) }
        let sheets = ["preview", "pick", "find"].filter { arguments.contains($0) }
        let defaults = panes.isEmpty && scenes.isEmpty && sheets.isEmpty
        for sheet in sheets {
            let sample = await Sample.interactiveDemo()
            let runtime = sample.runtime
            let view: AnyView
            if sheet == "find" {
                runtime.find()
                view = AnyView(FindTabSheet(runtime: runtime))
            } else {
                runtime.choose(sheet == "pick" ? .pick : .preview)
                await runtime.task?.value
                guard let draft = runtime.organizer.draft else { continue }
                view = AnyView(GroupingSheet(runtime: runtime, draft: draft))
            }
            let host = NSHostingController(rootView: view.environment(\.controlActiveState, .key))
            let window = SampleWindow(contentViewController: host)
            window.styleMask = [.titled, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.setContentSize(host.view.fittingSize)
            window.center()
            window.orderBack(nil)
            print("sheet-\(sheet) \(window.windowNumber)")
            gallery += [window, sample]
        }
        for pane in defaults ? [.overview] : panes {
            let sample = await Sample.scene(.news)
            sample.runtime.pane = pane
            let content = MainView(runtime: sample.runtime).environment(\.controlActiveState, .key)
            let window = dress(SampleWindow(contentViewController: NSHostingController(rootView: content)), for: sample.runtime)
            if arguments.contains("tall") { window.setContentSize(NSSize(width: 740, height: 1120)) }
            window.center()
            window.orderBack(nil)
            window.giveSidebarTheKeyboard()
            print("window-\(pane.rawValue.lowercased()) \(window.windowNumber)")
            gallery += [window, sample]
        }
        for scene in defaults ? [.news] : scenes {
            let sample = await Sample.scene(scene)
            let runtime = sample.runtime
            runtime.showWindow = { runtime.pane = $0 }
            let open: Set<String> = scene == .news ? [SidebarRows.loose] : []
            let host = NSHostingController(rootView: MenuContent(runtime: runtime, open: open).environment(\.controlActiveState, .key))
            host.sizingOptions = [.preferredContentSize]
            let popover = NSPopover()
            popover.animates = false
            popover.behavior = .applicationDefined
            popover.contentViewController = host
            popover.contentSize = host.view.fittingSize
            // An invisible stand-in for the menu bar icon, at the top of the screen.
            let top = NSScreen.main?.visibleFrame ?? .zero
            let anchor = NSWindow(contentRect: NSRect(x: top.midX - 12, y: top.maxY - 24, width: 24, height: 24),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            anchor.isReleasedWhenClosed = false
            anchor.isOpaque = false
            anchor.backgroundColor = .clear
            anchor.orderBack(nil)
            popover.show(relativeTo: anchor.contentView!.bounds, of: anchor.contentView!, preferredEdge: .minY)
            print("menu-\(scene.rawValue) \(host.view.window?.windowNumber ?? 0)")
            gallery += [anchor, popover, sample]
        }
        print("Gallery ready")
        try? await Task.sleep(for: .seconds(110))
        exit(0)
    }

    private static func capture<V: View>(_ view: V, size: NSSize?, _ appearance: NSAppearance, to url: URL) throws {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let frame = NSRect(origin: .zero, size: size ?? host.fittingSize)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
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
