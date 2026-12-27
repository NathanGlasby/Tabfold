import Foundation

public enum Trigger: String, Codable, Sendable {
    case hourly = "Hourly check"
    case burst = "Several new tabs"
    case focus = "After focused work"
    case related = "Related tabs"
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
    var related: Bool?
    var colors: Bool?
    var wishes: String?
    /// The names Codex has for them. Missing means GPT-6 Luna and nobody to step in for it.
    var model: String?
    var fallback: String?
    var appleIntelligence: Bool?
    public init() {}

    /// Look sooner when a new tab resembles another one. On unless it has been switched off.
    public var checksRelated: Bool { get { related ?? true } set { related = newValue } }
    /// Give new groups a colour that suits their topic. Off unless asked for.
    public var colorsGroups: Bool { get { colors ?? false } set { colors = newValue } }
    /// The model that sorts the tabs.
    public var first: Model {
        get { model.map(Model.init) ?? .luna }
        set {
            let old = first
            guard newValue != old else { return }
            // Someone who picks the stand-in wants the two to change places.
            if newValue == second { fallback = old.id }
            model = newValue == .luna ? nil : newValue.id
        }
    }
    /// The one that steps in if the first can't help.
    public var second: Model? {
        get { fallback.map(Model.init).flatMap { $0 == first ? nil : $0 } }
        set { fallback = newValue == first ? nil : newValue?.id }
    }
    /// Lets the model that comes with macOS try if the others can't help.
    public var usesAppleIntelligence: Bool { get { appleIntelligence ?? false } set { appleIntelligence = newValue } }
    /// Everyone who may be asked, in that order.
    public var models: [Model] { [first] + [second].compactMap { $0 } + (usesAppleIntelligence ? [.apple] : []) }

    /// Something the person typed for the model, such as "keep work and personal apart".
    public var preferences: String {
        get { wishes ?? "" }
        set { wishes = newValue.isEmpty ? nil : String(newValue.prefix(Self.preferenceLimit)) }
    }
    public static let preferenceLimit = 300

    /// True when a request that is already on its way would no longer match these settings.
    func changesRequest(from old: Settings) -> Bool {
        shareTitles != old.shareTitles || excluded != old.excluded || preferences != old.preferences
    }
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

/// Ten minutes of real use in one tab. A pause to read, a glance at another tab or a trip to
/// another app doesn't start the count again unless it lasts longer than five minutes.
public struct FocusSession: Sendable {
    private var work: [String: (seconds: TimeInterval, last: Date)] = [:]
    private var current: String?
    private var earned: Date?
    static let goal: TimeInterval = 600
    static let pause: TimeInterval = 300
    public init() {}

    public mutating func record(active: String?, now: Date, engaged: Bool) {
        work = work.filter { (0...Self.pause).contains(now.timeIntervalSince($0.value.last)) }
        guard engaged, let active else { current = nil; return }
        var seconds = work[active]?.seconds ?? 0
        // Only time between two nearby moments of activity counts as work.
        if current == active, let last = work[active]?.last {
            let gap = now.timeIntervalSince(last)
            if gap <= 50 { seconds += gap }
        }
        work[active] = (seconds, now)
        current = active
        if seconds >= Self.goal { earned = now }
    }

    public func qualifies(at now: Date) -> Bool {
        guard let earned else { return false }
        return (0...Self.pause).contains(now.timeIntervalSince(earned))
    }
}

/// The next automatic look, assuming the person keeps browsing.
public struct Upcoming: Equatable, Sendable {
    public let trigger: Trigger
    public let at: Date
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
    /// When each of those tabs opened. Browsing on in one of them doesn't make it open later.
    private var opened: [String: Date]?
    /// Tabfold 1.1 didn't track sleeping tabs. Missing until the first look after an update.
    private var tracksSleeping: Bool?
    /// When a model last saw each tab, for windows with more loose tabs than fit in one request.
    private var looked: [String: Date]?

    /// The most tabs one request holds.
    public static let limit = 64

    /// Quiet time after the last change, so a page can load and a burst can finish.
    static let quiet: TimeInterval = 25
    static let spacing: TimeInterval = 600
    static let hour: TimeInterval = 3600

    /// Everything in the space counts as already there.
    public init(space: Space, now: Date) {
        self.init(now: now)
        accept(space)
        inGroups = space.memberIDs
    }

    /// Whatever isn't known yet was there before Tabfold looked, so it isn't news.
    mutating func accept(_ space: Space) {
        known.merge(Self.sites(in: space)) { known, _ in known }
    }

    /// For a window that opened while Tabfold was watching. Its tabs are new, unless they came from another window.
    init(now: Date) {
        lastReview = now
        lastSeen = now
        tracksSleeping = true
    }

    private static func sites(in space: Space) -> [String: String] {
        Dictionary((space.tabs + space.skipped).map { ($0.id, Privacy.digest($0.site)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Takes over what another window's watch knows about tabs that were dragged here.
    mutating func adopt(from other: Watch, in space: Space) {
        for tab in space.tabs + space.skipped where known[tab.id] == nil {
            if other.inGroups.contains(tab.id) {
                known[tab.id] = Privacy.digest(tab.site)
                protected.insert(tab.id)
            } else if let site = other.known[tab.id] {
                known[tab.id] = site
                if other.protected.contains(tab.id) { protected.insert(tab.id) }
                if let date = other.pending[tab.id] { pending[tab.id] = date }
            }
        }
    }

    public mutating func observe(_ space: Space, now: Date, focusedWork: Bool) {
        let previous = known
        let sites = Self.sites(in: space)
        let top = Set(space.order)
        // A tab can leave the list for a while, on a settings page for instance, and still be the same old tab.
        let next = previous.filter { top.contains($0.key) }.merging(sites) { _, new in new }
        let loose = Set(space.tabs.map(\.id))
        let firstLookAtSleepers = tracksSleeping != true
        tracksSleeping = true
        lastSeen = now
        protected.formIntersection(top)
        protected.formUnion(inGroups.intersection(top))
        // A clock that was set back must not leave a change waiting for the old time to come round again.
        pending = pending.filter { loose.contains($0.key) && !protected.contains($0.key) }.mapValues { min($0, now) }
        burstIDs.formIntersection(pending.keys)
        looked = looked?.filter { top.contains($0.key) }
        opened = opened?.filter { burstIDs.contains($0.key) }.mapValues { min($0, now) }

        for tab in space.tabs {
            let id = tab.id
            if firstLookAtSleepers && tab.asleep && previous[id] == nil { continue }
            let changed = previous[id] != next[id]
            if previous[id] != nil && changed { protected.remove(id) }
            // Background redirects do not count as work. A navigation to a
            // different site matters only in the tab the person is using.
            guard !protected.contains(id), previous[id] == nil || (changed && tab.active) else { continue }
            pending[id] = now
            if previous[id] == nil {
                burstIDs.insert(id)
                opened = (opened ?? [:]).merging([id: now]) { first, _ in first }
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
        guard eligible.count > Self.limit else { return eligible }
        // Waiting tabs go first, then the ones no model has ever seen, then the ones it saw longest ago.
        func turn(_ tab: Tab) -> TimeInterval {
            pending[tab.id] != nil ? -2 : looked?[tab.id]?.timeIntervalSinceReferenceDate ?? -1
        }
        let queue = eligible.enumerated().sorted { one, two in
            let first = turn(one.element), second = turn(two.element)
            return first == second ? one.offset < two.offset : first < second
        }
        let chosen = Set(queue.prefix(Self.limit).map(\.element.id))
        return eligible.filter { chosen.contains($0.id) }
    }

    /// The loose tabs that neither made it into a request nor had their turn in the last hour.
    func waitingTurn(in space: Space, after chosen: [Tab], now: Date) -> Set<String> {
        Set(space.tabs.map(\.id)).subtracting(chosen.map(\.id)).filter { id in
            looked?[id].map { now.timeIntervalSince($0) < Self.hour } != true
        }
    }

    private static func enough(_ tabs: [Tab], in space: Space) -> Bool {
        !tabs.isEmpty && (tabs.count >= 2 || !space.destinations.isEmpty)
    }

    /// When the next automatic look is due and why, or nil while nothing is waiting for one.
    public func upcoming(in space: Space, settings: Settings, now: Date, lastAttempt: Date?,
                         notBefore: Date? = nil) -> Upcoming? {
        let options = candidates(in: space)
        guard settings.enabled, Self.enough(options, in: space),
              options.contains(where: { pending[$0.id] != nil }), let newest = pending.values.max() else { return nil }
        var earliest = newest.addingTimeInterval(Self.quiet)
        if let lastAttempt, lastAttempt <= now { earliest = max(earliest, lastAttempt.addingTimeInterval(Self.spacing)) }
        if let notBefore { earliest = max(earliest, notBefore) }
        if settings.bursts {
            let dates = burstIDs.intersection(options.map(\.id)).compactMap { opened?[$0] ?? pending[$0] }.sorted()
            if dates.count >= 4 && (3..<dates.count).contains(where: { dates[$0].timeIntervalSince(dates[$0-3]) <= 180 }) {
                return Upcoming(trigger: .burst, at: earliest)
            }
        }
        if settings.focus && afterFocus { return Upcoming(trigger: .focus, at: earliest) }
        if settings.checksRelated && space.hasLikelyMatch(for: Set(pending.keys), among: options) {
            return Upcoming(trigger: .related, at: earliest)
        }
        return Upcoming(trigger: .hourly, at: max(earliest, lastReview.addingTimeInterval(Self.hour)))
    }

    public func trigger(in space: Space, settings: Settings, now: Date, present: Bool, lastAttempt: Date?,
                        notBefore: Date? = nil, manual: Bool = false) -> Trigger? {
        if manual { return Self.enough(candidates(in: space, manual: true), in: space) ? .manual : nil }
        guard present, space.focused, space.shown,
              let next = upcoming(in: space, settings: settings, now: now, lastAttempt: lastAttempt, notBefore: notBefore),
              now >= next.at else { return nil }
        return next.trigger
    }

    /// A model has seen these tabs. Moving them can take a while, and what has changed since then still needs a look.
    public mutating func reviewed(_ ids: Set<String>, at time: Date) {
        settle(ids.filter { pending[$0].map { $0 <= time } != false })
        if known.count > Self.limit { for id in ids { looked = (looked ?? [:]).merging([id: time]) { max($0, $1) } } }
        if !pending.values.contains(where: { $0 > time }) { afterFocus = false }
        // A plan that waited can be done after a newer look.
        lastReview = max(lastReview, time)
    }

    /// Nothing came of the look at that time, so the tabs don't have to wait another hour because of it.
    mutating func discount(_ look: Date, since earlier: Date?) {
        if let earlier, lastReview == look { lastReview = earlier }
    }

    /// These tabs need no look anymore, but the hourly check keeps its own time.
    mutating func settle(_ ids: Set<String>) {
        for id in ids {
            pending.removeValue(forKey: id)
            opened?.removeValue(forKey: id)
        }
        burstIDs.subtract(ids)
    }
}

/// What happened to one group. The name is the only thing here that came from a page.
public struct GroupChange: Codable, Equatable, Sendable {
    public let name: String
    public let icon: GroupIcon?
    public let count: Int
    public let created: Bool
    public init(name: String, icon: GroupIcon?, count: Int, created: Bool) {
        self.name = name
        self.icon = icon
        self.count = count
        self.created = created
    }
}

public struct Entry: Identifiable, Codable, Sendable {
    public let id: UUID
    public let when: Date
    public let message: String
    public let moved: Int
    public let groups: [String]
    public let changes: [GroupChange]?
    /// How many checks in a row this line stands for.
    public var times: Int?
    public var undone: Bool?
    /// Who found this, if someone had to step in for the model the person picked.
    private let by: String?
    public var standIn: Model? { by.map(Model.init) }
    /// Tabfold 1.1 rejects a file with a reason it doesn't know, so it gets the closest one it does.
    private let saved: Trigger?
    private let related: Bool?
    public var trigger: Trigger? { related == true ? .related : saved }

    private enum CodingKeys: String, CodingKey {
        case id, when, message, moved, groups, changes, times, undone, by, related
        case saved = "trigger"
    }

    public init(_ message: String, when: Date, trigger: Trigger? = nil, moved: Int = 0, groups: [String] = [],
                changes: [GroupChange]? = nil, standIn: Model? = nil) {
        self.id = UUID()
        self.when = when
        self.message = message
        self.saved = trigger == .related ? .hourly : trigger
        self.related = trigger == .related ? true : nil
        self.moved = moved
        self.groups = groups
        self.changes = changes
        self.by = standIn?.id
    }
}

public struct Memory: Codable, Sendable {
    public var settings = Settings()
    public var watches: [String: Watch] = [:]
    public var history: [Entry] = []
    public var lastAttempt: Date?
    /// The latest grouping that can be undone. Tabfold 1.1 reads this one.
    public var undo: UndoRecord?
    /// Groupings before that, newest first.
    var earlier: [UndoRecord]?
    /// Automatic requests stay off until this time after nobody could answer one.
    var retryAfter: Date?
    public var attempts: [Date] = []
    public var seeded = false
    /// The old settings couldn't be read, and the person doesn't know yet. Missing means there's nothing to tell.
    var lost: Bool?
    public init() {}

    public static let historyLimit = 200
    /// The newest lines stay whatever they say, so nobody misses what became of their last requests.
    static let latest = 20
    static let undoLimit = 10
    /// ChatGPT's shorter limit lasts five hours. A longer one gets another try now and then.
    static let longestPause: TimeInterval = 6 * 3600

    public var undos: [UndoRecord] {
        get { (undo.map { [$0] } ?? []) + (earlier ?? []) }
        set {
            undo = newValue.first
            let rest = Array(newValue.dropFirst().prefix(Self.undoLimit - 1))
            earlier = rest.isEmpty ? nil : rest
        }
    }

    /// Set `opened` for a window that appeared while Tabfold was watching, so its tabs count as new.
    public mutating func observe(_ space: Space, now: Date, focusedWork: Bool = false, opened: Bool = false) -> Watch {
        var watch = watches[space.key] ?? Watch(now: now)
        // Windows get new names when Ardia restarts, but tabs keep theirs. The latest sighting counts.
        for other in watches.filter({ $0.key != space.key }).values.sorted(by: { $0.lastSeen > $1.lastSeen }) {
            watch.adopt(from: other, in: space)
        }
        if watches[space.key] == nil && !opened { watch.accept(space) }
        watch.observe(space, now: now, focusedWork: focusedWork)
        watches[space.key] = watch
        return watch
    }

    /// A grouping whose tabs have all moved on has nothing left to undo. A closed window may still come back.
    mutating func dropSpentUndos(in spaces: [Space]) {
        undos.removeAll { record in
            spaces.contains { $0.key == record.key } && spaces.allSatisfy { record.remaining(in: $0).isEmpty }
        }
    }

    /// Checks for the same reason that changed nothing share one line a day, so they can't push real groupings out of the list.
    /// A line that will be taken back stands alone.
    public mutating func record(_ entry: Entry, alone: Bool = false) {
        var entry = entry
        if !alone, let last = history.first, last.moved == 0, entry.moved == 0, last.message == entry.message,
           last.trigger == entry.trigger, last.standIn == entry.standIn, Calendar.current.isDate(last.when, inSameDayAs: entry.when) {
            entry.times = (last.times ?? 1) + 1
            history.removeFirst()
        }
        history.insert(entry, at: 0)
        while history.count > Self.historyLimit {
            history.remove(at: history.dropFirst(Self.latest).lastIndex { $0.moved == 0 } ?? history.count - 1)
        }
    }

    /// Takes back a line whose story has gone on.
    mutating func retract(_ line: UUID) { history.removeAll { $0.id == line } }

    public mutating func prune(at now: Date) {
        watches = watches.filter { now.timeIntervalSince($0.value.lastSeen) < 30 * 86400 }
        attempts = attempts.filter { now.timeIntervalSince($0) < 7 * 86400 }
        undos.removeAll { now.timeIntervalSince($0.when) > 7 * 86400 }
        // Longer than the longest pause means the clock was changed.
        if let retryAfter, retryAfter <= now || retryAfter.timeIntervalSince(now) > Self.longestPause { self.retryAfter = nil }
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

    public func read() throws -> Memory { try saved() ?? Memory() }

    /// Nil if there is no file. One that can't be opened may still hold everything, so that's an error.
    func saved() throws -> Memory? {
        var info = stat()
        if stat(file.path, &info) != 0, [ENOENT, ENOTDIR].contains(errno) { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Memory.self, from: Data(contentsOf: file))
    }

    /// The settings on their own, for when another part of the file is damaged.
    func salvagedSettings() -> Settings? {
        struct Part: Decodable { let settings: Settings }
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Part.self, from: $0) }?.settings
    }

    /// Keeps a file Tabfold can't read, under another name, so a new one can start beside it.
    public func setAside(now: Date) throws {
        let stamp = now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        do { try FileManager.default.moveItem(at: file, to: directory.appendingPathComponent("memory-unreadable-\(stamp).json")) }
        catch CocoaError.fileNoSuchFile { return }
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
