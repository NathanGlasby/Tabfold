import Foundation
import Testing
@testable import TabfoldCore

let beginning = Date(timeIntervalSince1970: 1_800_000_000)
func time(_ seconds: Double) -> Date { beginning.addingTimeInterval(seconds) }

func tab(_ number: Int, site: String? = nil, title: String? = nil, active: Bool = false, asleep: Bool = false) -> Tab {
    Tab(id: "t\(number)", site: site ?? "site\(number).example", title: title ?? "Page \(number)", active: active, asleep: asleep)
}

func space(_ count: Int, groups: [TabGroup] = []) -> Space {
    Space(window: "w1", profile: "p1", active: "t1",
          tabs: (0..<count).map { tab($0+1, active: $0 == 0) }, groups: groups)
}

extension Space {
    /// The same window with one more loose tab at the end.
    func adding(_ tab: Tab) -> Space {
        Space(window: window, profile: profile, active: active, tabs: tabs + [tab], groups: groups, order: order + [tab.id])
    }
}

extension Space {
    /// The same window with the person on another tab.
    func looking(at id: String) -> Space {
        var copy = self
        copy.active = id
        for index in copy.tabs.indices { copy.tabs[index].active = copy.tabs[index].id == id }
        return copy
    }
}

@MainActor func organizer(_ browser: FakeBrowser, _ model: CounterModel, _ clock: Clock = Clock(),
                          store: LocalStore? = nil, initial: Memory = Memory()) -> Organizer {
    Organizer(browser: browser, classifier: model, store: store, initial: initial, now: { clock.now })
}

/// A group whose members are known in detail, the way Ardia reports them.
func group(_ id: String, _ name: String, _ tabs: [Tab], collapsed: Bool = false, icon: SidebarIcon = .standard) -> TabGroup {
    TabGroup(id: id, name: name, members: tabs.map(\.id), tabs: tabs, collapsed: collapsed, icon: icon)
}

let present = Presence(frontmost: true, awake: true, inputAge: 2, sinceActivation: 100)
let absent = Presence(frontmost: true, awake: true, inputAge: 600, sinceActivation: 800)
let background = Presence(frontmost: false, awake: true, inputAge: 1, sinceActivation: 50)
let locked = Presence(frontmost: true, awake: false, inputAge: 30, sinceActivation: 500)

/// Stands in for Ardia. Where moved tabs end up was copied from the real one.
actor FakeBrowser: BrowserClient {
    var live: Space
    var others: [Space] = []
    var state = Readiness()
    var reads = 0
    var writes: [[BrowserOperation]] = []
    var focused: [String] = []
    private var refuseAfter: Int?
    private var silence = 0
    private var before = 0
    private var quietAfterWrite = 0
    private var hidesState = false
    private var losesReplies = false
    private var asked: (@Sendable () -> Void)?
    enum Moment: Sendable { case moving, checking }
    private var meanwhile: [Moment: @Sendable () async -> Void] = [:]
    /// How often Tabfold wanted to know which tabs are ready.
    private(set) var questions = 0
    private var pages: [String: Tab]

    init(_ space: Space, others: [Space] = []) {
        live = space
        self.others = others
        pages = Dictionary((space.tabs + space.groups.flatMap(\.tabs)).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func replace(_ input: Space, others: [Space] = []) {
        live = input
        self.others = others
        for tab in input.tabs + input.groups.flatMap(\.tabs) { pages[tab.id] = tab }
    }
    /// The person goes on to another page in one tab.
    func turnPage(_ id: String) {
        guard let index = live.tabs.firstIndex(where: { $0.id == id }) else { Issue.record("\(id) isn't loose"); return }
        live.tabs[index].title = "Another page"
        live.tabs[index].identity = "another page"
        pages[id] = live.tabs[index]
    }
    func ready(_ state: Readiness) { self.state = state }
    func stopAfter(_ count: Int?) { refuseAfter = count }
    /// Ardia misses this many reads: right away, after a few that work, or once the next batch has gone through.
    func miss(_ count: Int, after answers: Int = 0, afterWriting: Bool = false) {
        if afterWriting { quietAfterWrite = count } else { (silence, before) = (count, answers) }
    }

    func workspace() async throws -> Workspace {
        if !writes.isEmpty { await meanwhile.removeValue(forKey: .checking)?() }
        reads += 1
        if before > 0 { before -= 1 } else if silence > 0 {
            silence -= 1
            throw TabfoldError.unreachable("No answer")
        }
        return Workspace(spaces: [live] + others)
    }
    func readiness(_ space: Space) throws -> Readiness {
        questions += 1
        asked?()
        if hidesState { throw TabfoldError.unreachable("No state") }
        return state
    }
    /// Something that happens just as Tabfold asks which tabs are ready.
    func whenAsked(_ work: @escaping @Sendable () -> Void) { asked = work }
    /// Something that happens while the tabs are on the move, or just before Tabfold looks at the result.
    func during(_ moment: Moment, _ work: @escaping @Sendable () async -> Void) { meanwhile[moment] = work }
    /// Ardia lists its tabs but doesn't say which of them are ready.
    func hideState(_ hidden: Bool) { hidesState = hidden }
    /// Ardia does what it's told, but the confirmation never arrives.
    func loseReplies() { losesReplies = true }
    func focus(_ tab: String) -> Bool { focused.append(tab); return true }

    func apply(_ operations: [BrowserOperation]) async throws -> Bool {
        await meanwhile.removeValue(forKey: .moving)?()
        writes.append(operations)
        if quietAfterWrite > 0 { (silence, quietAfterWrite) = (quietAfterWrite, 0) }
        for (offset, op) in operations.enumerated() {
            if let refuseAfter, offset >= refuseAfter { return false }
            guard perform(op) else { return false }
        }
        if losesReplies { throw TabfoldError.unreachable("No answer") }
        return true
    }

    private func perform(_ op: BrowserOperation) -> Bool {
        if change(&live, op) { return true }
        for index in others.indices where change(&others[index], op) { return true }
        return false
    }

    private func change(_ live: inout Space, _ op: BrowserOperation) -> Bool {
        switch op {
        case .create(let name, let tabs, let before, let icon, _):
            guard tabs.allSatisfy(live.order.contains) else { return false }
            let first = live.order.firstIndex(of: tabs[0])!
            let made = TabGroup(id: "g-\(name)", name: name, members: tabs, tabs: tabs.compactMap { pages[$0] },
                                icon: .custom(icon.ardiaValue))
            live.groups.append(made)
            live.order.insert(made.id, at: before.flatMap { live.order.firstIndex(of: $0) } ?? first)
            live.order.removeAll(where: tabs.contains)
            live.tabs.removeAll { tabs.contains($0.id) }
        case .move(let tabs, let group):
            guard let i = live.groups.firstIndex(where: { $0.id == group }), tabs.allSatisfy(live.order.contains) else { return false }
            live.groups[i].members += tabs
            live.groups[i].tabs += tabs.compactMap { pages[$0] }
            live.order.removeAll(where: tabs.contains)
            live.tabs.removeAll { tabs.contains($0.id) }
        case .setIcon(let group, let icon):
            guard let i = live.groups.firstIndex(where: { $0.id == group }) else { return false }
            live.groups[i].icon = icon.map { .custom($0.ardiaValue) } ?? .standard
        case .restore(let id, let before, let after):
            guard let i = live.groups.firstIndex(where: { $0.members.contains(id) }) else { return false }
            let home = live.groups[i].id
            if let anchor = before ?? after, !live.order.contains(anchor) { return false }
            let place = before.flatMap { live.order.firstIndex(of: $0) }
                ?? live.order.firstIndex(of: after ?? home).map { $0 + 1 } ?? live.order.count
            live.order.insert(id, at: place)
            live.groups[i].members.removeAll { $0 == id }
            live.groups[i].tabs.removeAll { $0.id == id }
            if live.groups[i].members.isEmpty {
                live.groups.remove(at: i)
                live.order.removeAll { $0 == home }
            }
            if let page = pages[id] { live.tabs.append(page) }
            let order = live.order
            live.tabs.sort { order.firstIndex(of: $0.id)! < order.firstIndex(of: $1.id)! }
        }
        return true
    }
}

actor CounterModel: Classifier {
    var reviews: [Review] = []
    /// Who was asked, in that order.
    private(set) var asked: [Model] = []
    private(set) var patience: [TimeInterval] = []
    var failure: TabfoldError?
    /// The ones that fail on their own, whatever the others do.
    var broken: [Model: TabfoldError] = [:]
    var answer: Answer
    private var isReady = true
    private(set) var questions = 0
    let effect: (@Sendable () async -> Void)?
    init(_ groups: [Suggestion] = [], failure: TabfoldError? = nil, effect: (@Sendable () async -> Void)? = nil) {
        self.answer = Answer(groups: groups)
        self.failure = failure
        self.effect = effect
    }
    func reply(_ groups: [Suggestion]) { answer = Answer(groups: groups); failure = nil }
    func fail(_ error: TabfoldError) { failure = error }
    func fail(_ error: TabfoldError?, only model: Model) { broken[model] = error }
    func sign(in done: Bool) { isReady = done }
    func ready(_ model: Model) -> Bool { questions += 1; return isReady }
    func suggest(_ review: Review, by model: Model, patience: TimeInterval) async throws -> Answer {
        reviews.append(review)
        asked.append(model)
        self.patience.append(patience)
        await effect?()
        if let failure = broken[model] ?? failure { throw failure }
        return answer
    }
}

@MainActor final class Clock {
    var seconds: Double = 0
    var now: Date { time(seconds) }
    var presence = present
}
