import Foundation

public struct GroupMerge: Identifiable, Equatable, Sendable {
    public let source: TabGroup
    public let destination: TabGroup
    let key: String
    public var id: String { source.id }
    var members: Set<String> { Set(source.members + destination.members) }
}

extension Space {
    /// Offer a review, never an automatic merge. The larger group keeps its
    /// position, name, colour and icon. Sidebar order breaks ties.
    public var cleanupSuggestions: [GroupMerge] {
        guard shown else { return [] }
        var largest = [String: TabGroup](), candidates = [(String, TabGroup)]()
        for group in groups where group.ordinary && group.available && !group.members.isEmpty {
            guard group.members == group.tabs.map(\.id),
                  group.tabs.allSatisfy({ !$0.split && !$0.site.isEmpty }) else { continue }
            let name = group.name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !name.isEmpty else { continue }
            candidates.append((name, group))
            if group.members.count > (largest[name]?.members.count ?? 0) { largest[name] = group }
        }
        return candidates.compactMap { name, source in
            guard let destination = largest[name], destination.id != source.id,
                  !source.members.contains(where: { $0 == active }) else { return nil }
            return GroupMerge(source: source, destination: destination, key: key)
        }
    }
}
