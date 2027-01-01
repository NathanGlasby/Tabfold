import Foundation

/// A negative example is specific to a page, group name and profile. Only
/// digests are saved, and no correction is included in a model request.
struct Correction: Codable, Sendable, Equatable {
    let profile: String
    let page: String
    let token: String
    var when: Date

    init(_ tab: Tab, group: String, profile: String, now: Date) {
        page = Privacy.digest(tab.identity)
        self.profile = Privacy.digest(profile)
        let name = group.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        token = Privacy.digest(self.profile + "|" + tab.identity + "|" + name)
        when = now
    }

    func valid(at now: Date) -> Bool {
        (0..<(30 * 86400)).contains(now.timeIntervalSince(when))
    }
}

extension Memory {
    mutating func learn(_ record: UndoRecord, loose: Set<String>, in space: Space, now: Date) {
        guard let examples = record.examples, !loose.isEmpty,
              settings.effective(for: space.profile).learnCorrections else { return }
        let profile = Privacy.digest(space.profile)
        var saved = corrections ?? []
        for tab in space.tabs where loose.contains(tab.id) {
            guard let example = examples[tab.id], example.profile == profile,
                  record.targets[tab.id] != nil, example.page == Privacy.digest(tab.identity) else { continue }
            saved.removeAll { $0.token == example.token || !$0.valid(at: now) }
            var learned = example
            learned.when = now
            saved.append(learned)
        }
        corrections = saved.isEmpty ? nil : Array(saved.suffix(256))
    }

    func respectingCorrections(_ plan: Plan, now: Date) -> Plan {
        guard let corrections, !corrections.isEmpty else { return plan }
        let rejected = Set(corrections.filter { $0.valid(at: now) }.map(\.token))
        let pages = Dictionary(uniqueKeysWithValues: plan.before.tabs.map { ($0.id, $0) })
        let moves = plan.moves.compactMap { move -> Move? in
            var copy = move
            copy.ids.removeAll { id in
                guard let tab = pages[id] else { return true }
                return rejected.contains(Correction(tab, group: move.name, profile: plan.before.profile, now: now).token)
            }
            guard copy.ids.count >= (copy.target == nil ? 2 : 1),
                  plan.fresh?.isDisjoint(with: copy.ids) != true else { return nil }
            return copy
        }
        return Plan(before: plan.before, moves: moves, fresh: plan.fresh)
    }
}
