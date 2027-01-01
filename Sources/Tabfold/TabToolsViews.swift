import SwiftUI
import TabfoldCore

struct PauseControl: View {
    let runtime: Runtime

    var body: some View {
        Group {
            if runtime.organizer.memory.settings.enabled {
                Menu {
                    Button("15 Minutes") { runtime.pause(until: Date().addingTimeInterval(900)) }
                    Button("1 Hour") { runtime.pause(until: Date().addingTimeInterval(3600)) }
                    Button("Until Tomorrow at 8 AM") { runtime.pause(until: Self.tomorrow(from: Date())) }
                    Divider()
                    Button("Until I Resume") { runtime.pause(until: nil) }
                } label: {
                    Label("Pause", systemImage: "pause.fill").labelStyle(.iconOnly).frame(width: 16, height: 16)
                }
                .menuStyle(.button).menuIndicator(.hidden).help("Pause automatic grouping")
            } else {
                Button { runtime.toggle() } label: {
                    Label("Resume", systemImage: "play.fill").labelStyle(.iconOnly).frame(width: 16, height: 16)
                }.help("Resume automatic grouping")
            }
        }.disabled(runtime.organizer.settingsLocked)
    }

    static func tomorrow(from now: Date, calendar: Calendar = .current) -> Date? {
        guard let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return nil }
        return calendar.date(bySettingHour: 8, minute: 0, second: 0, of: next)
    }
}

struct GroupingSheet: View {
    let runtime: Runtime
    let draft: GroupingDraft
    @State private var selection: GroupingDraft.Selection
    @State private var filter = ""

    init(runtime: Runtime, draft: GroupingDraft) {
        self.runtime = runtime
        self.draft = draft
        var initial = draft.selection
        if draft.picking, let id = runtime.firstPick {
            initial.included.insert(id)
        }
        _selection = State(initialValue: initial)
    }

    private var picker: PickList? {
        guard draft.picking, let tabs = draft.sections.first?.tabs, tabs.count > 8 else { return nil }
        return PickList(tabs: tabs, query: filter, included: selection.included)
    }

    var body: some View {
        let list = picker
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(draft.picking ? "Pick tabs" : "Preview groups").font(.title2.bold())
                Text(draft.picking ? "Make a group yourself without using AI." :
                        draft.usesRules ? "Choose which tabs to move under your site rules." :
                        "Choose what to move. You can rename a new group.")
                    .foregroundStyle(.secondary)
            }
            if let list { filterBar(list) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(draft.sections) { section in
                        VStack(alignment: .leading, spacing: 9) {
                            if !draft.picking { heading(section) }
                            if list?.visible.isEmpty == true {
                                Text("No tabs match this filter.").foregroundStyle(.secondary)
                            }
                            ForEach(list?.visible ?? section.tabs) { tab in
                                Toggle(isOn: included(tab.id)) {
                                    Text(tab.label).lineLimit(1).truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .toggleStyle(.checkbox).help(tab.site.isEmpty ? tab.label : "\(tab.label)\n\(tab.site)")
                            }
                        }.padding(.horizontal, 5)
                        if section.id != draft.sections.last?.id { Divider() }
                    }
                }.padding(.vertical, 5)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(minHeight: list == nil ? 66 : 190, maxHeight: list == nil ? 280 : 210)
            .fixedSize(horizontal: false, vertical: true)
            if draft.picking {
                HStack {
                    if !draft.destinations.isEmpty {
                        Picker("Group", selection: $selection.target) {
                            Text("New group").tag(String?.none)
                            Divider()
                            ForEach(draft.destinations) { Text($0.label).tag(String?.some($0.id)) }
                        }.frame(maxWidth: selection.target == nil ? 190 : .infinity)
                    }
                    if selection.target == nil { nameField(draft.sections[0]) }
                }
            }
            let issue = draft.issue(with: selection)
            Text(issue ?? "Automatic grouping waits while you decide.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { runtime.organizer.cancelDraft() }
                    .secondaryAction().keyboardShortcut(.cancelAction)
                Button(selection.included.isEmpty ? "Move" : "Move \(counted(selection.included.count, "tab"))") { runtime.apply(selection) }
                    .primaryAction().keyboardShortcut(.defaultAction).disabled(issue != nil)
            }.controlSize(.large)
        }
        .frame(width: 410, alignment: .leading).padding(22)
        .disabled(runtime.byHand).interactiveDismissDisabled(runtime.byHand)
    }

    private func filterBar(_ list: PickList) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Filter by title or site", text: $filter).textFieldStyle(.plain)
                    if !filter.isEmpty {
                        Button { filter = "" } label: {
                            Label("Clear filter", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                        }.buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }.padding(7).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                Button(list.allChecked ? "Deselect shown" : "Select shown") {
                    selection.included = list.toggled(selection.included)
                }
                .disabled(!list.canToggle)
                .help("Select or deselect the visible tabs. You can move up to \(Watch.limit) at a time.")
            }
            let hidden = list.hiddenCount == 0 ? "" : " (\(list.hiddenCount) outside this filter)"
            Text("\(list.visible.count) of \(draft.sections[0].tabs.count) tabs · \(selection.included.count) selected\(hidden)")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func included(_ id: String) -> Binding<Bool> {
        Binding(get: { selection.included.contains(id) }, set: { checked in
            if checked { selection.included.insert(id) } else { selection.included.remove(id) }
        })
    }

    private func nameField(_ section: GroupingDraft.Section) -> some View {
        TextField("New group name", text: Binding(
            get: { selection.names[section.id] ?? section.name },
            set: { selection.names[section.id] = $0 }
        )).textFieldStyle(.roundedBorder)
    }

    private func heading(_ section: GroupingDraft.Section) -> some View {
        HStack {
            if draft.sections.count > 1 {
                Toggle("Include all tabs in \(section.name)", sources: section.tabs.map { included($0.id) }, isOn: \.self)
                    .toggleStyle(.checkbox).labelsHidden().help("Select or skip this group")
            }
            Image(systemName: section.icon.symbol).frame(width: iconColumn).foregroundStyle(.secondary).accessibilityHidden(true)
            if section.destination != nil || draft.usesRules {
                Text(section.name).font(.headline).lineLimit(1)
                Spacer()
            } else { nameField(section) }
            Text(section.destination != nil ? "Existing group" : "New group").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct FindTabSheet: View {
    let runtime: Runtime
    @State private var index: TabSearch?
    @State private var query = ""
    @State private var selected: String?
    @State private var error: String?
    @State private var switching: TabSearch.Match?
    @State private var duplicates: DuplicatePages?
    @State private var copiesOnly = false

    var body: some View {
        let all = index?.results(query, in: .allWindows) ?? []
        let results = copiesOnly ? duplicates?.matches(in: all) ?? [] : all
        let current = results.first(where: { $0.id == selected }) ?? results.first
        VStack(alignment: .leading, spacing: 12) {
            Text("Find a tab").font(.title2.bold())
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                FindField(query: $query, move: { move($0, in: results) }, submit: {
                    if let current { choose(current) }
                }, cancel: { runtime.finding = false })
                .onChange(of: query) { selected = nil; if index != nil { error = nil } }
                if duplicates?.isEmpty == false {
                    Toggle("Duplicates", isOn: $copiesOnly).toggleStyle(.checkbox).fixedSize()
                        .help("Only pages with the same address open more than once")
                        .onChange(of: copiesOnly) { selected = nil; error = nil }
                }
            }.padding(9).background(.quaternary, in: RoundedRectangle(cornerRadius: 8)).disabled(switching != nil)
            if let error {
                Text(error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if index == nil, error == nil {
                ProgressView("Reading tabs…").controlSize(.small)
            } else if results.isEmpty, error == nil {
                Text("No tabs match. Try a site or a shorter title.").foregroundStyle(.secondary)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(results) { hit in
                            row(hit, current: current?.id == hit.id).id(hit.id)
                        }
                    }
                }
                .onChange(of: current?.id) { _, id in if let id { proxy.scrollTo(id) } }
            }.frame(height: 260).disabled(switching != nil)
            HStack {
                Text("Use the arrow keys to choose. Press Return to switch.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { runtime.finding = false }.secondaryAction().keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 435).padding(22)
        .task { await load() }
        .task(id: switching?.id) {
            guard let match = switching else { return }
            defer { switching = nil }
            if await !runtime.switchTo(match), runtime.finding, !Task.isCancelled {
                error = "That tab changed or closed. Choose again."
                selected = nil
                await load()
            }
        }
    }

    private func row(_ hit: TabSearch.Match, current: Bool) -> some View {
        Button { choose(hit) } label: {
            HStack(spacing: 10) {
                GroupMark(icon: hit.icon ?? .standard)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hit.tab.label).lineLimit(1).truncationMode(.middle)
                    Text([hit.groupName ?? "Ungrouped", hit.tab.site].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(hit.isOtherWindow ? "Window \(hit.windowNumber)" : "This window").font(.caption).foregroundStyle(.secondary)
            }.padding(7).contentShape(.rect)
                .background(current ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
    }

    private func move(_ distance: Int, in results: [TabSearch.Match]) {
        guard !results.isEmpty else { return }
        let start = results.firstIndex { $0.id == selected } ?? 0
        selected = results[min(max(0, start + distance), results.count - 1)].id
    }

    private func load() async {
        do {
            let fresh = try await runtime.organizer.searchIndex()
            let copies = DuplicatePages(fresh)
            if copies.isEmpty { copiesOnly = false }
            duplicates = copies
            index = fresh
        }
        catch is CancellationError { return }
        catch { self.error = error.localizedDescription; index = nil; duplicates = nil; copiesOnly = false }
    }

    private func choose(_ match: TabSearch.Match) {
        if switching == nil { switching = match }
    }
}

/// A field editor normally treats the arrow keys as cursor movement and can swallow
/// Return before a SwiftUI shortcut sees it. Route those editing commands directly.
private struct FindField: NSViewRepresentable {
    @Binding var query: String
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            Task { @MainActor [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: FindField
        init(_ owner: FindField) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            owner.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)): owner.move(1)
            case #selector(NSResponder.moveUp(_:)): owner.move(-1)
            case #selector(NSResponder.insertNewline(_:)): owner.submit()
            case #selector(NSResponder.cancelOperation(_:)): owner.cancel()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field(string: query)
        field.delegate = context.coordinator
        field.placeholderString = "Title, site or group"
        field.setAccessibilityLabel("Find a tab")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.owner = self
        if field.stringValue != query, field.currentEditor() == nil { field.stringValue = query }
    }
}
