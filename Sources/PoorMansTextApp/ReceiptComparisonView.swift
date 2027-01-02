import Foundation
import PoorMansTextCore
import SwiftUI

struct ReceiptComparisonView: View {
    let evaluation: ReceiptBatchEvaluation
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Test PDF Results").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    GroupBox("PDF Documents") {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                            headings
                            ForEach(evaluation.documents.indices, id: \.self) { index in
                                let document = evaluation.documents[index]
                                counts(
                                    title: URL(fileURLWithPath: document.source).lastPathComponent,
                                    confirmed: document.confirmed, missing: document.missing,
                                    ambiguous: document.ambiguous
                                )
                                .help(document.source)
                                if let diagnostic = document.diagnostic {
                                    Text(verbatim: diagnostic).font(.caption).foregroundStyle(.secondary)
                                        .gridCellColumns(4)
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                    GroupBox("Fields Across Test PDFs") {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                            headings
                            ForEach(evaluation.fields.indices, id: \.self) { index in
                                let field = evaluation.fields[index]
                                counts(
                                    title: field.field, confirmed: field.confirmed, missing: field.missing,
                                    ambiguous: field.ambiguous)
                            }
                        }
                        .padding(.top, 6)
                    }
                }
            }
            Text("Counts show mask matches before manual corrections.").font(.caption).foregroundStyle(
                .secondary)
            HStack {
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 340, idealHeight: 460)
    }

    private var headings: some View {
        GridRow {
            Spacer()
            Text("Confirmed")
            Text("Missing")
            Text("Ambiguous")
        }
        .font(.caption.weight(.medium))
    }

    private func counts(title: String, confirmed: Int, missing: Int, ambiguous: Int) -> some View {
        GridRow {
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
            Text(confirmed.formatted()).gridColumnAlignment(.trailing)
            Text(missing.formatted()).gridColumnAlignment(.trailing)
            Text(ambiguous.formatted()).gridColumnAlignment(.trailing)
        }
        .monospacedDigit()
    }
}
