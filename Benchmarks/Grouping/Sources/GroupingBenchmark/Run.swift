import Darwin
import Foundation
import TabfoldCore

private func log(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

struct Options {
    var model: Model?
    var sets = [Dataset.development]
    var ids = Set<String>()
    var output: URL?
    var timeout = 90
    var label = "local"
    var reverseTabs = false
    var countAppleErrors = false

    func shouldStop(after failure: String?, previous: String?) -> Bool {
        !countAppleErrors && failure != nil && failure == previous
    }

    init(_ arguments: [String]) throws {
        var args = arguments.makeIterator()
        var flags = Set<String>()
        while let flag = args.next() {
            guard flags.insert(flag).inserted else { throw BenchmarkError("Repeated option \(flag)") }
            func value() throws -> String {
                guard let next = args.next(), !next.isEmpty, !next.hasPrefix("--") else {
                    throw BenchmarkError("Missing value for \(flag)")
                }
                return next
            }
            switch flag {
            case "--apple", "--codex":
                guard model == nil else { throw BenchmarkError("Select one model per run.") }
                if flag == "--apple" { model = .apple }
                else {
                    let id = try value()
                    guard id != Model.apple.id, id.wholeMatch(of: /[a-z][a-z0-9._-]*/) != nil else {
                        throw BenchmarkError("Expected a Codex model ID.")
                    }
                    model = Model(id)
                }
            case "--set":
                let selection = try value()
                if selection == "all" { sets = Dataset.allCases; continue }
                if selection == "standard" { sets = Dataset.standard; continue }
                if selection == "large" { sets = Dataset.large; continue }
                sets = try selection.components(separatedBy: ",").map {
                    guard let set = Dataset(rawValue: $0) else { throw BenchmarkError("Unknown set \($0)") }
                    return set
                }
                guard Set(sets).count == sets.count else { throw BenchmarkError("Repeated dataset.") }
            case "--cases": ids = Set(try value().components(separatedBy: ","))
            case "--timeout":
                guard let seconds = Int(try value()), [45, 90, 600].contains(seconds) else {
                    throw BenchmarkError("Choose 45, 90 or 600 seconds.")
                }
                timeout = seconds
            case "--output": output = URL(filePath: try value())
            case "--label": label = try value()
            case "--reverse-tabs": reverseTabs = true
            case "--count-apple-errors": countAppleErrors = true
            default: throw BenchmarkError("Unknown option \(flag). See Benchmarks/Grouping/README.md.")
            }
        }
        guard (model == nil) == (output == nil) else {
            throw BenchmarkError("Live runs require one model and an --output file.")
        }
        if countAppleErrors && model != .apple {
            throw BenchmarkError("--count-apple-errors requires --apple.")
        }
    }
}

struct Sample {
    let dataset: Dataset
    let fixture: Fixture
    let digest: String

    static func selected(_ options: Options) throws -> [Sample] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var samples = [Sample]()
        for dataset in options.sets {
            for original in try dataset.read() where options.ids.isEmpty || options.ids.contains(original.id) {
                let fixture = options.reverseTabs ? original.reversedTabs() : original
                let canonical = try encoder.encode(fixture)
                let digest = Privacy.digest(String(decoding: canonical, as: UTF8.self))
                samples.append(Sample(dataset: dataset, fixture: fixture, digest: digest))
            }
        }
        let names = Set(samples.map { $0.fixture.id })
        guard names.count == samples.count else { throw BenchmarkError("Case IDs must be unique across datasets.") }
        let missing = options.ids.subtracting(names)
        guard missing.isEmpty else { throw BenchmarkError("Unknown cases \(missing.sorted())") }
        return samples
    }
}

struct Record: Codable {
    let model: String
    let label: String
    let timeout: Int
    let dataset: Dataset
    let id: String
    let digest: String
    let seconds: Double
    // Old journals only contain elapsed time. Keep that measurement for
    // timeout scoring even when the Mac slept while an answer was pending.
    let awakeSeconds: Double?
    var suspended: Double? { awakeSeconds.map { max(0, seconds - $0) } }
    let answer: Answer?
    let error: String?
    let expected: [[Int]]
    let predicted: [[Int]]
    let score: Score

    init(sample: Sample, model: Model, options: Options, seconds: Double, awakeSeconds: Double? = nil,
         answer: Answer?, error: String?) {
        self.model = model.id
        label = options.label
        timeout = options.timeout
        dataset = sample.dataset
        id = sample.fixture.id
        digest = sample.digest
        self.seconds = seconds
        self.awakeSeconds = awakeSeconds
        self.answer = answer
        self.error = error
        expected = sample.fixture.expected
        predicted = answer.map(sample.fixture.placements) ?? []
        score = Score(expected: expected, predicted: predicted, ignoring: Set(sample.fixture.free ?? []))
    }
}

// Append and sync each answer before asking again. An interrupted run can pick up at the next case.
final class Journal {
    private let handle: FileHandle
    private(set) var records: [String: Record] = [:]

    init(_ file: URL, model: Model, options: Options) throws {
        let fd = open(file.path, O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BenchmarkError("Can't open \(file.path) for writing.") }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw BenchmarkError("This output file is already in use.") }
        let data = try handle.readToEnd() ?? Data()
        guard data.isEmpty || data.last == 10 else { throw BenchmarkError("Incomplete final line. Preserve this file and use a new one.") }
        for line in data.split(separator: 10) {
            let record = try JSONDecoder().decode(Record.self, from: line)
            guard record.model == model.id, record.timeout == options.timeout, record.label == options.label,
                  records[record.id] == nil else {
                throw BenchmarkError("This file contains a different run or duplicate case IDs.")
            }
            records[record.id] = record
        }
    }

    func remaining(_ samples: [Sample]) throws -> [Sample] {
        try samples.filter { sample in
            guard let previous = records[sample.fixture.id] else { return true }
            guard previous.dataset == sample.dataset, previous.digest == sample.digest else {
                throw BenchmarkError("Case \(previous.id) changed. Use a fresh output file.")
            }
            return false
        }
    }

    func save(_ record: Record) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(record)
        data.append(10)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        records[record.id] = record
    }
}

@main
struct GroupingBenchmark {
    private static func seconds(_ time: Duration) -> Double {
        let parts = time.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    static func main() async {
        do { try await run(Options(Array(CommandLine.arguments.dropFirst()))) }
        catch {
            log((error as? BenchmarkError)?.errorDescription ?? String(describing: error))
            exit(1)
        }
    }

    static func run(_ options: Options) async throws {
        let samples = try Sample.selected(options)
        guard let model = options.model, let file = options.output else {
            for dataset in options.sets {
                let fixtures = samples.filter { $0.dataset == dataset }.map(\.fixture)
                let wanted = fixtures.map { Score(expected: $0.expected, predicted: []) }.reduce(0) { $0 + $1.missed }
                print("\(dataset.rawValue)  \(fixtures.count) sidebars  \(wanted) links")
            }
            return
        }
        let journal = try Journal(file, model: model, options: options)
        let remaining = try journal.remaining(samples)
        log("\(model.id)  \(remaining.count) new requests  \(samples.count - remaining.count) already logged")
        if !remaining.isEmpty {
            let schema = URL(filePath: #filePath).deletingLastPathComponent()
                .appending(path: "../../../../Resources/Groups.schema.json").standardizedFileURL
            let tools = Executables(ardia: nil, codex: model == .apple ? nil : Executables.installed().codex, schema: schema)
            let classifier = Assistants(codex: Codex(tools: tools))
            guard await classifier.ready(model) else { throw BenchmarkError("\(model.name) isn't ready.") }
            if model != .apple && !FileManager.default.isReadableFile(atPath: schema.path) {
                throw BenchmarkError("Missing Groups.schema.json in Resources.")
            }
            var lastError: String?
            for sample in remaining {
                try Task.checkCancellation()
                let review = sample.fixture.review
                let start = ContinuousClock.now
                let awake = SuspendingClock.now
                var failure: String?
                var answer: Answer?
                do { answer = try await classifier.suggest(review, by: model, patience: Double(options.timeout)) }
                catch {
                    try Task.checkCancellation()
                    failure = error.localizedDescription
                }
                let running = seconds(awake.duration(to: .now))
                let elapsed = seconds(start.duration(to: .now))
                let record = Record(sample: sample, model: model, options: options, seconds: elapsed,
                                    awakeSeconds: running, answer: answer, error: failure)
                try journal.save(record)
                let score = record.score
                let result = failure ?? "\(score.correct) correct  \(score.wrong) wrong  \(score.missed) missed"
                let wait = String(format: "%.1fs", elapsed)
                let detail = (record.suspended ?? 0) >= 0.5 ? String(format: " (%.1fs awake)", running) : ""
                log("\(record.id)  \(wait)\(detail)  \(result)")
                if let failure, options.shouldStop(after: failure, previous: lastError) {
                    throw BenchmarkError("Two requests failed with the same error. Stopped. \(failure)")
                }
                lastError = failure
            }
        }
        let records = samples.compactMap { journal.records[$0.fixture.id] }
        let score = Score(summing: records.map(\.score))
        let errors = records.filter { $0.error != nil }.count
        log("\(records.count) requests  \(errors) errors  \(score.correct) correct  \(score.wrong) wrong  \(score.missed) missed")
        if errors > 0 { throw BenchmarkError("See the recorded errors in \(file.path).") }
    }
}
