import SwiftUI
import PoorMansTextAppSupport
import PoorMansTextCore

struct ConversionQueueView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Queue").font(.title2.bold())
                Spacer()
                Button(model.queuePaused ? "Resume" : "Pause after current documents") {
                    model.setQueuePaused(!model.queuePaused)
                }.disabled(!model.isConverting && model.pendingJobs.isEmpty && !model.queuePaused)
            }
            Text("Each job keeps its settings. Documents already in progress will finish.")
                .foregroundStyle(.secondary)
            List {
                Section("Waiting") {
                    if model.pendingJobs.isEmpty { Text("No jobs waiting.").foregroundStyle(.secondary) }
                    ForEach(model.pendingJobs) { job in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(job.inputs.map(\.lastPathComponent).joined(separator: ", "))
                                    .lineLimit(2).truncationMode(.middle)
                                if let folder = job.values.destinationFolder {
                                    Text(folder.path).lineLimit(1).truncationMode(.middle).font(.caption)
                                } else {
                                    Text("Next to each source").font(.caption)
                                }
                            }
                            Spacer()
                            Button {
                                model.moveJob(job.id, by: -1)
                            } label: {
                                Image(systemName: "arrow.up")
                            }
                            .disabled(job.id == model.pendingJobs.first?.id).help("Move up")
                            .accessibilityLabel("Move up")
                            Button {
                                model.moveJob(job.id, by: 1)
                            } label: {
                                Image(systemName: "arrow.down")
                            }
                            .disabled(job.id == model.pendingJobs.last?.id).help("Move down")
                            .accessibilityLabel("Move down")
                            Button {
                                model.removeJob(job.id)
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .help("Remove from queue").accessibilityLabel("Remove from queue")
                        }.buttonStyle(.borderless)
                    }
                }
                ForEach(model.previousJobs.indices.reversed(), id: \.self) { index in
                    Section("Earlier results") {
                        ForEach(model.previousJobs[index]) { item in
                            HStack {
                                Text(item.input.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if let file = item.markdownFile {
                                    Button("Show in Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([file])
                                    }
                                } else if let reason = item.error {
                                    Text(reason).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }.help(item.input.path)
                        }
                    }
                }
            }
            HStack {
                if !model.previousJobs.isEmpty {
                    Button("Clear History") { model.clearPreviousJobs() }
                        .help("Removes the list from this window. Output files stay in place.")
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(minWidth: 560, minHeight: 360)
    }
}

struct BatchPlanView: View {
    let plan: BatchPreflight
    let decide: (AppModel.PlanChoice) -> Void
    var body: some View {
        let conflicts = plan.entries.filter(\.conflict)
        VStack(alignment: .leading, spacing: 12) {
            Text("Review batch").font(.title2.bold())
            Text("Nothing has been written. Destinations will be checked again when saving.")
                .foregroundStyle(.secondary)
            List(plan.entries) { row in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(row.request.inputURL.lastPathComponent).fontWeight(.medium)
                        Spacer()
                        if let format = row.format {
                            Text(format.rawValue.uppercased()).foregroundStyle(.secondary)
                        } else {
                            Text("Unknown format").foregroundStyle(.orange)
                        }
                    }.help(row.request.inputURL.path)
                    Text(row.destination.path).lineLimit(1).truncationMode(.middle).help(row.destination.path)
                    if row.conflict {
                        HStack {
                            Label("Output already in use", systemImage: "exclamationmark.triangle")
                            if let newName = row.alternative { Text("→ " + newName.lastPathComponent) }
                        }.foregroundStyle(.orange)
                    }
                    if !row.missingTools.isEmpty {
                        Text(
                            String(
                                format: NSLocalizedString("Missing tools: %@", comment: ""),
                                row.missingTools.map(\.rawValue).joined(separator: ", "))
                        ).foregroundStyle(.orange)
                    }
                }.padding(.vertical, 3)
            }
            HStack {
                Button("Cancel") { decide(.cancel) }.keyboardShortcut(.cancelAction)
                Spacer()
                if conflicts.isEmpty {
                    Button("Convert") { decide(.original) }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Skip conflicts") { decide(.skipConflicts) }
                        .help("Keep conflicting inputs in the results for a later retry.")
                    Button("Use free names") { decide(.renameConflicts) }
                        .disabled(conflicts.contains { $0.alternative == nil })
                        .help("Use the suggested names without overwriting existing folders.")
                }
            }
        }.padding(20).frame(minWidth: 550, minHeight: 390)
    }
}
