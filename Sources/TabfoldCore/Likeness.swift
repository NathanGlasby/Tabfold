import Foundation

/// A quick local guess at whether two tabs belong together. It only decides how soon to ask
/// a model. It never groups anything, and the titles it compares aren't stored or sent.
enum Likeness {
    /// Two pages here often share nothing but the address, so their titles have to agree as well.
    private static let broad: Set<String> = [
        "google.com", "bing.com", "duckduckgo.com", "kagi.com", "ecosia.org", "search.brave.com", "yahoo.com",
        "youtube.com", "reddit.com", "wikipedia.org", "x.com", "twitter.com", "facebook.com", "instagram.com",
        "tiktok.com", "medium.com", "github.com", "amazon.com", "ebay.com", "chatgpt.com", "claude.ai", "perplexity.ai"
    ]
    /// Words that turn up in titles everywhere.
    private static let filler: Set<String> = [
        "about", "account", "also", "answer", "article", "best", "blog", "book", "buy", "cart", "chat", "click",
        "compare", "contact", "create", "dashboard", "deal", "detail", "docs", "documentation", "does", "download",
        "edit", "easy", "error", "every", "explained", "find", "free", "from", "full", "good", "great", "guide",
        "have", "help", "here", "home", "homepage", "inbox", "index", "info", "into", "just", "learn", "like", "list",
        "loading", "login", "mail", "make", "manage", "more", "most", "need", "news", "next", "official", "online",
        "open", "order", "overview", "page", "part", "photo", "post", "price", "product", "profile", "question",
        "read", "result", "review", "search", "setting", "shop", "should", "sign", "site", "some", "start", "store",
        "support", "than", "that", "their", "them", "then", "there", "these", "they", "thing", "this", "time", "today",
        "tutorial", "untitled", "update", "using", "video", "view", "watch", "website", "welcome", "what", "when",
        "where", "which", "will", "with", "work", "year", "your"
    ]

    static func words(_ text: String, site: String = "") -> Set<String> {
        let address = Set(site.split(separator: ".").map(String.init))
        return Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.compactMap { piece -> String? in
            guard piece.count >= 4, piece.contains(where: \.isLetter) else { return nil }
            let word = piece.count > 4 && piece.hasSuffix("s") && !piece.hasSuffix("ss") ? String(piece.dropLast()) : String(piece)
            return filler.contains(word) || address.contains(word) ? nil : word
        })
    }

    static func agree(_ one: Set<String>, _ two: Set<String>) -> Bool {
        let shared = one.intersection(two)
        return shared.count > 1 || shared.contains { $0.count > 4 }
    }

    static func sameSite(_ one: String, _ two: String) -> Bool {
        guard !one.isEmpty, !two.isEmpty else { return false }
        guard one == two || one.hasSuffix("." + two) || two.hasSuffix("." + one) else { return false }
        return !broad.contains { one == $0 || one.hasSuffix("." + $0) }
    }
}

extension Space {
    /// True when one of the waiting tabs resembles another loose tab or an existing group.
    func hasLikelyMatch(for fresh: Set<String>, among candidates: [Tab]) -> Bool {
        let known = candidates.map { (tab: $0, words: Likeness.words($0.title, site: $0.site)) }
        let targets = destinations.map { group in
            (name: Likeness.words(group.name),
             tabs: group.tabs.map { (site: $0.site, words: Likeness.words($0.title, site: $0.site)) })
        }
        return known.contains { item in
            guard fresh.contains(item.tab.id) else { return false }
            return known.contains {
                $0.tab.id != item.tab.id && (Likeness.sameSite($0.tab.site, item.tab.site) || Likeness.agree($0.words, item.words))
            } || targets.contains { group in
                !group.name.isDisjoint(with: item.words) || group.tabs.contains {
                    Likeness.sameSite($0.site, item.tab.site) || Likeness.agree($0.words, item.words)
                }
            }
        }
    }
}
