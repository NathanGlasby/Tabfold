import Foundation

/// Local hints for scheduling and choosing groups to offer. They never move a tab.
enum Likeness {
    /// Two pages here often share nothing but the address, so their titles have to agree as well.
    private static let broad: Set<String> = [
        "google.com", "bing.com", "duckduckgo.com", "kagi.com", "ecosia.org", "search.brave.com", "yahoo.com",
        "youtube.com", "reddit.com", "wikipedia.org", "x.com", "twitter.com", "facebook.com", "instagram.com",
        "tiktok.com", "medium.com", "github.com", "gitlab.com", "bitbucket.org", "amazon.com", "ebay.com", "chatgpt.com", "claude.ai", "perplexity.ai"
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
            let length = piece.count
            guard length >= 4, piece.contains(where: \.isLetter) else { return nil }
            let word = length > 4 && piece.hasSuffix("s") && !piece.hasSuffix("ss") ? String(piece.dropLast()) : String(piece)
            return filler.contains(word) || address.contains(word) ? nil : word
        })
    }

    static func agree(_ one: Set<String>, _ two: Set<String>) -> Bool {
        let (small, large) = one.count < two.count ? (one, two) : (two, one)
        var found = false
        for word in small where large.contains(word) {
            if found || word.count > 4 { return true }
            found = true
        }
        return false
    }

    static func sameSite(_ one: String, _ two: String) -> Bool {
        guard !one.isEmpty, !two.isEmpty else { return false }
        guard one == two || one.hasSuffix("." + two) || two.hasSuffix("." + one) else { return false }
        return !broad.contains { one == $0 || one.hasSuffix("." + $0) }
    }
}

extension Space {
    /// True when one of the waiting tabs resembles another loose tab or an existing group.
    func hasLikelyMatch(for fresh: Set<String>, among candidates: [Tab], shareTitles: Bool = true) -> Bool {
        func terms(_ tab: Tab) -> Set<String> {
            guard shareTitles, let title = Privacy.modelTitle(tab.title) else { return [] }
            return Likeness.words(title, site: tab.site)
        }
        // A single new tab can match the first loose one. Read the rest of the titles only as needed.
        let waiting = candidates.filter { fresh.contains($0.id) }.map {
            (tab: $0, words: terms($0))
        }
        guard !waiting.isEmpty else { return false }
        func resembles(_ tab: Tab, loose: Bool) -> Bool {
            if waiting.contains(where: {
                (!loose || tab.id != $0.tab.id) && Likeness.sameSite(tab.site, $0.tab.site)
            }) { return true }
            let words = terms(tab)
            return waiting.contains { (!loose || tab.id != $0.tab.id) && Likeness.agree(words, $0.words) }
        }
        if candidates.contains(where: { resembles($0, loose: true) }) { return true }
        // A model can't put the new tab in a group outside this request.
        // Matching local rules have their own trigger and can use the whole sidebar.
        return modelDestinations(for: candidates, fresh: fresh, shareTitles: shareTitles).contains { group in
            let name = Likeness.words(group.offered)
            if waiting.contains(where: { !name.isDisjoint(with: $0.words) }) { return true }
            return group.tabs.contains {
                // Excluded pages are still listed in the menu, but can't bring a review forward.
                !$0.site.isEmpty && resembles($0, loose: false)
            }
        }
    }
}
