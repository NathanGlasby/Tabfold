import Foundation
import TabfoldCore
import Testing
@testable import GroupingBenchmark

@Test func validatesAllSidebarsAndHistoricalScore() throws {
    let samples = try Sample.selected(Options(["--set", "all"]))
    #expect(samples.count == 157)
    #expect(try Sample.selected(Options(["--set","standard"])).count == 126)
    let legacy = samples.filter { $0.dataset == .legacy }.map(\.fixture)
    #expect(legacy.count == 22)
    let scores = legacy.map { Score(expected: $0.expected, predicted: $0.expected, ignoring: Set($0.free ?? [])) }
    #expect(Score(summing: scores).correct == 100)
    #expect(!scores.contains { !$0.exact })
    let validation = samples.filter { $0.dataset == .validation }.map(\.fixture)
    #expect(validation.count == 24)
    #expect(validation.reduce(0) { $0 + $1.tabs.count } == 157)
    #expect(validation.count(where: { $0.expected.isEmpty }) == 5)
    #expect(Score(summing: validation.map { Score(expected: $0.expected, predicted: []) }).missed == 60)
    let probes = samples.filter { $0.dataset == .probes }.map(\.fixture)
    #expect(probes.count == 30)
    #expect(probes.reduce(0) { $0 + $1.tabs.count } == 194)
    #expect(probes.count(where: { $0.expected.isEmpty }) == 6)
    #expect(Score(summing: probes.map { Score(expected: $0.expected, predicted: []) }).missed == 81)
    let wide = samples.filter { $0.dataset == .wide }.map(\.fixture)
    #expect(wide.count == 12)
    #expect(wide.reduce(0) { $0 + $1.tabs.count } == 431)
    #expect(wide.count(where: { $0.fresh != nil }) == 5)
    #expect(wide.count(where: { $0.expected.isEmpty }) == 1)
    #expect(Score(summing: wide.map { Score(expected: $0.expected, predicted: []) }).missed == 186)
}

@Test func independentLargeWindowsIncludeAutomaticAndManualReviews() throws {
    let large = try Sample.selected(Options(["--set", "large"]))
    #expect(large.count == 31)
    #expect(Dataset.standard + Dataset.large == Dataset.allCases)
    for (set, windows, count, automatic, links) in [(Dataset.busy, 10, 380, 3, 170), (.arrivals, 9, 321, 7, 151)] {
        let examples = large.filter { $0.dataset == set }.map(\.fixture)
        #expect(examples.count == windows)
        #expect(examples.reduce(0) { $0 + $1.tabs.count } == count)
        #expect(examples.count(where: { $0.fresh != nil }) == automatic)
        #expect(Score(summing: examples.map { Score(expected: $0.expected, predicted: []) }).missed == links)
        for example in examples {
            let reverse = example.reversedTabs()
            try reverse.validate(allowPublicDomains: false)
            #expect(reverse.reversedTabs().expected == example.expected)
        }
    }
}

@Test func groupOrderAndTabOrderDoNotMatter() {
    let score = Score(expected: [[1,4,7],[2,3]], predicted: [[3,2],[4,7,1]])
    #expect(score.exact)
    #expect(score.correct == 4 && score.precision == 1 && score.recall == 1)
}

@Test func overGroupingAddsWrongPairsAndSplittingLosesPairs() {
    let score = Score(expected: [[1,2,3],[4,5]], predicted: [[1,2,4,5]])
    #expect(score.correct == 2 && score.wrong == 4 && score.missed == 2)
    #expect(score.precision == 2.0 / 6.0 && score.recall == 0.5)
}

@Test func joinScoresOnlyTheDestinationAndIgnoresFreeTabs() {
    let score = Score(expected: [[-1,1,2,3]], predicted: [[4,2,1,-1],[-2,3],[5,6]], ignoring: [4,5])
    #expect(score.correct == 2 && score.missed == 1 && score.wrong == 1)
    let competing = Score(expected: [[-1,1,2]], predicted: [[1,2]])
    #expect(competing.correct == 0 && competing.missed == 2 && competing.wrong == 1)
}

@Test func emptyAnswerIsNotPerfectPrecision() {
    let score = Score(expected: [], predicted: [])
    #expect(score.exact && score.precision == nil && score.recall == nil)
    let missed = Score(expected: [[1,2]], predicted: [])
    #expect(missed.precision == nil && missed.recall == 0)
    let total = Score(summing: [missed, Score(expected: [[1,2,3]], predicted: [[1,2,3]])])
    #expect(total.recall == 0.75 && total.precision == 1)
}

@Test func productionPlannerRejectsStaleGroupsAndFitsExistingDestinations() throws {
    let fixtures = try Dataset.development.read()
    let automatic = try #require(fixtures.first { $0.id == "new-and-old" })
    let answer = Answer(groups: [
        Suggestion(name: "Garden shed", tabs: [1,2,5]),
        Suggestion(name: "Focaccia", tabs: [-5,3,4,4,90]),
        Suggestion(name: "Sports", tabs: [6])
    ])
    #expect(automatic.placements(for: answer) == [[3,4]])
    let existing = try #require(fixtures.first { $0.id == "one-to-existing" })
    #expect(existing.placements(for: Answer(groups: [.init(name: "Copenhagen trip", tabs: [1])])) == [[-1,1]])
}

@Test func modelOnlyGetsTheConfiguredInputs() throws {
    let fixtures = try Dataset.development.read()
    let noTitles = try #require(fixtures.first { $0.id == "host-only-no-hints" })
    #expect(!noTitles.review.request.tabs.contains { $0.title != nil })
    let focus = try #require(fixtures.first { $0.id == "fresh-unrelated" })
    #expect(focus.review.request.tabs.filter(\.fresh).map(\.number) == [5,6])
    let prompt = String(decoding: try focus.review.prompt(), as: UTF8.self)
    #expect(!prompt.contains(focus.id))
    #expect(!prompt.contains("expected"))
}

@Test func rejectsAmbiguousLabelsOrRealURLsInNewFixtures() throws {
    let bad = [
        #"{"id":"a","tabs":["mail.example","shop.example"],"groups":[[1,1]]}"#,
        #"{"id":"b","tabs":["mail.example","shop.example"],"groups":[[1,3]]}"#,
        #"{"id":"c","tabs":["mail.example","shop.example"],"groups":[[1,2]],"free":[2]}"#,
        #"{"id":"d","tabs":["mail.example","shop.example/path"],"groups":[]}"#,
        #"{"id":"e","tabs":["mail.example","shop.example","news.example"],"groups":[[1,2]],"fresh":[3]}"#
    ]
    for example in bad {
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(example.utf8))
        #expect(throws: BenchmarkError.self) { try fixture.validate() }
    }
}

@Test func onlyRunsModelsWithExplicitOptIn() throws {
    #expect(try Options([]).model == nil)
    #expect(throws: BenchmarkError.self) { try Options(["--codex","gpt-6-luna"]) }
    #expect(throws: BenchmarkError.self) { try Options(["--apple","--codex","gpt-6-luna","--output","x"]) }
    #expect(throws: BenchmarkError.self) { try Options(["--codex","--output","x"]) }
    #expect(throws: BenchmarkError.self) { try Options(["--codex","gpt%6","--output","x"]) }
    #expect(throws: BenchmarkError.self) { try Options(["--set","holdout,holdout"]) }
    #expect(try Options(["--timeout", "600"]).timeout == 600)
    #expect(throws: BenchmarkError.self) { try Options(["--timeout", "0"]) }
    #expect(throws: BenchmarkError.self) { try Sample.selected(Options(["--cases","bad-id"])) }
    let subset = try Sample.selected(Options(["--set","legacy,holdout","--cases","trip,retro"]))
    #expect(subset.map(\.fixture.id) == ["trip","retro"])
}

@Test func countsFailuresAsMissesAndRecordsTheReason() throws {
    let options = try Options(["--set","legacy","--cases","trip","--timeout","45"])
    let sample = try #require(Sample.selected(options).first)
    let result = Record(sample: sample, model: .apple, options: options, seconds: 45, answer: nil, error: "timeout")
    #expect(result.score.missed == 3)
    #expect(result.error == "timeout")
    let roundTrip = try JSONDecoder().decode(Record.self, from: JSONEncoder().encode(result))
    #expect(roundTrip.score == result.score && roundTrip.timeout == 45 && roundTrip.answer == nil)
    #expect(roundTrip.suspended == nil)
}

@Test func elapsedTimeSurvivesASleepDuringTheRequest() throws {
    let options = try Options(["--set", "legacy", "--cases", "trip"])
    let sample = try #require(Sample.selected(options).first)
    let result = Record(sample: sample, model: .apple, options: options, seconds: 305.5, awakeSeconds: 43.25,
                        answer: nil, error: "timeout")
    let decoded = try JSONDecoder().decode(Record.self, from: JSONEncoder().encode(result))
    #expect(decoded.seconds == 305.5)
    #expect(decoded.suspended == 262.25)
    #expect(decoded.score.missed == 3)
}

@Test func aLongOnDeviceRunCanCountRepeatedErrorsButNeverOptsInCloudCalls() throws {
    let local = try Options(["--apple", "--count-apple-errors", "--output", "samples"])
    #expect(!local.shouldStop(after: "failed", previous: "failed"))
    #expect(try Options(["--apple", "--output", "samples"]).shouldStop(after: "failed", previous: "failed"))
    #expect(throws: BenchmarkError.self) { try Options(["--count-apple-errors"]) }
    #expect(throws: BenchmarkError.self) {
        try Options(["--codex", "gpt-6-luna", "--count-apple-errors", "--output", "samples"])
    }
    let online = try Options(["--codex", "gpt-6-luna", "--output", "samples"])
    #expect(online.shouldStop(after: "failed", previous: "failed"))
    #expect(!online.shouldStop(after: nil, previous: nil))
}

@Test func reversingTabsKeepsEveryLabelOnTheSamePage() throws {
    let samples = try Sample.selected(Options(["--set", "all"]))
    let reversed = try Sample.selected(Options(["--set", "all", "--reverse-tabs"]))
    #expect(samples.count == reversed.count)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    for (original, result) in zip(samples, reversed) {
        let a = original.fixture, b = result.fixture
        try b.validate(allowPublicDomains: original.dataset == .legacy)
        #expect(try encoder.encode(a) == encoder.encode(b.reversedTabs()))
        #expect(a.tabs == Array(b.tabs.reversed()))
        let remapped = a.expected.map { group in group.map { $0 > 0 ? a.tabs.count + 1 - $0 : $0 } }
        #expect(b.expected == remapped)
        #expect(a.review.request.tabs.map(\.fresh) == Array(b.review.request.tabs.reversed().map(\.fresh)))
        if a.tabs.first != a.tabs.last { #expect(original.digest != result.digest) }
    }
}
