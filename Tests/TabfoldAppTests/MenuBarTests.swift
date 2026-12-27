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
        for pane in Pane.allCases { #expect(NSImage(systemSymbolName: pane.symbol, accessibilityDescription: nil) != nil) }
        let unexpected = #"{ "groups": [{ "name": "Things", "icon": "symbol:star", "tabs": [1,2] }] }"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Answer.self, from: Data(unexpected.utf8)) }
    }

    @Test func statusImagesHaveDistinctPixelsAtTheSameSize() throws {
        var images = Set<Data>()
        for glyph in Glyph.allCases {
            let image = glyph.image(edge: 21)
            #expect(image.isTemplate)
            #expect(image.size == NSSize(width: 21, height: 21))
            let tiff = try #require(image.tiffRepresentation)
            let rep = try #require(NSBitmapImageRep(data: tiff))
            images.insert(try #require(rep.representation(using: .png, properties: [:])))
            // A broken path would leave the menu bar empty, or a black square in it.
            let pixels = rep.pixelsWide * rep.pixelsHigh
            let inked = (0..<pixels).count { (rep.colorAt(x: $0 % rep.pixelsWide, y: $0 / rep.pixelsWide)?.alphaComponent ?? 0) > 0.5 }
            #expect((0.15...0.75).contains(Double(inked) / Double(pixels)), "\(glyph.rawValue) covers \(inked) of \(pixels) pixels")
        }
        #expect(images.count == Glyph.allCases.count)
    }

    @Test func previewExpiresAndNeverReplaysHistory() async throws {
        let app = await Sample.scene(.news).runtime
        #expect(app.menuIcon == .brand)
        let attempts = app.organizer.memory.attempts
        let history = app.organizer.memory.history.map(\.id)
        let log = IconLog(app)
        await log.catchUp()
        app.showCompletion(for: .milliseconds(30))
        #expect(app.menuIcon == .complete)
        #expect(app.look.words == "Tabfold, Icon preview")
        // The preview is no answer to anything.
        #expect(app.news == nil)
        await app.resetIcon?.value
        await log.catchUp()
        #expect(log.icons == [.brand, .complete, .brand])
        #expect(app.completion == nil)
        #expect(app.organizer.memory.attempts == attempts)
        #expect(app.organizer.memory.history.map(\.id) == history)
    }

    @Test func repeatCompletionAndPauseRestoreTheRightIcon() async throws {
        let app = await Sample.scene(.news).runtime
        app.showCompletion(for: .milliseconds(5))
        let firstReset = app.resetIcon
        app.organizer.didGroup?("Grouped 2 tabs")
        await firstReset?.value
        #expect(app.menuIcon == .complete)
        #expect(app.completion == "Grouped 2 tabs")
        app.toggle()
        #expect(app.menuIcon == .paused)
        app.showCompletion(for: .milliseconds(10))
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
        let app = Sample(thaw: link, demonstration: false).runtime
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
        app.showCompletion(interactive: true)
        await app.revealTask?.value
        #expect(requests == [true, false])
        app.stop()
    }

    @Test func onlyThePersonMayBringUpThawsQuestion() {
        let own = [Thaw.tabfoldID], others = ["com.example.other"]
        #expect(Thaw.refusal(enabled: true, allowed: own, interactive: false) == nil)
        for allowed in [nil, [], others] {
            #expect(Thaw.refusal(enabled: true, allowed: allowed, interactive: false) == "Click Test to ask Thaw for permission.")
            #expect(Thaw.refusal(enabled: true, allowed: allowed, interactive: true) == nil)
        }
        for enabled in [nil, false] {
            for interactive in [true, false] {
                #expect(Thaw.refusal(enabled: enabled, allowed: own, interactive: interactive)?.hasPrefix("Turn on Settings URI") == true)
            }
        }
    }

    @Test func thawUnavailableAndSampleUIKeepGroupingLocal() async throws {
        let link = Thaw(installed: { false }, reveal: { _ in "Open Thaw to try the reveal." })
        let app = Sample(thaw: link, demonstration: false).runtime
        #expect(!app.showThawSetting)
        app.setThaw(true)
        await app.revealTask?.value
        #expect(app.thawNote != nil)
        #expect(app.menuIcon == .complete)
        #expect(app.showThawSetting)
        app.stop()
        let demo = Sample(thaw: link).runtime
        demo.setThaw(true)
        demo.showCompletion(interactive: true)
        #expect(demo.revealTask == nil)
        #expect(demo.thawNote == nil)
        demo.stop()
    }
}
