import Foundation

/// A model that can sort tabs, by the name Codex or macOS has for it.
public struct Model: Hashable, Identifiable, Sendable {
    public let id: String
    public init(_ id: String) { self.id = id }

    public static let luna = Model("gpt-6-luna")
    /// The one that comes with macOS. It works on the Mac itself, so nothing leaves it.
    public static let apple = Model("apple-intelligence")

    /// "GPT-6 Luna" for gpt-6-luna.
    public var name: String {
        if self == .apple { return "Apple Intelligence" }
        let parts = id.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }
        guard parts.count > 1, parts[0] == "Gpt" else { return id }
        return (["GPT-" + parts[1]] + parts.dropFirst(2)).joined(separator: " ")
    }
    /// What it's called within a sentence: "Luna".
    public var short: String { self == .apple ? name : name.split(separator: " ").last.map(String.init) ?? name }
}

public protocol Classifier: Sendable {
    /// `patience` is how many seconds the answer may take.
    func suggest(_ review: Review, by model: Model, patience: TimeInterval) async throws -> Answer
    /// False while the person has to do something first, such as signing in. Asking this costs nothing.
    func ready(_ model: Model) async -> Bool
}

public extension Classifier {
    func ready(_ model: Model) async -> Bool { true }
}

/// Takes a request to whoever runs the model: Codex for the ones from ChatGPT, macOS for its own.
public struct Assistants: Classifier {
    private let codex: Codex
    private let mac = AppleIntelligence()
    public init(codex: Codex = Codex()) { self.codex = codex }

    public func suggest(_ review: Review, by model: Model, patience: TimeInterval) async throws -> Answer {
        model == .apple ? try await mac.suggest(review, patience: patience)
            : try await codex.suggest(review, by: model, patience: patience)
    }
    public func ready(_ model: Model) async -> Bool {
        model == .apple ? AppleIntelligence.state == .ready : await codex.ready()
    }
}
