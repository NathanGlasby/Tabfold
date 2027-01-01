import Testing
@testable import TabfoldCore

@Suite("On-device topic choices")
struct AppleChoicesTests {
    private func request(_ groups: [TabGroup] = []) -> Review.Request {
        let sample = space(5, groups: groups)
        return Review(space: sample, tabs: sample.tabs, fresh: [], trigger: .manual, shareTitles: true).request
    }

    @Test func choosingTopicsNeedsTitlesAndEnoughRoom() {
        func approach(_ count: Int, titles: Bool = true, wishes: String = "", blank: Bool = false) -> AppleIntelligence.Approach {
            let sample = space(count)
            let tabs = blank ? sample.tabs.map { Tab(id: $0.id, site: $0.site) } : sample.tabs
            let review = Review(space: sample, tabs: tabs, fresh: [], trigger: .manual, shareTitles: titles)
            return AppleIntelligence.Approach(review.request, wishes: wishes)
        }
        #expect(approach(5) == .topics)
        #expect(approach(5, wishes: "  \n") == .topics)
        #expect(approach(5, wishes: "Separate the trips") == .activities)
        #expect(approach(5, titles: false) == .activitiesOnly)
        #expect(approach(5, blank: true) == .activitiesOnly)
        #expect(approach(20) == .topics)
        #expect(approach(21, wishes: "Separate the trips") == .activitiesOnly)
    }

    @Test func eachPageChoosesAgainIncludingTabsMissingFromTheFirstGuess() {
        let pages = request([group("g", "Piano lessons", [tab(90)])])
        let ideas = [
            Suggestion(name: "Bread", tabs: [1, 3, 3, 5, 100], icon: .food),
            Suggestion(name: "Bread!", tabs: [1000]),
            Suggestion(name: "Piano Lessons", tabs: [-2]),
            Suggestion(name: "Knitting", tabs: [3, 5])
        ]
        let choices = AppleIntelligence.Choices(ideas, request: pages, wishes: "")
        #expect(choices.labels == ["Loose", "Piano lessons", "Bread", "Knitting"])
        let picks = ["Piano lessons", "Bread", "Loose", "Bread", "Knitting", "Knitting"]
        #expect(choices.groups(for: picks, in: pages) == [
            Suggestion(name: "Piano lessons", tabs: [1]),
            Suggestion(name: "Bread", tabs: [2, 4], icon: .food)
        ])
    }

    @Test func noProposalIsNeededToJoinAnExistingGroup() {
        let pages = request([group("g", "Bikes", [tab(90)])])
        let choices = AppleIntelligence.Choices([], request: pages, wishes: "")
        #expect(choices.groups(for: ["Bikes", "Unknown", "Unknown"], in: pages) == [
            Suggestion(name: "Bikes", tabs: [1])
        ])
        #expect(choices.groups(for: [], in: pages).isEmpty)
    }

    @Test func aRealGroupNamedLooseDoesNotReceiveUnmatchedPages() {
        let pages = request([group("g", "Loose", [tab(90)]), group("h", "Leave Loose", [tab(91)])])
        let choices = AppleIntelligence.Choices([], request: pages, wishes: "")
        #expect(Set(choices.labels).count == 3)
        #expect(choices.groups(for: [choices.skip, "Loose", choices.skip], in: pages) == [
            Suggestion(name: "Loose", tabs: [2])
        ])
    }

    @Test func emptyAndGenericTopicsCannotConsumeAChoice() {
        let pages = request()
        let ideas = ["", " \n ", "Misc", "Other", "LOOSE", "👁"].map { Suggestion(name: $0, tabs: [1, 2]) }
        let choices = AppleIntelligence.Choices(ideas, request: pages, wishes: "")
        #expect(choices.labels == ["Loose"])
        let wanted = AppleIntelligence.Choices(ideas, request: pages, wishes: "Use Other for occasional pages.")
        #expect(wanted.labels == ["Loose", "Other", "👁"])
    }
}
