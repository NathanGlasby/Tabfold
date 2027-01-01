import Foundation

/// Recognize explicit repository labels in page titles. No URL, tab identity
/// or browsing history participates. A bare code-host name is never a project.
private struct Repository: Hashable {
    static let hosts: Set<String> = ["github.com", "gitlab.com", "bitbucket.org"]
    let host: String
    let owner: String
    let name: String

    init?(site: String, title: String?) {
        guard Self.hosts.contains(site), let title, title.contains("/") else { return nil }
        // Only accept a full title segment. A filename or a quoted reference
        // in an issue description isn't enough to identify the repository.
        let parts = title.lowercased().split(separator: "·")
        let matches = parts.compactMap { part -> (String, String)? in
            let label = part.trimmingCharacters(in: .whitespaces)
            guard let match = label.wholeMatch(of: /(?:github - )?([a-z0-9][a-z0-9_-]*) *\/ *([a-z0-9][a-z0-9._-]*)(?:: .*)?/) else { return nil }
            return (String(match.1), String(match.2))
        }
        guard matches.count == 1, let match = matches.first else { return nil }
        host = site
        owner = match.0
        name = match.1
    }

    static func inTab(_ tab: Tab) -> Repository? {
        guard hosts.contains(tab.site), !tab.split else { return nil }
        return Repository(site: tab.site, title: Privacy.modelTitle(tab.title))
    }
}

extension Review.Request {
    /// Only tab numbers from the current question leave the Mac. Link a
    /// repository with documentation and discussion on other sites when the
    /// project name is distinctive and identifies just one repository.
    var projectHint: String? {
        guard tabs.contains(where: { Repository.hosts.contains($0.site) && $0.title != nil }) else { return nil }
        var projects: [Repository: [Int]] = [:]
        for tab in tabs {
            if let repo = Repository(site: tab.site, title: tab.title) {
                projects[repo, default: []].append(tab.number)
            }
        }
        guard !projects.isEmpty else { return nil }
        let byName = Dictionary(grouping: projects.keys, by: \.name)
        let generic: Set<String> = ["frontend", "backend", "client", "server", "website", "mobile", "project", "example", "sample", "library", "public", "template", "starter"]
        for tab in tabs where !Repository.hosts.contains(tab.site) {
            guard let title = tab.title, !title.isEmpty else { continue }
            let words = Set(title.lowercased().split { !$0.isLetter && !$0.isNumber && !"_-.".contains($0) }
                .map { $0.trimmingCharacters(in: .punctuationCharacters) })
            let matches = words.compactMap { word -> Repository? in
                guard word.count >= 5, !generic.contains(word), !Likeness.words(word).isEmpty,
                      let list = byName[word], list.count == 1 else { return nil }
                return list.first
            }
            if matches.count == 1, let project = matches.first { projects[project]?.append(tab.number) }
        }
        let sets = projects.values.filter { $0.count >= 2 }.map { $0.sorted() }.sorted { $0[0] < $1[0] }
        guard !sets.isEmpty else { return nil }
        let numbers = sets.map { $0.map(String.init).joined(separator: ", ") }.joined(separator: " / ")
        return "Possible shared projects by tab number: \(numbers). Check each match and keep different repositories separate unless requested."
    }
}

extension Review {
    /// The classifier can mistake two issues on the same host for one task.
    /// Apply this check only to model proposals with default instructions.
    func checkingProjects(_ plan: Plan, destinations: [TabGroup]) -> Plan {
        guard shareTitles, !plan.moves.isEmpty, !preferences.contains(where: { !$0.isWhitespace }),
              tabs.contains(where: { Repository.hosts.contains($0.site) }) else { return plan }
        var repos: [String: Repository] = [:]
        for tab in tabs { repos[tab.id] = Repository.inTab(tab) }
        guard !repos.isEmpty else { return plan }

        // Reuse a destination only if *every* member is known, all belong to
        // this one repository, and no second group fits. Titles stay local.
        var contents: [String: Set<Repository>] = [:]
        var choices: [Repository: [TabGroup]] = [:]
        var complete: Set<String> = []
        for group in destinations {
            let known = group.tabs.compactMap(Repository.inTab)
            let unique = Set(known)
            contents[group.id] = unique
            for repo in unique { choices[repo, default: []].append(group) }
            if unique.count == 1, known.count == group.tabs.count,
               Set(group.members) == Set(group.tabs.map(\.id)) {
                complete.insert(group.id)
            }
        }

        var moves: [Move] = []
        for var move in plan.moves {
            let pages = move.ids.compactMap { repos[$0] }
            let proposed = Set(pages)
            let existing = move.target.flatMap { contents[$0] } ?? []
            let conflict = proposed.contains { repo in
                let known = existing.filter { $0.host == repo.host }
                if !known.isEmpty { return !known.contains(repo) }
                return proposed.contains { $0.host == repo.host && $0 != repo }
            }
            if conflict { continue }
            if move.target == nil, pages.count == move.ids.count,
               proposed.count == 1, let repo = proposed.first,
               let matches = choices[repo], matches.count == 1, let group = matches.first,
               complete.contains(group.id) {
                move.target = group.id
                move.name = group.name
            }
            if let target = move.target, let index = moves.firstIndex(where: { $0.target == target }) {
                moves[index].ids += move.ids
            } else {
                moves.append(move)
            }
        }
        return Plan(before: plan.before, moves: moves, fresh: plan.fresh)
    }
}

extension Space {
    /// Rank only when the sidebar exceeds the disclosure limit. A new tab's
    /// best match outranks older pages, and equal scores keep sidebar order.
    /// Even after selection the question lists groups in their original order.
    func modelDestinations(for candidates: [Tab], fresh: Set<String>, shareTitles: Bool) -> [TabGroup] {
        let groups = destinations
        guard groups.count > Review.destinationLimit else { return groups }
        var sites = [String: Int](), terms = [String: Int](), repos = [Repository: Int]()
        for tab in candidates where !tab.site.isEmpty {
            let priority = fresh.contains(tab.id) ? 10 : 0
            if Likeness.sameSite(tab.site, tab.site) {
                sites[tab.site] = max(sites[tab.site] ?? 0, priority + 1)
            }
            guard shareTitles, let title = Privacy.modelTitle(tab.title) else { continue }
            for term in Likeness.words(title, site: tab.site) where term.count > 4 {
                terms[term] = max(terms[term] ?? 0, priority + 2)
            }
            if let repo = Repository(site: tab.site, title: title) {
                repos[repo] = max(repos[repo] ?? 0, priority + 3)
            }
        }
        let scores = groups.map { group -> Int in
            let name = terms.isEmpty ? 0 : Likeness.words(group.offered).compactMap { terms[$0] }.max() ?? 0
            let site = sites.isEmpty ? 0 : group.sites.compactMap { sites[$0] }.max() ?? 0
            var score = max(name, site)
            if !repos.isEmpty {
                for page in group.tabs {
                    if let repo = Repository.inTab(page), let match = repos[repo] { score = max(score, match) }
                }
            }
            return score
        }
        return groups.indices.sorted { scores[$0] > scores[$1] }.prefix(Review.destinationLimit).sorted().map { groups[$0] }
    }
}

extension Review {
    /// Small on-device models sometimes omit a project entirely. Require three
    /// independent pages, a matching title on each and an unambiguous repository.
    /// Leave other assignments, custom instructions and existing groups alone.
    func completingProjects(in answer: Answer) -> Answer {
        guard shareTitles, preferences.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              space.groups.isEmpty, tabs.contains(where: { Repository.hosts.contains($0.site) }) else { return answer }
        let pages = request.tabs
        let repos = pages.compactMap { page -> (Repository, Int)? in
            guard let repo = Repository(site: page.site, title: page.title) else { return nil }
            return (repo, page.number)
        }
        var result = answer
        for root in pages where root.site.split(separator: ".").count == 2 {
            guard let word = root.site.split(separator: ".").first.map(String.init), word.count >= 5,
                  !Likeness.words(word).isEmpty, Likeness.sameSite(root.site, root.site) else { continue }
            func mentions(_ page: Request.Page) -> Bool {
                page.title?.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(Substring(word)) == true
            }
            guard mentions(root) else { continue }
            let docs = pages.filter { $0.site == "docs." + root.site && mentions($0) }
            let matches = repos.filter { $0.0.name == word || $0.0.owner == word }
            guard !docs.isEmpty, matches.count == 1, let (repo, number) = matches.first,
                  (repo.name == word || repo.name.hasSuffix(word)),
                  let title = root.title, let name = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                    .first(where: { $0.lowercased() == word }) else { continue }
            let members = Set([root.number, number] + docs.map(\.number))
            let overlap = result.groups.indices.filter { !members.isDisjoint(with: result.groups[$0].tabs) }
            if overlap.isEmpty {
                guard !result.groups.contains(where: { Self.sameName($0.name, String(name)) }) else { continue }
                result.groups.append(Suggestion(name: String(name), tabs: members.sorted(), icon: .code))
            } else if overlap.count == 1, let index = overlap.first,
                      members.isSuperset(of: result.groups[index].tabs), result.groups[index].tabs.count >= 2 {
                result.groups[index].tabs = members.sorted()
            }
        }
        return result
    }
}
