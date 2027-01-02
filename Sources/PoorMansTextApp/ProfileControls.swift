import AppKit
import PoorMansTextAppSupport
import PoorMansTextCore
import SwiftUI
import UniformTypeIdentifiers

struct ProfileControls: View {
    @ObservedObject var model: AppModel
    // Auch manuelle Änderungen an den Konvertierungsoptionen aktualisieren die Profilwarnung.
    @ObservedObject private var settings: ConversionSettings
    @State private var showsManager = false
    @State private var name = ""
    @State private var error: String?
    @State private var pendingChoice: String?
    @State private var localChoice: String?
    @State private var confirmsDelete = false

    init(model: AppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        dialogs(controls, active: !showsManager)
            .sheet(isPresented: $showsManager) { dialogs(manager, active: showsManager) }
    }
    private var controls: some View {
        HStack(spacing: 5) {
            picker
                .frame(maxWidth: 300)
                .accessibilityLabel("Profile")
            Button {
                openManager()
            } label: {
                Label("Manage Profiles…", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .help("Manage Profiles…")
            .accessibilityIdentifier("manageProfiles")
            if let message = model.profileMessage {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .help(message)
                    .accessibilityLabel(Text(verbatim: message))
            } else if model.hasUnsavedProfileChanges {
                Image(systemName: "pencil.circle")
                    .foregroundStyle(.secondary)
                    .help("Unsaved profile changes")
                    .accessibilityLabel("Unsaved profile changes")
                    .accessibilityIdentifier("profileUnsavedChanges")
            }
        }
        .disabled(!model.acceptsNewDocuments)
    }
    private func openManager() {
        model.refreshProfiles()
        showsManager = true
    }
    private func dialogs<V: View>(_ content: V, active: Bool) -> some View {
        content
            .alert(
                "Profile",
                isPresented: Binding(get: { active && error != nil }, set: { if !$0 { error = nil } })
            ) {
                Button("OK", role: .cancel) { error = nil }
            } message: {
                Text(verbatim: error ?? "")
            }
            .confirmationDialog(
                "Replace unsaved profile changes?",
                isPresented: Binding(
                    get: { active && pendingChoice != nil }, set: { if !$0 { pendingChoice = nil } }),
                titleVisibility: .visible
            ) {
                Button("Load Saved Profile") {
                    let choice = pendingChoice
                    pendingChoice = nil
                    choose(choice)
                }
                Button("Cancel", role: .cancel) { pendingChoice = nil }
            } message: {
                Text("Your current values are kept until you load the saved profile.")
            }
            .confirmationDialog(
                "Allow local profile paths?",
                isPresented: Binding(
                    get: { active && localChoice != nil }, set: { if !$0 { localChoice = nil } }),
                titleVisibility: .visible
            ) {
                Button("Allow and Load") {
                    let choice = localChoice
                    localChoice = nil
                    attempt { try model.selectProfile(named: choice, allowLocalTargets: true) }
                }
                Button("Cancel", role: .cancel) { localChoice = nil }
            } message: {
                Text(
                    "This profile may change the output location or Pandoc executable. Only allow paths you trust on this Mac."
                )
            }
    }
    private var picker: some View {
        Picker(
            "Profile",
            selection: Binding(
                get: { model.selectedProfileName ?? "" },
                set: { value in
                    let choice = value.isEmpty ? nil : value
                    if choice != nil && model.hasUnsavedProfileChanges {
                        pendingChoice = choice
                    } else {
                        choose(choice)
                    }
                })
        ) {
            Text("Current settings").tag("")
            if let name = model.selectedProfileName, !model.profiles.contains(where: { $0.name == name }) {
                Text(verbatim: name).tag(name)
            }
            ForEach(model.profiles, id: \.name) { profile in Text(verbatim: profile.name).tag(profile.name) }
        }
        .pickerStyle(.menu).accessibilityIdentifier("conversionProfile")
    }
    private var manager: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Manage Profiles").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        picker
                        Spacer()
                        Button("Import Profile…", action: importProfile)
                            .accessibilityIdentifier("importProfile")
                        if let profile = model.selectedProfile {
                            Menu("Export Profile") {
                                Button("Export Portable JSON…") { exportProfile(profile) }
                                if profile.localTargets != nil {
                                    Button("Export JSON with Local Paths…") {
                                        exportProfile(profile, includeLocalTargets: true)
                                    }
                                }
                            }
                            .accessibilityIdentifier("exportProfile")
                        }
                    }
                    if let message = model.profileMessage {
                        Text(verbatim: message).font(.callout).textSelection(.enabled)
                    }
                    if let profile = model.selectedProfile {
                        ProfileDetailsView(
                            saved: profile,
                            current: ConversionProfileOptions(model.conversionOptions),
                            profiles: model.profiles
                        ) { option in
                            attempt { try model.restoreProfileValue(option) }
                        }
                        if profile.documentBinding != nil {
                            Text(
                                "Bound to one document; other files and batch imports require current settings without the binding."
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        if model.usesExactProfileDestination {
                            Text(
                                "The local profile destination is one exact output folder, not a batch destination."
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack { editButtons }
                            VStack(alignment: .leading, spacing: 8) { editButtons }
                        }
                        if profile.documentBinding != nil {
                            Button("Use Current Settings Without Binding") {
                                attempt { try model.clearProfileDocumentBinding() }
                            }
                            .accessibilityIdentifier("clearProfileBinding")
                        }
                    }
                    Divider()
                    TextField("New profile name", text: $name).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("newProfileName")
                    ViewThatFits(in: .horizontal) {
                        HStack { createButtons }
                        VStack(alignment: .leading, spacing: 8) { createButtons }
                    }
                    Text(
                        "New profiles save reusable options. Destination and batch parallelism remain separate. Duplicates and updates retain existing document bindings and local paths."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Menu("Add Example Profile") {
                        Button("Local scans") { attempt { try model.addExampleProfile(scans: true) } }
                        Button("Document review") { attempt { try model.addExampleProfile(scans: false) } }
                    }
                    Text(
                        "Structured OCR requires macOS 26. Earlier systems use standard OCR and report the fallback."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    Button("Refresh Profiles") { model.refreshProfiles() }.accessibilityIdentifier(
                        "refreshProfiles")
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Done") { showsManager = false }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(minWidth: 520, idealWidth: 600, minHeight: 400, idealHeight: 520)
        .confirmationDialog("Delete Saved Profile?", isPresented: $confirmsDelete, titleVisibility: .visible)
        {
            Button("Delete Profile", role: .destructive) { attempt { try model.deleteSelectedProfile() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the saved profile. Current option values are kept.")
        }
    }
    @ViewBuilder private var editButtons: some View {
        Button("Update Profile") { attempt { try model.updateSelectedProfile() } }
            .disabled(!model.hasUnsavedProfileChanges).accessibilityIdentifier("updateProfile")
        Button("Reload Profile") {
            if model.hasUnsavedProfileChanges {
                pendingChoice = model.selectedProfileName
            } else {
                choose(model.selectedProfileName)
            }
        }.accessibilityIdentifier("reloadProfile")
        Button("Delete…", role: .destructive) { confirmsDelete = true }.accessibilityIdentifier(
            "deleteProfile")
    }
    @ViewBuilder private var createButtons: some View {
        Button("Save New Profile") {
            attempt {
                try model.saveProfile(named: name)
                name = ""
            }
        }
        .disabled(name.isEmpty).accessibilityIdentifier("saveNewProfile")
        Button("Duplicate Profile") {
            attempt {
                try model.saveProfile(named: name, duplicateSelected: true)
                name = ""
            }
        }
        .disabled(name.isEmpty || model.selectedProfile == nil).accessibilityIdentifier("duplicateProfile")
    }
    private func importProfile() {
        let panel = NSOpenPanel()
        panel.title = NSLocalizedString("Import Profile…", comment: "")
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt {
            let profile = try ConversionProfileStore.readProfile(at: url)
            guard let local = profile.localTargets else {
                try model.importProfile(profile)
                return
            }
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("Import Local Profile Paths?", comment: "")
            let paths = [local.outputDirectory, local.pandocExecutable].compactMap { $0?.path }
            alert.informativeText =
                NSLocalizedString(
                    "Keep these paths only if you trust them on this Mac.", comment: ""
                ) + "\n\n" + paths.joined(separator: "\n")
            alert.addButton(withTitle: NSLocalizedString("Import Without Paths", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Keep Local Paths", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                try model.importProfile(profile)
            case .alertSecondButtonReturn:
                try model.importProfile(profile, includeLocalTargets: true)
            default:
                break
            }
        }
    }
    private func exportProfile(_ profile: ConversionProfile, includeLocalTargets: Bool = false) {
        let panel = NSSavePanel()
        panel.title = NSLocalizedString(
            includeLocalTargets ? "Export JSON with Local Paths…" : "Export Portable JSON…", comment: "")
        panel.message = NSLocalizedString("Choose a new JSON file for the saved profile.", comment: "")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = profile.name + ".json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { try model.exportProfile(profile, to: url, includeLocalTargets: includeLocalTargets) }
    }
    private func choose(_ name: String?) {
        if let name, model.profiles.first(where: { $0.name == name })?.localTargets != nil {
            localChoice = name
        } else {
            attempt { try model.selectProfile(named: name) }
        }
    }
    private func attempt(_ action: () throws -> Void) {
        do { try action() } catch { self.error = AppErrorMessage.describe(error) }
    }
}
