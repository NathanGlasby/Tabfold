import Foundation
import Testing
@testable import TabfoldCore

@Suite("Local memory recovery")
struct LocalStoreReliabilityTests {
    private func fresh() -> LocalStore {
        LocalStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("tabfold-memory-\(UUID().uuidString)", isDirectory: true))
    }

    @Test func twoFirstLaunchesCannotUndoAPrivacyChoice() throws {
        let first = fresh(), second = LocalStore(directory: first.directory)
        var edited = try first.read(), stale = try second.read()
        try second.checkForChanges()
        #expect(!FileManager.default.fileExists(atPath: first.directory.path))
        edited.settings.method = .rules
        edited.settings.excluded = ["protected.example"]
        try first.save(edited)
        stale.settings.focus = false
        #expect(throws: LocalStore.Conflict.self) { try second.checkForChanges() }
        #expect(throws: LocalStore.Conflict.self) { try second.save(stale) }
        #expect(try first.read().settings == edited.settings)
        var current = try second.read()
        current.settings.focus = false
        try second.save(current)
        #expect(try first.read().settings == current.settings)
    }

    @Test func equalLengthEditsAreDetectedWithoutWritingAnything() throws {
        let store = fresh()
        var memory = Memory()
        memory.settings.excluded = ["bank.example"]
        try store.save(memory)
        let old = try String(contentsOf: store.file, encoding: .utf8)
        let replacement = Data(old.replacingOccurrences(of: "bank.example", with: "mail.example").utf8)
        try #require(replacement.count == old.utf8.count)
        try replacement.write(to: store.file)
        #expect(throws: LocalStore.Conflict.self) { try store.checkForChanges() }
        #expect(throws: LocalStore.Conflict.self) { try store.save(memory) }
        #expect(try Data(contentsOf: store.file) == replacement)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path) == ["memory.json"])
        #expect(try store.read().settings.excluded == ["mail.example"])
        // A replacement containing exactly the same settings and history is fine.
        try replacement.write(to: store.file, options: .atomic)
        try store.checkForChanges()
        try FileManager.default.moveItem(at: store.file, to: store.directory.appendingPathComponent("taken-aside.json"))
        #expect(throws: LocalStore.Conflict.self) { try store.checkForChanges() }
    }

    @Test func aLockedReplacementIsAConflictButAnUnchangedFileCanBeRetried() throws {
        let store = fresh()
        let saved = Memory()
        try store.save(saved)
        let stale = LocalStore(directory: store.directory)
        let before = try stale.read()
        var updated = saved
        updated.settings.shareTitles = false
        try store.save(updated)
        let lock = open(store.directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(lock >= 0)
        defer { close(lock) }
        try #require(flock(lock, LOCK_EX | LOCK_NB) == 0)
        #expect(throws: LocalStore.Conflict.self) { try stale.save(before) }
        #expect(throws: POSIXError.self) { try store.save(updated) }
        try #require(flock(lock, LOCK_UN) == 0)
        try store.save(updated)
        #expect(try stale.read().settings == updated.settings)
    }

    @Test func anInterruptedResetNeverLooksLikeAFirstLaunch() throws {
        let store = fresh()
        var memory = Memory()
        memory.settings.method = .rules
        memory.settings.siteRules = [try SiteRule(name: "Trains", sites: ["rail.example"])]
        memory.settings.excluded = ["private.example"]
        memory.settings.pause(until: beginning)
        try store.save(memory)
        var raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.file)) as? [String: Any])
        raw["history"] = ["damaged"]
        let damaged = try JSONSerialization.data(withJSONObject: raw)
        try damaged.write(to: store.file)
        #expect(throws: DecodingError.self) { _ = try store.read() }
        #expect(throws: LocalStore.Conflict.self) { try store.save(Memory()) }
        try store.setAside(now: beginning)

        // Simulate a crash before Organizer can save the salvaged settings.
        let restart = LocalStore(directory: store.directory)
        #expect(throws: DecodingError.self) { _ = try restart.read() }
        let rescued = try #require(restart.salvagedSettings())
        #expect(rescued == memory.settings)
        try restart.setAside(now: beginning)
        var reset = Memory()
        reset.settings = rescued
        try restart.save(reset)
        #expect(try restart.read().settings == memory.settings)
        let backups = try FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("memory-unreadable-") }
        #expect(backups.count == 2)
        for backup in backups {
            #expect(try Data(contentsOf: backup) == damaged)
            let mode = try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test func aFileBeingRepairedIsNotAFirstLaunch() throws {
        let store = fresh()
        var old = try store.read()
        #expect(old.settings.enabled && old.lost == nil)
        old.settings.method = .rules
        try store.save(old)
        let saved = store.directory.appendingPathComponent("being-repaired")
        try FileManager.default.moveItem(at: store.file, to: saved)
        #expect(throws: LocalStore.Conflict.self) { try store.save(old) }
        #expect(!FileManager.default.fileExists(atPath: store.file.path))
        let reopened = LocalStore(directory: store.directory)
        let paused = try reopened.read()
        #expect(paused.lost == true && !paused.settings.enabled)
        try FileManager.default.moveItem(at: saved, to: store.file)
        #expect(throws: LocalStore.Conflict.self) { try reopened.save(paused) }
        #expect(try reopened.read().settings.method == .rules)
    }

    @Test func aRepairBeforeTheResetClickTakesPrecedence() throws {
        let store = fresh()
        var memory = Memory()
        memory.settings.shareTitles = false
        try store.save(memory)
        let valid = try Data(contentsOf: store.file)
        try Data("broken".utf8).write(to: store.file)
        #expect(throws: DecodingError.self) { _ = try store.read() }
        try valid.write(to: store.file)
        #expect(throws: LocalStore.Conflict.self) { try store.setAside(now: beginning) }
        #expect(try store.read().settings == memory.settings)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path) == ["memory.json"])
    }

    @Test func aDanglingLinkIsNotAnEmptyStore() throws {
        let store = fresh()
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let missing = store.directory.appendingPathComponent("missing.json")
        try FileManager.default.createSymbolicLink(at: store.file, withDestinationURL: missing)
        #expect(throws: POSIXError.self) { _ = try store.read() }
        #expect(throws: POSIXError.self) { try store.save(Memory()) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: store.file.path) == missing.path)
    }

    @Test func anObstructedFolderIsARecoverableIOError() throws {
        let store = fresh()
        try store.save(Memory())
        let moved = fresh().directory
        try FileManager.default.moveItem(at: store.directory, to: moved)
        try Data().write(to: store.directory)
        #expect(throws: POSIXError.self) { try store.checkForChanges() }
        let incoming = LocalStore(directory: store.directory)
        #expect(try incoming.saved() == nil)
        try FileManager.default.moveItem(at: store.directory, to: fresh().directory)
        try FileManager.default.moveItem(at: moved, to: store.directory)
        try store.checkForChanges()
    }

    @Test func onlyOneConcurrentWriterCanReplaceTheSameSnapshot() async throws {
        let store = fresh()
        try store.save(Memory())
        let writers = try (0..<8).map { _ in
            let writer = LocalStore(directory: store.directory)
            return (writer, try writer.read())
        }
        let saved = await withTaskGroup(of: Int?.self) { group in
            for (index, pair) in writers.enumerated() {
                group.addTask {
                    var memory = pair.1
                    memory.settings.excluded = ["choice\(index).example"]
                    do { try pair.0.save(memory); return index }
                    catch LocalStore.Conflict.changed { return nil }
                    catch let error as POSIXError where error.code.rawValue == EWOULDBLOCK { return nil }
                    catch { Issue.record(error); return nil }
                }
            }
            var winners = [Int]()
            for await result in group { if let result { winners.append(result) } }
            return winners
        }
        try #require(saved.count == 1)
        #expect(try store.read().settings.excluded == ["choice\(saved[0]).example"])
    }
}
