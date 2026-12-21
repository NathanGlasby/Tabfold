import AppKit
import Testing
@testable import Tabfold
import TabfoldCore

@Suite("Menu bar and Ardia artwork") @MainActor
struct MenuBarTests {
    @Test func symbolNamesMatchTheLunaSchemaAndRenderOnMac() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Groups.schema.json")
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! NSDictionary
        let keys = "properties.groups.items.properties.icon.enum"
        let topics = try #require(root.value(forKeyPath: keys) as? [String])
        #expect(Set(topics) == Set(GroupIcon.allCases.map(\.rawValue)))
        for icon in GroupIcon.allCases {
            #expect(NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil) != nil)
            #expect(icon.symbol.count <= 64)
            #expect(icon.symbol.wholeMatch(of: /[a-z0-9]+(\.[a-z0-9]+)*/) != nil)
        }
        let unexpected = #"{ "groups": [{ "name": "Things", "icon": "symbol:star", "tabs": [1,2] }] }"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Answer.self, from: Data(unexpected.utf8)) }
    }

    @Test func statusImagesHaveDistinctPixelsAtTheSameSize() throws {
        var images = Set<Data>()
        for glyph: Glyph in [.brand, .complete, .paused] {
            let image = glyph.image(edge: 21)
            #expect(image.isTemplate)
            #expect(image.size == NSSize(width: 21, height: 21))
            let tiff = try #require(image.tiffRepresentation)
            let rep = try #require(NSBitmapImageRep(data: tiff))
            images.insert(try #require(rep.representation(using: .png, properties: [:])))
        }
        #expect(images.count == 3)
    }

    @Test func previewExpiresAndNeverReplaysHistory() async throws {
        let app = await Samples.example()
        #expect(app.menuIcon == .brand)
        let attempts = app.organizer.memory.attempts
        let history = app.organizer.memory.history.map(\.id)
        var changes: [Glyph] = []
        app.onChange = { [weak app] in if let app { changes.append(app.menuIcon) } }
        app.showCheckmark(for: .milliseconds(10))
        #expect(app.menuIcon == .complete)
        try await Task.sleep(for: .milliseconds(100))
        #expect(changes == [.complete, .brand])
        #expect(app.completion == nil)
        #expect(app.organizer.memory.attempts == attempts)
        #expect(app.organizer.memory.history.map(\.id) == history)
    }

    @Test func repeatCompletionAndPauseRestoreTheRightIcon() async throws {
        let app = await Samples.example()
        app.showCheckmark(for: .milliseconds(5))
        app.organizer.didGroup?("Grouped 2 tabs")
        try await Task.sleep(for: .milliseconds(60))
        #expect(app.menuIcon == .complete)
        #expect(app.completion == "Grouped 2 tabs")
        app.toggle()
        #expect(app.menuIcon == .paused)
        app.showCheckmark(for: .milliseconds(10))
        #expect(app.menuIcon == .complete)
        try await Task.sleep(for: .milliseconds(100))
        #expect(app.menuIcon == .paused)
        app.stop()
    }
}
