import Foundation

/// Ardia sends null for its default folder. Missing or unrecognized fields
/// aren't permission to replace an icon on an existing group.
public enum SidebarIcon: Equatable, Sendable {
    case unknown, standard, custom(String)

    init(_ field: Any?) {
        switch field {
        case is NSNull: self = .standard
        case let value as String: self = .custom(value)
        default: self = .unknown
        }
    }

    public var symbol: String? {
        guard case let .custom(value) = self, value.hasPrefix("symbol:"),
              value != "symbol:square.stack.fill" else { return nil }
        return String(value.dropFirst("symbol:".count))
    }
}

/// The model chooses a topic in the grouping response. Only the local app can
/// turn that topic into a value for Ardia's icon picker.
public enum GroupIcon: String, Codable, CaseIterable, Sendable {
    case video, music, audio, games, social, messages, news, reading, research, education
    case ai, code, tools, power, hardware, network, cloud, security, data, science
    case design, photos, writing, files, work, calendar, shopping, finance, travel
    case maps, food, health, sport, home, nature, collection

    public var symbol: String {
        switch self {
        case .video: "play.rectangle.fill"
        case .music: "music.note"
        case .audio: "waveform"
        case .games: "gamecontroller.fill"
        case .social: "person.2.fill"
        case .messages: "bubble.left.and.bubble.right.fill"
        case .news: "newspaper.fill"
        case .reading: "book.fill"
        case .research: "magnifyingglass"
        case .education: "graduationcap.fill"
        case .ai: "cpu"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .tools: "wrench.and.screwdriver.fill"
        case .power: "bolt.fill"
        case .hardware: "desktopcomputer"
        case .network: "network"
        case .cloud: "cloud.fill"
        case .security: "lock.shield.fill"
        case .data: "chart.bar.fill"
        case .science: "atom"
        case .design: "paintpalette.fill"
        case .photos: "camera.fill"
        case .writing: "pencil.line"
        case .files: "doc.on.doc.fill"
        case .work: "briefcase.fill"
        case .calendar: "calendar"
        case .shopping: "cart.fill"
        case .finance: "creditcard.fill"
        case .travel: "airplane"
        case .maps: "map.fill"
        case .food: "fork.knife"
        case .health: "heart.fill"
        case .sport: "figure.run"
        case .home: "house.fill"
        case .nature: "leaf.fill"
        case .collection: "square.grid.2x2.fill"
        }
    }

    public var ardiaValue: String { "symbol:" + symbol }

    /// The Ardia colour that suits the topic, for people who like coloured groups.
    public var color: GroupColor {
        switch self {
        case .video, .health, .calendar: .red
        case .music, .audio, .design: .pink
        case .games, .ai, .science: .purple
        case .social, .code, .data, .work: .blue
        case .messages, .security, .finance, .sport, .maps, .nature: .green
        case .news, .photos, .shopping, .food: .orange
        case .reading, .education, .power, .writing, .home: .yellow
        case .research, .network, .cloud, .travel: .cyan
        case .tools, .hardware, .files, .collection: .grey
        }
    }
}

/// The names Ardia uses for its group colours.
public enum GroupColor: String, Sendable, CaseIterable {
    case grey, blue, red, yellow, green, pink, purple, cyan, orange
}
