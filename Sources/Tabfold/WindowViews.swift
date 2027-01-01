import SwiftUI
import Charts
import ServiceManagement
import TabfoldCore

struct MainView: View {
    let runtime: Runtime

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: Binding<Pane?>(
                get: { runtime.pane },
                set: { if let pane = $0 { runtime.pane = pane } }
            )) { pane in
                Label(pane.rawValue, systemImage: pane.symbol).tag(pane)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 230)
            .safeAreaInset(edge: .bottom) { ConnectionLine(runtime: runtime) }
        } detail: {
            Group {
                switch runtime.pane {
                case .overview: OverviewView(runtime: runtime)
                case .activity: ActivityView(runtime: runtime)
                case .settings: SettingsView(runtime: runtime)
                case .privacy: PrivacyView(runtime: runtime)
                }
            }
            .safeAreaBar(edge: .bottom) { AnswerBar(runtime: runtime) }
            .navigationTitle(runtime.pane.rawValue)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    PauseControl(runtime: runtime)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Preview") { runtime.choose(.preview) }
                        .disabled(!runtime.canOrganize).help("Review suggestions before moving tabs")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Organize Now") { runtime.organize() }.primaryAction()
                        .disabled(!runtime.canOrganize).help(runtime.obstacle ?? "Sorts every loose tab in this window now (⌘↩)")
                }
            }
        }
        .frame(minWidth: 660, idealWidth: 720, minHeight: 460, idealHeight: 560)
        .sheet(item: Binding(get: { runtime.organizer.draft }, set: { if $0 == nil { runtime.organizer.cancelDraft() } })) { draft in
            GroupingSheet(runtime: runtime, draft: draft)
        }
        .sheet(isPresented: Binding(get: { runtime.finding }, set: { runtime.finding = $0 })) {
            FindTabSheet(runtime: runtime)
        }
    }
}

// Both of these change more often than the window around them, so they read the runtime on their own.

struct ConnectionLine: View {
    let runtime: Runtime
    var body: some View {
        let (words, tone) = runtime.connection
        Label { Text(words) } icon: {
            Circle().fill(tone == .active ? Color.green : tone == .warning ? .orange : .secondary).frame(width: 7, height: 7)
        }
        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(16)
    }
}

/// The overview says what is going on. The other panes say it here.
struct AnswerBar: View {
    let runtime: Runtime
    var body: some View {
        if runtime.pane != .overview, let news = runtime.news {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ToneMark(tone: news.tone)
                // Without a limit, the smallest window would have to fit the sentence written one letter below the other.
                Text(news.text).lineLimit(3)
                Spacer(minLength: 8)
                switch news.tone {
                case .busy: EmptyView()
                case .active, .warning: Button("Show") { runtime.pane = .overview }.secondaryAction().controlSize(.small)
                case .quiet:
                    Button { runtime.forgetNote() } label: { Label("Close", systemImage: "xmark").labelStyle(.iconOnly) }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help("Close")
                }
            }.padding(.horizontal, 20).padding(.vertical, 12)
        }
    }
}

// MARK: Overview

struct OverviewView: View {
    let runtime: Runtime
    var open: Set<String> = []
    private var engine: Organizer { runtime.organizer }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    StatusBlock(runtime: runtime)
                    if let hint = runtime.hint {
                        Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, iconColumn + 8)
                    }
                }.padding(.vertical, 4)
            }
            if let latest = runtime.recent {
                Section {
                    LatestGroups(runtime: runtime, latest: latest)
                } header: {
                    HStack {
                        Text(runtime.title(of: latest))
                        Spacer()
                        Button("Undo") { runtime.undo(latest.entry) }.secondaryAction().controlSize(.small)
                            .disabled(!runtime.canUndo).help("Puts these tabs back where they were (⌘Z)")
                    }
                }
            }
            if let space = engine.space, runtime.connected {
                Section {
                    SidebarRows(runtime: runtime, space: space, open: open)
                } header: {
                    HStack {
                        Text(runtime.windowTitle)
                        Spacer()
                        CleanupButton(runtime: runtime, space: space)
                        Button("Pick Tabs…") { runtime.choose(.pick) }.disabled(!runtime.canPick).buttonStyle(.link)
                        Text(counted(space.total, "tab")).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    }
                } footer: {
                    if space.tabs.count < space.loose { Text("Pinned tabs, split views, tabs in containers, local pages and sites you skip stay where they are.") }
                }
            }
        }.formStyle(.grouped)
    }
}

// MARK: Activity

struct ActivityView: View {
    let runtime: Runtime
    @State private var shown = 40
    private var memory: Memory { runtime.organizer.memory }

    var body: some View {
        if memory.history.isEmpty {
            ContentUnavailableView("No activity yet", systemImage: "clock.arrow.circlepath",
                                   description: Text("Each time a model looks at your tabs, the result shows up here."))
        } else {
            Form {
                let week = runtime.organizer.week()
                Section("Last 7 days") { WeekChart(days: week) }
                ForEach(days) { day in
                    Section(day.name) { ForEach(day.entries) { EntryRow(runtime: runtime, entry: $0) } }
                }
                if memory.history.count > shown {
                    Button("Show older activity") { shown += 80 }.buttonStyle(.link)
                }
            }.formStyle(.grouped)
        }
    }

    private struct Batch: Identifiable { let id: Date; let name: String; let entries: [Entry] }
    private var days: [Batch] {
        let calendar = Calendar.current
        return Dictionary(grouping: memory.history.prefix(shown)) { calendar.startOfDay(for: $0.when) }
            .sorted { $0.key > $1.key }
            .map { day, entries in
                let name = calendar.isDate(day, inSameDayAs: runtime.now) ? "Today"
                    : calendar.isDate(day.addingTimeInterval(129_600), inSameDayAs: runtime.now) ? "Yesterday"
                    : day.formatted(.dateTime.weekday(.wide).day().month(.wide))
                return Batch(id: day, name: name, entries: entries)
            }
    }
}

struct WeekChart: View {
    let days: [Day]
    var body: some View {
        let moved = days.reduce(0) { $0 + $1.moved }, runs = days.reduce(0) { $0 + $1.runs }
        VStack(alignment: .leading, spacing: 12) {
            Text("\(counted(moved, "tab")) grouped in \(counted(runs, "AI run"))").font(.title3.weight(.semibold))
            Chart {
                ForEach(days) { day in
                    BarMark(x: .value("Day", day.date, unit: .day), y: .value("Tabs grouped", day.moved), width: .fixed(22))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                        .annotation(position: .top, spacing: 3) {
                            if day.moved > 0 { Text("\(day.moved)").font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                        }
                        .accessibilityLabel(day.date.formatted(.dateTime.weekday(.wide)))
                        .accessibilityValue("\(counted(day.moved, "tab")) grouped, \(counted(day.runs, "AI run"))")
                }
                RuleMark(y: .value("Baseline", 0)).lineStyle(.init(lineWidth: 1)).foregroundStyle(.separator).accessibilityHidden(true)
            }
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true) }
            }
            .frame(height: 104)
        }.padding(.vertical, 4)
    }
}

/// One line in the activity list: what happened, to which groups, and a way back.
struct EntryRow: View {
    let runtime: Runtime
    let entry: Entry
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(entry.when.formatted(date: .omitted, time: .shortened))
                .font(.callout).monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                // A problem can take a whole sentence. Then the reason goes below it.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) { title.fixedSize(); caption.fixedSize() }
                    VStack(alignment: .leading, spacing: 2) { title.fixedSize(horizontal: false, vertical: true); caption }
                }
                if let changes = entry.changes {
                    ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
                        Label {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(change.name).lineLimit(1)
                                Text(change.created ? "New group, \(counted(change.count, "tab"))" : "\(change.count) added")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            GroupMark(icon: change.icon.map { .custom($0.ardiaValue) } ?? .standard).foregroundStyle(.secondary)
                        }
                    }
                } else if !entry.groups.isEmpty {
                    Text(entry.groups.joined(separator: ", ")).foregroundStyle(.secondary)
                }
            }.opacity(entry.undone == true ? 0.55 : 1)
            Spacer(minLength: 8)
            if entry.undone == true { Text("Undone").font(.callout).foregroundStyle(.secondary) }
            else if runtime.organizer.hasUndo(entry) {
                Button("Undo") { runtime.undo(entry.id) }.secondaryAction().controlSize(.small)
                    .disabled(!runtime.canUndo).help("Puts these tabs back where they were")
            }
        }.padding(.vertical, 3)
    }

    private var title: some View { Text(entry.message).foregroundStyle(entry.moved > 0 ? .primary : .secondary) }
    private var caption: some View { Text(Self.caption(entry)).font(.caption).foregroundStyle(.secondary) }

    /// Why Tabfold looked, who stepped in, and how often it came to the same thing.
    static func caption(_ entry: Entry) -> String {
        [reason(entry.trigger), entry.standIn?.name, entry.times.flatMap { $0 > 1 ? "\($0) times" : nil }].compactMap { $0 }.joined(separator: ", ")
    }
    private static func reason(_ trigger: Trigger?) -> String? {
        switch trigger {
        case .hourly: "Hourly check"
        case .burst: "Several new tabs"
        case .focus: "After focused work"
        case .related: "Related tabs"
        case .manual: "Organize Now"
        case nil: nil
        }
    }
}

// MARK: Settings

extension Runtime {
    func binding(_ property: WritableKeyPath<TabfoldCore.Settings, Bool>) -> Binding<Bool> {
        Binding(get: { self.organizer.settings[keyPath: property] },
                set: { value in self.edit { $0[keyPath: property] = value } })
    }
}

struct SettingsView: View {
    let runtime: Runtime

    var body: some View {
        let on = runtime.organizer.settings.enabled, locked = runtime.organizer.settingsLocked
        Form {
            ProfileSection(runtime: runtime)
            Section {
                Toggle(isOn: runtime.binding(\.enabled)) {
                    Text("Group tabs automatically")
                    Text("Tabfold looks once an hour while you browse, and only if there’s something new.")
                }
            }.disabled(locked)
            ModelSection(runtime: runtime).id(runtime.organizer.space?.profile).disabled(locked)
            Section {
                Toggle(isOn: runtime.binding(\.checksRelated)) {
                    Text("Related tabs")
                    Text("When a new tab resembles another tab or a group.")
                }
                Toggle(isOn: runtime.binding(\.bursts)) {
                    Text("Several new tabs")
                    Text("When you open four tabs within three minutes.")
                }
                Toggle(isOn: runtime.binding(\.focus)) {
                    Text("Focused work")
                    Text("When you open a tab after ten minutes of work in another one.")
                }
            } header: {
                Text("Look sooner")
            } footer: {
                Text("Automatic AI runs are at least ten minutes apart. None happen while you’re away, in another app or watching a video.")
            }.disabled(!on || locked)
            Section {
                if runtime.organizer.settings.method != .rules {
                    WishesField(runtime: runtime).id(runtime.organizer.space?.profile)
                    LearningControls(runtime: runtime)
                }
                Toggle(isOn: runtime.binding(\.colorsGroups)) {
                    Text("Color new groups by topic")
                    Text("Music turns pink and code turns blue, for example. Existing groups keep their color.")
                }
            } header: {
                Text("How groups are made")
            } footer: {
                if runtime.organizer.settings.method != .rules { Text("Your wishes go along with every AI run.") }
            }.disabled(locked)
            MacSettings(runtime: runtime)
            Section("Menu bar") {
                MarkLegend()
                LabeledContent {
                    Button("Test") { runtime.showCompletion(interactive: true) }.secondaryAction()
                        .disabled(runtime.completion != nil || runtime.byHand).help("Shows the smiling dog without moving tabs or using AI")
                } label: {
                    Text("After a grouping")
                    Text("The dog in the menu bar raises its ear and smiles for \(Runtime.smile) seconds.")
                }
                if runtime.showThawSetting {
                    Toggle(isOn: Binding(get: { runtime.useThaw }, set: { runtime.setThaw($0) })) {
                        Text("Reveal the icon in Thaw")
                        Text("Thaw asks you to allow this. Tabfold only asks it to show this icon.")
                    }.disabled(locked || runtime.byHand)
                    if let note = runtime.thawNote { Text(note).font(.callout).foregroundStyle(.secondary) }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { runtime.login }, set: { runtime.setLogin($0) })) {
                    Text("Open at login")
                    Text("Tabfold starts in the menu bar, without a window or Dock icon.")
                }
                if runtime.needsApproval {
                    LabeledContent("macOS needs your approval.") {
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }.secondaryAction()
                    }
                }
                if let error = runtime.loginError { Text(error).font(.callout).foregroundStyle(.orange) }
            } footer: {
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                   let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                    Text("Tabfold \(version) (\(build))")
                }
            }
        }
        .formStyle(.grouped).toggleStyle(.switch)
    }
}

/// Who sorts the tabs, and who steps in.
struct ModelSection: View {
    let runtime: Runtime

    var body: some View {
        let settings = runtime.organizer.settings, apple = runtime.appleNote
        Section {
            Picker("Group with", selection: Binding(get: { settings.method }, set: { method in runtime.edit { $0.method = method } })) {
                ForEach(GroupingMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if settings.method == .rules {
                SiteRuleList(runtime: runtime)
            } else if settings.method == .chatGPT {
                cloud(settings, apple: apple)
            }
        } header: {
            Text("Grouping")
        } footer: {
            switch settings.method {
            case .chatGPT: Text("ChatGPT models usually share one allowance. Automatic runs skip a model for a while if it fails. Organize Now tries your first choice again.")
            case .apple: Text(runtime.setback(of: .apple) ?? apple.words)
            case .rules: Text("Only exact sites in your rules can move automatically. Tabfold won’t ask an AI model.")
            }
        }.task(id: settings.method) { await runtime.findModels() }
    }

    @ViewBuilder private func cloud(_ settings: TabfoldCore.Settings, apple: (words: String, works: Bool)) -> some View {
            Picker(selection: Binding(get: { settings.first }, set: { model in runtime.edit { $0.first = model } })) {
                ForEach(runtime.choices) { Text($0.name).tag($0) }
            } label: {
                Text("Model")
                Text(runtime.setback(of: settings.first) ?? "Sorts your tabs.")
            }
            Picker(selection: Binding(get: { settings.second }, set: { model in runtime.edit { $0.second = model } })) {
                Text("None").tag(Model?.none)
                Divider()
                ForEach(runtime.choices.filter { $0 != settings.first }) { Text($0.name).tag(Model?.some($0)) }
            } label: {
                Text("Fallback model")
                Text(runtime.setback(of: settings.second) ?? "Steps in if the first one can’t help.")
            }
            Toggle(isOn: runtime.binding(\.usesAppleIntelligence)) {
                Text(settings.second == nil ? "Use Apple Intelligence if it fails" : "Use Apple Intelligence if both fail")
                Text(settings.usesAppleIntelligence ? runtime.setback(of: .apple) ?? apple.words : apple.words)
            }.toggleStyle(.checkbox).disabled(!apple.works && !settings.usesAppleIntelligence)
    }
}

/// Saves what the person types a moment later, and at once before a request or when they leave.
struct WishesField: View {
    let runtime: Runtime
    @FocusState private var writing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Your wishes")
            TextField("Your wishes", text: Binding(get: { runtime.wishes }, set: { runtime.wishes = $0 }),
                      prompt: Text("For example: keep work and personal tabs apart"), axis: .vertical)
                .labelsHidden().textFieldStyle(.roundedBorder).lineLimit(2...4).focused($writing)
                // Return would select everything, and the next letter would replace it.
                .onSubmit { writing = false }
            if let room = runtime.wishesRoom { Text(room).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 2)
        .onChange(of: writing, initial: true) { runtime.writing = writing }
        .onDisappear { runtime.writing = false }
    }
}

// MARK: Privacy

struct PrivacyView: View {
    let runtime: Runtime
    @State private var entry = ""
    @State private var error = false
    @State private var showsRequest = false

    var body: some View {
        Form {
            Section {
                let method = runtime.organizer.settings.method
                if method == .rules {
                    Text("Site rules match the sites you choose on this Mac.")
                } else {
                Toggle(isOn: runtime.binding(\.shareTitles)) {
                    Text("Include short tab titles")
                    Text("Up to 80 characters each. Titles can contain personal information.")
                }.disabled(runtime.organizer.settingsLocked)
                DisclosureGroup(method == .apple ? "See what Apple Intelligence reads" : "See what gets sent about this window", isExpanded: $showsRequest) {
                    RequestPreview(request: runtime.organizer.request, loose: runtime.organizer.space?.tabs.count ?? 0)
                }
                }
            } header: {
                Text(runtime.organizer.settings.method == .chatGPT ? "What gets sent" : "Local grouping")
            } footer: {
                Text(Self.summary(runtime.organizer.settings))
            }
            Section {
                HStack {
                    TextField("Site to skip", text: $entry, prompt: Text("example.com")).labelsHidden().onSubmit(add)
                    Button("Add", action: add).secondaryAction().disabled(entry.isEmpty)
                }
                if error { Text("Type a site name, such as example.com.").foregroundStyle(.orange).font(.callout) }
                ForEach(runtime.organizer.settings.excluded, id: \.self) { site in
                    LabeledContent(site) {
                        Button { runtime.edit { $0.excluded.removeAll { $0 == site } } } label: {
                            Label("Stop skipping \(site)", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                        }.buttonStyle(.borderless).foregroundStyle(.secondary).help("Stop skipping \(site)")
                    }
                }
            } header: {
                Text("Skip these sites")
            } footer: {
                Text("Tabs on these sites and their subdomains never reach a model and never move.")
            }.disabled(runtime.organizer.settingsLocked)
            Section {
                LabeledContent {
                    Button("Show in Finder") { runtime.showFile() }.secondaryAction()
                } label: {
                    Text("Memory file")
                    Text("It stores tab IDs, site fingerprints, group names and settings, including sites you add to rules or skip. It leaves out tab titles and full addresses.")
                }
            } header: {
                Text("On this Mac")
            }
        }
        .formStyle(.grouped).toggleStyle(.switch)
        .onChange(of: entry) { error = false }
    }

    /// Who gets what, by name.
    static func summary(_ settings: TabfoldCore.Settings) -> String {
        if settings.method == .rules { return "Tabfold uses site names only. No model receives your tabs." }
        if settings.method == .apple { return "Apple Intelligence sorts tabs on this Mac. Tabfold won’t contact ChatGPT." }
        let names = [settings.first.name] + [settings.second?.name].compactMap { $0 }
        return "\(names.joined(separator: " and ")) \(names.count == 1 ? "gets" : "get") site names, group names and the sites in each group through your ChatGPT sign-in, along with your wishes from Settings. Tabfold never sends full addresses or page contents."
            + (settings.usesAppleIntelligence ? " Apple Intelligence works on this Mac, so nothing leaves it." : "")
    }

    private func add() {
        guard entry.contains(where: { !$0.isWhitespace }) else { return }
        if runtime.skip(entry) { entry = "" } else { error = true }
    }
}

/// The same value that goes to the model, line by line. Looking at it sends nothing.
struct RequestPreview: View {
    let request: Review.Request?
    /// Some loose tabs may be busy or beyond the first batch.
    let loose: Int
    var body: some View {
        if let request, !request.tabs.isEmpty {
            ForEach(Array(Self.lines(request).enumerated()), id: \.offset) { _, line in
                VStack(alignment: .leading, spacing: 1) {
                    Text(line.name).lineLimit(1)
                    if !line.detail.isEmpty { Text(line.detail).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                }.textSelection(.enabled).accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: 4) {
                if loose > request.tabs.count {
                    Text("\(counted(loose - request.tabs.count, "more tab")) left out of this request. Busy tabs wait, and large windows take turns.")
                }
                Text("Opening this list doesn’t send anything.")
            }.font(.callout).foregroundStyle(.secondary)
        } else {
            Text(request == nil ? "Show a regular Ardia window to see what Tabfold can read." : "No loose tabs are ready to group.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    /// Every tab and every group in it.
    static func lines(_ request: Review.Request) -> [(name: String, detail: String)] {
        request.tabs.map { ($0.site, $0.title ?? "") }
            + request.existing.map { ("Group “\($0.name)”", $0.sites.joined(separator: ", ")) }
    }
}
