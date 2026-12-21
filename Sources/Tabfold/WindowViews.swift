import SwiftUI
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
                Label { Text(pane.rawValue) } icon: { Icon(pane.icon) }.tag(pane)
            }
            .listStyle(.sidebar)
            .navigationTitle("Tabfold")
            .navigationSplitViewColumnWidth(min: 155, ideal: 176, max: 230)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    Label {
                        Text(runtime.connected ? "Ardia connected" : "Ardia closed")
                    } icon: {
                        Circle().fill(runtime.connected ? Color.green : .secondary).frame(width: 6, height: 6)
                    }
                    Text("GPT-6 Luna · Low").font(.caption).foregroundStyle(.secondary)
                }
                .font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(17)
            }
        } detail: {
            Group {
                switch runtime.pane {
                case .overview: OverviewView(runtime: runtime)
                case .activity: ActivityView(runtime: runtime)
                case .settings: SettingsView(runtime: runtime)
                case .privacy: PrivacyView(runtime: runtime)
                }
            }
            .navigationTitle(runtime.pane.rawValue)
            .toolbar {
                if runtime.pane == .overview {
                    ToolbarItem(placement: .primaryAction) {
                        Button { runtime.refresh() } label: {
                            Label { Text("Refresh") } icon: { Icon(.refresh) }
                        }.help("Refresh from Ardia").disabled(runtime.organizer.busy)
                    }
                }
            }
        }
        .frame(minWidth: 660, idealWidth: 720, minHeight: 460, idealHeight: 500)
    }
}

struct OverviewView: View {
    let runtime: Runtime
    private var engine: Organizer { runtime.organizer }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    StatusLine(runtime: runtime)
                    HStack(spacing: 8) {
                        OrganizeActions(runtime: runtime)
                        Spacer()
                        let on = engine.memory.settings.enabled
                        Button { runtime.toggle() } label: {
                            Label { Text(on ? "Pause" : "Resume") } icon: { Icon(on ? .pause : .play, 14) }
                        }.secondaryAction().controlSize(.large).disabled(!runtime.interruptible)
                    }
                    if let note = engine.note, note != runtime.summary && !runtime.current.working {
                        Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.vertical, 4)
            }
            if let space = engine.space, runtime.connected {
                Section {
                    ForEach(space.groups) { group in
                        row(group.name.isEmpty ? "Untitled group" : group.name, icon: group.icon, count: group.members.count)
                    }
                    let loose = max(0, space.total - space.groups.reduce(0) { $0 + $1.members.count })
                    row("Ungrouped", icon: nil, count: loose)
                } header: {
                    HStack {
                        Text("Current window")
                        Spacer()
                        Text("\(space.total) \(space.total == 1 ? "tab" : "tabs")").font(.callout).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("\(space.tabs.count) eligible for grouping. Pinned tabs, split views and sleeping tabs stay put.")
                }
            } else {
                Section { Text("Open Ardia to see your groups.").foregroundStyle(.secondary) }
            }
        }.formStyle(.grouped)
    }

    private func row(_ title: String, icon: SidebarIcon?, count: Int) -> some View {
        LabeledContent {
            Text("\(count) \(count == 1 ? "tab" : "tabs")").monospacedDigit().foregroundStyle(.secondary)
        } label: {
            Label { Text(title).lineLimit(1) } icon: {
                if let icon { GroupMark(icon: icon).foregroundStyle(Color.accentColor) }
                else { Icon(.stack).foregroundStyle(.secondary) }
            }
        }
    }
}

struct ActivityView: View {
    let runtime: Runtime
    var body: some View {
        let entries = runtime.organizer.memory.history
        VStack(spacing: 0) {
            HStack {
                Text("\(runtime.runsToday) AI \(runtime.runsToday == 1 ? "run" : "runs") today").font(.headline)
                Spacer()
                Button { runtime.undo() } label: {
                    Label { Text("Undo last grouping") } icon: { Icon(.undo, 14) }
                }.secondaryAction().disabled(!runtime.organizer.canUndo || !runtime.connected)
            }.padding()
            Divider()
            if entries.isEmpty {
                ContentUnavailableView {
                    Label { Text("No activity yet") } icon: { Icon(.clock, 34) }
                } description: { Text("When Luna checks your tabs, you’ll see what changed here.") }
            } else {
                List(entries) { entry in
                    HStack(alignment: .top, spacing: 12) {
                        Icon(entry.moved > 0 ? .folder : .clock, 17).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.message).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                            if !entry.groups.isEmpty { Text(entry.groups.joined(separator: ", ")).foregroundStyle(.secondary) }
                            if let trigger = entry.trigger { Text(trigger.rawValue).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Text(entry.when.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 7)
                }.listStyle(.inset)
                Text("The last 50 entries stay on this Mac.").font(.caption).foregroundStyle(.secondary).padding(.bottom)
            }
        }
    }
}

extension Runtime {
    func binding(_ property: WritableKeyPath<TabfoldCore.Settings, Bool>) -> Binding<Bool> {
        Binding(get: { self.organizer.memory.settings[keyPath: property] },
                set: { value in self.edit { $0[keyPath: property] = value } })
    }
}

struct SettingsView: View {
    let runtime: Runtime
    var body: some View {
        Form {
            Section {
                Toggle(isOn: runtime.binding(\.enabled)) {
                    Text("Automatic grouping")
                    Text("Check for changes every hour while you use Ardia.")
                }
                Toggle(isOn: Binding(get: { runtime.login }, set: { runtime.setLogin($0) })) {
                    Text("Open at login")
                    Text("Start in the menu bar with no window or Dock icon.")
                }
                if runtime.needsApproval {
                    Button("Allow Tabfold in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let error = runtime.loginError { Text(error).font(.callout).foregroundStyle(.orange) }
            }
            Section("Menu bar") {
                LabeledContent {
                    Button("Test icon") { runtime.showCheckmark(interactive: true) }
                        .secondaryAction()
                        .disabled(runtime.completion != nil)
                        .help("Preview the checkmark without moving tabs or using Luna.")
                } label: {
                    Label { Text("A checkmark appears for 20 seconds after grouping.") } icon: {
                        Icon(runtime.menuIcon)
                    }
                }
                if runtime.showThawSetting {
                    Toggle(isOn: Binding(get: { runtime.useThaw }, set: { runtime.setThaw($0) })) {
                        Text("Reveal Tabfold in Thaw")
                        Text("Thaw asks for settings access. Tabfold only asks it to show this icon.")
                    }
                    if let note = runtime.thawNote { Text(note).font(.callout).foregroundStyle(.secondary) }
                }
            }
            Section {
                Toggle(isOn: runtime.binding(\.bursts)) {
                    Text("After a burst of tabs")
                    Text("When you open four tabs in three minutes.")
                }
                Toggle(isOn: runtime.binding(\.focus)) {
                    Text("After focused work")
                    Text("When you open another tab after ten minutes working in one tab.")
                }
            } header: {
                Text("Check sooner")
            } footer: {
                Text("Automatic runs are at least ten minutes apart. Tabfold waits 25 seconds after the last change and skips idle time and video playback.")
            }
            Section("Model") {
                LabeledContent("ChatGPT", value: "GPT-6 Luna")
                LabeledContent("Reasoning effort", value: "Low")
            }
        }
        .formStyle(.grouped).toggleStyle(.switch).disabled(!runtime.interruptible)
    }
}

struct PrivacyView: View {
    let runtime: Runtime
    @State private var entry = ""
    @State private var error = false
    var body: some View {
        Form {
            Section {
                Toggle(isOn: runtime.binding(\.shareTitles)) {
                    Text("Include short tab titles")
                    Text("Up to 80 characters per title. Titles can contain personal information.")
                }
            } header: {
                Text("What Luna sees")
            } footer: {
                Text("Luna gets site names and group names through your ChatGPT sign-in. Tabfold leaves out full URLs and page contents.")
            }
            Section {
                HStack {
                    TextField("example.com", text: $entry).labelsHidden().onSubmit { add() }
                    Button("Add") { add() }.secondaryAction().disabled(entry.isEmpty)
                }
                if error { Text("Enter a site name, such as example.com.").foregroundStyle(.orange).font(.callout) }
                ForEach(runtime.organizer.memory.settings.excluded, id: \.self) { site in
                    HStack {
                        Text(site).lineLimit(1)
                        Spacer()
                        Button { runtime.edit { $0.excluded.removeAll { $0 == site } } } label: {
                            Label { Text("Stop skipping \(site)") } icon: { Icon(.close, 13) }.labelStyle(.iconOnly)
                        }.buttonStyle(.borderless).help("Stop skipping \(site)")
                    }
                }
            } header: { Text("Skip these sites") }
              footer: { Text("Subdomains are included.") }
            Section {
                Button { NSWorkspace.shared.activateFileViewerSelecting([LocalStore.standard.file]) } label: {
                    Label { Text("Show memory in Finder") } icon: { Icon(.external, 13) }
                }.buttonStyle(.link)
            } header: { Text("On this Mac") }
              footer: { Text("Tabfold remembers tab IDs, site fingerprints and recent group changes. It doesn’t keep a list of titles or URLs.") }
        }
        .formStyle(.grouped).toggleStyle(.switch).disabled(!runtime.interruptible)
    }

    private func add() {
        let name = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let site = Privacy.site(name.contains("://") ? name : "https://" + name) else { error = true; return }
        error = false
        runtime.edit {
            if !$0.excluded.contains(site) { $0.excluded.append(site); $0.excluded.sort() }
        }
        entry = ""
    }
}
