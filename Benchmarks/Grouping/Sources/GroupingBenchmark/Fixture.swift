import Foundation
import TabfoldCore

struct BenchmarkError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Dataset: String, CaseIterable, Codable {
    case legacy, development, holdout, challenge, validation, probes, wide, busy, arrivals

    static let standard: [Self] = [.legacy, .development, .holdout, .challenge, .validation, .probes]
    static let large: [Self] = [.wide, .busy, .arrivals]

    func read() throws -> [Fixture] {
        guard let url = Bundle.module.url(forResource: rawValue, withExtension: "json") else {
            throw BenchmarkError("Missing \(rawValue).json")
        }
        let cases = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url))
        guard !cases.isEmpty, Set(cases.map(\.id)).count == cases.count else {
            throw BenchmarkError("Empty dataset or repeated case ID in \(rawValue).json")
        }
        for fixture in cases { try fixture.validate(allowPublicDomains: self == .legacy) }
        return cases
    }
}

struct Fixture: Codable {
    struct Destination: Codable {
        let name: String
        let sites: [String]
        let join: [Int]
    }

    let id: String
    let tabs: [String]
    let groups: [[Int]]
    let existing: [Destination]?
    let fresh: [Int]?
    let titles: Bool?
    let preferences: String?
    let free: [Int]?

    /// Test how sensitive the model is to the order tabs were opened in.
    /// The loose tabs are numbered from one. Existing destinations stay put.
    func reversedTabs() -> Fixture {
        func mirror(_ positions: [Int]) -> [Int] {
            positions.map { tabs.count + 1 - $0 }
        }
        return Fixture(id: id, tabs: tabs.reversed(), groups: groups.map(mirror), existing: existing?.map {
            Destination(name: $0.name, sites: $0.sites, join: mirror($0.join))
        }, fresh: fresh.map(mirror), titles: titles, preferences: preferences, free: free.map(mirror))
    }

    // Positive numbers identify loose tabs. Negative numbers anchor existing groups so even one
    // tab joining an existing group contributes a pair and choosing the wrong destination matters.
    var expected: [[Int]] {
        groups + (existing ?? []).enumerated().compactMap { index, group in
            group.join.isEmpty ? nil : [-(index + 1)] + group.join
        }
    }

    func validate(allowPublicDomains: Bool = false) throws {
        func check(_ condition: Bool, _ reason: String) throws {
            guard condition else { throw BenchmarkError("\(id) has \(reason)") }
        }
        try check(!id.isEmpty && (1...Watch.limit).contains(tabs.count), "a missing ID or invalid tab count")
        try check(tabs.count >= 2 || !(existing ?? []).isEmpty, "one tab and no possible destination")
        let destinations = existing ?? []
        try check(destinations.count <= 40, "too many existing groups")
        try check(Set(destinations.map(\.name)).count == destinations.count, "duplicate existing group names")
        for group in destinations {
            try check(!Privacy.trim(group.name).isEmpty && !group.sites.isEmpty, "an invalid destination")
        }
        for site in tabs.map({ String($0.prefix { $0 != " " }) }) + destinations.flatMap(\.sites) {
            try check((allowPublicDomains || site.hasSuffix(".example")) && Privacy.site("https://" + site) == site,
                      "an invalid site")
        }
        try check((preferences ?? "").count <= Settings.preferenceLimit, "a wish that exceeds the app's limit")
        try check(groups.allSatisfy { $0.count >= 2 }, "a new group with fewer than two tabs")
        let labels = groups.flatMap { $0 } + destinations.flatMap(\.join)
        try check(Set(labels).count == labels.count, "a tab in two groups")
        try check(Set(labels).isDisjoint(with: free ?? []), "an ignored tab with a label")
        let numbers = labels + (fresh ?? []) + (free ?? [])
        try check(numbers.allSatisfy { (1...tabs.count).contains($0) }, "an invalid tab number")
        if let fresh {
            try check(!fresh.isEmpty && Set(fresh).count == fresh.count, "an empty or repeated fresh list")
            try check(expected.allSatisfy { !Set(fresh).isDisjoint(with: $0) }, "a group with no fresh tab")
        }
    }

    var review: Review {
        let loose = tabs.enumerated().map { index, line in
            let fields = line.split(separator: " ", maxSplits: 1)
            return Tab(id: String(index + 1), site: String(fields[0]), title: fields.count == 2 ? String(fields[1]) : "")
        }
        let folders = (existing ?? []).enumerated().map { index, group in
            let members = group.sites.enumerated().map { Tab(id: "member-\(index)-\($0.offset)", site: $0.element) }
            return TabGroup(id: String(-(index + 1)), name: group.name, members: members.map(\.id), tabs: members)
        }
        let space = Space(window: "sample", profile: "sample", tabs: loose, groups: folders)
        return Review(space: space, tabs: loose, fresh: Set((fresh ?? []).map(String.init)),
                      trigger: fresh == nil ? .manual : .related, shareTitles: titles ?? true, preferences: preferences ?? "")
    }

    func placements(for answer: Answer) -> [[Int]] {
        review.plan(answer).moves.map { move in
            ([move.target].compactMap { $0 } + move.ids).map { Int($0)! }
        }
    }
}
