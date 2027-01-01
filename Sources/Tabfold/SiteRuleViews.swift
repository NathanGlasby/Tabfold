import SwiftUI
import TabfoldCore

struct SiteRuleList: View {
    let runtime: Runtime
    @State private var editing: RuleEditor?

    private struct RuleEditor: Identifiable {
        let id = UUID()
        let rule: SiteRule?
    }

    var body: some View {
        ForEach(runtime.organizer.memory.settings.siteRules) { rule in
            HStack {
                Image(systemName: rule.icon.symbol).frame(width: iconColumn).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(rule.name).lineLimit(1)
                    Text(rule.sites.joined(separator: ", ")).foregroundStyle(.secondary).font(.caption).lineLimit(2)
                }.help(rule.sites.joined(separator: "\n"))
                Spacer()
                Button("Edit…") { editing = RuleEditor(rule: rule) }
                Toggle(rule.name, isOn: Binding(get: { rule.enabled }, set: { value in
                    runtime.edit { settings in
                        if let index = settings.siteRules.firstIndex(where: { $0.id == rule.id }) {
                            settings.siteRules[index].enabled = value
                        }
                    }
                })).labelsHidden().toggleStyle(.switch)
            }
        }
        Button("Add Site Rule…") { editing = RuleEditor(rule: nil) }
            .sheet(item: $editing) { item in SiteRuleSheet(runtime: runtime, rule: item.rule) }
    }
}

struct SiteRuleSheet: View {
    let runtime: Runtime
    let rule: SiteRule?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var sites: String
    @State private var icon: GroupIcon
    @State private var error: String?
    @State private var confirm = false

    init(runtime: Runtime, rule: SiteRule?) {
        self.runtime = runtime
        self.rule = rule
        _name = State(initialValue: rule?.name ?? "")
        _sites = State(initialValue: rule?.sites.joined(separator: "\n") ?? "")
        _icon = State(initialValue: rule?.icon ?? .collection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(rule == nil ? "New site rule" : "Edit site rule").font(.title2.bold())
            HStack {
                Picker("Icon", selection: $icon) {
                    ForEach(GroupIcon.allCases, id: \.self) { type in
                        Label(type.rawValue.capitalized, systemImage: type.symbol).tag(type)
                    }
                }.labelsHidden().frame(width: 145)
                TextField("Group name", text: $name).textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Sites").font(.headline)
                Text("Enter one site per line or separate them with commas. If you paste a link, only the site name is saved.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $sites).font(.body).autocorrectionDisabled()
                    .frame(height: 96).accessibilityLabel("Sites")
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                Text("For example, trains.example and hotels.example. Add subdomains separately.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if let rule {
                    Button("Remove Rule…", role: .destructive) { confirm = true }
                        .confirmationDialog("Remove “\(rule.name)”?", isPresented: $confirm) {
                            Button("Remove Rule", role: .destructive) {
                                runtime.edit { $0.siteRules.removeAll { $0.id == rule.id } }
                                dismiss()
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text("Your existing groups and tabs will stay where they are.") }
                }
                Spacer()
                Button("Cancel") { dismiss() }.secondaryAction().keyboardShortcut(.cancelAction)
                Button("Save") { save() }.primaryAction().keyboardShortcut(.defaultAction)
                    .disabled(name.isEmpty || sites.isEmpty)
            }.controlSize(.large)
        }
        .frame(width: 408).padding(22)
    }

    private func save() {
        do {
            let values = sites.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: ",")))
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let new = try SiteRule(id: rule?.id ?? UUID(), name: name, icon: icon, sites: values, enabled: rule?.enabled ?? true)
            let current = runtime.organizer.memory.settings
            try new.validate(against: current.siteRules, excluding: current.excluded)
            runtime.edit { settings in
                if let index = settings.siteRules.firstIndex(where: { $0.id == new.id }) {
                    settings.siteRules[index] = new
                } else { settings.siteRules.append(new) }
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
