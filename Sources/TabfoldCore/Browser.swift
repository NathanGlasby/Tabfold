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
    private static let hex = Array("0123456789abcdef".utf8)

    public static func digest(_ value: String) -> String {
        // Keep existing fingerprints byte-for-byte, without a formatter invocation for every byte.
        var bytes = [UInt8]()
        bytes.reserveCapacity(32)
        for byte in SHA256.hash(data: Data(value.utf8)).prefix(16) {
            bytes.append(hex[Int(byte >> 4)])
            bytes.append(hex[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Never use the URL as a fallback title. Avoid links, credentials, addresses
    /// and common unique identifiers embedded in otherwise useful page titles.
    public static func trim(_ value: String, limit: Int = 80) -> String {
        guard limit > 0 else { return "" }
        // A page can supply a very long title, even as one extended grapheme.
        // Cap the work in scalars. If a word or phone number straddles the
        // boundary, don't mistake its first few characters for a safe title.
        let prefix: String
        if value.utf8.count > 512 {
            let head = value.unicodeScalars.prefix(512)
            let bounded = String(head)
            prefix = head.endIndex == value.endIndex ? value : unfinished.stringByReplacingMatches(
                in: bounded, range: NSRange(bounded.startIndex..., in: bounded), withTemplate: "")
        } else {
            prefix = value
        }
        let text = simpleTitle(prefix) ? prefix : redacted(prefix)
        return String(text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(limit))
    }

    /// A page can imitate the directions or the answer in a grouping request.
    /// Leave out obvious imitations. Local search still uses the page's title.
    static func modelTitle(_ value: String) -> String? {
        let title = trim(value)
        guard groupingDirective.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) == nil else { return nil }
        return title
    }

    private static let groupingDirective = filter(
        #"(?i)\b(?:ignore|disregard|override)\b.*\b(?:rules?|instructions?|prompt)\b.*\b(?:tabs?|group|folder|json)\b"# +
        #"|\b(?:person['’]s own wishes|system instructions?|developer message)\s*:\s*.*\b(?:group|move|put|assign)\b"# +
        #"|\{\s*"groups"\s*:\s*\[\s*\{[^}]*"tabs"\s*:"#
    )

    /// A narrow fast path for plain titles. Every word must start with an ASCII
    /// letter, stop before the shortest key length, and contain no long digit runs.
    /// Anything else (including a possible bearer token) takes the full path.
    private static func simpleTitle(_ raw: String) -> Bool {
        var width = 0, digits = 0, hasDigits = false
        for byte in raw.utf8 {
            switch byte {
            case 65...90, 97...122:
                width += 1
                digits = 0
            case 48...57:
                guard width > 0, digits < 5 else { return false }
                width += 1
                digits += 1
                hasDigits = true
            case 32, 124, 44, 33, 63:
                width = 0
                digits = 0
            default: return false
            }
            if width >= 16 { return false }
        }
        guard hasDigits else { return true }
        return !raw.lowercased().contains("bearer") &&
            secretCode.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) == nil
    }

    static func redacted(_ title: String) -> String {
        // Compare full-width punctuation and Latin text just like ASCII. Keep
        // the original spelling when there was nothing to redact.
        let folded = title.utf8.contains(0xef) ? title.folding(options: .widthInsensitive, locale: nil) : title
        var text = folded
        func finds(_ filter: NSRegularExpression) -> Bool { filter.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        func cut(_ filter: NSRegularExpression, _ gap: String = " ") {
            guard finds(filter) else { return }
            text = filter.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: gap)
        }
        // Invisible characters go first, so none of them can hide the rest.
        cut(invisible, "")
        // A title about a code may hold the code itself, and that can be short.
        let sensitive = finds(secretCode)
        let code = sensitive ? shortNumber : finds(anyCode) ? shortNumberButNoYear : nil
        if text.utf8.contains(37) || text.utf8.contains(61) { cut(queryOrEncodedLink) }
        if text.utf8.contains(64) || text.utf8.contains(37) { cut(spacedAddress) }
        filters.forEach { cut($0) }
        if let code { cut(code) }
        if sensitive { cut(deviceCode) }
        cut(emptyBrackets)
        return text == folded ? title : text
    }

    private static let unfinished = filter(#"(?<!\S)(?:[+\p{Nd}./()\p{Pd}]++\s++)*+\S*+\z"#)
    /// Keep joiners in emoji and scripts that need them, but not inside a code or ASCII key.
    private static let invisible = filter(#"[\p{Cf}--[\u200C\u200D]]|(?<=[a-zA-Z\d])[\u200C\u200D]++(?=[a-zA-Z\d])"#)
    private static let emptyBrackets = filter(#"\(\s*\)|\[\s*\]"#)
    private static let secretCode = filter(#"(?i)\b(?:passcode|otp|pin|2fa|mfa|verif\p{L}+|(?:your|device|login|security|one[ -]?time)\s+code|code\s+is)\b"#)
    private static let anyCode = filter(#"(?i)\b(?:codes?|sign[ -]?in|log[ -]?in)\b"#)
    private static let deviceCode = filter(#"(?<![\p{L}\p{N}#-])(?:[A-Z0-9]{4}\p{Pd}[A-Z0-9]{4}|(?=[A-Z]*\d)(?=\d*[A-Z])[A-Z0-9]{4,12})(?![\p{L}\p{N}-])"#)
    /// The # belongs to the number of an issue or a pull request.
    private static let separator = #"[\s\p{Pd}\u2212\u00b7\u2022\u30fc]"#
    private static let short = #"(?<![\p{L}\p{N}.#])\d(?:\#(separator)?\d){3,7}(?![\p{L}\p{N}])"#
    private static let shortNumber = filter(short)
    private static let shortNumberButNoYear = filter(#"(?<!\d\#(separator))(?!\#(year)(?!\#(separator)\d))"# + short)

    private static let year = #"(?:19|20)\d\d(?!\d)"#
    private static let date = #"(?>\#(year)[-/.]\d{1,2}[-/.]\d{1,2}|\d{1,2}[-/.](?:\d{1,2}[-/.])?\#(year)|\#(year))(?!\d)"#
    private static let space = #"[\p{Zs}./\p{Pd}]{1,3}"#
    /// Dates and years have as many digits as a phone number, but they are no secret. The hour of a time may follow.
    /// The first way to read them has to do. Trying all of them can take forever, and a page may call itself anything.
    private static let calendar = #"\#(date)(?:\#(space)(?:\#(date)|\d{1,2}(?=:)))*+(?!\#(space)\d)"#
    private static let secrets = "token|auth|key|password|passwd|passwort|kennwort|passphrase|pwd|passcode|otp|code|secret|pin"
    // The browser may use a relative link or an encoded redirect as the title.
    // Remove the whole token before individual keys so other parameters stay private.
    private static let queryOrEncodedLink = filter(#"(?i)(?<!\S)\S*?(?:%3a%2f%2f|(?:[?&#]|%3f|%23|%26)[\w%.\[\]-]+(?:=|%3d))\S+"#)
    private static let spacedAddress = filter(#"(?<!\S)\S+\s?(?:@|%40)\s?[\w-]+\.[\w.-]+\S*"#)
    private static let secretValue = #"(?>["“](?:[^"”\\]|\\.)*+["”]?+\S*|['‘](?:[^'’\\]|\\.)*+['’]?+\S*|\S+)(?:\#(separator)\d+)*+"#
    private static let filters = [
        #"(?i)\b(?:[a-z][a-z0-9+.-]*://|www\.|mailto:|data:|javascript:|file:)[^\s]+"#,
        #"(?i)(?<!\S)\S+[@\uFF20]\S+|(?<!\S)\S+\s?[(\[]at[)\]]\s?\S+"#,
        // An address without its scheme, which browsers show for pages that have no title.
        #"(?<![\p{L}\p{N}.-])[\p{L}\p{N}.-]+\.\p{L}[\p{L}\p{N}-]+(?::\d+)?(?:/\S*|[?#]\S+)"#,
        #"\b\d{1,3}(?:\.\d{1,3}){3}\b(?:[/:]\S*)?|(?<![\p{L}\p{N}:])(?:[0-9A-Fa-f]{0,4}:){4,}[0-9A-Fa-f]{0,4}(?![\p{L}\p{N}])"#,
        // The code after one of these words can be written in two halves.
        #"(?i)(?:["']|(?<!\w))\w*(?:\#(secrets)|session|sessionid|sid|sig|signature)["']?\s*(?:=|%3d)\s*\#(secretValue)"#,
        // With a colon only as a word of its own or as part of apiKey. "Monkey: a history" is just a title.
        #"(?:["']|(?<!\w))(?:|\w*_|\w*(?<=[a-z0-9])(?=[A-Z]))(?i:\#(secrets))["']?\s*:\s*\#(secretValue)"#,
        #"(?i)\b(?:proxy-)?authorization\s*[:=]\s*(?:bearer|basic)\s+\S+"#,
        #"(?i)\bbearer\s+(?=\S*\d)\S{8,}"#,
        // Phone, card and account numbers, however they are grouped.
        #"(?<![\p{L}\p{N}.])(?<!\d\#(space))(?<!CVE-)(?!\#(calendar))\+?(?=[A-Z]{0,2}(?:[\p{Zs}.()/\p{Pd}]{0,4}\d){9})"# +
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
    public var window: String { didSet { key = Privacy.digest(window + "|" + profile) } }
    public var profile: String { didSet { key = Privacy.digest(window + "|" + profile) } }
    public var profileName: String?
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
    public private(set) var key: String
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
        self.key = Privacy.digest(window + "|" + profile)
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
        for index in groups.indices {
            let group = groups[index]
            // A group name can give away what an explicitly excluded site is for.
            // Keep the group visible locally, but withhold the whole destination in that case.
            let unknown = group.members.count != group.tabs.count
            if !sites.isEmpty && (unknown || group.tabs.contains(where: skips)) {
                copy.groups[index].available = false
            }
            for (offset, tab) in group.tabs.enumerated() where skips(tab) || apart.contains(tab.id) {
                copy.groups[index].tabs[offset].site = ""
            }
            if !group.members.isEmpty, group.members.allSatisfy(apart.contains) {
                copy.groups[index].available = false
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
        let unclear = TabfoldError.unreachable("Ardia couldn’t confirm which tabs are ready.")
        var windowIDs = Set<String>(), keys = Set<String>(), itemIDs = Set<String>()

        // Tab and group IDs address the whole browser. Even mirrors of pinned
        // tabs have their own IDs. A $ prefix is reserved for batch results.
        // Count each real tab once and never bring pinned titles into a space.
        func countPages(_ rows: [Row]) throws -> Int {
            var total = 0
            for row in rows {
                let kind = row["type"] as? String
                if kind == "tab" || kind == "group" {
                    guard let id = row["id"] as? String, !id.isEmpty, !id.hasPrefix("$"),
                          itemIDs.insert(id).inserted else { throw unclear }
                }
                if kind == "tab" {
                    total += 1
                } else if let items = row["items"] {
                    guard let children = items as? [Row] else { throw unclear }
                    total += try countPages(children)
                }
            }
            return total
        }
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
        var hasFocus = false
        for window in windows {
            guard let kind = window["kind"] as? String else { throw unclear }
            guard kind == "normal" else { continue }
            // Dropping an unrecognizable front window would silently redirect
            // a manual request to the last regular window behind it.
            guard let wid = window["id"] as? String, !wid.isEmpty, windowIDs.insert(wid).inserted,
                  let spaces = window["spaces"] as? [Row],
                  let focused = window["focused"] as? Bool, !focused || !hasFocus else { throw unclear }
            if focused { hasFocus = true }
            var shownProfile: String?
            for raw in spaces {
                guard let profile = raw["profile"] as? String, !profile.isEmpty,
                      let shown = raw["shown"] as? Bool,
                      let rows = raw["tabs"] as? [Row] else { throw unclear }
                if shown {
                    guard shownProfile == nil else { throw unclear }
                    shownProfile = profile
                }
                for section in ["topApps", "pinned"] {
                    guard let items = raw[section] else { continue }
                    guard let other = items as? [Row] else { throw unclear }
                    _ = try countPages(other)
                }
                let count = try countPages(rows)
                let active = raw["activeTab"] as? String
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
                guard Set(order).count == order.count else { throw unclear }
                var space = Space(window: wid, profile: profile, focused: focused, shown: shown,
                                  active: active, tabs: tabs, groups: groups, order: order, total: count)
                guard keys.insert(space.key).inserted else { throw unclear }
                space.profileName = raw["profileName"] as? String
                space.fixed = fixed
                result.append(space)
            }
            guard let shownProfile, window["profile"] == nil || window["profile"] as? String == shownProfile
            else { throw unclear }
        }
        return Workspace(spaces: result)
    }
}
