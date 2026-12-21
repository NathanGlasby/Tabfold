import SwiftUI
import TabfoldCore

struct ToolButton: View {
    let icon: Glyph
    let name: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label { Text(name) } icon: { Icon(icon, 15) }.labelStyle(.iconOnly)
        }
        .secondaryAction().buttonBorderShape(.circle)
        .controlSize(.large).help(name).accessibilityLabel(name)
    }
}

extension Runtime {
    var runsToday: Int { organizer.memory.attempts.filter { Calendar.current.isDateInToday($0) }.count }
    var current: Phase { if let missingTool { return .issue(missingTool) }; return organizer.phase }
    var headline: String {
        switch current {
        case .background, .idle: "On standby"
        case .playback: "On hold"
        case .queued: "\(organizer.pending) \(organizer.pending == 1 ? "change" : "changes") waiting"
        default: current.title
        }
    }
    var summary: String {
        switch current {
        case .waiting: "Open a regular Ardia window to get started."
        case .paused: "You can still use Organize now."
        case .background: "Grouping resumes when you use Ardia."
        case .idle: "Tabfold will wait until you’re browsing again."
        case .ready: "No new tabs to sort. Luna is idle."
        case .queued: "Tabfold will check for a match while you browse."
        case .playback: "Tabfold waits while a page loads or plays media."
        case .thinking: "Luna is looking for related tabs."
        case .applying: "Checking the groups in Ardia."
        case .restoring: "Putting tabs back in their original order."
        case .issue(let message): message
        }
    }
    var dotColor: Color {
        switch current {
        case .issue: .orange
        case .waiting, .paused, .idle, .background, .playback: .secondary
        default: .accentColor
        }
    }
    var interruptible: Bool { current != .applying && current != .restoring }
    var canRun: Bool { connected && missingTool == nil && organizer.canOrganize }
}

struct StatusLine: View {
    let runtime: Runtime
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if runtime.current.working { ProgressView().controlSize(.small) }
                else { Circle().fill(runtime.dotColor).frame(width: 7, height: 7) }
                Text(runtime.headline).font(compact ? .title3 : .title2).fontWeight(.semibold)
            }
            Text(runtime.summary).font(compact ? .callout : .body).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct OrganizeActions: View {
    let runtime: Runtime
    var expand = false
    var body: some View {
        HStack(spacing: 8) {
            Button { runtime.perform(.manual) } label: {
                Label { Text("Organize now").lineLimit(1) } icon: { Icon(.stack, 15) }
                    .frame(maxWidth: expand ? .infinity : nil)
            }
            .primaryAction().disabled(!runtime.canRun)
            .help("Ask Luna to group eligible tabs in the current window.")
            Button { runtime.undo() } label: {
                Label { Text("Undo") } icon: { Icon(.undo, 15) }
            }
            .secondaryAction().disabled(!runtime.organizer.canUndo || !runtime.connected)
            .help("Restore the most recent group changes.")
        }.groupedControls().controlSize(.large)
    }
}

struct MenuContent: View {
    let runtime: Runtime
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { runtime.open(.overview) } label: {
                    Label { Text("Tabfold").font(.headline) } icon: { Icon(runtime.menuIcon, 20) }
                }.buttonStyle(.plain).help("Open Tabfold")
                Spacer()
                HStack(spacing: 6) {
                    let enabled = runtime.organizer.memory.settings.enabled
                    ToolButton(icon: enabled ? .pause : .play, name: enabled ? "Pause automatic grouping" : "Resume automatic grouping") {
                        runtime.toggle()
                    }.disabled(!runtime.interruptible)
                    ToolButton(icon: .settings, name: "Settings") { runtime.open(.settings) }
                }.groupedControls()
            }.padding(.bottom, 14)

            StatusLine(runtime: runtime, compact: true)
            if let space = runtime.organizer.space, runtime.connected {
                Divider().padding(.vertical, 13)
                HStack {
                    Text("Current window")
                    Spacer()
                    Text("\(space.total) \(space.total == 1 ? "tab" : "tabs")").monospacedDigit()
                }.font(.callout).foregroundStyle(.secondary).padding(.bottom, 5)
                ForEach(Array(space.groups.prefix(3))) { group in
                    tabRow(group.icon, name: group.name.isEmpty ? "Untitled group" : group.name, count: group.members.count)
                }
                if space.groups.count > 3 {
                    Button("Show all \(space.groups.count) groups") { runtime.open(.overview) }
                        .font(.callout).buttonStyle(.link).padding(.vertical, 5)
                }
                let loose = max(0, space.total - space.groups.reduce(0) { $0 + $1.members.count })
                tabRow(nil, name: "Ungrouped", count: loose)
            }
            if let note = runtime.organizer.note, note != runtime.summary && !runtime.current.working {
                Text(note).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
            OrganizeActions(runtime: runtime, expand: true).padding(.vertical, 15)
            Divider()
            HStack(spacing: 6) {
                Button { runtime.open(.activity) } label: {
                    HStack(spacing: 6) {
                        Icon(.clock, 14)
                        Text("\(runtime.runsToday) AI \(runtime.runsToday == 1 ? "run" : "runs") today")
                        Icon(.arrow, 10)
                    }
                }.buttonStyle(.plain).help("Show activity")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain).disabled(!runtime.interruptible)
            }.foregroundStyle(.secondary).font(.callout).padding(.top, 12)
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 15)
        .frame(width: 336).fixedSize(horizontal: false, vertical: true)
    }

    private func tabRow(_ icon: SidebarIcon?, name: String, count: Int) -> some View {
        HStack(spacing: 9) {
            Group {
                if let icon { GroupMark(icon: icon) }
                else { Icon(.stack) }
            }.foregroundStyle(.secondary)
            Text(name).lineLimit(1).truncationMode(.tail)
            Spacer()
            Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
        }.frame(height: 27)
    }
}
