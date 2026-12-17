import Foundation

struct PriceListColumns {
    var code: Int?
    var name: Int
    var specification: Int?
    var unit: Int
    var price: Int
    var validUntil: Int? = nil
}

struct PriceListSheet: Identifiable {
    var id: String { name }
    var name: String
    var rows: [[String]]
}

enum PriceListImport {
    static func sheets(in url: URL) throws -> [PriceListSheet] {
        guard url.pathExtension.lowercased() == "xlsx" else {
            throw TenderError.invalidInput("Pasirinkite .xlsx kainyno failą.")
        }
        let pages = try DocumentProcessor.read(url)
        return try pages.enumerated().map { index, page in
            PriceListSheet(
                name: page.location,
                rows: try tableRows(from: page.text)
            )
        }
    }

    static func csv(_ text: String, separator: Character, supplier: String, columns: PriceListColumns) throws -> [PriceItem] {
        let rows = try parseCSV(text, separator: separator)
        return try items(rows: rows, supplier: supplier, columns: columns)
    }

    static func xlsx(
        _ sheets: [PriceListSheet],
        worksheet: Int,
        supplier: String,
        columns: PriceListColumns
    ) throws -> [PriceItem] {
        guard sheets.indices.contains(worksheet) else {
            throw TenderError.invalidInput("Pasirinkite kainyno darbalapį.")
        }
        return try items(rows: sheets[worksheet].rows, supplier: supplier, columns: columns)
    }

    private static func items(rows: [[String]], supplier: String, columns: PriceListColumns) throws -> [PriceItem] {
        let supplier = supplier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !supplier.isEmpty else { throw TenderError.invalidInput("Įrašykite tiekėjo pavadinimą.") }
        guard rows.count > 1 else { throw TenderError.invalidInput("CSV turi turėti antraštę ir bent vieną duomenų eilutę.") }
        let indexes = [columns.name, columns.unit, columns.price]
            + [columns.code, columns.specification, columns.validUntil].compactMap { $0 }
        guard indexes.allSatisfy({ $0 >= 0 }), Set(indexes).count == indexes.count,
              indexes.allSatisfy({ $0 < rows[0].count }) else {
            throw TenderError.invalidInput("Pasirinkite skirtingus, esamus kainyno stulpelius.")
        }
        return try rows.dropFirst().enumerated().map { index, row in
            guard indexes.allSatisfy({ $0 < row.count }) else {
                throw TenderError.invalidInput("CSV įraše \(index + 2) trūksta stulpelių.")
            }
            let name = row[columns.name].trimmingCharacters(in: .whitespacesAndNewlines)
            let unit = row[columns.unit].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !unit.isEmpty,
                  let price = CostCalculator.parseDecimal(row[columns.price]), price >= 0 else {
                throw TenderError.invalidInput("CSV įraše \(index + 2) neteisingas pavadinimas, vienetas arba kaina.")
            }
            let validUntil: String?
            if let dateColumn = columns.validUntil {
                validUntil = try normalizeDate(row[dateColumn], rowNumber: index + 2)
            } else {
                validUntil = nil
            }
            return PriceItem(
                id: UUID().uuidString, supplier: supplier,
                code: columns.code.map { row[$0] } ?? "",
                name: name,
                specification: columns.specification.map { row[$0] } ?? "",
                unit: unit, currency: "EUR", unitPrice: price, validUntil: validUntil, version: 1
            )
        }
    }

    private static func normalizeDate(_ raw: String, rowNumber: Int) throws -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        for format in ["yyyy-MM-dd", "dd.MM.yyyy", "d.M.yyyy", "dd/MM/yyyy", "d/M/yyyy"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.isLenient = false
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                let output = DateFormatter()
                output.locale = Locale(identifier: "en_US_POSIX")
                output.timeZone = TimeZone(secondsFromGMT: 0)
                output.dateFormat = "yyyy-MM-dd"
                return output.string(from: date)
            }
        }
        throw TenderError.invalidInput("Kainyno įraše \(rowNumber) netinkama galiojimo data. Naudokite YYYY-MM-DD arba DD.MM.YYYY.")
    }

    private static func tableRows(from text: String) throws -> [[String]] {
        let cellPattern = try NSRegularExpression(pattern: #"^([A-Z]+)([0-9]+): (.*)$"#)
        var rows: [Int: [Int: String]] = [:]
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            guard let match = cellPattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let columnRange = Range(match.range(at: 1), in: line),
                  let rowRange = Range(match.range(at: 2), in: line),
                  let valueRange = Range(match.range(at: 3), in: line),
                  let rowNumber = Int(line[rowRange]) else { continue }
            let columnNumber = line[columnRange].utf8.reduce(0) { partial, byte in
                partial * 26 + Int(byte - 64)
            } - 1
            let value = String(line[valueRange])
            guard !value.contains(" [formulė: =") else { continue }
            rows[rowNumber, default: [:]][columnNumber] = value
        }
        guard let lastRow = rows.keys.max(), let lastColumn = rows.values.flatMap(\.keys).max() else { return [] }
        guard lastRow <= 200_000, lastColumn <= 512 else {
            throw TenderError.invalidInput("Kainyno darbalapis viršija saugią importo ribą (200 000 eilučių arba 512 stulpelių).")
        }
        return (1...lastRow).map { row in
            (0...lastColumn).map { rows[row]?[$0] ?? "" }
        }
    }

    static func parseCSV(_ source: String, separator: Character) throws -> [[String]] {
        let chars = Array(source.replacingOccurrences(of: "\u{FEFF}", with: ""))
        var rows: [[String]] = [], row: [String] = []
        var cell = "", quoted = false, closedQuote = false
        var i = 0
        while i < chars.count {
            let char = chars[i]
            if quoted {
                if char == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { cell.append("\""); i += 1 }
                    else { quoted = false; closedQuote = true }
                } else { cell.append(char) }
            } else if char == "\"" {
                guard cell.isEmpty, !closedQuote else { throw TenderError.invalidInput("Netaisyklingos CSV kabutės.") }
                quoted = true
            } else if char == separator || char == "\n" || char == "\r" {
                row.append(cell); cell = ""; closedQuote = false
                if char != separator {
                    if char == "\r", i + 1 < chars.count, chars[i + 1] == "\n" { i += 1 }
                    if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
                    row = []
                }
            } else {
                guard !closedQuote else { throw TenderError.invalidInput("Simboliai po CSV uždarančių kabučių.") }
                cell.append(char)
            }
            i += 1
        }
        guard !quoted else { throw TenderError.invalidInput("Neuždarytos CSV kabutės.") }
        row.append(cell)
        if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
        return rows
    }
}
