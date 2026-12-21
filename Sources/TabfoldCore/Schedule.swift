import Foundation

public enum Trigger: String, Codable, Sendable {
    case hourly = "Hourly check"
    case burst = "Several new tabs"
    case focus = "After focused work"
    case manual = "Organize now"
}

public struct Settings: Codable, Sendable, Equatable {
    public var enabled = true
    public var bursts = true
    public var focus = true
    public var shareTitles = true
    public var excluded: [String] = []
    /// Absent in earlier memory files and off until explicitly requested.
    public var revealInThaw: Bool?
    public init() {}
}

public struct Presence: Sendable {
    public var frontmost: Bool
    public var awake: Bool
    public var inputAge: TimeInterval
    public var sinceActivation: TimeInterval
    public init(frontmost: Bool, awake: Bool, inputAge: TimeInterval, sinceActivation: TimeInterval) {
        self.frontmost = frontmost
        self.awake = awake
        self.inputAge = inputAge
        self.sinceActivation = sinceActivation
    }
    public var engaged: Bool {
        awake && frontmost && inputAge.isFinite && inputAge >= 0 &&
            inputAge <= 45 && inputAge < sinceActivation
    }
}

public struct FocusSession: Sendable {
    private var tab: String?
    private var last: Date?
    private var elapsed: TimeInterval = 0
    private var earned: Date?
    public init() {}

    public mutating func record(active: String?, now: Date, engaged: Bool) {
        guard engaged, let active else { self = FocusSession(); return }
        let gap = now.timeIntervalSince(last ?? now)
        if gap > 50 || gap < 0 { self = FocusSession() }
        if tab == active {
            elapsed += max(0, gap)
        } else {
            tab = active
            elapsed = 0
        }
        if elapsed >= 600 { earned = now }
        last = now
    }

    public func qualifies(at now: Date) -> Bool {
        guard let earned else { return false }
        return (0...120).contains(now.timeIntervalSince(earned))
    }
}

public struct Watch: Codable, Sendable {
    public var known: [String: String] = [:]
    public var inGroups: Set<String> = []
    public var protected: Set<String> = []
    public var pending: [String: Date] = [:]
    public var lastSeen: Date
    public var lastReview: Date
    public var afterFocus = false
    public var burstIDs: Set<String> = []

    public init(space: Space, now: Date) {
        lastReview = now
        lastSeen = now
        known = Dictionary(uniqueKeysWithValues: space.tabs.map { ($0.id, Privacy.digest($0.site)) })
        inGroups = space.memberIDs
    }

    public mutating func observe(_ space: Space, now: Date, focusedWork: Bool) {
        let previous = known
        let next = Dictionary(uniqueKeysWithValues: space.tabs.map { ($0.id, Privacy.digest($0.site)) })
        let loose = Set(next.keys)
        lastSeen = now
        protected.formIntersection(loose)
        protected.formUnion(inGroups.intersection(loose))
        pending = pending.filter { loose.contains($0.key) && !protected.contains($0.key) }
        burstIDs.formIntersection(pending.keys)

        for tab in space.tabs {
            let id = tab.id
            let changed = previous[id] != next[id]
            if previous[id] != nil && changed { protected.remove(id) }
            // Background redirects do not count as work. A navigation to a
            // different site matters only in the tab the person is using.
            guard !protected.contains(id), previous[id] == nil || (changed && tab.active) else { continue }
            pending[id] = now
            if previous[id] == nil {
                burstIDs.insert(id)
                if focusedWork { afterFocus = true }
            }
        }
        if pending.isEmpty { afterFocus = false }
        known = next
        inGroups = space.memberIDs
        if lastReview > now { lastReview = now }
    }

    public func candidates(in space: Space, manual: Bool = false) -> [Tab] {
        let eligible = space.tabs.filter { manual || !protected.contains($0.id) }
        let fresh = eligible.filter { pending[$0.id] != nil }
        let rest = eligible.filter { pending[$0.id] == nil }
        let chosen = Set((fresh + rest).prefix(64).map(\.id))
        return eligible.filter { chosen.contains($0.id) }
    }

    public func trigger(in space: Space, settings: Settings, now: Date, present: Bool,
                        lastAttempt: Date?, manual: Bool = false) -> Trigger? {
        let options = candidates(in: space, manual: manual)
        guard !options.isEmpty, options.count >= 2 || !space.destinations.isEmpty else { return nil }
        if manual { return .manual }
        guard settings.enabled, present, space.focused, space.shown,
              !pending.isEmpty, options.contains(where: { pending[$0.id] != nil }),
              let newest = pending.values.max(), now.timeIntervalSince(newest) >= 25 else { return nil }
        if let lastAttempt, (0..<600).contains(now.timeIntervalSince(lastAttempt)) { return nil }
        if settings.bursts {
            let dates = burstIDs.compactMap { pending[$0] }.sorted()
            if dates.count >= 4 && (3..<dates.count).contains(where: { dates[$0].timeIntervalSince(dates[$0-3]) <= 180 }) {
                return .burst
            }
        }
        if settings.focus && afterFocus { return .focus }
        return now.timeIntervalSince(lastReview) >= 3600 ? .hourly : nil
    }

    public mutating func reviewed(_ ids: Set<String>, at now: Date) {
        for id in ids { pending.removeValue(forKey: id) }
        burstIDs.subtract(ids)
        afterFocus = false
        lastReview = now
    }
}

public struct Entry: Identifiable, Codable, Sendable {
    public let id: UUID
    public let when: Date
    public let message: String
    public let trigger: Trigger?
    public let moved: Int
    public let groups: [String]
    public init(_ message: String, when: Date, trigger: Trigger? = nil, moved: Int = 0, groups: [String] = []) {
        self.id = UUID()
        self.when = when
        self.message = message
        self.trigger = trigger
        self.moved = moved
        self.groups = groups
    }
}

public struct Memory: Codable, Sendable {
    public var settings = Settings()
    public var watches: [String: Watch] = [:]
    public var history: [Entry] = []
    public var lastAttempt: Date?
    public var undo: UndoRecord?
    public var attempts: [Date] = []
    public var seeded = false
    public init() {}

    public mutating func observe(_ space: Space, now: Date, focusedWork: Bool = false) -> Watch {
        var watch = watches[space.key] ?? Watch(space: space, now: now)
        watch.observe(space, now: now, focusedWork: focusedWork)
        watches[space.key] = watch
        return watch
    }

    public mutating func record(_ entry: Entry) {
        history.insert(entry, at: 0)
        history = Array(history.prefix(50))
    }

    public mutating func prune(at now: Date) {
        watches = watches.filter { now.timeIntervalSince($0.value.lastSeen) < 30 * 86400 }
        attempts = attempts.filter { now.timeIntervalSince($0) < 7 * 86400 }
        if let undo, now.timeIntervalSince(undo.when) > 7 * 86400 { self.undo = nil }
    }
}

public struct LocalStore: Sendable {
    public let directory: URL
    public var file: URL { directory.appendingPathComponent("memory.json") }

    public init(directory: URL) { self.directory = directory }
    public static var standard: LocalStore {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return LocalStore(directory: root.appendingPathComponent("Tabfold", isDirectory: true))
    }

    public func read() throws -> Memory {
        guard FileManager.default.fileExists(atPath: file.path) else { return Memory() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Memory.self, from: Data(contentsOf: file))
    }

    public func save(_ memory: Memory) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(memory)
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
