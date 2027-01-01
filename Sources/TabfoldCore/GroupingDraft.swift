import Foundation

public enum GroupingAction: Sendable { case organize, preview, pick }

/// An in-memory proposal. Only the organizer retains the original plan. A window can
/// change its selection and names, but it never supplies browser commands or tab data.
public struct GroupingDraft: Identifiable, Sendable {
    public struct Section: Identifiable, Sendable {
        public let id: Int
        public let name: String
        public let destination: String?
        public let tabs: [Tab]
        public let icon: GroupIcon
    }

    public struct Selection: Sendable {
        public let draftID: UUID
        public var included: Set<String>
        public var names: [Int: String] = [:]
        public var target: String?
    }

    public let id = UUID()
    public let sections: [Section]
    public let picking: Bool
    public let usesRules: Bool
    public let expires: Date
    public var destinations: [TabGroup] { before.destinations }
    let before: Space
    let by: Model?
    let line: UUID?

    init(space: Space, suggestions: Plan?, rules: Bool, now: Date, by: Model? = nil, line: UUID? = nil) {
        self.before = space
        self.by = by
        self.line = line
        self.picking = suggestions == nil
        self.usesRules = rules && suggestions != nil
        self.expires = now.addingTimeInterval(600)
        if let suggestions {
            let byID = Dictionary(space.tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            sections = suggestions.moves.enumerated().map { index, move in
                Section(id: index, name: move.name, destination: move.target,
                        tabs: move.ids.compactMap { byID[$0] }, icon: move.icon)
            }
        } else {
            sections = [Section(id: 0, name: "", destination: nil, tabs: space.tabs, icon: .collection)]
        }
    }

    public var selection: Selection {
        Selection(draftID: id, included: picking ? [] : Set(sections.flatMap { $0.tabs.map(\.id) }))
    }

    public func issue(with choice: Selection) -> String? {
        do { _ = try plan(choice); return nil }
        catch { return error.localizedDescription }
    }

    func plan(_ choice: Selection) throws -> Plan {
        guard choice.draftID == id else { throw TabfoldError.problem("Open a fresh preview.") }
        guard !choice.included.isEmpty else { throw TabfoldError.problem("Choose the tabs you want to move.") }
        guard choice.included.count <= Watch.limit else {
            throw TabfoldError.problem("Move up to \(Watch.limit) tabs at a time.")
        }
        var moves = [Move]()
        for section in sections {
            let ids = section.tabs.map(\.id).filter(choice.included.contains)
            guard !ids.isEmpty else { continue }
            let target = picking ? choice.target : section.destination
            let name: String
            if let target {
                guard let destination = destinations.first(where: { $0.id == target }) else {
                    throw TabfoldError.problem("Choose an available group.")
                }
                name = destination.name
            } else {
                guard ids.count >= 2 else {
                    throw TabfoldError.problem("Each new group needs at least two tabs. Uncheck all its tabs to skip it.")
                }
                name = (usesRules ? section.name : choice.names[section.id] ?? section.name)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, name.count <= 36,
                      (!picking && name == section.name) || Review.tidyName(name, wishes: name) == name else {
                    throw TabfoldError.problem("Give the group a name of up to 36 characters.")
                }
                guard !moves.contains(where: { Review.sameName($0.name, name) }),
                      !before.groups.contains(where: { Review.sameName($0.name, name) }) else {
                    throw TabfoldError.problem("There’s already a group with that name.")
                }
            }
            moves.append(Move(name: name, ids: ids, target: target, icon: section.icon))
        }
        let plan = Plan(before: before, moves: moves, fresh: nil)
        guard plan.ids == choice.included else { throw TabfoldError.problem("The selection changed. Start again.") }
        return plan
    }

    /// One stale selection invalidates the whole click. Silent partial application
    /// is useful in the background, but would contradict a specific list of picks.
    func checked(_ choice: Selection, live: Space, state: Readiness, now: Date, rules: SiteRules) throws -> Plan {
        let original = try plan(choice)
        let ids = original.ids
        let changed = TabfoldError.problem("The tabs or group changed. Check them again before moving anything.")
        guard (0...600).contains(expires.timeIntervalSince(now)), live.key == before.key, live.shown,
              state.block != .hidden, state.unavailable.isDisjoint(with: ids) else { throw changed }
        let old = Dictionary(before.tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let selected = live.tabs.filter { ids.contains($0.id) }
        guard selected.count == ids.count,
              selected.allSatisfy({ !$0.split && old[$0.id]?.identity == $0.identity && old[$0.id]?.site == $0.site }) else { throw changed }
        for move in original.moves {
            if let target = move.target {
                guard let dest = live.destinations.first(where: { $0.id == target }),
                      dest.members == before.groups.first(where: { $0.id == target })?.members else { throw changed }
            }
        }
        let fitted = usesRules ? rules.fitted(original, to: live, apart: state.separate) : original.fitted(to: live)
        guard let fitted, fitted.moves == original.moves else { throw changed }
        guard fitted.split().later == nil else {
            throw TabfoldError.problem("Expand the destination group or switch tabs so the current page stays visible.")
        }
        return fitted
    }
}
