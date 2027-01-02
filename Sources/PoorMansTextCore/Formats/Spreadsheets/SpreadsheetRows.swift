/// Die logische Zeilenbreite umfasst auch ausgelassene Zellen. XLSX speichert
/// solche Lücken kompakt, damit eine späte Zelle nicht Tausende leere Werte
/// im Speicher belegt. Dichte ODS- und XLS-Arrays bleiben wie eingelesen.
struct SpreadsheetRow: RandomAccessCollection, Equatable, Sendable {
    private var dense: [SpreadsheetCell]
    private var sparse: [Int: SpreadsheetCell]?
    private(set) var endIndex: Int
    var startIndex: Int { 0 }

    init(_ cells: [SpreadsheetCell] = []) {
        dense = cells
        endIndex = cells.count
    }

    subscript(column: Int) -> SpreadsheetCell {
        get {
            precondition(indices.contains(column))
            if let sparse { return sparse[column] ?? .empty }
            return dense[column]
        }
        set {
            precondition(indices.contains(column))
            if sparse != nil { sparse![column] = newValue } else { dense[column] = newValue }
        }
    }

    /// Diagnosen und Fence-Vorlauf können Lücken ohne Zelltext überspringen.
    var storedColumns: [Int]? { sparse.map { $0.keys.sorted() } }

    mutating func append(_ cell: SpreadsheetCell, at column: Int) {
        precondition(column >= endIndex)
        if column > endIndex { extend(to: column) }
        if sparse != nil { sparse![column] = cell } else { dense.append(cell) }
        endIndex += 1
    }

    mutating func extend(to width: Int) {
        guard width > endIndex else { return }
        if sparse == nil {
            let gap = width - endIndex
            if gap <= dense.count / 2 {
                dense.append(contentsOf: repeatElement(.empty, count: gap))
            } else {
                sparse = Dictionary(uniqueKeysWithValues: dense.enumerated().map { ($0.offset, $0.element) })
                dense = []
            }
        }
        endIndex = width
    }

    func selectingColumns(_ columns: Range<Int>) -> SpreadsheetRow {
        if let sparse {
            var result = SpreadsheetRow()
            var selected = [Int: SpreadsheetCell]()
            if columns.count < sparse.count {
                for column in columns {
                    selected[column - columns.lowerBound] = sparse[column]
                }
            } else {
                for (column, cell) in sparse where columns.contains(column) {
                    selected[column - columns.lowerBound] = cell
                }
            }
            result.sparse = selected
            result.endIndex = columns.count
            return result
        }
        let end = Swift.min(columns.upperBound, dense.count)
        let start = Swift.min(columns.lowerBound, end)
        var result = SpreadsheetRow(Array(dense[start..<end]))
        result.extend(to: columns.count)
        return result
    }

    mutating func trimAfterReading() {
        if let stored = sparse {
            let width = stored.reduce(0) { width, pair in
                pair.value.isEmpty ? width : Swift.max(width, pair.key + 1)
            }
            if width < endIndex {
                sparse = stored.filter { $0.key < width }
                endIndex = width
            }
            // Ein einzelnes Loch in einer sonst dicht gefüllten Zeile soll
            // nicht alle übrigen Zellen dauerhaft zu Dictionary-Einträgen machen.
            if let sparse, sparse.count >= (endIndex + 1) / 2 {
                dense = (0..<endIndex).map { sparse[$0] ?? .empty }
                self.sparse = nil
            }
        } else if let last = dense.lastIndex(where: { !$0.isEmpty }) {
            dense.removeLast(dense.count - last - 1)
            endIndex = dense.count
        } else {
            dense = []
            endIndex = 0
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.endIndex == rhs.endIndex && lhs.elementsEqual(rhs)
    }
}

enum SpreadsheetRows: RandomAccessCollection, Equatable, Sendable {
    case dense([[SpreadsheetCell]])
    case compact([SpreadsheetRow])

    var startIndex: Int { 0 }
    var endIndex: Int {
        switch self {
        case .dense(let rows): rows.count
        case .compact(let rows): rows.count
        }
    }

    subscript(index: Int) -> SpreadsheetRow {
        switch self {
        case .dense(let rows): SpreadsheetRow(rows[index])
        case .compact(let rows): rows[index]
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.endIndex == rhs.endIndex && lhs.elementsEqual(rhs)
    }
}
