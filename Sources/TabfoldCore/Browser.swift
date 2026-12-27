import Foundation
import CryptoKit

public enum TabfoldError: LocalizedError, Sendable, Equatable {
    case problem(String)
    /// Ardia didn't answer, or not in a way Tabfold understands. Often it's only starting or
    /// updating, so one miss isn't worth a warning.
    case unreachable(String)
    /// This model couldn't help. The delay is how long automatic grouping should leave it alone.
    case model(String, wait: TimeInterval)
    /// Codex itself doesn't work, so there's no point in asking another one of its models.
    case codex(String, wait: TimeInterval)
    public var errorDescription: String? {
        switch self {
        case .problem(let message), .unreachable(let message), .model(let message, _), .codex(let message, _): return message
        }
    }
    var wait: TimeInterval? {
        switch self {
        case .model(_, let wait), .codex(_, let wait): wait
        case .problem, .unreachable: nil
        }
    }
    var isAboutCodex: Bool { if case .codex = self { true } else { false } }

    /// What went wrong with one model after the other, each thing once. The first to be over ends the wait.
    static func together(_ problems: [TabfoldError]) -> TabfoldError {
        guard problems.count > 1, let wait = problems.compactMap(\.wait).min() else {
            return problems.first ?? .problem("Something went wrong. Your tabs are unchanged.")
        }
        let calm = " Your tabs are unchanged."
        var parts: [String] = []
        for message in problems.map({ $0.localizedDescription.replacing(calm, with: "") }) where !parts.contains(message) { parts.append(message) }
        return .model(parts.joined(separator: " ") + calm, wait: wait)
    }
}

public enum Privacy {
    public static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Never use the URL as a fallback title. Avoid links, credentials, addresses
    /// and common unique identifiers embedded in otherwise useful page titles.
    public static func trim(_ value: String, limit: Int = 80) -> String {
        var text = String(value.prefix(512))
        func finds(_ filter: NSRegularExpression) -> Bool { filter.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        func cut(_ filter: NSRegularExpression, _ gap: String = " ") {
            text = filter.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: gap)
        }
        // Invisible characters go first, so none of them can hide the rest.
        cut(invisible, "")
        // A title about a code may hold the code itself, and that can be short.
        let code = finds(secretCode) ? shortNumber : finds(anyCode) ? shortNumberButNoYear : nil
        filters.forEach { cut($0) }
        if let code { cut(code) }
        cut(emptyBrackets)
        return String(text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(limit))
    }

    /// The two joiners stay, because some emoji and scripts need them.
    private static let invisible = filter(#"[\p{Cf}--[\u200C\u200D]]"#)
    private static let emptyBrackets = filter(#"\(\s*\)|\[\s*\]"#)
    private static let secretCode = filter(#"(?i)\b(?:passcode|otp|pin|verif\p{L}+)\b"#)
    private static let anyCode = filter(#"(?i)\b(?:codes?|sign[ -]?in|log[ -]?in)\b"#)
    /// The # belongs to the number of an issue or a pull request.
    private static let short = #"(?<![\p{L}\p{N}.#])\d(?:[ -]?\d){3,7}(?![\p{L}\p{N}])"#
    private static let shortNumber = filter(short)
    private static let shortNumberButNoYear = filter(#"(?<!\d[ -])(?!\#(year)(?![ -]\d))"# + short)

    private static let year = #"(?:19|20)\d\d(?!\d)"#
    private static let date = #"(?>\#(year)[-/.]\d{1,2}[-/.]\d{1,2}|\d{1,2}[-/.](?:\d{1,2}[-/.])?\#(year)|\#(year))(?!\d)"#
    private static let space = #"[ ./\u2013\u00A0\u202F-]{1,3}"#
    /// Dates and years have as many digits as a phone number, but they are no secret. The hour of a time may follow.
    /// The first way to read them has to do. Trying all of them can take forever, and a page may call itself anything.
    private static let calendar = #"\#(date)(?:\#(space)(?:\#(date)|\d{1,2}(?=:)))*+(?!\#(space)\d)"#
    private static let secrets = "token|auth|key|password|passwd|passwort|kennwort|passphrase|pwd|passcode|otp|code|secret|pin"
    private static let filters = [
        #"(?i)\b(?:[a-z][a-z0-9+.-]*://|www\.|mailto:|data:|javascript:|file:)[^\s]+"#,
        #"(?i)(?<!\S)\S+[@\uFF20]\S+|(?<!\S)\S+\s?[(\[]at[)\]]\s?\S+"#,
        // An address without its scheme, which browsers show for pages that have no title.
        #"(?<![\p{L}\p{N}.-])[\p{L}\p{N}.-]+\.\p{L}[\p{L}\p{N}-]+(?::\d+)?(?:/\S*|[?#]\S+)"#,
        #"\b\d{1,3}(?:\.\d{1,3}){3}\b(?:[/:]\S*)?|(?<![\p{L}\p{N}:])(?:[0-9A-Fa-f]{0,4}:){4,}[0-9A-Fa-f]{0,4}(?![\p{L}\p{N}])"#,
        // The code after one of these words can be written in two halves.
        #"(?i)(?:["']|(?<!\w))\w*(?:\#(secrets)|session|sessionid|sid|sig|signature)["']?\s*=\s*\S+(?:[ -]\d+)*"#,
        // With a colon only as a word of its own or as part of apiKey. "Monkey: a history" is just a title.
        #"(?:["']|(?<!\w))(?:|\w*_|\w*(?<=[a-z0-9])(?=[A-Z]))(?i:\#(secrets))["']?\s*:\s*\S+(?:[ -]\d+)*"#,
        #"(?i)\bbearer\s+(?=\S*\d)\S{8,}"#,
        // Phone, card and account numbers, however they are grouped.
        #"(?<![\p{L}\p{N}.])(?<!\d\#(space))(?<!CVE-)(?!\#(calendar))\+?(?=[A-Z]{0,2}(?:[ .()/\u2013\u00A0\u202F-]{0,4}\d){9})"# +
            #"(?:[A-Z]{2}\d{2} ?|(?<=\+)\d{1,3}[ .-]{0,3}(?:\(\d\)|\d(?!\d))[ .-]?)?\(?\d+\)?(?:\#(space)\(?\d{2,}\)?)+(?:[ -]\d)?(?![\p{L}\p{N}])"#,
        // Order and tracking numbers. Everyone knows the number of a security hole.
        #"\+?(?<![A-Za-z0-9_-])(?!CVE-)[A-Za-z0-9_-]*\d{6,}[A-Za-z0-9_-]*"#,
        // Keys mix letters with digits or capitals. A long word, a file name or the name of a function doesn't.
        #"(?<![\p{L}\p{N}_-])(?=[A-Za-z0-9_-]*(?:[A-Za-z]\d+[A-Za-z]|\d[A-Za-z]+\d|[A-Z][a-z][A-Z]))[A-Za-z0-9_-]{26,}(?![\p{L}\p{N}_-])"#,
        #"(?<![\p{L}\p{N}])(?=[A-Za-z]*\d)(?=\d*[A-Za-z])[A-Za-z0-9]{16,}(?![\p{L}\p{N}])|\b(?=[A-Z-]*\d)[A-Z0-9]{4,}(?:-[A-Z0-9]{4,}){3,}\b"#,
        #"\p{Cc}"#
    ].map(filter)
    private static func filter(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    public static func site(_ text: String) -> String? {
        guard let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              parts.user == nil, parts.password == nil,
              var host = parts.host?.lowercased(), host.count <= 253 else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let labels = host.components(separatedBy: ".")
        guard labels.count > 1, let last = labels.last,
              last.rangeOfCharacter(from: .letters) != nil,
              !["localhost","local","internal","lan","home","corp","private","onion","arpa"].contains(last),
              !host.contains(":"), !host.contains("%"),
              labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } })
        else { return nil }
        return host
    }
}

public struct Tab: Equatable, Sendable, Identifiable {
    public var id: String
    /// Empty for a page without a public site name. Those tabs are shown on this Mac and never sent.
    public var site: String
    public var title: String
    public var active: Bool
    public var asleep: Bool
    /// Part of a split view. Moving one half takes the other half along.
    public var split: Bool
    public var identity: String

    public init(id: String, site: String, title: String = "", active: Bool = false, asleep: Bool = false,
                split: Bool = false, identity: String? = nil) {
        self.id = id
        self.site = site
        self.title = title
        self.active = active
        self.asleep = asleep
        self.split = split
        self.identity = identity ?? Privacy.digest(site)
    }

    /// What to call it in the menu.
    public var label: String { !title.isEmpty ? title : !site.isEmpty ? site : "Untitled tab" }
}

public struct TabGroup: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String { didSet { offered = Self.offer(name) } }
    /// The name as a model gets to see it. Anything that looks like an address or a key is left out.
    public private(set) var offered: String
    public var members: [String]
    /// What Ardia calls it in the sidebar, which also covers a group without a name.
    public var label: String
    /// The members in detail, for the menu and for local matching. Titles stay on this Mac.
    public var tabs: [Tab]
    /// A plain group in the tab list: not pinned, nested, shared or live.
    public var ordinary: Bool
    /// An ordinary group with a name that can be shown to a model, so tabs may join it.
    public var available: Bool
    public var collapsed: Bool
    public var icon: SidebarIcon
    public init(id: String, name: String, members: [String], label: String? = nil, tabs: [Tab] = [],
                ordinary: Bool? = nil, available: Bool = true, collapsed: Bool = false, icon: SidebarIcon = .standard) {
        self.id = id
        self.name = name
        self.offered = Self.offer(name)
        self.label = label.flatMap { $0.isEmpty ? nil : $0 } ?? (name.isEmpty ? "Unnamed group" : name)
        self.members = members
        self.tabs = tabs
        self.ordinary = ordinary ?? available
        self.available = available
        self.collapsed = collapsed
        self.icon = icon
    }

    private static func offer(_ name: String) -> String { Privacy.trim(name) }

    /// Up to four site names already in the group, most common first. They explain a name like "Autumn".
    public var sites: [String] {
        var counts: [String: Int] = [:]
        for tab in tabs where !tab.site.isEmpty { counts[tab.site, default: 0] += 1 }
        let ranked = counts.keys.sorted { one, two in
            counts[one] == counts[two] ? one < two : counts[one, default: 0] > counts[two, default: 0]
        }
        return Array(ranked.prefix(4))
    }
}

public struct Space: Equatable, Sendable {
    public var window: String
    public var profile: String
    public var focused: Bool
    public var shown: Bool
    public var active: String?
    public var tabs: [Tab]
    public var groups: [TabGroup]
    public var order: [String]
    public var total: Int
    /// Loose tabs on sites the person asked Tabfold to skip. Remembered, so allowing a site again
    /// doesn't make its old tabs look new.
    public var skipped: [Tab] = []
    /// Loose tabs that always stay put: split views, folders, containers and pages without a public address.
    public var fixed: [Tab] = []
    /// Everything outside a group, in sidebar order. For the menu only.
    public var ungrouped: [Tab] {
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return (tabs + skipped + fixed).enumerated().sorted { one, two in
            let first = place[one.element.id] ?? order.count, second = place[two.element.id] ?? order.count
            return first == second ? one.offset < two.offset : first < second
        }.map(\.element)
    }
    public var key: String { Privacy.digest(window + "|" + profile) }
    /// The person is looking at this tab, or would be if the window were in front.
    func isInUse(_ id: String) -> Bool { id == active || tabs.contains { $0.id == id && $0.active } }
    public var memberIDs: Set<String> { Set(groups.flatMap(\.members)) }
    /// Every tab outside a group, including the ones Tabfold leaves alone.
    public var loose: Int { max(0, total - groups.reduce(0) { $0 + $1.members.count }) }
    public var destinations: [TabGroup] {
        let names = Dictionary(grouping: groups, by: { $0.offered.lowercased() })
        return groups.filter { $0.available && !$0.offered.isEmpty && names[$0.offered.lowercased()]?.count == 1 }
    }
    public init(window: String, profile: String, focused: Bool = true, shown: Bool = true,
                active: String? = nil, tabs: [Tab], groups: [TabGroup] = [], order: [String]? = nil, total: Int? = nil) {
        self.window = window
        self.profile = profile
        self.focused = focused
        self.shown = shown
        self.active = active
        self.tabs = tabs
        self.groups = groups
        self.order = order ?? (tabs.map(\.id) + groups.map(\.id))
        self.total = total ?? (tabs.count + groups.flatMap(\.members).count)
    }

    /// Without the sites the person skips and the tabs that live apart in a container.
    public func excluding(_ sites: [String], apart: Set<String> = []) -> Space {
        guard !sites.isEmpty || !apart.isEmpty else { return self }
        func skips(_ tab: Tab) -> Bool { sites.contains { tab.site == $0 || tab.site.hasSuffix("." + $0) } }
        var copy = self
        copy.skipped += tabs.filter(skips)
        copy.fixed += tabs.filter { !skips($0) && apart.contains($0.id) }
        copy.tabs.removeAll { skips($0) || apart.contains($0.id) }
        // A grouped tab still shows in the menu, but its site can't be matched or sent as a hint.
        for group in copy.groups.indices {
            for tab in copy.groups[group].tabs.indices where skips(copy.groups[group].tabs[tab]) {
                copy.groups[group].tabs[tab].site = ""
            }
        }
        return copy
    }
}

/// Only these fields are read. Unexpected sidebar items stay outside the
/// candidate list, including Top Apps, folders, pinned tabs and split panes.
public struct Workspace: Sendable {
    public let spaces: [Space]
    public init(spaces: [Space]) { self.spaces = spaces }
    public var foreground: Space? { spaces.first(where: { $0.focused && $0.shown }) }

    /// The space to show when nobody asked for a particular one. A private or small window can have
    /// the focus, and then it's the regular window the person used last.
    public func visible(last key: String? = nil) -> Space? {
        foreground ?? spaces.first { $0.shown && $0.key == key } ?? spaces.first(where: \.shown)
    }

    public static func decode(_ data: Data) throws -> Workspace {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let windows = root["windows"] as? [[String: Any]] else {
            throw TabfoldError.unreachable("Ardia sent a tab list Tabfold doesn’t recognize. An update to Tabfold may be needed.")
        }
        typealias Row = [String: Any]
        func absent(_ item: Any?) -> Bool { item == nil || item is NSNull }
        func leafIDs(_ rows: [Row]) -> [String] {
            rows.flatMap { row -> [String] in
                if row["type"] as? String == "tab", let id = row["id"] as? String { return [id] }
                return leafIDs(row["items"] as? [Row] ?? [])
            }
        }
        func pages(_ row: Row, active: String?) -> [Tab] {
            if row["type"] as? String == "tab" { return page(row, active: active).map { [$0] } ?? [] }
            return (row["items"] as? [Row] ?? []).flatMap { pages($0, active: active) }
        }
        func page(_ row: Row, active: String?) -> Tab? {
            guard let id = row["id"] as? String, !id.isEmpty else { return nil }
            let url = row["url"] as? String ?? ""
            return Tab(id: id, site: Privacy.site(url) ?? "", title: Privacy.trim(row["title"] as? String ?? ""),
                       active: active == id, asleep: row["asleep"] as? Bool == true, split: !absent(row["split"]),
                       identity: Privacy.digest(url))
        }
        var result: [Space] = []
        for window in windows {
            guard window["kind"] as? String == "normal", let wid = window["id"] as? String,
                  let spaces = window["spaces"] as? [Row] else { continue }
            for raw in spaces {
                guard let profile = raw["profile"] as? String, let rows = raw["tabs"] as? [Row] else { continue }
                let active = raw["activeTab"] as? String
                let focused = window["focused"] as? Bool == true
                let shown = raw["shown"] as? Bool == true
                var tabs: [Tab] = []
                var groups: [TabGroup] = []
                var fixed: [Tab] = []
                let order = rows.compactMap { $0["id"] as? String }
                for row in rows {
                    guard let id = row["id"] as? String, !id.isEmpty else { continue }
                    switch row["type"] as? String {
                    case "group":
                        let members = row["items"] as? [Row] ?? []
                        let name = row["name"] as? String ?? ""
                        let ordinary = row["pinned"] as? Bool == false && absent(row["parent"]) &&
                            absent(row["folder"]) && absent(row["sharedFolder"]) &&
                            !members.isEmpty && members.allSatisfy { $0["type"] as? String == "tab" }
                        groups.append(TabGroup(id: id, name: name, members: leafIDs(members), label: row["label"] as? String,
                                               tabs: members.filter { $0["type"] as? String == "tab" }.compactMap { page($0, active: active) },
                                               ordinary: ordinary,
                                               available: ordinary && !name.isEmpty,
                                               collapsed: row["collapsed"] as? Bool == true, icon: SidebarIcon(row["icon"])))
                    case "tab":
                        // Ardia keeps a sleeping tab asleep when it joins or leaves a group.
                        guard row["pinned"] as? Bool == false, absent(row["pin"]), absent(row["split"]),
                              absent(row["group"]), absent(row["folder"]),
                              let tab = page(row, active: active), !tab.site.isEmpty else {
                            fixed += pages(row, active: active)
                            continue
                        }
                        tabs.append(tab)
                    default: fixed += pages(row, active: active)
                    }
                }
                guard Set(order).count == order.count, Set(tabs.map(\.id)).count == tabs.count else { continue }
                var space = Space(window: wid, profile: profile, focused: focused, shown: shown,
                                  active: active, tabs: tabs, groups: groups, order: order, total: leafIDs(rows).count)
                space.fixed = fixed
                result.append(space)
            }
        }
        return Workspace(spaces: result)
    }
}
