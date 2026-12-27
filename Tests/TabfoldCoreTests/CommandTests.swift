import Foundation
import Testing
@testable import TabfoldCore

@Suite("Helper programs")
struct CommandTests {
    private func shell(_ script: String, input: Data? = nil, timeout: Double = 5) async throws -> Output {
        try await Job().run(URL(filePath: "/bin/sh"), arguments: ["-c", script], input: input, timeout: timeout)
    }
    private func text(_ output: Output) -> String {
        String(decoding: output.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// A folder with an executable script in it, removed again afterwards.
    @discardableResult
    private func with<T>(script: String, _ body: (URL) async throws -> T) async throws -> T {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("tabfold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: place) }
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let file = place.appendingPathComponent("tool")
        try Data(("#!/bin/sh\nhere=\"\(place.path)\"\n" + script).utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return try await body(file)
    }

    @Test func passesInputAndReportsTheResult() async throws {
        let output = try await shell("cat; echo problem >&2; exit 3", input: Data("hello".utf8))
        #expect(text(output) == "hello" && output.status == 3)
        #expect(output.diagnostic == "problem\n")
        let large = try await shell("head -c 3000000 /dev/zero")
        #expect(large.data.count == 3_000_000)
    }

    @Test func aProgramThatIgnoresItsInputDoesNoHarm() async throws {
        let output = try await shell("exit 0", input: Data(count: 2_000_000))
        #expect(output.status == 0)
    }

    /// 1.1 waited for the leftover program here, however long that took.
    @Test func aLeftoverProgramDoesntHoldUpTheAnswer() async throws {
        let start = ContinuousClock.now
        let output = try await shell("sleep 6 & echo done", timeout: 5)
        #expect(text(output) == "done")
        #expect(ContinuousClock.now - start < .seconds(3))
        // Not even if that one keeps talking.
        let chatty = try await shell("(while echo more; do sleep 0.05; done) & echo done", timeout: 5)
        #expect(text(chatty).contains("done") && chatty.status == 0)
        #expect(ContinuousClock.now - start < .seconds(6))
    }

    @Test func aTimeoutStopsTheProgramAndWhatItStarted() async throws {
        let start = ContinuousClock.now
        let marker = "31\(Int.random(in: 100_000...999_999))"
        await #expect(throws: JobError.timedOut) { try await shell("sleep \(marker) & sleep \(marker)", timeout: 0.4) }
        #expect(ContinuousClock.now - start < .seconds(4))
        let left = try await shell("ps -axo command | grep -c '[s]leep \(marker)'")
        #expect(text(left) == "0")
    }

    /// Either the program itself ignores the signal, or only something it has started.
    @Test(arguments: ["trap '' TERM; sleep # & sleep #", "(trap '' TERM; sleep #) & wait"])
    func whateverIgnoresTheSignalIsStoppedAnyway(_ script: String) async throws {
        let marker = "32\(Int.random(in: 100_000...999_999))"
        await #expect(throws: JobError.timedOut) { try await shell(script.replacing("#", with: marker), timeout: 0.3) }
        func left() async throws -> String { text(try await shell("ps -axo command | grep -c '[s]leep \(marker)'")) }
        for _ in 0..<25 where try await left() != "0" { try await Task.sleep(for: .milliseconds(200)) }
        #expect(try await left() == "0")
    }

    @Test func cancellingStopsTheProgram() async throws {
        let start = ContinuousClock.now
        let task = Task { try await shell("sleep 20") }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(4))
    }

    // MARK: Codex

    /// Codex logs the whole prompt. A tab called "Sign in to GitHub" once read as a signed-out Codex.
    @Test func onlyCodexsOwnErrorsCount() {
        func message(_ log: String) -> String { Codex.failure(log, status: 1).localizedDescription }
        let prompt = "user\nData:\n{\"tabs\":[{\"title\":\"Sign in to GitHub · unauthorized · usage limit\"}]}\n"
        #expect(message(prompt + "ERROR: stream disconnected before completion").contains("internet"))
        #expect(message(prompt).contains("stopped with an error"))
        #expect(message("Error: Not logged in. Run `codex login` or set CODEX_API_KEY.").contains("signed out"))
        #expect(message(prompt + "ERROR: You've hit your usage limit. Try again at 3:05 PM.").contains("usage limit"))
        #expect(message("ERROR: unexpected status 401 Unauthorized: token expired").contains("signed out"))
        #expect(message("ERROR: The 'gpt-6-luna' model is not supported when using Codex with a ChatGPT account.").contains("unavailable"))
        #expect(Codex.failure("ERROR: rate limit", status: 1).wait == 3600)
    }

    /// The menu says when automatic checks start again. That used to be an hour later, whatever ChatGPT had said.
    @Test func aLimitLastsAsLongAsCodexSays() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 20, minute: 24)))
        let words = "ERROR: You’ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/settings/usage to purchase more credits or try again at "
        let minutes: [(String, Double)] = [
            ("8:59 PM.", 36), ("12:24 AM.", 241), ("8:24 PM.", 1), ("Dec 27th, 2026 12:10 AM.", 227),
            // Much later, or nothing Tabfold understands. Then it looks now and then.
            ("Dec 31st, 2026 9:00 AM.", 360), ("Jan 2nd, 2027 9:00 AM.", 360), ("noon.", 60),
        ]
        for (end, wait) in minutes {
            let failure = Codex.failure(words + end, status: 1, now: now)
            #expect(failure == .model("ChatGPT reached a usage limit.", wait: wait * 60), "\(end)")
        }
        // Some models have an allowance of their own.
        let single = Codex.failure("ERROR: You've hit your usage limit for GPT-6.3-Astra. Switch to another model now, or try again later.",
                                   status: 1, model: Model("gpt-6.3-astra"))
        #expect(single == .model("GPT-6.3 Astra reached a usage limit.", wait: 3600))
    }

    @Test func everyKnownProblemHasItsOwnWords() {
        let limit = "usage limit", signedOut = "Run “codex login” in Terminal", busy = "too busy", offline = "internet connection"
        for (error, words, wait) in [
            ("You've hit your usage limit. Upgrade to Pro, or try again later.", limit, 3600.0),
            ("exceeded retry limit, last status: 429 Too Many Requests", limit, 3600),
            ("Your workspace is out of credits. Add credits to continue.", limit, 3600),
            ("Your access token could not be refreshed. Please log out and sign in again.", signedOut, 600),
            ("unexpected status 401 Unauthorized: Your session has ended. Please log in again.", signedOut, 600),
            ("The 'gpt-6-luna' model requires a newer version of Codex. Please upgrade to the latest app or CLI and try again.", "too old", 3600),
            ("To use Codex with your ChatGPT plan, upgrade to Plus.", "plan doesn’t include Codex", 3600),
            ("Selected model is at capacity. Please try a different model.", busy, 600),
            ("We're currently experiencing high demand, which may cause temporary errors.", busy, 600),
            ("unexpected status 503 Service Unavailable", busy, 600),
            ("The 'gpt-6-luna' model is not supported when using Codex with a ChatGPT account.", "Pick another model in Settings", 3600),
            ("stream disconnected before completion: error sending request for url", offline, 300),
            ("failed to lookup address information: dns error", offline, 300),
            ("something new", "said “something new”", 600)] {
            let failure = Codex.failure("ERROR: " + error, status: 1)
            #expect(failure.localizedDescription.contains(words), "\(error) became “\(failure.localizedDescription)”")
            #expect(failure.wait == wait, "\(error)")
            // Another model can't sign the person in or bring the internet back.
            #expect(failure.isAboutCodex == [signedOut, offline, "plan doesn’t include Codex"].contains(words), "\(error)")
        }
        #expect(Codex.failure("ERROR: The model is not available", status: 1, model: Model("gpt-6.2-sol")).localizedDescription.hasPrefix("GPT-6.2 Sol is"))
    }

    /// Codex says it's signed in even after ChatGPT has ended that. Then only a new sign-in counts.
    @Test func afterARefusalOnlyANewSignInCounts() async throws {
        try await with(script: """
        [ "$*" = 'login status' ] && exit 0
        echo 'ERROR: unexpected status 401 Unauthorized: Please log in again.' >&2; exit 1
        """) { (tool: URL) async throws -> Void in
            let signIn = tool.deletingLastPathComponent().appendingPathComponent("auth.json")
            try Data("{}".utf8).write(to: signIn)
            let luna = Codex(tools: Executables(ardia: nil, codex: tool, schema: URL(filePath: "/tmp/schema.json")), signIn: signIn)
            #expect(await luna.ready())
            await #expect(throws: Codex.signedOut) { try await luna.suggest(sample()) }
            #expect(await !luna.ready())
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: signIn.path)
            #expect(await luna.ready())
        }
    }

    /// Sometimes the next request works without a new sign-in. A short outage after that isn't about the sign-in anymore.
    @Test func aRefusalIsForgottenOnceLunaWorksAgain() async throws {
        try await with(script: """
        [ "$*" = 'login status' ] && exit 0
        case $(cat "$here/state") in
        refused) echo 'ERROR: unexpected status 401 Unauthorized: Please log in again.' >&2; exit 1;;
        works) echo '{"groups":[]}';;
        *) echo 'ERROR: error sending request for url' >&2; exit 1;;
        esac
        """) { (tool: URL) async throws -> Void in
            let folder = tool.deletingLastPathComponent(), signIn = folder.appendingPathComponent("auth.json")
            try Data("{}".utf8).write(to: signIn)
            let luna = Codex(tools: Executables(ardia: nil, codex: tool, schema: URL(filePath: "/tmp/schema.json")), signIn: signIn)
            for (state, ready) in [("offline", true), ("refused", false), ("offline", false), ("works", true), ("offline", true)] {
                try Data(state.utf8).write(to: folder.appendingPathComponent("state"))
                do {
                    _ = try await luna.suggest(sample())
                    #expect(state == "works")
                } catch { #expect(state != "works") }
                #expect(await luna.ready() == ready, "\(state)")
            }
        }
    }

    @Test func codexKnowsWhetherItIsSignedIn() async throws {
        for (status, expected) in [(0, true), (1, false)] {
            try await with(script: "[ \"$*\" = 'login status' ] || exit 7\nexit \(status)") { (tool: URL) async throws -> Void in
                #expect(await Codex(tools: Executables(ardia: nil, codex: tool, schema: nil)).ready() == expected)
            }
        }
        #expect(await !Codex(tools: Executables(ardia: nil, codex: nil, schema: nil)).ready())
    }

    private func sample() -> Review {
        let live = space(2)
        return Review(space: live, tabs: live.tabs, fresh: [], trigger: .manual, shareTitles: true)
    }

    /// Luna sorts a list. She gets no tools, no web and no other files for that, and Codex keeps no record of it.
    @Test func lunaGetsNothingButTheList() {
        let list = Codex.arguments(schema: URL(filePath: "/tmp/schema.json"))
        func values(_ flag: String) -> Set<String> { Set(list.indices.filter { list[$0] == flag }.map { list[$0 + 1] }) }
        #expect(values("--model") == ["gpt-6-luna"] && values("--sandbox") == ["read-only"])
        #expect(Set(list).isSuperset(of: ["--ephemeral", "--ignore-user-config", "--no-subagents"]))
        #expect(values("-c").isSuperset(of: ["model_reasoning_effort=\"low\"", "approval_policy=\"never\"", "web_search=\"disabled\"",
                                             "project_doc_max_bytes=0", "history.persistence=\"none\""]))
        #expect(values("--disable").isSuperset(of: ["shell_tool", "browser_use", "in_app_browser", "computer_use", "plugins", "apps", "memories"]))
        // The list goes through a pipe. Other programs on this Mac could read it from the arguments.
        #expect(list.last == "-")
    }

    @Test func aRetiredSwitchIsLeftOut() async throws {
        let schema = URL(filePath: "/tmp/schema.json")
        let all = Codex.arguments(schema: schema)
        #expect(all.filter { $0 == "--disable" }.count == Codex.switchedOff.count)
        #expect(!Codex.arguments(schema: schema, without: ["hooks"]).contains("hooks"))
        #expect(all.contains("gpt-6-luna") && all.contains("model_reasoning_effort=\"low\"") && all.contains("--no-subagents"))
        try await with(script: """
        for a in "$@"; do case "$a" in hooks|memories) echo "Error: Unknown feature flag: $a" >&2; exit 1;; esac; done
        cat > "$here/prompt"; echo x >> "$here/runs"
        echo '{"groups":[{"name":"Docs","tabs":[1,2],"icon":"reading"}]}'
        """) { (tool: URL) async throws -> Void in
            let luna = Codex(tools: Executables(ardia: nil, codex: tool, schema: schema))
            #expect(try await luna.suggest(sample()).groups.map(\.name) == ["Docs"])
            let folder = tool.deletingLastPathComponent()
            #expect(try String(contentsOf: folder.appendingPathComponent("runs"), encoding: .utf8) == "x\n")
            #expect(try String(contentsOf: folder.appendingPathComponent("prompt"), encoding: .utf8).contains("site1.example"))
        }
    }

    @Test func lunaExplainsWhatWentWrong() async throws {
        for (script, expected) in [("echo 'Error: Not logged in.' >&2; exit 1", "signed out"), ("echo nonsense", "unreadable"),
                                   ("echo 'Error: Unknown feature flag: something_else' >&2; exit 1", "said “Unknown feature flag: something_else”"),
                                   ("exit 4", "exit 4")] {
            try await with(script: script) { (tool: URL) async throws -> Void in
                let luna = Codex(tools: Executables(ardia: nil, codex: tool, schema: URL(filePath: "/tmp/schema.json")))
                do { _ = try await luna.suggest(sample()); Issue.record("should have failed") }
                catch { #expect(error.localizedDescription.contains(expected)) }
            }
        }
        await #expect(throws: TabfoldError.self) {
            try await Codex(tools: Executables(ardia: nil, codex: nil, schema: nil)).suggest(sample())
        }
    }

    // MARK: Ardia

    @Test func readinessNamesTheReason() async throws {
        func state(geometry: String = #"{"miniaturized":false,"visible":true,"pageFullScreen":false}"#,
                   front: String = #""loading":false,"playingAudio":false"#) async throws -> Readiness {
            try await with(script: """
            echo "$@" >> "$here/calls"
            case "$*" in
            *windows.geometry*) echo '\(geometry)';;
            *tabs.list*) echo '[{"id":"t1","window":"w1","profile":"p1","active":true,\(front)},
              {"id":"t2","window":"w1","profile":"p1","active":false,"loading":false,"playingAudio":true},
              {"id":"t3","window":"w1","profile":"p1","active":false,"loading":false,"playingAudio":false},
              {"id":"t4","window":"w1","profile":"p1","active":false,"loading":false,"playingAudio":false,"container":"work"},
              {"id":"t1","window":"w2","profile":"p1","active":true,"loading":true,"playingAudio":true}]';;
            esac
            """) { (tool: URL) async throws -> Readiness in
                let client = Ardia(tools: Executables(ardia: tool, codex: nil, schema: nil), dataDirectory: URL(filePath: "/tmp/lab"))
                let state = try await client.readiness(space(4))
                let calls = try String(contentsOf: tool.deletingLastPathComponent().appendingPathComponent("calls"), encoding: .utf8)
                #expect(calls.split(separator: "\n").allSatisfy { $0.hasPrefix("--data-dir /tmp/lab call ") && $0.hasSuffix("--json") })
                return state
            }
        }
        #expect(try await state() == Readiness(unavailable: ["t2"], separate: ["t4"]))
        #expect(try await state(front: #""loading":false,"playingAudio":true"#).block == .playing)
        #expect(try await state(front: #""loading":true,"playingAudio":false"#).block == .loading)
        #expect(try await state(geometry: #"{"miniaturized":true,"visible":true,"pageFullScreen":false}"#).block == .hidden)
        #expect(try await state(geometry: #"{"miniaturized":false,"visible":true,"pageFullScreen":true}"#).block == .fullScreen)
        await #expect(throws: TabfoldError.unreachable("Ardia couldn’t confirm the window state.")) { try await state(geometry: "") }
    }

    @Test func applyNeedsEveryStepConfirmed() async throws {
        for (reply, expected) in [(#"{"ok":true,"applied":1}"#, true), (#"{"ok":false,"applied":0}"#, false), ("", false)] {
            try await with(script: "cat > \"$here/sent\"; echo '\(reply)'") { (tool: URL) async throws -> Void in
                let client = Ardia(tools: Executables(ardia: tool, codex: nil, schema: nil))
                #expect(try await client.apply([.restore(tab: "t1", before: nil, after: "t2")]) == expected)
                let sent = try Data(contentsOf: tool.deletingLastPathComponent().appendingPathComponent("sent"))
                let op = try #require((JSONSerialization.jsonObject(with: sent) as? [[String: Any]])?.first)
                #expect(op["op"] as? String == "tab.move" && op["after"] as? String == "t2" && op["group"] is NSNull && op["before"] == nil)
            }
        }
        await #expect(throws: TabfoldError.self) { try await Ardia(tools: Executables(ardia: nil, codex: nil, schema: nil)).workspace() }
        try await with(script: "exit 2") { (tool: URL) async throws -> Void in
            await #expect(throws: TabfoldError.unreachable("Ardia isn’t answering. Turn on Command Line in Ardia under Settings › Plugins.")) {
                try await Ardia(tools: Executables(ardia: tool, codex: nil, schema: nil)).workspace()
            }
        }
    }
}
