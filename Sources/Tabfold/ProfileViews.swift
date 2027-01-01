import SwiftUI
import TabfoldCore

struct ProfileSection: View {
    let runtime: Runtime
    @State private var reverting: String?

    var body: some View {
        let engine = runtime.organizer
        if let space = engine.space {
            Section {
                Toggle("Use separate settings for \(space.profileName ?? "this profile")",
                       isOn: Binding(get: { engine.hasProfileSettings }, set: { enabled in
                    if enabled { runtime.separateSettings(true) }
                    else { reverting = space.profile }
                }))
                .disabled(engine.settingsLocked || engine.busy || engine.draft != nil)
                .alert("Use shared settings again?", isPresented: Binding(
                    get: { reverting != nil }, set: { if !$0 { reverting = nil } }
                ), presenting: reverting) { profile in
                    Button("Use Shared Settings", role: .destructive) {
                        if engine.space?.profile == profile { runtime.separateSettings(false) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("This replaces the profile’s grouping choices and site rules. The shared method is \(engine.memory.settings.method.rawValue).")
                }
            } footer: {
                Text("Choose a method, rules and timing for this profile. Pause, title sharing and skipped sites apply to all profiles.")
            }
        }
    }
}

struct LearningControls: View {
    let runtime: Runtime
    var body: some View {
        let engine = runtime.organizer
        Toggle(isOn: runtime.binding(\.learnCorrections)) {
            Text("Learn from corrections")
            Text("Undo a grouping or pull a tab out. For 30 days, automatic runs won’t put that page back in a group with the same name. This stays on your Mac.")
        }
        if engine.correctionCount > 0 {
            LabeledContent(counted(engine.correctionCount, "remembered correction")) {
                Button("Forget") { engine.forgetCorrections() }.secondaryAction()
            }
        }
    }
}

struct MacSettings: View {
    let runtime: Runtime
    var body: some View {
        let updates = runtime.updates
        Section("On this Mac") {
            Toggle(isOn: runtime.binding(\.batterySaver)) {
                Text("Battery saver")
                Text("Check Ardia less often. Low Power Mode does this automatically.")
            }.disabled(runtime.organizer.settingsLocked)
            if !runtime.demonstration {
                Toggle(isOn: Binding(get: { updates.automatic }, set: { updates.automatic = $0 })) {
                    Text("Automatic updates")
                    Text("Check GitHub daily. Install signed updates when Tabfold is idle.")
                }.disabled(!updates.available)
                LabeledContent {
                    Button("Check Now") { updates.check() }.disabled(updates.busy).secondaryAction()
                } label: {
                    Text("Tabfold \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                    if !updates.status.isEmpty { Text(updates.status) }
                }
            }
        }
    }
}

struct CleanupButton: View {
    let runtime: Runtime
    let space: Space
    @State private var reviewing = false
    @State private var selection: GroupMerge?
    var body: some View {
        let suggestions = space.cleanupSuggestions
        if !suggestions.isEmpty {
            Button("Clean Up…") { reviewing = true }.buttonStyle(.link)
                .disabled(runtime.organizer.busy || runtime.byHand)
                .sheet(isPresented: $reviewing) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Merge matching groups").font(.title2.bold())
                        Text("The larger group keeps its name, color and icon. No pages will close.").foregroundStyle(.secondary)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(suggestions) { suggestion in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 5) {
                                            ForEach([suggestion.destination, suggestion.source]) { group in
                                                Text("\(group.name)  ·  \(counted(group.members.count, "tab"))")
                                                Text(group.tabs.map(\.label).joined(separator: ", "))
                                                    .lineLimit(2).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Button("Review Merge…") { selection = suggestion }
                                    }
                                    Divider()
                                }
                            }
                        }.frame(maxHeight: 265)
                        HStack {
                            Spacer()
                            Button("Keep Groups Separate") { reviewing = false }.keyboardShortcut(.cancelAction)
                        }
                    }.padding(22).frame(width: 455)
                    .alert("Merge these groups?", isPresented: Binding(
                        get: { selection != nil }, set: { if !$0 { selection = nil } }
                    ), presenting: selection) { merge in
                        Button("Merge") { reviewing = false; runtime.merge(merge) }
                            .disabled(runtime.organizer.busy || !suggestions.contains(merge))
                        Button("Cancel", role: .cancel) {}
                    } message: { merge in
                        Text("Move \(counted(merge.source.members.count, "tab")) into \(merge.destination.name). Tabfold can’t undo a merge.")
                    }
                }
        }
    }
}
