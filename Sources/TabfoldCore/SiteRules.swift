import Foundation

private let nameCharacters = CharacterSet.alphanumerics.union(.init(charactersIn: "+#&"))

/// A loose spelling can veto a move, but it can never authorize one. Keep C, C++ and C# distinct.
private func ruleName(_ name: String) -> String {
    let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    return String(String.UnicodeScalarView(folded.unicodeScalars.filter {
        !$0.properties.isVariationSelector && $0.properties.generalCategory != .enclosingMark && nameCharacters.contains($0)
    }))
}

/// A person picks the hosts that belong together. Subdomains need their own entries.
public struct SiteRule: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let icon: GroupIcon
    public let sites: [String]
    public var enabled: Bool

    public init(id: UUID = UUID(), name: String, icon: GroupIcon = .collection,
                sites: [String], enabled: Bool = true) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Review.tidyName(title) == title, !title.contains("//") else {
            throw TabfoldError.problem("Choose a specific group name of up to 36 characters.")
        }
        guard !sites.isEmpty else { throw TabfoldError.problem("Add at least one site.") }
        let hosts = try sites.map { raw in
            guard let host = Self.domain(raw) else {
                throw TabfoldError.problem("Enter a site such as example.com or paste a web address.")
            }
            return host
        }
        self.id = id
        self.name = title
        self.icon = icon
        self.sites = Set(hosts).sorted()
        self.enabled = enabled
    }

    /// Apply the same privacy checks to saved rules as to a newly pasted address.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: fields.decode(UUID.self, forKey: .id),
                      name: fields.decode(String.self, forKey: .name),
                      icon: fields.decode(GroupIcon.self, forKey: .icon),
                      sites: fields.decode([String].self, forKey: .sites),
                      enabled: fields.decode(Bool.self, forKey: .enabled))
    }

    public static func domain(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A second URL can appear in a query. Only the first authority can supply the site.
        let start = text.prefix(8).lowercased()
        let prefix = start.hasPrefix("https://") ? 8 : start.hasPrefix("http://") ? 7 : 0
        let authority = text.dropFirst(prefix).prefix { !"/?#".contains($0) }
        guard !authority.isEmpty, !authority.contains(where: { $0.isWhitespace || "\\%@".contains($0) }) else { return nil }
        if let colon = authority.firstIndex(of: ":") {
            guard UInt16(authority[authority.index(after: colon)...]) != nil else { return nil }
        }
        guard let host = Privacy.site("https://" + authority),
              !host.hasPrefix("www."), // A second prefix would change the host on the next decode.
              !host.split(separator: ".").contains(where: { $0.hasPrefix("-") || $0.hasSuffix("-") })
        else { return nil }
        return host
    }

    /// An edit keeps its ID. Reserve names and sites even while a rule is switched off.
    public func validate(against rules: [SiteRule], excluding excluded: [String] = []) throws {
        let key = ruleName(name)
        for other in rules where other.id != id {
            if ruleName(other.name) == key {
                throw TabfoldError.problem("There’s already a rule for “\(other.name)”. Edit it to add sites.")
            }
            if let site = sites.first(where: other.sites.contains) {
                throw TabfoldError.problem("\(site) already belongs to “\(other.name)”.")
            }
        }
        if let site = sites.first(where: Self.skips(excluded)) {
            throw TabfoldError.problem("You’ve asked Tabfold to skip \(site) in Privacy.")
        }
    }

    /// A privacy exclusion covers subdomains too, just as it does in Space.excluding.
    fileprivate static func skips(_ sites: [String]) -> (String) -> Bool {
        let excluded = sites.map { domain($0) ?? $0.lowercased() }
        return { host in excluded.contains { host == $0 || host.hasSuffix("." + $0) } }
    }
}

/// Rebuild from the current settings before applying a plan. An empty list never groups anything.
public struct SiteRules: Sendable {
    private var bySite: [String: SiteRule] = [:]

    public init(_ rules: [SiteRule], excluding excluded: [String] = []) {
        // A saved conflict must never depend on the order of the rules.
        let active = rules.filter(\.enabled)
        guard !active.isEmpty else { return }
        let skips = SiteRule.skips(excluded)
        let ids = Dictionary(grouping: active, by: \.id)
        let names = Dictionary(grouping: active, by: { ruleName($0.name) })
        let sites = Dictionary(grouping: active.flatMap(\.sites), by: { $0 })
        for rule in active {
            guard ids[rule.id]?.count == 1, names[ruleName(rule.name)]?.count == 1,
                  rule.sites.allSatisfy({ sites[$0]?.count == 1 }) else { continue }
            for site in rule.sites where !skips(site) { bySite[site] = rule }
        }
    }

    /// Takes the normalized site from a Tab. Titles never participate in matching.
    public func rule(for site: String) -> SiteRule? { bySite[site] }

    /// Choose a batch and validate the eventual moves against the same rules.
    /// An unsafe group still reserves its name, but can't take any tabs.
    private struct Sidebar {
        let loose: [String: Tab]
        var target: [UUID: String] = [:]
        private let reserved: Set<String>

        init(_ space: Space, bySite: [String: SiteRule], excluding excluded: Set<String> = []) {
            var blocked = excluded.union(space.fixed.map(\.id)).union(space.skipped.map(\.id))
            var seen = Set<String>()
            func record(_ id: String) {
                if id.isEmpty || !seen.insert(id).inserted { blocked.insert(id) }
            }
            for tab in space.tabs { record(tab.id) }
            var names: [String: Int] = [:]
            for group in space.groups {
                record(group.id)
                for id in group.members { record(id) }
                let name = ruleName(group.name)
                names[name, default: 0] += 1
                if group.offered != group.name {
                    let offered = ruleName(group.offered)
                    if offered != name { names[offered, default: 0] += 1 }
                }
            }
            reserved = Set(names.keys)
            loose = Dictionary(uniqueKeysWithValues: space.tabs.compactMap { tab in
                blocked.contains(tab.id) || tab.split ? nil : (tab.id, tab)
            })
            for group in space.destinations {
                guard group.ordinary, !blocked.contains(group.id),
                      let first = group.tabs.first, let rule = bySite[first.site],
                      group.name.lowercased() == rule.name.lowercased(), names[ruleName(rule.name)] == 1,
                      group.members == group.tabs.map(\.id),
                      group.tabs.allSatisfy({ !$0.split && !blocked.contains($0.id) && bySite[$0.site]?.id == rule.id })
                else { continue }
                target[rule.id] = group.id
            }
        }

        func canCreate(_ rule: SiteRule) -> Bool { !reserved.contains(ruleName(rule.name)) }
    }

    /// All loose pages a rule can place, before the per-batch limit. A single
    /// page with no group can wait for a companion, but isn't an overflow tab.
    func eligibleTabs(in space: Space, includingSingletons: Bool = false) -> [Tab] {
        guard !bySite.isEmpty, !space.tabs.isEmpty else { return [] }
        return matches(space.tabs, in: Sidebar(space, bySite: bySite), includingSingletons: includingSingletons)
    }

    private func matches(_ pages: [Tab], in sidebar: Sidebar, includingSingletons: Bool) -> [Tab] {
        var allowed: [UUID: Bool] = [:]
        var counts: [UUID: Int] = [:]
        var result = [Tab]()
        for tab in pages {
            guard let rule = bySite[tab.site], let live = sidebar.loose[tab.id],
                  live.site == tab.site, live.identity == tab.identity else { continue }
            if allowed[rule.id] == nil {
                allowed[rule.id] = sidebar.target[rule.id] != nil || sidebar.canCreate(rule)
            }
            guard allowed[rule.id] == true else { continue }
            counts[rule.id, default: 0] += 1
            result.append(tab)
        }
        if !includingSingletons {
            result.removeAll { tab in
                guard let id = bySite[tab.site]?.id else { return true }
                return counts[id] == 1 && sidebar.target[id] == nil
            }
        }
        return result
    }

    /// A local rule gives stronger evidence than title similarity. For large
    /// windows, take the companions of a waiting tab with it in the same batch.
    func batch(_ eligible: [Tab], in space: Space, fresh: Set<String>, looked: [String: Date], manual: Bool) -> [Tab] {
        guard !bySite.isEmpty, !eligible.isEmpty else { return [] }
        let sidebar = Sidebar(space, bySite: bySite)
        let tabs = matches(eligible, in: sidebar, includingSingletons: false)
        guard tabs.count > Watch.limit else { return tabs }
        let priority = Watch.priority(tabs, fresh: fresh, looked: looked)
        let related = Dictionary(grouping: priority, by: { bySite[tabs[$0].site]?.id })
        var selected = [Int]()
        for index in priority {
            guard let rule = bySite[tabs[index].site], let members = related[rule.id],
                  members.first == index, manual || fresh.contains(tabs[index].id) else { continue }
            let count = min(members.count, Watch.limit - selected.count)
            guard count >= 2 || sidebar.target[rule.id] != nil else { continue }
            selected += members.prefix(count)
            if selected.count == Watch.limit { break }
        }
        return selected.sorted().map { tabs[$0] }
    }

    func hasMatch(for fresh: Set<String>, among tabs: [Tab], in space: Space) -> Bool {
        let rules = Set(tabs.compactMap { fresh.contains($0.id) ? bySite[$0.site]?.id : nil })
        guard !rules.isEmpty else { return false }
        let targets = Set(space.destinations.map { $0.name.lowercased() })
        var seen = Set<UUID>()
        for tab in tabs {
            guard let rule = bySite[tab.site], rules.contains(rule.id) else { continue }
            if targets.contains(rule.name.lowercased()) || !seen.insert(rule.id).inserted { return true }
        }
        return false
    }

    /// Only the review's candidates may move. Pass the latest Readiness.separate, including grouped tabs.
    public func plan(for review: Review, apart: Set<String>, protected: Set<String> = []) -> Plan {
        guard !bySite.isEmpty else { return review.plan(Answer(groups: [])) }
        let loose = Dictionary(review.space.tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var order: [SiteRule] = []
        var numbers: [UUID: [Int]] = [:]
        var seen = Set<String>()
        for (offset, tab) in review.tabs.enumerated() {
            guard let rule = bySite[tab.site], !tab.split, !apart.contains(tab.id),
                  !protected.contains(tab.id), let page = loose[tab.id], page.site == tab.site,
                  page.identity == tab.identity, seen.insert(tab.id).inserted else { continue }
            if numbers[rule.id] == nil { order.append(rule) }
            numbers[rule.id, default: []].append(offset + 1)
        }
        let destinations = review.space.destinations
        let existing = Set(destinations.map { $0.name.lowercased() })
        let groups = order.compactMap { rule -> Suggestion? in
            guard let tabs = numbers[rule.id],
                  tabs.count >= 2 || existing.contains(rule.name.lowercased()),
                  review.trigger == .manual || tabs.contains(where: { review.fresh.contains(review.tabs[$0 - 1].id) })
            else { return nil }
            return Suggestion(name: rule.name, tabs: tabs, icon: rule.icon)
        }
        let plan = review.plan(for: groups[...], destinations: destinations)
        return checked(plan, apart: apart, protected: protected)
    }

    /// Like Plan.fitted, with an extra check on every destination, even a group that appeared since planning.
    public func fitted(_ plan: Plan, to live: Space, apart: Set<String>, protected: Set<String> = []) -> Plan? {
        guard !bySite.isEmpty, !plan.moves.isEmpty else { return nil }
        let planned = plan.ids
        var blocked = apart.union(protected)
        for tab in live.tabs where planned.contains(tab.id) && (tab.split || bySite[tab.site] == nil) { blocked.insert(tab.id) }
        guard let fitted = plan.without(blocked)?.fitted(to: live) else { return nil }
        let result = checked(fitted, apart: apart, protected: protected)
        return result.moves.isEmpty ? nil : result
    }

    private func checked(_ plan: Plan, apart: Set<String>, protected: Set<String>) -> Plan {
        guard !plan.moves.isEmpty else { return plan }
        let sidebar = Sidebar(plan.before, bySite: bySite, excluding: apart.union(protected))
        let moves = plan.moves.filter { move in
            guard let first = move.ids.first, let site = sidebar.loose[first]?.site, let rule = bySite[site],
                  rule.name.lowercased() == move.name.lowercased(), rule.icon == move.icon, Set(move.ids).count == move.ids.count,
                  move.ids.allSatisfy({ id in
                      guard let tab = sidebar.loose[id] else { return false }
                      return bySite[tab.site]?.id == rule.id
                  }) else { return false }
            guard let target = move.target else { return sidebar.canCreate(rule) }
            return sidebar.target[rule.id] == target
        }
        return Plan(before: plan.before, moves: moves, fresh: plan.fresh)
    }
}
