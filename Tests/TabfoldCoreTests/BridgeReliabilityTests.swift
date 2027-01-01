import Foundation
import Testing
@testable import TabfoldCore

@Suite("Command bridge reliability")
struct BridgeReliabilityTests {
    private func shell(_ script: String, input: Data? = nil, timeout: TimeInterval = 5) async throws -> Output {
        try await Job().run(URL(filePath: "/bin/sh"), arguments: ["-c", script], input: input, timeout: timeout)
    }

    @Test func inheritedPipesCannotTurnSuccessIntoATimeout() async throws {
        let result = try await shell("sleep 2 & printf done", input: Data(count: 500_000), timeout: 0.8)
        #expect(result.status == 0)
        #expect(result.data == Data("done".utf8))
    }

    @Test func inputOutputAndDiagnosticsCanAllExceedPipeCapacity() async throws {
        let input = Data(repeating: 42, count: 500_000)
        let result = try await shell("""
        head -c 500000 /dev/zero >&2
        head -c 500000 /dev/zero
        cat
        printf done >&2
        """, input: input)
        #expect(result.data == Data(count: 500_000) + input)
        #expect(result.diagnostic.utf8.count <= 8192)
        #expect(result.diagnostic.hasSuffix("done"))
    }

    @Test func aSilentProgramCannotOutliveItsTimeoutBySeconds() async throws {
        let started = ContinuousClock.now
        await #expect(throws: JobError.timedOut) {
            try await shell("trap '' TERM; exec 0<&- 1>&- 2>&-; exec sleep 5", timeout: 0.2)
        }
        #expect(ContinuousClock.now - started < .seconds(1.5))
    }

    @Test func cancellingWhileTheHelperIgnoresInputStopsOnlyThatJob() async throws {
        async let other = shell("sleep 0.3; printf ok")
        let task = Task { try await shell("trap '' TERM; exec sleep 5", input: Data(count: 1_000_000)) }
        try await Task.sleep(for: .milliseconds(150))
        let started = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - started < .seconds(1.5))
        let output = try await other
        #expect(output.data == Data("ok".utf8))
    }

    @Test func anExpiredDeadlineNeverAttemptsToLaunch() async throws {
        let missing = URL(filePath: "/no-such-fixture/tabfold")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Job().run(missing, arguments: [], input: nil, timeout: 1)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        await #expect(throws: JobError.timedOut) {
            try await Job().run(missing, arguments: [], input: nil, deadline: .now())
        }
        await #expect(throws: JobError.unavailable) {
            try await Job().run(missing, arguments: [], input: nil, timeout: 1)
        }
    }

    @Test func anOversizeAnswerStopsAtTheModelLimit() async throws {
        func answer(_ count: Int) async throws -> Output {
            try await Job().run(URL(filePath: "/usr/bin/head"), arguments: ["-c", String(count), "/dev/zero"],
                                input: nil, deadline: .now() + 3, limit: 65_536)
        }
        #expect(try await answer(65_536).data.count == 65_536)
        await #expect(throws: JobError.tooLarge) { try await answer(65_537) }
    }

    private func readiness(_ rows: String) throws -> Readiness {
        let geometry = #"{"miniaturized":false,"visible":true,"pageFullScreen":false}"#
        return try Ardia.readiness(space(4),
            geometry: Output(status: 0, data: Data(geometry.utf8), diagnostic: ""),
            state: Output(status: 0, data: Data(rows.utf8), diagnostic: ""))
    }

    @Test func aMissingBackgroundFieldNeverMeansReady() throws {
        let state = try readiness("""
        [{"id":"t1","window":"w1","profile":"p1","loading":false,"playingAudio":false},
         {"id":"t2","window":"w1","profile":"p1","loading":false},
         {"id":"t3","window":"w1","profile":"p1","playingAudio":false,"container":"work"},
         {"id":"t2","window":"w1","profile":"other","active":true,"loading":false,"playingAudio":false}]
        """)
        #expect(state == Readiness(unavailable: ["t2"], separate: ["t3"], missing: ["t4"]))
    }

    @Test func groupedTabsMustBeConfirmedInTheSameWindow() throws {
        let snapshot = space(1, groups: [group("g", "Reference", [tab(2), tab(3)])])
        let geometry = #"{"miniaturized":false,"visible":true,"pageFullScreen":false}"#
        let rows = """
        [{"id":"t1","window":"w1","profile":"p1","active":true,"playingAudio":false,"loading":false},
         {"id":"t2","window":"w1","profile":"p1","loading":false,"playingAudio":true},
         {"id":"t3","window":"w2","profile":"p1","loading":false,"playingAudio":false}]
        """
        let state = try Ardia.readiness(snapshot,
            geometry: Output(status: 0, data: Data(geometry.utf8), diagnostic: ""),
            state: Output(status: 0, data: Data(rows.utf8), diagnostic: ""))
        #expect(state.missing == ["t3"])
        #expect(state.unavailable.contains("t3"))
        #expect(state.separate.isEmpty)
    }

    @Test func theNewSelectionWinsOverAnOlderSnapshot() throws {
        let state = try readiness("""
        [{"id":"t1","window":"w1","profile":"p1","loading":false,"playingAudio":false},
         {"id":"t2","window":"w1","profile":"p1","active":true,"loading":false,"playingAudio":true}]
        """)
        #expect(state.block == .playing)
        #expect(state.unavailable.contains("t2"))
    }

    @Test func ambiguousOrMissingActiveStateStopsTheReview() {
        let front = #"{"id":"t1","window":"w1","profile":"p1","active":true,"loading":false,"playingAudio":false}"#
        let other = #"{"id":"t2","window":"w1","profile":"p1","active":true,"loading":false,"playingAudio":false}"#
        let incomplete = #"{"id":"t1","window":"w1","profile":"p1","active":true,"loading":false}"#
        for rows in ["[]", "[\(front),\(front)]", "[\(front),\(other)]", "[\(incomplete)]"] {
            #expect(throws: TabfoldError.unreachable("Ardia couldn’t confirm which tabs are ready.")) {
                try readiness(rows)
            }
        }
    }

    @Test func onlyAnExactRetiredSwitchCanChangeTheNextCommand() {
        #expect(Codex.unknownSwitch("Error: Unknown feature flag: hooks\n") == "hooks")
        for diagnostic in [
            "Error: Unknown feature flag: hooks_v2",
            "Error: Unknown feature flag: HOOKS",
            "Error: Unknown feature flag: browser_use.extra",
            "ERROR: failed to parse 'unknown feature flag: shell_tool'",
            "user\nERROR: Unknown feature flag: apps",
            "ERROR: Unknown feature flag: apps\nERROR: Not logged in"
        ] {
            #expect(Codex.unknownSwitch(diagnostic) == nil, "\(diagnostic)")
        }
    }

    private let schema = URL(filePath: "/no-such-fixture/groups.json")
    private var helper: Codex {
        Codex(tools: Executables(ardia: nil, codex: URL(filePath: "/no-such-fixture/tool"), schema: schema),
              signIn: URL(filePath: "/no-such-fixture/signin"))
    }
    private var review: Review {
        let live = space(2)
        return Review(space: live, tabs: live.tabs, fresh: [], trigger: .manual, shareTitles: true)
    }

    @Test func retriesKeepOneDeadlineAndOnlyRetireSwitchesForThisCall() async throws {
        let codex = helper
        for model in [Model("gpt-6.2-sol"), .luna] {
            var deadlines = [DispatchTime]()
            let prompt = try review.prompt()
            let answer = try await codex.suggest(review, by: model, patience: 5) { _, arguments, input, deadline in
                let retired = Set(["hooks", "memories"].prefix(deadlines.count))
                #expect(arguments == Codex.arguments(schema: schema, model: model, without: retired))
                #expect(input == prompt)
                deadlines.append(deadline)
                if let flag = ["hooks", "memories"].first(where: arguments.contains) {
                    return Output(status: 1, data: Data(), diagnostic: "Error: Unknown feature flag: \(flag)")
                }
                return Output(status: 0, data: Data(#"{"groups":[]}"#.utf8), diagnostic: "")
            }
            #expect(answer.groups.isEmpty)
            #expect(deadlines.count == 3)
            #expect(deadlines.allSatisfy { $0 == deadlines.first })
        }
    }

    @Test func aPartialAnswerNeverJustifiesRelaxingARestriction() async throws {
        var calls = 0
        do {
            _ = try await helper.suggest(review, by: .luna, patience: 5) { _, _, _, _ in
                calls += 1
                return Output(status: 1, data: Data("partial".utf8), diagnostic: "Error: Unknown feature flag: shell_tool")
            }
            Issue.record("Expected a command failure")
        } catch let error as TabfoldError {
            #expect(error.isAboutCodex)
        }
        #expect(calls == 1)
    }

    @Test func anIncompatibleCLIStopsBeforeTryingAnotherModel() {
        let error = Codex.failure("error: unexpected argument '--no-subagents' found", status: 2)
        #expect(error.isAboutCodex)
        #expect(error.localizedDescription.contains("Update Codex"))
    }

    @Test func unsafeAndOnDeviceModelIDsNeverReachTheCLI() async {
        for model in [Model.apple, Model("--sandbox"), Model("bad\nmodel"), Model("")] {
            await #expect(throws: TabfoldError.self) {
                try await helper.suggest(review, by: model, patience: 5) { _, _, _, _ in
                    Issue.record("Invalid model reached the CLI")
                    throw JobError.unavailable
                }
            }
        }
    }

    @Test func unusableAnswersStillAllowTheSelectedFallback() async {
        let expected = TabfoldError.model("Luna returned an unreadable plan. Your tabs are unchanged.", wait: 600)
        let tooLong = #"{"groups":[]}"# + String(repeating: " ", count: 65_536)
        for data in ["{}", #"{"groups":[{"name":"Docs","tabs":[1,2]}]}"#, #"{"groups":"invalid"}"#, tooLong] {
            await #expect(throws: expected) {
                try await helper.suggest(review, by: .luna, patience: 5) { _, _, _, _ in
                    Output(status: 0, data: Data(data.utf8), diagnostic: "")
                }
            }
        }
        await #expect(throws: expected) {
            try await helper.suggest(review, by: .luna, patience: 5) { _, _, _, _ in throw JobError.tooLarge }
        }
    }

    @Test func aBrokenCatalogEntryDoesNotHideValidModels() {
        let catalog = """
        {"models":[
          {"visibility":"list"},
          {"slug":"gpt-6-luna","visibility":"list","supported_reasoning_levels":[{},{"effort":"low"}]},
          {"slug":"invalid","visibility":"list","supported_reasoning_levels":"low"},
          {"slug":"gpt-6-luna","visibility":"list","supported_reasoning_levels":[{"effort":"low"}]},
          {"slug":"apple-intelligence","visibility":"list","supported_reasoning_levels":[{"effort":"low"}]},
          {"slug":"gpt-6.2-sol","visibility":"list","supported_reasoning_levels":[{"effort":"low"}]}
        ]}
        """
        #expect(Codex.models(in: Data(catalog.utf8)) == [.luna, Model("gpt-6.2-sol")])
    }

    @Test func malformedResetTimesUseTheNormalRetryDelay() {
        for time in ["0:30 AM", "13:40 PM", "11:99 AM", "1:30 AMjunk", "Xxx 4th, 2027 1:30 PM",
                     "Feb 29th, 2027 1:30 PM", "May 32nd, 2027 4:00 AM", "Jan 4zz, 2027 4:00 AM",
                     "١:30 PM", "５:30 AM", "Jan 1th, 2027 4:00 AM"] {
            let diagnostic = "ERROR: Usage limit. Try again at \(time)."
            #expect(Codex.reset(in: diagnostic, now: beginning) == nil, "\(time)")
            #expect(Codex.failure(diagnostic, status: 1, now: beginning).wait == 3600, "\(time)")
        }
    }

    @Test func promptTextAndPrivateDetailsStayOutOfErrors() {
        for diagnostic in [
            "ERROR: Unable to read /Users/fixture/Documents/secret-folder/plan.txt",
            "ERROR: Authorization: Bearer secret-without-digits",
            "ERROR: secret project",
            "ERROR: bearer secret",
            #"ERROR: {"title":"secret project","site":"secret.example"}"#,
            "ERROR: failed to load \"secret project\"",
        ] {
            let message = Codex.failure(diagnostic, status: 2).localizedDescription
            #expect(!message.contains("secret"))
        }
        let echoed = "user\nData:\n{\"title\":\"something\u{2028}ERROR: Not logged in\"}"
        #expect(Codex.failure(echoed, status: 1) != Codex.signedOut)
    }
}
