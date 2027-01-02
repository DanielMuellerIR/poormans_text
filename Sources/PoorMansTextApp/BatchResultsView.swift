import SwiftUI
import PoorMansTextAppSupport
import PoorMansTextCore

struct BatchResultsView: View {
    @EnvironmentObject private var model: AppModel
    let items: [BatchItem]
    @Binding var selection: Set<String>
    @State private var filter = 0
    @State private var sort = 0
    @State private var query = ""
    @State private var sizes: [String: Int] = [:]
    @State private var ascending = true

    private func status(_ item: BatchItem) -> Int {
        guard let result = item.result else { return 3 }
        return result.diagnostics.isEmpty ? 1 : 2
    }

    private var visible: [BatchItem] {
        let matches = items.filter {
            (filter == 0 || status($0) == filter)
                && (query.isEmpty || $0.input.lastPathComponent.localizedCaseInsensitiveContains(query))
        }
        if sort == 0 { return ascending ? matches : Array(matches.reversed()) }
        let sorted = matches.sorted {
            switch sort {
            case 1:
                return $0.input.lastPathComponent.localizedStandardCompare($1.input.lastPathComponent)
                    == .orderedAscending
            case 2: return status($0) < status($1)
            case 3: return $0.input.pathExtension.lowercased() < $1.input.pathExtension.lowercased()
            case 4: return (sizes[$0.id] ?? -1) < (sizes[$1.id] ?? -1)
            default: return false
            }
        }
        return ascending ? sorted : Array(sorted.reversed())
    }

    var body: some View {
        let rows = visible
        VStack(spacing: 8) {
            HStack {
                TextField("Find a file", text: $query).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("batchSearch")
                Picker("Filter", selection: $filter) {
                    Text("All").tag(0)
                    Text("Converted").tag(1)
                    Text("Warnings").tag(2)
                    Text("Failed").tag(3)
                }.labelsHidden().frame(width: 132)
                Picker("Sort", selection: $sort) {
                    Text("Original order").tag(0)
                    Text("Name").tag(1)
                    Text("Status").tag(2)
                    Text("File Type").tag(3)
                    Text("Size").tag(4)
                }.labelsHidden().frame(width: 142)
                Button {
                    ascending.toggle()
                } label: {
                    Image(systemName: ascending ? "arrow.up" : "arrow.down")
                }.help("Reverse sort order").accessibilityLabel("Reverse sort order")
            }
            List(rows, selection: $selection) { item in
                HStack {
                    let state = status(item)
                    Image(
                        systemName: state == 1
                            ? "checkmark.circle.fill"
                            : state == 2 ? "exclamationmark.triangle.fill" : "xmark.circle.fill"
                    )
                    .foregroundStyle(state == 1 ? Color.green : state == 2 ? Color.orange : Color.red)
                    Text(item.input.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let size = sizes[item.id] {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                            .monospacedDigit()
                    }
                    Text(LocalizedStringKey(state == 1 ? "Converted" : state == 2 ? "Warnings" : "Failed"))
                        .font(.callout)
                }.tag(item.id).help(item.input.path)
            }
            .listStyle(.bordered).frame(minHeight: 65)
            .overlay { if rows.isEmpty { Text("No matching documents.").foregroundStyle(.secondary) } }
            .onAppear { selectVisible(rows, prefer: model.selectedInput) }
            .onChange(of: rows.map(\.id)) { _ in selectVisible(rows, prefer: model.selectedInput) }
            .onChange(of: selection) { ids in
                let current = ids.count == 1 ? ids.first : nil
                if current != model.selectedInput { model.selectedInput = current }
            }
            .task {
                let paths = items.map(\.input)
                sizes = await Task.detached(priority: .utility) {
                    var values = [String: Int]()
                    for url in paths {
                        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                            values[url.path] = size
                        }
                    }
                    return values
                }.value
            }
        }
    }

    private func selectVisible(_ rows: [BatchItem], prefer: String?) {
        let valid = Set(rows.map(\.id))
        selection.formIntersection(valid)
        if selection.isEmpty, let first = prefer.flatMap({ valid.contains($0) ? $0 : nil }) ?? rows.first?.id
        {
            selection = [first]
        }
        if rows.isEmpty { model.selectedInput = nil }
    }
}

struct FormatCatalogView: View {
    @Environment(\.dismiss) private var dismiss
    var pandoc: () -> Void
    var commandLine: () -> Void
    @State private var formats: [FormatAvailability] = []
    @State private var query = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Formats and Tools").font(.title2.bold())
            TextField("Find a format", text: $query).textFieldStyle(.roundedBorder)
            List(
                formats.filter { entry in
                    query.isEmpty
                        || entry.format.requiredTools.contains {
                            $0.rawValue.localizedCaseInsensitiveContains(query)
                        }
                        || entry.format.fileExtensions.contains { $0.localizedCaseInsensitiveContains(query) }
                }, id: \.format.format.rawValue
            ) { item in
                HStack {
                    Image(systemName: item.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle")
                        .foregroundStyle(item.isAvailable ? Color.green : Color.orange)
                        .accessibilityLabel(item.isAvailable ? "Available" : "Unavailable")
                    Text(item.format.fileExtensions.joined(separator: ", ").uppercased())
                    Spacer()
                    if item.format.requiredTools.isEmpty {
                        Text("Built in").foregroundStyle(.secondary)
                    } else {
                        Text(item.format.requiredTools.map(\.rawValue).joined(separator: ", "))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                if formats.contains(where: { $0.missingTools.contains(.pandoc) }) {
                    Button("Install Pandoc…", action: pandoc)
                }
                Button("Command-Line Tool…", action: commandLine)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(minWidth: 520, minHeight: 400)
        .task { formats = await Task.detached { DocumentConverter().formatCatalog() }.value }
    }
}
