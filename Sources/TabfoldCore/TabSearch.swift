import Darwin
import Foundation

/// An in-memory index for one finder session. No browser calls or saved queries.
public struct TabSearch: Sendable {
    public enum Scope: Equatable, Sendable {
        case window, allWindows, ungrouped, group(String)
    }

    public struct Match: Identifiable, Equatable, Sendable {
        public var id: String { tab.id }
        public let tab: Tab
        public let originKey: String
        public let spaceKey: String
        public let windowNumber: Int
        public var isOtherWindow: Bool { spaceKey != originKey }
        public let groupID: String?
        public let groupName: String?
        public let icon: SidebarIcon?

        fileprivate func belongs(to scope: Scope) -> Bool {
            switch scope {
            case .window: !isOtherWindow
            case .allWindows: true
            case .ungrouped: !isOtherWindow && groupID == nil
            case .group(let id): !isOtherWindow && groupID == id
            }
        }
    }

    private struct Item: Sendable {
        let match: Match
        let title, site, group: String

        /// Exact, prefix, then substring. Within each tier prefer the title, then the host.
        func score(_ word: String) -> Int? {
            // Both sides are normalized UTF-8. A bounded byte search is enough
            // to distinguish prefixes without constructing a String.Index for
            // every field of every result on each keystroke.
            var word = word
            return word.withUTF8 { needle in
                guard !needle.isEmpty else { return nil }
                func rank(_ field: String, _ priority: Int) -> Int {
                    guard field.utf8.count >= needle.count else { return 9 }
                    var field = field
                    return field.withUTF8 { bytes in
                        guard let start = bytes.baseAddress, let query = needle.baseAddress,
                              let hit = memmem(start, bytes.count, query, needle.count) else { return 9 }
                        if UnsafeRawPointer(hit) != UnsafeRawPointer(start) { return 6 + priority }
                        return bytes.count == needle.count ? priority : 3 + priority
                    }
                }
                let best = min(rank(title, 0), rank(site, 1), rank(group, 2))
                return best == 9 ? nil : best
            }
        }
    }

    private let items: [Item]
    public let windowCount: Int

    /// Windows to ask about, in sidebar order with the origin first. Use the live
    /// snapshot even when the caller still holds an older copy of the current space.
    public static func windows(in snapshot: Workspace, current: Space) -> [Space] {
        let shown = snapshot.spaces.filter(\.shown)
        guard current.shown, !current.profile.isEmpty,
              !shown.contains(where: { $0.focused && $0.profile != current.profile }) else { return [] }
        let byWindow = Dictionary(grouping: shown, by: \.window)
        let candidates = shown.filter {
            !$0.window.isEmpty && $0.profile == current.profile && byWindow[$0.window]?.count == 1
        }
        guard let origin = candidates.first(where: { $0.window == current.window }) else { return [] }
        return [origin] + candidates.filter { $0.window != current.window }
    }

    /// Each readiness check already launches two Ardia commands. Keep at most
    /// two checks in flight and stop scheduling when the finder closes.
    static func load(from browser: any BrowserClient, current: Space, excluding sites: [String],
                     selecting selection: Match?) async throws -> TabSearch {
        try Task.checkCancellation()
        let snapshot = try await browser.workspace()
        try Task.checkCancellation()
        var windows = windows(in: snapshot, current: current)
        if let selection {
            // Focus needs fresh state only for the origin and destination. The
            // *whole* snapshot still participates in the duplicate ID check.
            windows.removeAll { $0.key != current.key && $0.key != selection.spaceKey }
        }
        let states = await withTaskGroup(of: (String, Readiness?).self) { tasks in
            var states: [String: Readiness] = [:]
            var iterator = windows.makeIterator()
            @Sendable func inspect(_ window: Space) async -> (String, Readiness?) {
                guard !Task.isCancelled else { return (window.key, nil) }
                return (window.key, try? await browser.readiness(window))
            }
            for _ in 0..<2 {
                guard let window = iterator.next() else { break }
                tasks.addTask { await inspect(window) }
            }
            while let (key, state) = await tasks.next() {
                guard !Task.isCancelled else { break }
                if state?.block != .hidden { states[key] = state }
                if let window = iterator.next() { tasks.addTask { await inspect(window) } }
            }
            return states
        }
        try Task.checkCancellation()
        guard states[current.key] != nil else {
            throw TabfoldError.problem("Ardia couldn’t confirm the tabs in this window.")
        }
        let index = TabSearch(current: current, snapshot: snapshot, excluding: sites, readiness: states,
                              selecting: selection?.id)
        guard let selection, index.revalidate(selection) != nil else { return index }

        // A tab can navigate or disappear while we ask about its container.
        // Use those answers only for the page checked above. The final sidebar
        // must independently confirm its identity, window and unique ID.
        let latest = try await browser.workspace()
        try Task.checkCancellation()
        return TabSearch(current: current, snapshot: latest, excluding: sites, readiness: states,
                         selecting: selection.id)
    }

    /// Supply fresh readiness by Space.key. Omit windows that couldn't be checked.
    /// An empty set of containers and an unchecked window have different meanings.
    public init(current: Space, snapshot: Workspace, excluding sites: [String], readiness: [String: Readiness]) {
        self.init(current: current, snapshot: snapshot, excluding: sites, readiness: readiness, selecting: nil)
    }

    private init(current: Space, snapshot: Workspace, excluding sites: [String], readiness: [String: Readiness],
                 selecting selectedID: String?) {
        let windows = Self.windows(in: snapshot, current: current)
        let origin = current.key
        guard !windows.isEmpty, let originState = readiness[origin], originState.block != .hidden else {
            items = []
            windowCount = 0
            return
        }
        let ambiguous = Self.ambiguousIDs(in: snapshot)
        let excluded = sites.map { $0.lowercased() }
        var entries = [Item]()
        var number = 0
        for raw in windows {
            let key = raw.key
            guard let state = readiness[key], state.block != .hidden else { continue }
            number += 1
            let space = raw.excluding(excluded, apart: state.separate)
            let loose = Dictionary(space.tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var groups = Dictionary(grouping: space.groups, by: \.id)
            func append(_ tab: Tab, in group: TabGroup? = nil, foldedName: String = "") {
                if let selectedID, tab.id != selectedID { return }
                // Space.excluding keeps grouped pages for the menu, even inside a container.
                guard !tab.id.isEmpty, !tab.identity.isEmpty, !tab.site.isEmpty, !tab.split,
                      !state.separate.contains(tab.id), !state.missing.contains(tab.id), !ambiguous.contains(tab.id) else { return }
                let match = Match(tab: tab, originKey: origin, spaceKey: key, windowNumber: number,
                                  groupID: group?.id, groupName: group?.name, icon: group?.icon)
                entries.append(Item(match: match, title: Self.fold(tab.title), site: Self.fold(tab.site), group: foldedName))
            }
            for id in space.order {
                if let tab = loose[id] { append(tab); continue }
                // A group is local to its window. Visit it at most once, even with a repeated row.
                guard !id.isEmpty, let rows = groups.removeValue(forKey: id), rows.count == 1,
                      let group = rows.first, group.ordinary else { continue }
                let name = Self.fold(group.name)
                let members = Dictionary(group.tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for member in group.members {
                    if let tab = members[member] { append(tab, in: group, foldedName: name) }
                }
            }
        }
        items = entries
        windowCount = number
    }

    /// Ardia takes just a tab ID to focus. Check the entire snapshot, including
    /// hidden spaces and excluded pages. Each tab has both a position and a record.
    static func ambiguousIDs(in snapshot: Workspace) -> Set<String> {
        var positions = Set<String>(), records = Set<String>(), duplicates = Set<String>()
        func check(_ id: String, in seen: inout Set<String>) {
            if !seen.insert(id).inserted { duplicates.insert(id) }
        }
        for space in snapshot.spaces {
            for id in space.order { check(id, in: &positions) }
            for list in [space.tabs, space.fixed, space.skipped] {
                for tab in list { check(tab.id, in: &records) }
            }
            for group in space.groups {
                check(group.id, in: &records)
                for id in group.members { check(id, in: &positions) }
                for tab in group.tabs { check(tab.id, in: &records) }
            }
        }
        return duplicates
    }

    private static let locale = Locale(identifier: "en_US_POSIX")

    private static func fold(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 128 }) { return text.lowercased() }
        // Folding alone can leave canonically equal Hangul and Arabic text
        // with different UTF-8 bytes. Both sides of the literal search need NFC.
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
            .precomposedStringWithCanonicalMapping
    }

    public func results(_ query: String = "", in scope: Scope = .window) -> [Match] {
        var seen = Set<String>()
        let parts = Self.fold(query).split(whereSeparator: \.isWhitespace)
        let words = parts.compactMap { part in
            let word = String(part)
            return seen.insert(word).inserted ? word : nil
        }
        if words.isEmpty { return items.compactMap { $0.match.belongs(to: scope) ? $0.match : nil } }
        let phrase = parts.count > 1 ? parts.joined(separator: " ") : nil
        var ranked = [(score: Int, index: Int)]()
        outer: for index in items.indices where items[index].match.belongs(to: scope) {
            var score = 0
            for word in words {
                guard let rank = items[index].score(word) else { continue outer }
                score += rank
            }
            // The whole phrase ranks ahead of the same words scattered
            // through a title or across the title, group and site.
            if let phrase { score = items[index].score(phrase) ?? (score + 9) }
            ranked.append((score, index))
        }
        // Swift's stable sort keeps equally good results in window and sidebar order.
        ranked.sort { $0.score < $1.score }
        return ranked.map { items[$0.index].match }
    }

    /// Call on a newly built index just before focusing. A rename or regroup
    /// is fine, but a different page at the same host is a different target.
    public func revalidate(_ selected: Match) -> Match? {
        guard let live = items.first(where: { $0.match.id == selected.id })?.match,
              live.originKey == selected.originKey, live.spaceKey == selected.spaceKey,
              live.tab.identity == selected.tab.identity, live.tab.site == selected.tab.site else { return nil }
        return live
    }
}
