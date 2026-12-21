import Foundation
import Darwin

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

/// Launch directly without a shell. Input goes through a pipe, never argv.
/// All blocking I/O is kept off the main actor. Cancellation stops this job only.
private final class Job: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var stopped = false
    private var expired = false

    private func stop(timeout: Bool) {
        lock.withLock {
            stopped = true
            expired = timeout
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                lock.withLock {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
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
            try process.run()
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
        DispatchQueue.global(qos: .utility).async {
            defer { try? stdin.fileHandleForWriting.close() }
            if let input { try? stdin.fileHandleForWriting.write(contentsOf: input) }
        }
        var result = Data()
        let reader = stdout.fileHandleForReading
        while let data = try reader.read(upToCount: 65536), !data.isEmpty {
            if result.count + data.count > 24_000_000 {
                stop(timeout: false)
                throw TabfoldError.problem("The browser returned too much data. Nothing was changed.")
            }
            result.append(data)
        }
        process.waitUntilExit()
        _ = drains.wait(timeout: .now() + 1)
        let (cancelled, timedOut) = lock.withLock { (stopped, expired) }
        if timedOut { throw TabfoldError.problem("\(executable.lastPathComponent) took too long to respond.") }
        if cancelled { throw CancellationError() }
        return Output(status: process.terminationStatus, data: result, diagnostic: diagnostics.text)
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
}

public struct Readiness: Equatable, Sendable {
    public var blocked: Bool
    public var unavailable: Set<String>
    public init(blocked: Bool = false, unavailable: Set<String> = []) {
        self.blocked = blocked
        self.unavailable = unavailable
    }
}

public struct Ardia: BrowserClient {
    public var tools: Executables
    public init(tools: Executables = .installed()) { self.tools = tools }

    private func run(_ arguments: [String], data: Data? = nil) async throws -> Output {
        guard let path = tools.ardia else { throw TabfoldError.problem("Install the Ardia CLI to connect your tabs.") }
        let result = try await Job().run(path, arguments: arguments + ["--json"], input: data, timeout: 8)
        try Task.checkCancellation()
        return result
    }

    public func workspace() async throws -> Workspace {
        let output = try await run(["tabs"])
        guard output.status == 0 else { throw TabfoldError.problem("Open Ardia and check that CLI control is on.") }
        return try Workspace.decode(output.data)
    }

    public func readiness(_ space: Space) async throws -> Readiness {
        struct Geometry: Decodable { let miniaturized: Bool; let visible: Bool; let pageFullScreen: Bool }
        struct State: Decodable {
            let id: String
            let window: String
            let profile: String
            let loading: Bool
            let playingAudio: Bool
            let container: String?
        }
        let geometry = try await run(["call", "windows.geometry", "-p", "window=" + space.window])
        guard geometry.status == 0, let g = try? JSONDecoder().decode(Geometry.self, from: geometry.data) else {
            throw TabfoldError.problem("Ardia couldn't confirm the window state.")
        }
        if g.miniaturized || !g.visible || g.pageFullScreen { return Readiness(blocked: true) }
        let state = try await run(["call", "tabs.list"])
        guard state.status == 0, let all = try? JSONDecoder().decode([State].self, from: state.data) else {
            throw TabfoldError.problem("Ardia couldn't confirm which tabs are ready.")
        }
        let entries = all.filter { $0.window == space.window && $0.profile == space.profile }
        let ready = Set(entries.filter { !$0.loading && !$0.playingAudio && $0.container == nil }.map(\.id))
        let blocked = entries.contains { $0.id == space.active && ($0.playingAudio || $0.loading) }
        return Readiness(blocked: blocked, unavailable: Set(space.tabs.map(\.id)).subtracting(ready))
    }

    public func apply(_ operations: [BrowserOperation]) async throws -> Bool {
        guard !operations.isEmpty else { return true }
        let result = try await run(["apply"], data: JSONEncoder().encode(operations))
        struct Reply: Decodable { let ok: Bool; let applied: Int }
        guard result.status == 0, let reply = try? JSONDecoder().decode(Reply.self, from: result.data) else { return false }
        return reply.ok && reply.applied == operations.count
    }
}

public protocol Classifier: Sendable {
    func suggest(_ review: Review) async throws -> Answer
}

public struct Luna: Classifier {
    public var tools: Executables
    public init(tools: Executables = .installed()) { self.tools = tools }

    public static func arguments(schema: URL) -> [String] {
        [
            "exec", "--model", "gpt-6-luna", "-c", "model_reasoning_effort=\"low\"",
            "--ignore-user-config", "--no-subagents", "--ephemeral", "--skip-git-repo-check",
            "--sandbox", "read-only", "-c", "approval_policy=\"never\"", "-c", "web_search=\"disabled\"",
            "-c", "project_doc_max_bytes=0", "-c", "skills.include_instructions=false",
            "-c", "skills.bundled.enabled=false", "-c", "history.persistence=\"none\"",
            "--disable", "shell_tool", "--disable", "shell_snapshot", "--disable", "hooks",
            "--disable", "plugins", "--disable", "apps", "--disable", "memories",
            "--disable", "computer_use", "--disable", "browser_use", "--disable", "in_app_browser",
            "--color", "never", "--output-schema", schema.path, "-"
        ]
    }

    public func suggest(_ review: Review) async throws -> Answer {
        guard let executable = tools.codex else { throw TabfoldError.problem("Install Codex and sign in with ChatGPT.") }
        guard let schema = tools.schema else { throw TabfoldError.problem("The app is missing its grouping schema.") }
        let output = try await Job().run(executable, arguments: Self.arguments(schema: schema),
                                         input: review.prompt(), timeout: 90)
        try Task.checkCancellation()
        guard output.status == 0 else {
            let error = output.diagnostic.lowercased()
            if error.contains("usage limit") || error.contains("rate limit") {
                throw TabfoldError.problem("ChatGPT reached a usage limit. Tabfold will wait.")
            }
            if error.contains("unauthorized") || error.contains("sign in") || error.contains("login") {
                throw TabfoldError.problem("Sign in to ChatGPT with codex login.")
            }
            if error.contains("not supported") || error.contains("not available") {
                throw TabfoldError.problem("GPT-6 Luna is unavailable. No other model was used.")
            }
            throw TabfoldError.problem("Codex couldn't reach Luna (exit \(output.status)). Your tabs are unchanged.")
        }
        guard output.data.count <= 65536, let answer = try? JSONDecoder().decode(Answer.self, from: output.data) else {
            throw TabfoldError.problem("Luna returned an unreadable plan. Your tabs are unchanged.")
        }
        return answer
    }
}
