import Foundation
import TabfoldCore

/// Filtering a long list never changes what is checked. Keep the count of
/// hidden selections next to the filter so a second search can't hide a move.
struct PickList {
    let visible: [Tab]
    let ids: Set<String>
    let hiddenCount: Int
    let allChecked: Bool
    let canToggle: Bool

    init(tabs: [Tab], query: String, included: Set<String>) {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        visible = words.isEmpty ? tabs : tabs.filter { tab in
            words.allSatisfy { tab.title.localizedStandardContains($0) || tab.site.localizedStandardContains($0) }
        }
        let shown = Set(visible.map(\.id))
        ids = shown
        hiddenCount = included.subtracting(shown).count
        allChecked = !shown.isEmpty && shown.isSubset(of: included)
        canToggle = !shown.isEmpty && (allChecked || hiddenCount + shown.count <= Watch.limit)
    }

    func toggled(_ selection: Set<String>) -> Set<String> {
        guard canToggle else { return selection }
        return allChecked ? selection.subtracting(ids) : selection.union(ids)
    }
}

/// Only the searchable pages in this profile participate. The browser adapter
/// fingerprints each complete address in memory. A site's name alone (the
/// fallback for samples with no address) isn't evidence of a duplicate.
struct DuplicatePages {
    private var addresses: Set<String> = []
    var isEmpty: Bool { addresses.isEmpty }

    init(_ search: TabSearch) {
        var seen: Set<String> = []
        for result in search.results(in: .allWindows) {
            let page = result.tab
            guard !page.site.isEmpty, !page.identity.isEmpty,
                  !seen.insert(page.identity).inserted, !addresses.contains(page.identity),
                  page.identity != Privacy.digest(page.site) else { continue }
            addresses.insert(page.identity)
        }
    }

    /// Show copies next to one another, using the best-ranked match for
    /// each address to decide which set comes first.
    func matches(in results: [TabSearch.Match]) -> [TabSearch.Match] {
        var order: [String] = []
        var groups: [String: [TabSearch.Match]] = [:]
        for result in results where addresses.contains(result.tab.identity) {
            let key = result.tab.identity
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(result)
        }
        return order.flatMap { groups[$0] ?? [] }
    }
}
