import Foundation
import CryptoKit

public enum TabfoldError: LocalizedError, Sendable {
    case problem(String)
    public var errorDescription: String? {
        switch self { case .problem(let message): return message }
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
        for pattern in [
            #"(?i)\b(?:[a-z][a-z0-9+.-]*://|www\.|mailto:|data:|javascript:|file:)[^\s]+"#,
            #"(?i)\S+@\S+|\b[\p{L}0-9.-]+\.[a-z]{2,}/\S*"#,
            #"(?i)\b(?:token|auth|key|password|passcode|otp|code)\s*[=:]\s*\S+"#,
            #"\b[a-zA-Z0-9_-]{26,}\b|\b\d{6,}\b"#,
            #"[\p{Cc}\p{Cf}]"#
        ] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return String(text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(limit))
    }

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

public struct Tab: Equatable, Sendable {
    public var id: String
    public var site: String
    public var title: String
    public var active: Bool
    public var identity: String

    public init(id: String, site: String, title: String = "", active: Bool = false, identity: String? = nil) {
        self.id = id
        self.site = site
        self.title = title
        self.active = active
        self.identity = identity ?? Privacy.digest(site)
    }
}

public struct TabGroup: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var members: [String]
    public var available: Bool
    public var collapsed: Bool
    public var icon: SidebarIcon
    public init(id: String, name: String, members: [String], available: Bool = true,
                collapsed: Bool = false, icon: SidebarIcon = .standard) {
        self.id = id
        self.name = name
        self.members = members
        self.available = available
        self.collapsed = collapsed
        self.icon = icon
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
    public var key: String { Privacy.digest(window + "|" + profile) }
    public var memberIDs: Set<String> { Set(groups.flatMap(\.members)) }
    public var destinations: [TabGroup] {
        let names = Dictionary(grouping: groups, by: { $0.name.lowercased() })
        return groups.filter { $0.available && !$0.name.isEmpty && names[$0.name.lowercased()]?.count == 1 }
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

    public func excluding(_ sites: [String]) -> Space {
        var copy = self
        copy.tabs.removeAll { tab in sites.contains { tab.site == $0 || tab.site.hasSuffix("." + $0) } }
        return copy
    }
}

/// Only these fields are read. Unexpected sidebar items stay outside the
/// candidate list, including Top Apps, folders, pinned tabs and split panes.
public struct Workspace: Sendable {
    public let spaces: [Space]
    public init(spaces: [Space]) { self.spaces = spaces }
    public var foreground: Space? { spaces.first(where: { $0.focused && $0.shown }) }
    public var visible: Space? { foreground ?? spaces.first(where: \.shown) }

    public static func decode(_ data: Data) throws -> Workspace {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let windows = root["windows"] as? [[String: Any]] else {
            throw TabfoldError.problem("Ardia returned an unfamiliar tab list.")
        }
        typealias Row = [String: Any]
        func absent(_ item: Any?) -> Bool { item == nil || item is NSNull }
        func leafIDs(_ rows: [Row]) -> [String] {
            rows.flatMap { row -> [String] in
                if row["type"] as? String == "tab", let id = row["id"] as? String { return [id] }
                return leafIDs(row["items"] as? [Row] ?? [])
            }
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
                let order = rows.compactMap { $0["id"] as? String }
                for row in rows {
                    guard let id = row["id"] as? String, !id.isEmpty else { continue }
                    switch row["type"] as? String {
                    case "group":
                        let members = row["items"] as? [Row] ?? []
                        let name = row["name"] as? String ?? ""
                        let safe = row["pinned"] as? Bool == false && absent(row["parent"]) &&
                            absent(row["folder"]) && absent(row["sharedFolder"]) &&
                            !members.isEmpty && members.allSatisfy { $0["type"] as? String == "tab" && absent($0["split"]) } &&
                            Privacy.trim(name, limit: 36) == name && !name.isEmpty
                        groups.append(TabGroup(id: id, name: name, members: leafIDs(members), available: safe,
                                               collapsed: row["collapsed"] as? Bool == true, icon: SidebarIcon(row["icon"])))
                    case "tab":
                        guard row["pinned"] as? Bool == false, absent(row["pin"]), absent(row["split"]),
                              absent(row["group"]), absent(row["folder"]), row["asleep"] as? Bool == false,
                              let url = row["url"] as? String, let host = Privacy.site(url) else { continue }
                        let title = Privacy.trim(row["title"] as? String ?? "")
                        tabs.append(Tab(id: id, site: host, title: title, active: active == id,
                                        identity: Privacy.digest(url)))
                    default: continue
                    }
                }
                guard Set(order).count == order.count, Set(tabs.map(\.id)).count == tabs.count else { continue }
                result.append(Space(window: wid, profile: profile, focused: focused, shown: shown,
                                    active: active, tabs: tabs, groups: groups, order: order, total: leafIDs(rows).count))
            }
        }
        return Workspace(spaces: result)
    }
}
