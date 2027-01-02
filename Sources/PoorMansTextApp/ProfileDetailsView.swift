import PoorMansTextAppSupport
import PoorMansTextCore
import SwiftUI

struct ProfileDetailsView: View {
    let saved: ConversionProfile
    let current: ConversionProfileOptions
    let profiles: [ConversionProfile]
    let restore: (AppProfileOption) -> Void

    @State private var showsSavedOptions = false
    @State private var comparison = ""

    private var differences: [AppProfileOption] {
        AppProfileOption.all.filter { $0.differs(saved.options, current) }
    }
    private var comparedProfile: ConversionProfile? {
        profiles.first { $0.name == comparison && $0.name != saved.name }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let binding = saved.documentBinding {
                LabeledContent("Document selection") {
                    Text(verbatim: selectionDescription(binding))
                }
            }
            if let destination = saved.localTargets?.outputDirectory {
                path("Destination", destination)
            }
            if let pandoc = saved.localTargets?.pandocExecutable {
                path("Pandoc executable", pandoc)
            }
            DisclosureGroup("Saved Options", isExpanded: $showsSavedOptions) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                    ForEach(AppProfileOption.all) { option in
                        GridRow {
                            Text(verbatim: option.title)
                            Text(verbatim: option.display(saved.options)).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 8)
            }
            if !differences.isEmpty { unsavedValues }
            if profiles.contains(where: { $0.name != saved.name }) { profileComparison }
        }
        .onChange(of: saved.name) { _ in comparison = "" }
        .onChange(of: profiles) { _ in
            if comparedProfile == nil { comparison = "" }
        }
    }

    private var unsavedValues: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Unsaved profile changes").fontWeight(.medium)
            ForEach(differences) { option in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: option.title)
                        Text(verbatim: valueChange(option.display(saved.options), option.display(current)))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button("Use Saved Value") { restore(option) }
                        .help("Restores this option from the saved profile.")
                        .accessibilityIdentifier("restoreProfileValue.\(option.id)")
                }
            }
        }
    }

    private var profileComparison: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Compare with Profile", selection: $comparison) {
                Text("Choose Profile").tag("")
                ForEach(profiles.filter { $0.name != saved.name }, id: \.name) {
                    Text(verbatim: $0.name).tag($0.name)
                }
            }
            .accessibilityIdentifier("compareProfile")
            if let comparedProfile { comparisonDetails(comparedProfile) }
        }
    }

    @ViewBuilder private func comparisonDetails(_ other: ConversionProfile) -> some View {
        let changes = AppProfileOption.all.filter { $0.differs(saved.options, other.options) }
        let differentBinding = saved.documentBinding != other.documentBinding
        let differentDestination = saved.localTargets?.outputDirectory != other.localTargets?.outputDirectory
        let differentPandoc = saved.localTargets?.pandocExecutable != other.localTargets?.pandocExecutable
        if changes.isEmpty && !differentBinding && !differentDestination && !differentPandoc {
            Text("The saved profiles have the same values.").foregroundStyle(.secondary)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                GridRow {
                    Text("Profile option")
                    Text(verbatim: saved.name)
                    Text(verbatim: other.name)
                }
                .fontWeight(.medium)
                ForEach(changes) { option in
                    comparisonRow(option.title, option.display(saved.options), option.display(other.options))
                }
                if differentBinding {
                    comparisonRow(
                        NSLocalizedString("Document selection", comment: ""),
                        bindingDescription(saved.documentBinding), bindingDescription(other.documentBinding)
                    )
                }
                if differentDestination {
                    comparisonRow(
                        NSLocalizedString("Destination", comment: ""),
                        pathDescription(saved.localTargets?.outputDirectory),
                        pathDescription(other.localTargets?.outputDirectory)
                    )
                }
                if differentPandoc {
                    comparisonRow(
                        NSLocalizedString("Pandoc executable", comment: ""),
                        pathDescription(saved.localTargets?.pandocExecutable),
                        pathDescription(other.localTargets?.pandocExecutable)
                    )
                }
            }
            .textSelection(.enabled)
        }
    }

    private func comparisonRow(_ label: String, _ left: String, _ right: String) -> some View {
        GridRow {
            Text(verbatim: label)
            Text(verbatim: left).lineLimit(2).truncationMode(.middle).help(left)
            Text(verbatim: right).lineLimit(2).truncationMode(.middle).help(right)
        }
    }

    private func path(_ title: LocalizedStringKey, _ url: URL) -> some View {
        LabeledContent(title) {
            Text(verbatim: url.path)
                .lineLimit(1).truncationMode(.middle).help(url.path).textSelection(.enabled)
        }
    }

    private func pathDescription(_ url: URL?) -> String {
        url?.path ?? NSLocalizedString("None", comment: "")
    }

    private func bindingDescription(_ binding: ConversionProfileDocumentBinding?) -> String {
        guard let binding else { return NSLocalizedString("None", comment: "") }
        return String(
            format: NSLocalizedString("%@ · file fingerprint %@", comment: ""),
            selectionDescription(binding), String(binding.sha256.prefix(12))
        )
    }

    private func selectionDescription(_ binding: ConversionProfileDocumentBinding) -> String {
        let selection = binding.selection
        if let pages = selection.pdfPages {
            return String(format: NSLocalizedString("PDF pages %@", comment: ""), pages.description)
        }
        if let slides = selection.presentationSlides {
            return String(format: NSLocalizedString("Slides %@", comment: ""), slides.description)
        }
        if let chapters = selection.epubChapters {
            return String(format: NSLocalizedString("EPUB chapters %@", comment: ""), chapters.description)
        }
        if let sheet = selection.spreadsheet {
            let names = sheet.sheetNames?.joined(separator: ", ")
            let scope =
                switch sheet.sheets {
                case "all": NSLocalizedString("All sheets", comment: "")
                case "visible": NSLocalizedString("Visible sheets", comment: "")
                default: sheet.sheets ?? names ?? ""
                }
            let ranges = sheet.cellRanges.map(\.description).joined(separator: ", ")
            let description = String(format: NSLocalizedString("Sheets %@", comment: ""), scope)
            return ranges.isEmpty ? description : "\(description) · \(ranges)"
        }
        return NSLocalizedString("Options bound to one document", comment: "")
    }

    private func valueChange(_ left: String, _ right: String) -> String {
        String(format: NSLocalizedString("Saved: %@ · Current: %@", comment: ""), left, right)
    }
}
