import Foundation
import Darwin
import Synchronization

public struct Executables: Sendable {
    public let ardia: URL?
    public let codex: URL?
    public let schema: URL?

    public init(ardia: URL?, codex: URL?, schema: URL?) {
        self.ardia = ardia
        self.codex = codex
        self.schema = schema
    }

    public static func installed() -> Self {
        let home = FileManager.default.homeDirectoryForCurrentUser
        func find(_ executable: String) -> URL? {
            let dirs = [home.appendingPathComponent(".local/bin"), URL(filePath: "/opt/homebrew/bin"),
                        URL(filePath: "/usr/local/bin"), home.appendingPathComponent("Library/Application Support/Ardia/ProgramsV3/cli/current/bin")]
            return dirs.map { $0.appendingPathComponent(executable) }.first {
                FileManager.default.isExecutableFile(atPath: $0.path)
            }
        }
        return Self(ardia: find("ardia"), codex: find("codex"),
                    schema: Bundle.main.url(forResource: "Groups.schema", withExtension: "json"))
    }
}

public struct Output: Sendable {
    public let status: Int32
    public let data: Data
    public let diagnostic: String
}

enum JobError: Error { case timedOut, tooLarge, unavailable }

/// Launch directly without a shell. Input goes through a pipe, never argv.
/// All blocking I/O is kept off the main actor. Cancellation stops this job only.
final class Job: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var stopped = false
    private var expired = false

    private func stop(timeout: Bool) {
        lock.withLock {
            guard !stopped else { return }
            stopped = true
            expired = timeout
            let id = process.processIdentifier
            guard process.isRunning, id > 0 else { return }
            // Each job leads its own process group, so the programs it started stop with it.
            let group = getpgid(id) == id
            kill(group ? -id : id, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                // The program may be gone while something it started ignores the first signal.
                if group || process.isRunning { kill(group ? -id : id, SIGKILL) }
            }
        }
    }

    func run(_ executable: URL, arguments: [String], input: Data?, timeout: Double) async throws -> Output {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async { [self] in
                    do {
                        let result = try execute(executable, arguments: arguments, input: input, timeout: timeout)
                        continuation.resume(returning: result)
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { self.stop(timeout: false) }
    }

    private func execute(_ executable: URL, arguments: [String], input: Data?, timeout: Double) throws -> Output {
        let stdout = Pipe()
        let stderr = Pipe()
        let stdin = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = URL(filePath: "/")
        let inherited = ProcessInfo.processInfo.environment
        var env = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                   "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
                   "LANG": "en_US.UTF-8", "NO_COLOR": "1"]
        for key in ["TMPDIR", "USER", "LOGNAME", "SSH_AUTH_SOCK_DISABLED", "__CF_USER_TEXT_ENCODING"] {
            env[key] = inherited[key]
        }
        process.environment = env
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = stdin
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            do { try process.run() } catch { throw JobError.unavailable }
        }
        let deadline = DispatchWorkItem { [weak self] in self?.stop(timeout: true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { deadline.cancel() }
        let diagnostics = DiagnosticBuffer()
        let drains = DispatchGroup()
        drains.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { drains.leave() }
            let handle = stderr.fileHandleForReading
            while let data = try? handle.read(upToCount: 8192), !data.isEmpty {
                diagnostics.append(data)
            }
        }
        // A program that quits before reading its input must not take Tabfold down with it.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global(qos: .utility).async {
            defer { try? stdin.fileHandleForWriting.close() }
            if let input { try? stdin.fileHandleForWriting.write(contentsOf: input) }
        }
        let result: Data
        do { result = try collect(stdout.fileHandleForReading.fileDescriptor) }
        catch {
            stop(timeout: false)
            throw error
        }
        process.waitUntilExit()
        _ = drains.wait(timeout: .now() + 1)
        let (cancelled, timedOut) = lock.withLock { (stopped, expired) }
        if timedOut { throw JobError.timedOut }
        if cancelled { throw CancellationError() }
        return Output(status: process.terminationStatus, data: result, diagnostic: diagnostics.text)
    }

    /// Reads until the program closes its output or ends. Something it left running can keep the
    /// pipe open for good, so the end of the program counts as well.
    private func collect(_ pipe: Int32) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        var silence = 0
        var ended: ContinuousClock.Instant?
        while true {
            if ended == nil && !process.isRunning { ended = .now }
            // Its own output is in the pipe by now. Whatever still comes after a second is someone else's.
            if let ended, ContinuousClock.now - ended > .seconds(1) { return result }
            var item = pollfd(fd: pipe, events: Int16(POLLIN), revents: 0)
            let ready = poll(&item, 1, 100)
            if ready == 0 {
                silence = ended == nil ? 0 : silence + 1
                if silence >= 3 { return result }
                continue
            }
            let count = ready < 0 ? -1 : read(pipe, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return result }
            if result.count + count > 24_000_000 { throw JobError.tooLarge }
            result.append(contentsOf: buffer[..<count])
        }
    }
}

private final class DiagnosticBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    func append(_ data: Data) { lock.withLock { bytes = Data((bytes + data).suffix(8192)) } }
    var text: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }
}

public protocol BrowserClient: Sendable {
    func workspace() async throws -> Workspace
    func readiness(_ space: Space) async throws -> Readiness
    func apply(_ operations: [BrowserOperation]) async throws -> Bool
    /// Shows a tab in the browser. True once its window has the focus.
    func focus(_ tab: String) async throws -> Bool
}

public extension BrowserClient {
    func focus(_ tab: String) async throws -> Bool { false }
}

public struct Readiness: Equatable, Sendable {
    /// Why the sidebar shouldn't move under the person right now.
    public enum Block: Sendable { case loading, playing, fullScreen, hidden }
    public var block: Block?
    /// Tabs that shouldn't move now because they're loading or playing, along with the separate ones.
    public var unavailable: Set<String>
    /// Tabs in a container, which has its own sign-ins. They never move.
    public var separate: Set<String>
    public init(_ block: Block? = nil, unavailable: Set<String> = [], separate: Set<String> = []) {
        self.block = block
        self.unavailable = unavailable.union(separate)
        self.separate = separate
    }
}

public struct Ardia: BrowserClient {
    private let tools: Executables?
    private let dataDirectory: URL?

    /// Without explicit tools, each command looks them up again. Installing or updating the CLI
    /// while Tabfold is open then just works. The data folder is for tests on a separate Ardia.
    public init(tools: Executables? = nil, dataDirectory: URL? = nil) {
        self.tools = tools
        self.dataDirectory = dataDirectory
    }

    private func run(_ arguments: [String], data: Data? = nil) async throws -> Output {
        guard let path = (tools ?? .installed()).ardia else {
            throw TabfoldError.unreachable("Tabfold can’t find the Ardia command line tool. Turn on Command Line in Ardia under Settings › Plugins.")
        }
        let place = dataDirectory.map { ["--data-dir", $0.path] } ?? []
        do {
            let result = try await Job().run(path, arguments: place + arguments + ["--json"], input: data, timeout: 8)
            try Task.checkCancellation()
            return result
        } catch let error as JobError {
            switch error {
            case .timedOut: throw TabfoldError.unreachable("Ardia took too long to answer.")
            case .unavailable: throw TabfoldError.unreachable("The Ardia CLI didn’t start.")
            case .tooLarge: throw TabfoldError.unreachable("Ardia returned more data than Tabfold can read.")
            }
        }
    }

    public func workspace() async throws -> Workspace {
        let output = try await run(["tabs"])
        guard output.status == 0 else {
            throw TabfoldError.unreachable("Ardia isn’t answering. Turn on Command Line in Ardia under Settings › Plugins.")
        }
        return try Workspace.decode(output.data)
    }

    public func readiness(_ space: Space) async throws -> Readiness {
        struct Geometry: Decodable { let miniaturized: Bool; let visible: Bool; let pageFullScreen: Bool }
        struct State: Decodable {
            let id: String
            let window: String
            let profile: String
            let active: Bool?
            let loading: Bool
            let playingAudio: Bool
            let container: String?
        }
        async let shape = run(["call", "windows.geometry", "-p", "window=" + space.window])
        async let list = run(["call", "tabs.list", "-p", "window=" + space.window, "-p", "profile=" + space.profile])
        let (geometry, state) = try await (shape, list)
        guard geometry.status == 0, let window = try? JSONDecoder().decode(Geometry.self, from: geometry.data) else {
            throw TabfoldError.unreachable("Ardia couldn’t confirm the window state.")
        }
        guard state.status == 0, let all = try? JSONDecoder().decode([State].self, from: state.data) else {
            throw TabfoldError.unreachable("Ardia couldn’t confirm which tabs are ready.")
        }
        let entries = all.filter { $0.window == space.window && $0.profile == space.profile }
        let ready = Set(entries.filter { !$0.loading && !$0.playingAudio && $0.container == nil }.map(\.id))
        let front = entries.first { $0.active ?? ($0.id == space.active) }
        let block: Readiness.Block? = window.miniaturized || !window.visible ? .hidden : window.pageFullScreen ? .fullScreen
            : front?.playingAudio == true ? .playing : front?.loading == true ? .loading : nil
        let separate = Set(entries.filter { $0.container != nil }.map(\.id))
        return Readiness(block, unavailable: Set(space.tabs.map(\.id)).subtracting(ready), separate: separate)
    }

    public func focus(_ tab: String) async throws -> Bool {
        try await run(["call", "tabs.focus", "-p", "tab=" + tab]).status == 0
    }

    public func apply(_ operations: [BrowserOperation]) async throws -> Bool {
        guard !operations.isEmpty else { return true }
        let result = try await run(["apply"], data: JSONEncoder().encode(operations))
        struct Reply: Decodable { let ok: Bool; let applied: Int }
        guard result.status == 0, let reply = try? JSONDecoder().decode(Reply.self, from: result.data) else { return false }
        return reply.ok && reply.applied == operations.count
    }
}

/// Reaches the models of ChatGPT through the signed-in Codex CLI.
public final class Codex: Sendable {
    private let tools: Executables?
    /// Where Codex keeps its sign-in. Tabfold only checks when it last changed and never reads it.
    private let signIn: URL
    /// The sign-in that ChatGPT turned down, by the time it changed.
    private let refused = Mutex<Date?>(nil)

    public init(tools: Executables? = nil,
                signIn: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/auth.json")) {
        self.tools = tools
        self.signIn = signIn
    }
    private var signedIn: Date? { try? FileManager.default.attributesOfItem(atPath: signIn.path)[.modificationDate] as? Date }

    /// Parts of Codex that sorting tabs has no use for.
    static let switchedOff = ["shell_tool", "shell_snapshot", "hooks", "plugins", "apps", "memories",
                              "computer_use", "browser_use", "in_app_browser"]

    /// Sorting tabs is easy work, so every model does it at its lowest setting.
    static let effort = "low"

    public static func arguments(schema: URL, model: Model = .luna, without retired: Set<String> = []) -> [String] {
        [
            "exec", "--model", model.id, "-c", "model_reasoning_effort=\"\(effort)\"",
            "--ignore-user-config", "--no-subagents", "--ephemeral", "--skip-git-repo-check",
            "--sandbox", "read-only", "-c", "approval_policy=\"never\"", "-c", "web_search=\"disabled\"",
            "-c", "project_doc_max_bytes=0", "-c", "skills.include_instructions=false",
            "-c", "skills.bundled.enabled=false", "-c", "history.persistence=\"none\""
        ] + switchedOff.filter { !retired.contains($0) }.flatMap { ["--disable", $0] } + [
            "--color", "never", "--output-schema", schema.path, "-"
        ]
    }

    /// Codex looks this up on the Mac, without contacting ChatGPT. It doesn't notice when ChatGPT has ended a sign-in,
    /// so after a refusal only a new one counts.
    public func ready() async -> Bool {
        guard let executable = (tools ?? .installed()).codex else { return false }
        if let old = refused.withLock({ $0 }), old == signedIn { return false }
        return (try? await Job().run(executable, arguments: ["login", "status"], input: nil, timeout: 10))?.status == 0
    }

    /// The models this account can use, best first. Codex lists them without using up any of the allowance.
    public func models() async -> [Model] {
        guard let executable = (tools ?? .installed()).codex,
              let output = try? await Job().run(executable, arguments: ["debug", "models"], input: nil, timeout: 10),
              output.status == 0 else { return [] }
        return Self.models(in: output.data)
    }

    /// Leaves out the ones Codex keeps to itself and any that can't run at the lowest setting.
    static func models(in catalog: Data) -> [Model] {
        struct Catalog: Decodable {
            struct Level: Decodable { let effort: String }
            struct Entry: Decodable { let slug: String, visibility: String?, supportedReasoningLevels: [Level]? }
            let models: [Entry]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let entries = (try? decoder.decode(Catalog.self, from: catalog))?.models ?? []
        return entries.filter {
            $0.visibility == "list" && $0.supportedReasoningLevels?.contains { $0.effort == effort } == true
                && $0.slug.wholeMatch(of: /[a-z][a-z0-9._-]*/) != nil
        }.map { Model($0.slug) }
    }

    public func suggest(_ review: Review, by model: Model = .luna, patience: TimeInterval = 90) async throws -> Answer {
        let tools = tools ?? .installed()
        guard let executable = tools.codex else {
            throw TabfoldError.codex("Tabfold can’t find Codex. Install it and sign in with ChatGPT.", wait: 600)
        }
        guard let schema = tools.schema else { throw TabfoldError.problem("The app is missing its grouping schema.") }
        let prompt = try review.prompt()
        var retired: Set<String> = []
        while true {
            let output: Output
            do {
                output = try await Job().run(executable, arguments: Self.arguments(schema: schema, model: model, without: retired),
                                             input: prompt, timeout: patience)
            } catch let error as JobError {
                throw error == .timedOut ? TabfoldError.model("\(model.short) took too long to answer. Your tabs are unchanged.", wait: 600)
                    : TabfoldError.codex("Codex didn’t start. Your tabs are unchanged.", wait: 600)
            }
            try Task.checkCancellation()
            if output.status != 0 {
                // An updated Codex refuses a switch it no longer has, before it contacts ChatGPT.
                if let gone = Self.unknownSwitch(output.diagnostic), retired.insert(gone).inserted { continue }
                let failure = Self.failure(output.diagnostic, status: output.status, model: model)
                if failure == Self.signedOut { refused.withLock { $0 = signedIn } }
                throw failure
            }
            guard output.data.count <= 65536, let answer = try? JSONDecoder().decode(Answer.self, from: output.data) else {
                throw TabfoldError.model("\(model.short) returned an unreadable plan. Your tabs are unchanged.", wait: 600)
            }
            // It works again, so a later outage isn't about the sign-in.
            refused.withLock { $0 = nil }
            return answer
        }
    }

    /// Codex repeats the whole prompt in its log, tab titles included. Only its own error lines count.
    private static func errors(in diagnostic: String) -> [String] {
        diagnostic.split(whereSeparator: \.isNewline).filter { $0.lowercased().hasPrefix("error") }.map(String.init)
    }

    static func unknownSwitch(_ diagnostic: String) -> String? {
        let error = errors(in: diagnostic).joined(separator: "\n").lowercased()
        return switchedOff.first { error.contains("unknown feature flag: \($0)") }
    }

    static let signedOut = TabfoldError.codex("Codex is signed out. Run “codex login” in Terminal.", wait: 600)

    /// When a limit ends, in Codex's words: "try again at 8:59 PM", or with a date if that's on another day.
    static func reset(in error: String, now: Date) -> Date? {
        guard let match = error.firstMatch(of: /(?i)try again at (?:(\w{3}) (\d{1,2})\w{2}, (\d{4}) )?(\d{1,2}):(\d{2})\s?([AP])M/) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        var parts = DateComponents(hour: Int(match.4)! % 12 + (match.6.lowercased() == "p" ? 12 : 0), minute: Int(match.5))
        guard let month = match.1 else { return calendar.nextDate(after: now.addingTimeInterval(-60), matching: parts, matchingPolicy: .nextTime) }
        parts.month = calendar.shortMonthSymbols.firstIndex { $0.lowercased() == month.lowercased() }.map { $0 + 1 }
        parts.day = match.2.flatMap { Int($0) }
        parts.year = match.3.flatMap { Int($0) }
        return calendar.date(from: parts)
    }

    static func failure(_ diagnostic: String, status: Int32, model: Model = .luna, now: Date = Date()) -> TabfoldError {
        let errors = errors(in: diagnostic), text = errors.joined(separator: "\n").lowercased()
        func mentions(_ phrases: String...) -> Bool { phrases.contains(where: text.contains) }
        if mentions("usage limit", "rate limit", "quota", "too many requests", "status 429", "out of credits", "spend cap", "spend limit") {
            // A minute more, because Codex leaves out the seconds.
            let wait = reset(in: errors.joined(separator: "\n"), now: now).map { min(max(60, $0.timeIntervalSince(now) + 60), Memory.longestPause) } ?? 3600
            // Most models share an allowance and some have their own, so another one may still work.
            return .model("\(mentions("usage limit for") ? model.name : "ChatGPT") reached a usage limit.", wait: wait)
        }
        if mentions("not logged in", "codex login", "unauthorized", "status 401", "sign in again", "log in again") { return signedOut }
        if mentions("newer version of codex") {
            return .model("This version of Codex is too old for \(model.name). Update Codex, then click Organize Now.", wait: 3600)
        }
        if mentions("upgrade to plus") {
            return .codex("Your ChatGPT plan doesn’t include Codex, which Tabfold needs to reach \(model.short).", wait: 3600)
        }
        if mentions("capacity", "high demand", "overloaded", "status 500", "status 502", "status 503", "status 504") {
            return .model("ChatGPT is too busy right now. Your tabs are unchanged.", wait: 600)
        }
        if mentions("not supported", "not available", "does not exist", "model_not_found") {
            return .model("\(model.name) is unavailable. Pick another model in Settings.", wait: 3600)
        }
        if mentions("stream disconnected", "error sending request", "connection", "network", "dns", "timed out") {
            return .codex("Codex couldn’t reach ChatGPT. Check your internet connection.", wait: 300)
        }
        // Codex's own words say more than a number.
        let words = Privacy.trim((errors.last ?? "").replacing(/(?i)^error:?\s*/, with: ""), limit: 120)
        return .model(words.isEmpty ? "Codex stopped with an error (exit \(status)). Your tabs are unchanged."
            : "Codex stopped and said “\(words)”. Your tabs are unchanged.", wait: 600)
    }
}
