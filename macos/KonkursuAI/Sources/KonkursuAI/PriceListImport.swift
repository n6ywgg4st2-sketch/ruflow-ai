import Foundation

struct PriceListColumns {
    var code: Int?
    var name: Int
    var specification: Int?
    var unit: Int
    var price: Int
}

enum PriceListImport {
    static func csv(_ text: String, separator: Character, supplier: String, columns: PriceListColumns) throws -> [PriceItem] {
        let supplier = supplier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !supplier.isEmpty else { throw TenderError.invalidInput("Įrašykite tiekėjo pavadinimą.") }
        let rows = try parseCSV(text, separator: separator)
        guard rows.count > 1 else { throw TenderError.invalidInput("CSV turi turėti antraštę ir bent vieną duomenų eilutę.") }
        let indexes = [columns.name, columns.unit, columns.price] + [columns.code, columns.specification].compactMap { $0 }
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
            return PriceItem(
                id: UUID().uuidString, supplier: supplier,
                code: columns.code.map { row[$0] } ?? "",
                name: name,
                specification: columns.specification.map { row[$0] } ?? "",
                unit: unit, currency: "EUR", unitPrice: price, validUntil: nil, version: 1
            )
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
