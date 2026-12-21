import Foundation
import Testing
@testable import TabfoldCore

@Suite("Opt-in integration")
struct IntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TABFOLD_CHECK_ARDIA"] == "1"))
    func readArdia() async throws {
        let browser = Ardia()
        let workspace = try await browser.workspace()
        let space = try #require(workspace.visible)
        let state = try await browser.readiness(space)
        print("Ardia • \(workspace.spaces.count) regular spaces, \(space.tabs.count) eligible tabs, \(space.groups.count) groups. Playback gate: \(state.blocked).")
        #expect(space.total >= space.tabs.count)
        #expect(state.unavailable.count <= space.tabs.count)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TABFOLD_CHECK_LUNA"] == "1"))
    func sampleLuna() async throws {
        let schema = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Groups.schema.json")
        let sample: [Tab] = [
            Tab(id: "a", site: "developer.apple.com", title: "SwiftUI view layout"),
            Tab(id: "b", site: "swift.org", title: "SwiftUI on macOS"),
            Tab(id: "c", site: "example.org", title: "Sourdough bread recipe")
        ]
        let review = Review(space: Space(window: "sample", profile: "sample", tabs: sample), tabs: sample,
                            fresh: ["a","b","c"], trigger: .manual, shareTitles: true)
        let model = Luna(tools: Executables(ardia: nil, codex: Executables.installed().codex, schema: schema))
        let response = try await model.suggest(review)
        let plan = try review.plan(response)
        print("Luna sample: \(response.groups)")
        #expect(plan.ids == ["a","b"])
        #expect(plan.operations.count == 1)
        #expect(plan.moves.first?.icon == .code)
    }
}
