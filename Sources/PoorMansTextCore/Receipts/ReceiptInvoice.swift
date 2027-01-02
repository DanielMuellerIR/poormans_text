import Foundation

public struct ReceiptLineItem: Encodable, Sendable {
    public let position: String?
    public let description: String
    public let quantity: String?
    public let unitPrice: String?
    public let amount: String
    public let sources: [ReceiptEvidence]
}

public struct ReceiptTotals: Encodable, Sendable {
    public enum Status: String, Encodable, Sendable {
        case matched, mismatch, incomplete, ambiguous
    }

    public struct Candidates: Encodable, Sendable {
        public let net: [ReceiptEvidence]?
        public let tax: [ReceiptEvidence]?
        public let gross: [ReceiptEvidence]?
    }

    public let net: ReceiptEvidence?
    public let tax: ReceiptEvidence?
    public let gross: ReceiptEvidence?
    public let status: Status
    public let candidates: Candidates?
}

struct ReceiptInvoice: Sendable {
    var lineItems: [ReceiptLineItem] = []
    var lineItemsMayBeIncomplete = false
    var totals: ReceiptTotals?

    private enum Column: Hashable {
        case position, description, quantity, unitPrice, amount
    }

    private enum Total: Hashable {
        case net, tax, gross
    }

    private struct Amount {
        let value: Decimal
        let evidence: ReceiptEvidence
        let currency: String?
        var uncertainLabel = false

        var isUncertain: Bool { uncertainLabel || evidence.uncertain == true }
    }

    private static let headers: [(Column, Set<String>)] = [
        (.position, ["pos", "position", "line"]),
        (
            .description,
            ["description", "item description", "bezeichnung", "beschreibung", "artikel", "leistung"]
        ),
        (.quantity, ["quantity", "qty", "menge", "anzahl"]),
        (.unitPrice, ["unit price", "unit cost", "price", "einzelpreis", "stuckpreis", "stueckpreis"]),
        (.amount, ["amount", "line total", "total", "gesamtpreis", "gesamt", "betrag", "nettobetrag"]),
    ]
    private static let totalLabels: [(Total, Set<String>)] = [
        (
            .net,
            [
                "subtotal", "net", "net total", "net amount", "netto", "nettobetrag", "summe netto",
                "nettosumme",
            ]
        ),
        (
            .tax,
            [
                "tax", "vat", "tax amount", "vat amount", "sales tax", "mwst", "ust", "mehrwertsteuer",
                "umsatzsteuer",
            ]
        ),
        (
            .gross,
            [
                "total", "total due", "amount due", "grand total", "invoice total", "gross", "gross total",
                "gross amount",
                "brutto", "bruttobetrag", "gesamtbetrag", "rechnungsbetrag", "summe brutto", "endbetrag",
            ]
        ),
    ]
    private static let paymentLabels: Set<String> = [
        "amount paid", "paid", "payment", "payments", "balance", "balance due",
        "remaining balance", "change", "change due", "credit", "deposit",
        "bezahlt", "bereits bezahlt", "gezahlt", "zahlung", "zahlungen",
        "restbetrag", "offener betrag", "restzahlung", "anzahlung",
        "guthaben", "ruckgeld", "rueckgeld", "wechselgeld",
    ]
    private static let currencyCodes: [String: String] = [
        "EUR": "EUR", "€": "EUR", "USD": "USD", "US$": "USD", "$": "$",
        "GBP": "GBP", "£": "GBP", "CHF": "CHF", "CAD": "CAD", "AUD": "AUD",
    ]
    private static let moneyPattern = try! NSRegularExpression(
        pattern: #"^[+-]?(?:[0-9]+|[0-9]{1,3}(?:[.,'’ ][0-9]{3})+)[.,][0-9]{2}$"#)
    private static let quantityPattern = try! NSRegularExpression(pattern: #"^[+-]?[0-9]+(?:[.,][0-9]+)?$"#)
    private static let positionPattern = try! NSRegularExpression(pattern: #"^[0-9]+(?:[.-][0-9]+)*[.)]?$"#)

    static func analyze<Failure: Error>(
        _ pages: [ReceiptPage], checkCancellation: () throws(Failure) -> Void
    ) throws(Failure) -> Self {
        var items: [ReceiptLineItem] = []
        var totals: [Total: [Amount]] = [:]
        var incomplete = false
        var itemEvidenceCount = 0
        for (page, receiptPage) in pages.enumerated() {
            try checkCancellation()
            let words = receiptPage.readingOrderWords
            var columns: [(column: Column, x: Double)]?
            var tableRows = 0
            let pageRows = rows(words)
            var possibleTotals: [(Total, Amount)?] = []
            possibleTotals.reserveCapacity(pageRows.count)
            for (index, row) in pageRows.enumerated() {
                if index.isMultiple(of: 256) { try checkCancellation() }
                possibleTotals.append(total(row, page: page))
            }
            var nextNonTotal = 0
            var afterPayments = 0
            var totalKinds = Set<Total>()
            var uncertainHeader = false
            for (index, row) in pageRows.enumerated() {
                if index.isMultiple(of: 256) { try checkCancellation() }
                let possibleTotal = possibleTotals[index]
                let possibleItem = columns.flatMap { lineItem(row, columns: $0, page: page) }
                var continuesTable = false
                var trailingItemAfterTotals = false
                if possibleTotal != nil, let layout = columns {
                    if nextNonTotal <= index {
                        totalKinds.removeAll(keepingCapacity: true)
                        nextNonTotal = index
                        while nextNonTotal < pageRows.count, let amount = possibleTotals[nextNonTotal] {
                            totalKinds.insert(amount.0)
                            if nextNonTotal.isMultiple(of: 256) { try checkCancellation() }
                            nextNonTotal += 1
                        }
                        afterPayments = nextNonTotal
                        while afterPayments < pageRows.count,
                            paymentRow(pageRows[afterPayments], page: page)
                        {
                            if afterPayments.isMultiple(of: 256) { try checkCancellation() }
                            afterPayments += 1
                        }
                    }
                    let hasFollowingItem =
                        afterPayments < pageRows.count
                        && header(pageRows[afterPayments]) == nil
                        && lineItem(pageRows[afterPayments], columns: layout, page: page) != nil
                    // Eine einzelne „Tax“-Position kann Teil der Tabelle sein, solange
                    // direkt dahinter (ohne Zahlungszeile) weitere Positionen folgen.
                    // Eine mehrteilige Summengruppe oder eine Zahlungszeile beendet die
                    // Tabelle; eine unerwartete Folgezeile bleibt aber prüfpflichtig.
                    if possibleItem != nil, totalKinds.count == 1, afterPayments == nextNonTotal,
                        hasFollowingItem
                    {
                        continuesTable = true
                        incomplete = true
                    } else if hasFollowingItem {
                        trailingItemAfterTotals = true
                    }
                }

                if let (kind, amount) = possibleTotal, !continuesTable {
                    if let duplicate = totals[kind, default: []].firstIndex(where: {
                        $0.value == amount.value && $0.currency == amount.currency
                    }) {
                        if totals[kind]?[duplicate].isUncertain == true, !amount.isUncertain {
                            totals[kind]?[duplicate] = amount
                        }
                    } else if totals[kind, default: []].count < 20 {
                        totals[kind, default: []].append(amount)
                    }
                    if columns != nil, tableRows == 0 || trailingItemAfterTotals { incomplete = true }
                    columns = nil
                } else if let header = header(row) {
                    if columns != nil, tableRows == 0 { incomplete = true }
                    columns = header
                    uncertainHeader = row.contains { $0.source.isUncertain }
                    tableRows = 0
                } else if let layout = columns {
                    guard let item = possibleItem else {
                        // Fortgesetzte Beschreibungen oder neue Positionsnummern
                        // bleiben im Beleg und werden als offene Tabelle gemeldet.
                        let first = row[0]
                        let descriptionStart = layout.first(where: { $0.column == .description })?.x
                        let positionStart = layout.first(where: { $0.column == .position })?.x
                        let continuation = descriptionStart.map { abs(first.bounds.minX - $0) < 4 } ?? false
                        let nextPosition = positionStart.map { abs(first.bounds.minX - $0) < 4 } ?? false
                        if tableRows == 0 || continuation
                            || (nextPosition && matches(first.text, positionPattern))
                        {
                            incomplete = true
                        }
                        columns = nil
                        continue
                    }
                    guard items.count < 2_000, itemEvidenceCount + item.sources.count <= 8_000 else {
                        incomplete = true
                        columns = nil
                        continue
                    }
                    items.append(item)
                    if uncertainHeader || item.sources.contains(where: { $0.uncertain == true }) {
                        incomplete = true
                    }
                    tableRows += 1
                    itemEvidenceCount += item.sources.count
                }
            }
            if columns != nil, tableRows == 0 { incomplete = true }
        }
        return Self(lineItems: items, lineItemsMayBeIncomplete: incomplete, totals: reconcile(totals))
    }

    private static func rows(_ words: [ReceiptPositionedWord]) -> [[ReceiptPositionedWord]] {
        let ordered = words.sorted {
            let a = $0.bounds
            let b = $1.bounds
            return a.midY == b.midY ? a.minX < b.minX : a.midY > b.midY
        }
        var result: [[ReceiptPositionedWord]] = []
        var row: [ReceiptPositionedWord] = []
        var reference = CGRect.null
        for word in ordered {
            let bounds = word.bounds
            if row.isEmpty
                || reference.midY - bounds.midY > min(1.7, min(reference.height, bounds.height) * 0.6)
            {
                if !row.isEmpty { result.append(row.sorted { $0.bounds.minX < $1.bounds.minX }) }
                row = []
                reference = bounds
            }
            row.append(word)
        }
        if !row.isEmpty { result.append(row.sorted { $0.bounds.minX < $1.bounds.minX }) }
        return result
    }

    private static func header(_ row: [ReceiptPositionedWord]) -> [(column: Column, x: Double)]? {
        guard (2...20).contains(row.count) else { return nil }
        var result: [(column: Column, x: Double)] = []
        var index = 0
        while index < row.count {
            let one = normalized(row[index].text)
            let two =
                index + 1 < row.count
                ? one + " " + normalized(row[index + 1].text) : ""
            if let match = headers.first(where: { $0.1.contains(two) }) {
                result.append((match.0, row[index].bounds.minX))
                index += 2
            } else if let match = headers.first(where: { $0.1.contains(one) }) {
                result.append((match.0, row[index].bounds.minX))
                index += 1
            } else {
                return nil
            }
        }
        let columns = Set(result.map(\.column))
        guard columns.count == result.count, columns.contains(.description), columns.contains(.amount)
        else { return nil }
        return result
    }

    private static func lineItem(
        _ row: [ReceiptPositionedWord], columns: [(column: Column, x: Double)], page: Int
    ) -> ReceiptLineItem? {
        guard (2...40).contains(row.count) else { return nil }
        var cells: [Column: [ReceiptPositionedWord]] = [:]
        for word in row {
            // Der Spaltenanfang kann bei rechtsbündigen Zahlen leicht wandern.
            let column = columns.last(where: { word.bounds.minX >= $0.x - 4 }) ?? columns[0]
            cells[column.column, default: []].append(word)
        }
        let description = text(cells[.description] ?? [])
        guard description.unicodeScalars.contains(where: CharacterSet.letters.contains),
            let amount = monetary(cells[.amount] ?? [], page: page)
        else { return nil }
        let pos = cells[.position].map(text)
        let qty = cells[.quantity].map(text)
        let unit = cells[.unitPrice].flatMap { monetary($0, page: page)?.evidence.text }
        if let pos, !matches(pos, positionPattern) { return nil }
        if let qty, !matches(qty, quantityPattern) { return nil }
        if cells[.unitPrice] != nil && unit == nil { return nil }
        return ReceiptLineItem(
            position: pos, description: description, quantity: qty, unitPrice: unit,
            amount: amount.evidence.text, sources: row.map { evidence([$0], page: page) })
    }

    private static func total(_ row: [ReceiptPositionedWord], page: Int) -> (Total, Amount)? {
        guard (2...16).contains(row.count) else { return nil }
        for index in 1..<row.count {
            let label = normalized(text(Array(row[..<index])))
            guard let kind = totalLabels.first(where: { $0.1.contains(label) })?.0 ?? taxLabel(label),
                var amount = monetary(Array(row[index...]), page: page)
            else { continue }
            amount.uncertainLabel = row[..<index].contains { $0.source.isUncertain }
            return (kind, amount)
        }
        return nil
    }

    private static func paymentRow(_ row: [ReceiptPositionedWord], page: Int) -> Bool {
        guard (2...16).contains(row.count) else { return false }
        for index in 1..<row.count {
            let label = normalized(text(Array(row[..<index])))
            if paymentLabels.contains(label), monetary(Array(row[index...]), page: page) != nil {
                return true
            }
        }
        return false
    }

    private static func taxLabel(_ label: String) -> Total? {
        // Nur beim Steuerlabel ist ein angehängter Prozentsatz üblich.
        let trimmed = label.trimmingCharacters(in: CharacterSet(charactersIn: ") "))
        guard trimmed.hasSuffix("%") else { return nil }
        let bare = trimmed.dropLast().trimmingCharacters(in: .whitespaces)
        guard let separator = bare.lastIndex(where: { $0 == " " || $0 == "(" }),
            matches(String(bare[bare.index(after: separator)...]), quantityPattern)
        else { return nil }
        let prefix = normalized(String(bare[..<separator]))
        return totalLabels.first(where: { $0.0 == .tax && $0.1.contains(prefix) })?.0
    }

    private static func monetary(_ words: [ReceiptPositionedWord], page: Int) -> Amount? {
        guard (1...6).contains(words.count) else { return nil }
        var token = text(words)
        var currency: String?
        for marker in currencyCodes.keys.sorted(by: { $0.count > $1.count }) {
            if token.hasPrefix(marker) {
                currency = currencyCodes[marker]
                token = String(token.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
                break
            }
            if token.hasSuffix(marker) {
                currency = currencyCodes[marker]
                token = String(token.dropLast(marker.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        token = token.replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .replacingOccurrences(of: "\u{202f}", with: " ")
        guard matches(token, moneyPattern), let point = token.lastIndex(where: { $0 == "." || $0 == "," })
        else { return nil }
        let integer = token[..<point]
        let separators = Set(integer.filter { ".,'’ ".contains($0) })
        guard separators.count <= 1, !separators.contains(token[point]),
            integer.filter(\.isNumber).count <= 20
        else { return nil }
        let digits = integer.filter { $0.isNumber || $0 == "-" || $0 == "+" }
        let fraction = token[token.index(after: point)...]
        guard let value = Decimal(string: digits + "." + fraction, locale: Locale(identifier: "en_US_POSIX"))
        else { return nil }
        return Amount(value: value, evidence: evidence(words, page: page), currency: currency)
    }

    private static func reconcile(_ totals: [Total: [Amount]]) -> ReceiptTotals? {
        guard !totals.isEmpty else { return nil }
        func unique(_ kind: Total) -> Amount? {
            guard let amounts = totals[kind], amounts.count == 1 else { return nil }
            return amounts[0]
        }
        let net = unique(.net)
        let tax = unique(.tax)
        let gross = unique(.gross)
        let status: ReceiptTotals.Status
        if totals.values.contains(where: { $0.count > 1 || $0.contains(where: \.isUncertain) }) {
            status = .ambiguous
        } else if let net, let tax, let gross {
            let currencies = Set([net.currency, tax.currency, gross.currency].compactMap { $0 })
            if currencies.count > 1 {
                status = .ambiguous
            } else {
                status = net.value + tax.value == gross.value ? .matched : .mismatch
            }
        } else {
            status = .incomplete
        }
        func candidates(_ kind: Total) -> [ReceiptEvidence]? {
            guard let amounts = totals[kind], amounts.count > 1 else { return nil }
            return amounts.map(\.evidence)
        }
        let conflicts = ReceiptTotals.Candidates(
            net: candidates(.net), tax: candidates(.tax), gross: candidates(.gross))
        let hasConflicts = conflicts.net != nil || conflicts.tax != nil || conflicts.gross != nil
        return ReceiptTotals(
            net: net?.evidence, tax: tax?.evidence, gross: gross?.evidence, status: status,
            candidates: hasConflicts ? conflicts : nil)
    }

    private static func evidence(_ words: [ReceiptPositionedWord], page: Int) -> ReceiptEvidence {
        let bounds = words.reduce(CGRect.null) { $0.union($1.source.rectangle.cgRect) }
        return ReceiptEvidence(
            page: page, rectangle: ReceiptRectangle(bounds), text: text(words),
            origin: words.contains(where: { $0.source.origin == .ocr }) ? .ocr : .embeddedText,
            isUncertain: words.contains { $0.source.isUncertain })
    }

    private static func text(_ words: [ReceiptPositionedWord]) -> String {
        words.map(\.text).joined(separator: " ")
    }

    static func normalized(_ value: String) -> String {
        value.folding(
            options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")
        )
        .trimmingCharacters(in: CharacterSet(charactersIn: ":. ").union(.whitespacesAndNewlines))
    }

    private static func matches(_ text: String, _ pattern: NSRegularExpression) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
