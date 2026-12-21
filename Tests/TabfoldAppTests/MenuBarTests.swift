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
        await app.resetIcon?.value
        #expect(changes == [.complete, .brand])
        #expect(app.completion == nil)
        #expect(app.organizer.memory.attempts == attempts)
        #expect(app.organizer.memory.history.map(\.id) == history)
    }

    @Test func repeatCompletionAndPauseRestoreTheRightIcon() async throws {
        let app = await Samples.example()
        app.showCheckmark(for: .milliseconds(5))
        let firstReset = app.resetIcon
        app.organizer.didGroup?("Grouped 2 tabs")
        await firstReset?.value
        #expect(app.menuIcon == .complete)
        #expect(app.completion == "Grouped 2 tabs")
        app.toggle()
        #expect(app.menuIcon == .paused)
        app.showCheckmark(for: .milliseconds(10))
        #expect(app.menuIcon == .complete)
        await app.resetIcon?.value
        #expect(app.menuIcon == .paused)
        app.stop()
    }

    @Test func thawReceivesOnlyOwnIdentifierAndOnlyAfterOptIn() async throws {
        #expect(Thaw.request.absoluteString == "thaw://reveal-item?bundle=app.tabfold.macos")
        var requests: [Bool] = []
        let link = Thaw(installed: { true }, reveal: { interactive in
            requests.append(interactive)
            return nil
        })
        let sample = await Samples.example()
        let app = Runtime(organizer: sample.organizer, thaw: link)
        #expect(!app.useThaw)
        app.organizer.didGroup?("Grouped 3 tabs")
        #expect(app.revealTask == nil)
        #expect(requests.isEmpty)
        app.setThaw(true)
        await app.revealTask?.value
        #expect(requests == [true])
        app.organizer.didGroup?("Grouped 2 tabs")
        await app.revealTask?.value
        #expect(requests == [true, false])
        app.setThaw(false)
        app.showCheckmark(interactive: true)
        await app.revealTask?.value
        #expect(requests == [true, false])
        app.stop()
    }

    @Test func thawUnavailableAndSampleUIKeepGroupingLocal() async throws {
        let link = Thaw(installed: { false }, reveal: { _ in "Open Thaw to try the reveal." })
        let sample = await Samples.example()
        let app = Runtime(organizer: sample.organizer, thaw: link)
        #expect(!app.showThawSetting)
        app.setThaw(true)
        await app.revealTask?.value
        #expect(app.thawNote != nil)
        #expect(app.menuIcon == .complete)
        #expect(app.showThawSetting)
        app.stop()
        let demo = Runtime(organizer: sample.organizer, demonstration: true, thaw: link)
        demo.showCheckmark(interactive: true)
        #expect(demo.revealTask == nil)
        #expect(demo.thawNote == nil)
        demo.stop()
    }
}
