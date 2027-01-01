import SwiftUI
import TabfoldCore

/// What opens under the menu bar icon.
struct MenuContent: View {
    let runtime: Runtime
    /// How much of the screen is left for the menu, below the menu bar and above the Dock.
    var room: CGFloat = 800
    /// Rows that start open. Only the sample pictures use this.
    var open: Set<String> = []
    /// The list goes on below its bottom edge.
    @State private var more = false
    private var engine: Organizer { runtime.organizer }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            StatusBlock(runtime: runtime)
            let latest = runtime.recent, space = runtime.connected ? engine.space : nil
            if latest != nil || space != nil {
                Divider()
                // The rest of the menu stays in place, however many groups there are.
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let latest { news(latest) }
                        if latest != nil && space != nil { Divider() }
                        if let space { window(space) }
                    }.padding(.horizontal, 6)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.maxY < $0.contentSize.height - 1 } action: { more = $1 }
                .overlay(alignment: .bottom) { if more { Divider().padding(.horizontal, 6) } }
                .frame(maxHeight: max(150, min(460, room - Self.surroundings))).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, -6)
            }
            let hint = runtime.hint
            if runtime.connected || hint != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if runtime.connected {
                        HStack(spacing: 8) {
                            Button("Preview") { runtime.choose(.preview) }.secondaryAction()
                                .help("Review suggestions before moving tabs")
                            Button { runtime.organize() } label: { Text("Organize Now").frame(maxWidth: .infinity) }
                                .primaryAction().keyboardShortcut(.defaultAction)
                                .help("Group loose tabs in this window now")
                        }.controlSize(.large).disabled(!runtime.canOrganize)
                    }
                    if let hint { Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            Divider()
            footer
        }
        .padding(16).frame(width: 336).fixedSize(horizontal: false, vertical: true)
    }

    /// The most that everything around the list ever needs, and the arrow that points at the icon.
    static let surroundings: CGFloat = 360

    private func news(_ latest: Outcome) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(runtime.title(of: latest)).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Undo") { runtime.undo(latest.entry) }.secondaryAction().controlSize(.small)
                    .disabled(!runtime.canUndo).help("Puts these tabs back where they were (⌘Z)")
            }
            LatestGroups(runtime: runtime, latest: latest)
        }
    }

    private func window(_ space: Space) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(runtime.windowTitle)
                Spacer()
                Text(counted(space.total, "tab")).monospacedDigit()
            }.font(.callout).foregroundStyle(.secondary)
            VStack(spacing: 0) { SidebarRows(runtime: runtime, space: space, height: 28, open: open) }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { runtime.open(.overview) } label: {
                HStack(spacing: 8) {
                    BrandMark(glyph: runtime.menuIcon)
                    Text("Tabfold").font(.headline)
                }.contentShape(.rect)
            }.buttonStyle(.plain).help("Open the Tabfold window")
            Spacer()
            HStack(spacing: 6) {
                tool("Find a tab (⌘F)", "magnifyingglass") { runtime.find() }.disabled(!runtime.canFind)
                PauseControl(runtime: runtime).secondaryAction().buttonBorderShape(.circle).controlSize(.large)
                tool("Settings", "gearshape") { runtime.open(.settings) }
            }.groupedControls()
        }
    }

    private func tool(_ name: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(name, systemImage: symbol).labelStyle(.iconOnly).frame(width: 16, height: 16) }
            .secondaryAction().buttonBorderShape(.circle).controlSize(.large).help(name)
    }

    private var footer: some View {
        HStack {
            Button { runtime.open(.activity) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").frame(width: iconColumn).accessibilityHidden(true)
                    Text("\(counted(runtime.requestsToday, "AI run")) today")
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                }.contentShape(.rect)
            }.buttonStyle(.plain).help("Show what Tabfold did")
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain).help("Quit Tabfold")
        }.font(.callout).foregroundStyle(.secondary)
    }
}
