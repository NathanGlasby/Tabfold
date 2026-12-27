import Foundation
import Testing
@testable import TabfoldCore

@Suite("Opt-in integration")
struct IntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TABFOLD_CHECK_ARDIA"] == "1"))
    func readArdia() async throws {
        let browser = Ardia()
        let workspace = try await browser.workspace()
        let space = try #require(workspace.visible())
        let state = try await browser.readiness(space)
        print("Ardia • \(workspace.spaces.count) regular spaces, \(space.tabs.count) eligible tabs, \(space.groups.count) groups. Held back by: \(state.block.map { "\($0)" } ?? "nothing").")
        #expect(space.total >= space.tabs.count)
        #expect(state.unavailable.count <= space.tabs.count)
    }

    /// Another model can be named in TABFOLD_CHECK_MODEL.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TABFOLD_CHECK_LUNA"] == "1"))
    func sampleLuna() async throws {
        let schema = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Groups.schema.json")
        let codex = Codex(tools: Executables(ardia: nil, codex: Executables.installed().codex, schema: schema))
        let offered = await codex.models()
        #expect(offered.contains(.luna))
        let model = ProcessInfo.processInfo.environment["TABFOLD_CHECK_MODEL"].map(Model.init) ?? .luna
        let review = Self.sample, response = try await codex.suggest(review, by: model)
        let plan = review.plan(response)
        print("\(model.name) sample: \(response.groups). On offer: \(offered.map(\.name))")
        #expect(plan.ids == ["a","b"])
        #expect(plan.operations.count == 1)
        #expect(plan.moves.first?.icon == .code)
    }

    /// Runs on the Mac and sends nothing. It's a small model, so only the grouping counts.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TABFOLD_CHECK_APPLE"] == "1"))
    func sampleAppleIntelligence() async throws {
        try #require(AppleIntelligence.state == .ready)
        let response = try await AppleIntelligence().suggest(Self.sample, patience: 60)
        print("Apple Intelligence sample: \(response.groups)")
        #expect(Self.sample.plan(response).ids == ["a","b"])
    }

    private static let sample: Review = {
        let tabs = [Tab(id: "a", site: "developer.apple.com", title: "SwiftUI view layout"),
                    Tab(id: "b", site: "swift.org", title: "SwiftUI on macOS"),
                    Tab(id: "c", site: "example.org", title: "Sourdough bread recipe")]
        return Review(space: Space(window: "sample", profile: "sample", tabs: tabs), tabs: tabs,
                      fresh: ["a","b","c"], trigger: .manual, shareTitles: true)
    }()

    /// This one moves real tabs, so it only runs against a separate Ardia started with its own
    /// --data-dir. Open at least four loose tabs in it first.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TABFOLD_SPARE_ARDIA"] != nil)) @MainActor
    func groupAndUndoInASpareArdia() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["TABFOLD_SPARE_ARDIA"]!)
        let browser = Ardia(dataDirectory: folder)
        let start = try #require(try await browser.workspace().visible())
        let count = start.tabs.count
        try #require(count >= 4)
        let known = start.destinations.first?.name ?? "First spare group"
        let model = CounterModel([.init(name: known, tabs: start.destinations.isEmpty ? [1, count] : [count], icon: .reading),
                                  .init(name: "Spare group", tabs: [2, 3], icon: .code)])
        let app = Organizer(browser: browser, classifier: model, store: nil)
        app.configure { $0.colorsGroups = true }
        await app.check(.manual) { background }
        let entry = try #require(app.memory.history.first)
        print("Spare Ardia: \(entry.message). \(entry.changes?.map { "\($0.count) in \($0.name)" } ?? [])")
        #expect(entry.message.hasPrefix("Grouped") && !entry.message.contains("confirm"))
        let sorted = try #require(try await browser.workspace().visible())
        #expect(sorted.groups.contains { $0.name == "Spare group" && $0.icon == .custom(GroupIcon.code.ardiaValue) && $0.members.count == 2 })
        #expect(sorted.groups.first { $0.name == known }?.members.contains(start.tabs[count-1].id) == true)
        await app.undo { background }
        let end = try #require(try await browser.workspace().visible())
        #expect(end.order == start.order)
        #expect(end.groups.map(\.members) == start.groups.map(\.members))
        #expect(end.groups.map(\.icon) == start.groups.map(\.icon))
        #expect(end.active == start.active)
        #expect(!app.canUndo)
    }
}
