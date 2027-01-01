import SwiftUI
import TabfoldCore

// Pieces the menu and the window share. Every icon sits in a column of this width, so the text beside it lines up.
let iconColumn: CGFloat = 20

/// Says what Tabfold is doing, why, and what the person can do about it.
struct StatusBlock: View {
    let runtime: Runtime
    var body: some View {
        let status = runtime.status
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ToneMark(tone: status.tone)
            VStack(alignment: .leading, spacing: 3) {
                Text(status.headline).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(status.detail).font(.callout).foregroundStyle(.secondary)
                if !status.actions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(status.actions, id: \.self) { action in
                            Button(title(action)) { runtime.act(on: action) }.secondaryAction()
                                .help(action == .startFresh ? "The old file stays in the same folder under another name." : "")
                        }
                    }.groupedControls().padding(.top, 7)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func title(_ action: Status.Action) -> String {
        switch action {
        case .openArdia: "Open Ardia"
        case .resume: "Resume"
        case .copyLogin: runtime.copied ? "Copied" : "Copy Command"
        case .getCodex: "Get Codex"
        case .showFile: "Show in Finder"
        case .startFresh: "Start Fresh"
        case .settings: "Open Settings"
        }
    }
}

/// A dot, a spinner or a warning sign on the first line of a text.
struct ToneMark: View {
    let tone: Status.Tone
    var body: some View {
        Group {
            switch tone {
            // A spinner has no baseline of its own, so it borrows the one of an invisible dot.
            case .busy: dot.hidden().overlay { ProgressView().controlSize(.small) }
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .active: dot.foregroundStyle(.tint)
            case .quiet: dot.foregroundStyle(.secondary)
            }
        }.frame(width: iconColumn).accessibilityHidden(true)
    }
    private var dot: some View { Image(systemName: "circle.fill").font(.system(size: 9)).baselineOffset(1.5) }
}

/// What the latest grouping did, group by group, with the tabs that moved.
struct LatestGroups: View {
    let runtime: Runtime
    let latest: Outcome
    var body: some View {
        ForEach(latest.parts) { part in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                GroupMark(icon: part.icon).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(part.label).lineLimit(1)
                        Text(part.created ? "New group" : "\(part.count) added").font(.caption).foregroundStyle(.secondary)
                    }
                    if !part.titles.isEmpty {
                        Text(part.titles.joined(separator: "\n")).font(.callout).foregroundStyle(.secondary).lineLimit(4)
                    }
                }
                Spacer(minLength: 0)
            }.accessibilityElement(children: .combine)
        }
        if latest.parts.isEmpty, let names = runtime.names(of: latest) {
            Label(names, systemImage: "macwindow").foregroundStyle(.secondary).lineLimit(2)
        }
    }
}

/// The tabs outside groups, then every group. Each row opens to its tabs and each tab leads to Ardia.
struct SidebarRows: View {
    let runtime: Runtime
    let space: Space
    /// The rows of a form bring their own height.
    let height: CGFloat?
    @State private var open: Set<String>

    init(runtime: Runtime, space: Space, height: CGFloat? = nil, open: Set<String> = []) {
        self.runtime = runtime
        self.space = space
        self.height = height
        _open = State(initialValue: open)
    }

    var body: some View {
        let loose = space.ungrouped
        let fresh = runtime.organizer.fresh
        if !loose.isEmpty {
            row(Self.loose, "Ungrouped", loose, count: loose.count, fresh: fresh) {
                Image(systemName: "rectangle.stack").frame(width: iconColumn).accessibilityHidden(true)
            }
        }
        ForEach(space.groups) { group in
            row(group.id, group.label, group.tabs, count: group.members.count, fresh: []) { GroupMark(icon: group.icon) }
        }
    }
    static let loose = "loose tabs"
    /// What the dot and the darker text say, in words.
    static func marks(_ tab: TabfoldCore.Tab, waiting: Bool) -> String {
        [waiting ? "Waiting" : nil, tab.active ? "Current tab" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    @ViewBuilder private func row(_ id: String, _ name: String, _ tabs: [TabfoldCore.Tab], count: Int, fresh: Set<String>,
                                  icon: () -> some View) -> some View {
        let expanded = open.contains(id)
        Button { if open.remove(id) == nil { open.insert(id) } } label: {
            HStack(spacing: 8) {
                icon().foregroundStyle(.secondary)
                Text(name).lineLimit(1)
                Spacer(minLength: 8)
                if !fresh.isEmpty {
                    // Colored text gets lost when the glass of the menu has a bright page behind it.
                    HStack(spacing: 5) { FreshDot(); Text("\(fresh.count) waiting").font(.caption).foregroundStyle(.secondary) }
                }
                Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 10).accessibilityHidden(true)
            }.frame(height: height)
        }
        .buttonStyle(.row).disabled(tabs.isEmpty)
        .accessibilityLabel("\(name), \(counted(count, "tab"))\(fresh.isEmpty ? "" : ", \(fresh.count) waiting")")
        .accessibilityValue(expanded ? "Open" : "Closed")
        if expanded {
            ForEach(tabs) { tab in
                Button { runtime.show(tab, in: space.key) } label: {
                    HStack(spacing: 8) {
                        FreshDot().opacity(fresh.contains(tab.id) ? 1 : 0).frame(width: iconColumn)
                        Text(tab.label).lineLimit(1).foregroundStyle(tab.active ? .primary : .secondary)
                        Spacer(minLength: 0)
                    }.frame(height: height.map { $0 - 4 })
                }
                .buttonStyle(.row).help(tab.site.isEmpty ? tab.label : "\(tab.label)\n\(tab.site)")
                .accessibilityValue(Self.marks(tab, waiting: fresh.contains(tab.id)))
                .accessibilityHint("Shows this tab in Ardia")
                .contextMenu {
                    if id == Self.loose, space.tabs.contains(where: { $0.id == tab.id }) {
                        let kept = runtime.organizer.isKeptLoose(tab.id)
                        Button(kept ? "Allow Automatic Grouping" : "Keep Loose") {
                            runtime.organizer.keepLoose(tab, !kept)
                        }.disabled(runtime.organizer.settingsLocked || runtime.organizer.phase.moving || runtime.byHand)
                        Button("Group Selected Tabs…") { runtime.choose(.pick, startingWith: tab.id, in: space) }
                            .disabled(!runtime.canPick)
                    }
                }
            }
        }
    }
}

/// Marks what is waiting for a look.
private struct FreshDot: View {
    var body: some View { Circle().fill(.tint).frame(width: 5, height: 5).accessibilityHidden(true) }
}

/// A full-width row that lights up under the pointer, the way menu and sidebar rows do.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        var body: some View {
            configuration.label
                .contentShape(.rect)
                .background {
                    RoundedRectangle(cornerRadius: 6).padding(.horizontal, -6)
                        .foregroundStyle(configuration.isPressed ? .tertiary : .quaternary)
                        .opacity(isEnabled && (hovering || configuration.isPressed) ? 1 : 0)
                }
                .onHover { hovering = $0 }
        }
    }
}
extension ButtonStyle where Self == RowButtonStyle { static var row: RowButtonStyle { RowButtonStyle() } }
