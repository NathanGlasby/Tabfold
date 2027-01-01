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
final class Job: Sendable {
    private let cancelled = Atomic<Bool>(false)

    func run(_ executable: URL, arguments: [String], input: Data?, timeout: Double) async throws -> Output {
        guard timeout.isFinite, timeout > 0 else { throw JobError.timedOut }
        return try await run(executable, arguments: arguments, input: input, deadline: .now() + timeout)
    }

    func run(_ executable: URL, arguments: [String], input: Data?, deadline: DispatchTime,
             limit: Int = 24_000_000) async throws -> Output {
        try Task.checkCancellation()
        let result: Result<Output, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async { [self] in
                    continuation.resume(returning: Result {
                        try execute(executable, arguments: arguments, input: input ?? Data(), deadline: deadline, limit: limit)
                    })
                }
            }
        } onCancel: { cancelled.store(true, ordering: .relaxed) }
        // Cancellation also wins if it arrived during cleanup after a timeout or a failed launch.
        try Task.checkCancellation()
        return try result.get()
    }

    private func check(_ deadline: DispatchTime) throws {
        if cancelled.load(ordering: .relaxed) { throw CancellationError() }
        if DispatchTime.now() >= deadline { throw JobError.timedOut }
    }

    private func execute(_ executable: URL, arguments: [String], input: Data, deadline: DispatchTime, limit: Int) throws -> Output {
        try check(deadline)
        let process = Process()
        let stdout = Pipe(), stderr = Pipe(), stdin = Pipe()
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
        let handles = [stdout.fileHandleForReading, stderr.fileHandleForReading, stdin.fileHandleForWriting]
        defer { for handle in handles { try? handle.close() } }
        for handle in handles {
            let fd = handle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw JobError.unavailable }
        }
        // The helper may quit without reading the prompt.
        guard fcntl(handles[2].fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw JobError.unavailable }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try check(deadline)
        do { try process.run() } catch { throw JobError.unavailable }
        let pid = process.processIdentifier
        let group = pid > 0 && getpgid(pid) == pid
        do {
            return try collect(process, exited: exited, handles: handles, input: input, deadline: deadline, limit: limit)
        } catch {
            // Only signal a whole group if this job was its leader. A child may ignore TERM even after its parent exits.
            let target = group ? -pid : pid
            if pid > 0, group || process.isRunning, kill(target, SIGTERM) == 0 {
                let grace = DispatchTime.now() + .milliseconds(150)
                while (group || process.isRunning) && kill(target, 0) == 0 {
                    if DispatchTime.now() >= grace {
                        kill(target, SIGKILL)
                        if process.isRunning { _ = exited.wait(timeout: .now() + .milliseconds(50)) }
                        break
                    }
                    usleep(5_000)
                }
            }
            throw error
        }
    }

    /// Poll all three pipes together. A child can inherit any of them and keep it open after the command exits.
    private func collect(_ process: Process, exited: DispatchSemaphore, handles: [FileHandle], input: Data,
                         deadline: DispatchTime, limit: Int) throws -> Output {
        var pipes = handles.map { pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        pipes[2].events = Int16(POLLOUT)
        var sent = 0
        var result = Data(), diagnostics = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var ended: DispatchTime?
        while true {
            try check(deadline)
            if ended == nil, !process.isRunning { ended = .now() }
            if pipes[2].fd >= 0, sent == input.count || ended != nil {
                try? handles[2].close()
                pipes[2].fd = -1
            }
            // Drain the command's buffered bytes. Don't follow a descendant that keeps writing.
            if let ended, DispatchTime.now() >= ended + .milliseconds(50) { break }
            if pipes.allSatisfy({ $0.fd < 0 }) {
                if ended != nil { break }
                _ = exited.wait(timeout: min(deadline, .now() + .milliseconds(50)))
                continue
            }
            let now = DispatchTime.now()
            let remaining = deadline > now ? deadline.uptimeNanoseconds - now.uptimeNanoseconds : 0
            let wait = Int32(min(50, remaining / 1_000_000 + 1))
            let ready = poll(&pipes, 3, ended == nil ? wait : 0)
            if ready < 0 && errno == EINTR { continue }
            guard ready >= 0 else { throw JobError.unavailable }
            if ready == 0, ended != nil { break }
            for index in 0...1 where pipes[index].revents != 0 {
                let count = read(pipes[index].fd, &buffer, buffer.count)
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                guard count >= 0 else { throw JobError.unavailable }
                if count == 0 { pipes[index].fd = -1; continue }
                if index == 0 {
                    guard result.count + count <= limit else { throw JobError.tooLarge }
                    result.append(contentsOf: buffer[..<count])
                } else {
                    diagnostics.append(contentsOf: buffer[..<count])
                    // A line cut in the middle must not be mistaken for a standalone CLI error.
                    if diagnostics.count > 8192 { diagnostics = Data("...".utf8) + diagnostics.suffix(8189) }
                }
            }
            if pipes[2].fd >= 0, pipes[2].revents != 0 {
                // A cancellation can arrive while the input pipe is full.
                try check(deadline)
                let count = input.withUnsafeBytes { bytes in
                    guard let base = bytes.baseAddress else { return 0 }
                    return write(pipes[2].fd, base + sent, min(input.count - sent, buffer.count))
                }
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                if count < 0, errno == EPIPE { sent = input.count; continue }
                guard count > 0 else { throw JobError.unavailable }
                sent += count
            }
        }
        return Output(status: process.terminationStatus, data: result, diagnostic: String(decoding: diagnostics, as: UTF8.self))
    }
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
    /// Tabs that shouldn't move now because they're busy, separate or missing.
    public var unavailable: Set<String>
    public var busyMembers: Set<String> = []
    /// Tabs in a container, which has its own sign-ins. They never move.
    public var separate: Set<String>
    /// Present in the sidebar but absent from the more recent per-window tab list.
    /// Unlike a playing tab, we can't even confirm its container or window.
    public var missing: Set<String>
    public init(_ block: Block? = nil, unavailable: Set<String> = [], separate: Set<String> = [], missing: Set<String> = []) {
        self.block = block
        self.unavailable = unavailable.union(separate).union(missing)
        self.separate = separate
        self.missing = missing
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
        async let shape = run(["call", "windows.geometry", "-p", "window=" + space.window])
        async let list = run(["call", "tabs.list", "-p", "window=" + space.window, "-p", "profile=" + space.profile])
        return try await Self.readiness(space, geometry: shape, state: list)
    }

    static func readiness(_ space: Space, geometry: Output, state: Output) throws -> Readiness {
        struct Geometry: Decodable { let miniaturized: Bool; let visible: Bool; let pageFullScreen: Bool }
        struct State: Decodable {
            let id: String
            let window: String
            let profile: String
            let active: Bool?
            let loading: Bool?
            let playingAudio: Bool?
            let container: String?
        }
        guard geometry.status == 0, let window = try? JSONDecoder().decode(Geometry.self, from: geometry.data) else {
            throw TabfoldError.unreachable("Ardia couldn’t confirm the window state.")
        }
        let unknown = TabfoldError.unreachable("Ardia couldn’t confirm which tabs are ready.")
        guard state.status == 0, let all = try? JSONDecoder().decode([State].self, from: state.data) else { throw unknown }
        var unavailable = Set(space.tabs.map(\.id)), separate = Set<String>(), seen = Set<String>()
        var busyMembers = space.memberIDs
        var active: State?, previous: State?
        for tab in all where tab.window == space.window && tab.profile == space.profile {
            guard !tab.id.isEmpty, seen.insert(tab.id).inserted else { throw unknown }
            if tab.active == true {
                guard active == nil else { throw unknown }
                active = tab
            } else if tab.active == nil, tab.id == space.active { previous = tab }
            if tab.container != nil { separate.insert(tab.id) }
            else if tab.loading == false, tab.playingAudio == false {
                unavailable.remove(tab.id)
                busyMembers.remove(tab.id)
            }
        }
        // Older replies can omit the active flag. An explicit selection always wins over the earlier snapshot.
        guard let front = active ?? previous, let playing = front.playingAudio, let loading = front.loading else { throw unknown }
        if front.id != space.active { unavailable.insert(front.id) }
        let block: Readiness.Block? = window.miniaturized || !window.visible ? .hidden : window.pageFullScreen ? .fullScreen
            : playing ? .playing : loading ? .loading : nil
        let missing = space.memberIDs.union(space.tabs.map(\.id)).subtracting(seen)
        var result = Readiness(block, unavailable: unavailable, separate: separate, missing: missing)
        result.busyMembers = busyMembers
        return result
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
    private static let answerLimit = 65_536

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

    private static func validModel(_ id: String) -> Bool {
        id != Model.apple.id && id.wholeMatch(of: /[a-z][a-z0-9._-]*/) != nil
    }

    /// Missing information disqualifies that entry, without hiding unrelated models.
    static func models(in catalog: Data) -> [Model] {
        struct Item<Value: Decodable>: Decodable {
            let value: Value?
            init(from decoder: Decoder) { value = try? Value(from: decoder) }
        }
        struct Catalog: Decodable {
            struct Level: Decodable { let effort: String }
            struct Entry: Decodable { let slug: String, visibility: String, supportedReasoningLevels: [Item<Level>] }
            let models: [Item<Entry>]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let entries = (try? decoder.decode(Catalog.self, from: catalog))?.models ?? []
        var seen = Set<String>()
        return entries.compactMap { item in
            guard let entry = item.value, entry.visibility == "list", validModel(entry.slug),
                  entry.supportedReasoningLevels.contains(where: { $0.value?.effort == effort }),
                  seen.insert(entry.slug).inserted else { return nil }
            return Model(entry.slug)
        }
    }

    public func suggest(_ review: Review, by model: Model = .luna, patience: TimeInterval = 90) async throws -> Answer {
        try await suggest(review, by: model, patience: patience) { executable, arguments, input, deadline in
            try await Job().run(executable, arguments: arguments, input: input, deadline: deadline, limit: Self.answerLimit)
        }
    }

    func suggest(_ review: Review, by model: Model, patience: TimeInterval,
                 run: (URL, [String], Data, DispatchTime) async throws -> Output) async throws -> Answer {
        try Task.checkCancellation()
        guard Self.validModel(model.id) else {
            throw TabfoldError.model("Codex can’t use that model. Pick another model in Settings.", wait: 3600)
        }
        let tools = tools ?? .installed()
        guard let executable = tools.codex else {
            throw TabfoldError.codex("Tabfold can’t find Codex. Install it and sign in with ChatGPT.", wait: 600)
        }
        guard let schema = tools.schema else { throw TabfoldError.problem("The app is missing its grouping schema.") }
        let timeout = TabfoldError.model("\(model.short) took too long to answer. Your tabs are unchanged.", wait: 600)
        let unreadable = TabfoldError.model("\(model.short) returned an unreadable plan. Your tabs are unchanged.", wait: 600)
        guard patience.isFinite, patience > 0 else { throw timeout }
        let deadline = DispatchTime.now() + patience
        let prompt = try review.prompt()
        var retired: Set<String> = []
        while true {
            let output: Output
            do {
                output = try await run(executable, Self.arguments(schema: schema, model: model, without: retired), prompt, deadline)
            } catch let error as JobError {
                switch error {
                case .timedOut: throw timeout
                case .tooLarge: throw unreadable
                case .unavailable: throw TabfoldError.codex("Codex didn’t start. Your tabs are unchanged.", wait: 600)
                }
            }
            try Task.checkCancellation()
            if output.status != 0 {
                // An updated Codex refuses a switch it no longer has, before it contacts ChatGPT.
                if output.data.isEmpty, let gone = Self.unknownSwitch(output.diagnostic), retired.insert(gone).inserted { continue }
                let failure = Self.failure(output.diagnostic, status: output.status, model: model)
                if failure == Self.signedOut { refused.withLock { $0 = signedIn } }
                throw failure
            }
            guard output.data.count <= Self.answerLimit,
                  let answer = try? JSONDecoder().decode(Answer.self, from: output.data) else { throw unreadable }
            // It works again, so a later outage isn't about the sign-in.
            refused.withLock { $0 = nil }
            return answer
        }
    }

    /// Unicode line separators can occur inside a JSON title. Only CLI output lines count.
    private static func errors(in diagnostic: String) -> [String] {
        diagnostic.split { $0 == "\n" || $0 == "\r\n" }
            .filter { $0.lowercased().hasPrefix("error:") }.map(String.init)
    }

    static func unknownSwitch(_ diagnostic: String) -> String? {
        let line = diagnostic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = line.wholeMatch(of: /(?i:error: unknown feature flag: )([a-z_]+)/) else { return nil }
        return switchedOff.first { $0 == match.1 }
    }

    static let signedOut = TabfoldError.codex("Codex is signed out. Run “codex login” in Terminal.", wait: 600)

    /// When a limit ends, in Codex's words: "try again at 8:59 PM", or with a date if that's on another day.
    static func reset(in error: String, now: Date) -> Date? {
        let pattern = /(?i)try again at (?:([a-z]{3}) ([0-9]{1,2})(st|nd|rd|th), ([0-9]{4}) )?([0-9]{1,2}):([0-9]{2})\s?([AP])M\b/
        guard let match = error.firstMatch(of: pattern), let hour = Int(match.5), (1...12).contains(hour),
              let minute = Int(match.6), (0...59).contains(minute) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        var parts = DateComponents(hour: hour % 12 + (match.7.lowercased() == "p" ? 12 : 0), minute: minute)
        guard let name = match.1 else { return calendar.nextDate(after: now.addingTimeInterval(-60), matching: parts, matchingPolicy: .nextTime) }
        guard let month = calendar.shortMonthSymbols.firstIndex(where: { $0.lowercased() == name.lowercased() }),
              let day = match.2.flatMap({ Int($0) }), let year = match.4.flatMap({ Int($0) }), year > 0 else { return nil }
        let suffix = switch day {
        case 1, 21, 31: "st"
        case 2, 22: "nd"
        case 3, 23: "rd"
        default: "th"
        }
        parts.month = month + 1
        parts.day = day
        parts.year = year
        guard match.3?.lowercased() == suffix, parts.isValidDate(in: calendar) else { return nil }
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
        if mentions("unexpected argument", "unrecognized option", "unknown option") {
            return .codex("Codex doesn’t recognize a command option. Update Codex, then try again.", wait: 3600)
        }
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
        // Activity keeps these messages. Even a short diagnostic can contain a private title.
        if mentions("unknown feature flag:") {
            return .codex("Codex doesn’t recognize a feature flag. Update Codex, then try again.", wait: 600)
        }
        return .model("Codex stopped with an error (exit \(status)). Your tabs are unchanged.", wait: 600)
    }
}
