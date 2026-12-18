import Foundation
import PDFKit

enum ExcelValueType: String, CaseIterable, Codable {
    case text, decimal, integer, currency, percentage, date

    var label: String {
        switch self {
        case .text: return "Tekstas"
        case .decimal: return "Dešimtainis skaičius"
        case .integer: return "Sveikasis skaičius"
        case .currency: return "Valiuta"
        case .percentage: return "Procentai"
        case .date: return "Data (MMMM-MM-DD)"
        }
    }
}

struct ExcelCellMapping: Equatable, Identifiable {
    var id: String { "\(worksheet):\(cell)" }
    var worksheet: String
    var cell: String
    var value: String
    var valueType: ExcelValueType = .text
}

struct ExcelTableRow: Identifiable {
    var id: String { "\(worksheet):\(row)" }
    let worksheet: String
    let sheetName: String
    let row: Int
    let position: String
    let name: String
    let specification: String
    let unit: String
    let quantity: String
    let priceCell: String
    let price: String
    let priceCellExists: Bool
    let priceIsFormula: Bool
    let total: String
}

enum CustomerPriceMappings {
    static func suggestions(rows: [ExcelTableRow], materials: [TenderMaterial]) -> [ExcelCellMapping] {
        func normalized(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "lt_LT"))
        }
        return rows.compactMap { row in
            guard row.priceCellExists, row.price.isEmpty, !row.priceIsFormula,
                  !row.specification.isEmpty, !row.unit.isEmpty, !row.quantity.isEmpty,
                  let quantity = CostCalculator.parseDecimal(row.quantity) else { return nil }
            let candidates = materials.filter { material in
                material.status == .confirmed && material.sellingPriceConfirmed && material.unitSellingPrice != nil
                    && normalized(material.position ?? "") == normalized(row.position)
                    && normalized(material.name) == normalized(row.name)
                    && normalized(material.specification) == normalized(row.specification)
                    && normalized(material.unit ?? "") == normalized(row.unit)
                    && material.quantity.flatMap(CostCalculator.parseDecimal) == quantity
            }
            guard candidates.count == 1, let price = candidates.first?.unitSellingPrice else { return nil }
            return ExcelCellMapping(worksheet: row.worksheet, cell: row.priceCell,
                                    value: NSDecimalNumber(decimal: price).stringValue, valueType: .currency)
        }
    }
}

enum CustomerDocumentPolicy {
    static func canAutofillField(key: String, label: String) -> Bool {
        let text = (key + " " + label).lowercased()
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "lt_LT"))
            .filter { $0.isLetter || $0.isNumber }
        let restricted = ["savikain", "tiekej", "peln", "antkain", "kain", "suma", "verte",
                          "cost", "supplier", "profit", "markup", "price", "total"]
        return !restricted.contains { text.contains($0) }
    }
}

struct ExcelWorksheet: Identifiable {
    var id: String { path }
    let path: String
    let name: String
}

struct PDFPositionedText {
    let page: Int
    let bounds: CGRect
    let value: String
}

struct PDFOCRSuggestion: Identifiable {
    var id: String { "\(page):\(suggestedKey):\(bounds.minX):\(bounds.minY)" }
    let page: Int
    let bounds: CGRect
    let label: String
    let suggestedKey: String
}

struct PDFOCRScan {
    let suggestions: [PDFOCRSuggestion]
    let issues: [String]
}

struct WordTableField: Identifiable {
    var id: String { "table:\(row):\(column)" }
    let row: Int
    let column: Int
    let label: String
    let suggestedKey: String
}

struct WordTableMapping {
    let field: WordTableField
    let value: String
}

struct WordContentField: Identifiable {
    var id: String { "content:\(index)" }
    let index: Int
    let label: String
    let suggestedKey: String
}

struct WordContentMapping {
    let field: WordContentField
    let value: String
}

struct WordUnderlineField: Identifiable {
    var id: String { "underline:\(index)" }
    let index: Int
    let label: String
    let suggestedKey: String
}

struct WordUnderlineMapping {
    let field: WordUnderlineField
    let value: String
}

enum DocumentFiller {
    static func validateDraftFilename(_ destination: URL) throws {
        let name = destination.deletingPathExtension().lastPathComponent
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "lt_LT"))
        guard name.hasSuffix("_juodrastis") else {
            throw TenderError.invalidInput("Galutinis eksportas neparengtas. Juodraščio failo pavadinimas privalo baigtis „_juodrastis“.")
        }
    }

    private static let wordAliases: [String: String] = [
        "imones pavadinimas": "company_name", "tiekejo pavadinimas": "company_name",
        "imones kodas": "company_code", "pvm moketojo kodas": "vat_code",
        "imones adresas": "company_address", "buveines adresas": "company_address",
        "banko rekvizitai": "company_bank", "vadovas": "company_director",
        "kontaktinis asmuo": "company_contacts", "kontaktai": "company_contacts",
        "konkurso pavadinimas": "tender_title", "uzsakovas": "tender_organization",
        "pasiulymo pateikimo terminas": "tender_deadline", "pasiulymo suma": "offer_total",
        "pasiulymo kaina": "offer_total"
    ]

    private static func wordKey(for label: String) -> String? {
        let normalized = label.lowercased().folding(options: .diacriticInsensitive, locale: Locale(identifier: "lt_LT"))
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let key = wordAliases[normalized] { return key }
        let rawKey = normalized.replacingOccurrences(of: " ", with: "_")
        return wordAliases.values.contains(rawKey) ? rawKey : nil
    }

    static func wordContentFields(at source: URL) throws -> [WordContentField] {
        let archive = try extract(source)
        defer { try? FileManager.default.removeItem(at: archive.root) }
        let document = try XMLDocument(contentsOf: archive.root.appendingPathComponent("word/document.xml"), options: .nodePreserveAll)
        return wordContentFields(in: document)
    }

    private static func wordContentFields(in document: XMLDocument) -> [WordContentField] {
        descendants(of: document, named: "sdt").enumerated().compactMap { index, control in
            var ancestor = control.parent
            while let node = ancestor {
                if (node.localName ?? node.name) == "sdt" { return nil }
                ancestor = node.parent
            }
            let children = (control.children ?? []).compactMap { $0 as? XMLElement }
            guard let properties = children.first(where: { ($0.localName ?? $0.name) == "sdtPr" }),
                  let content = children.first(where: { ($0.localName ?? $0.name) == "sdtContent" }),
                  descendants(of: properties, named: "text").count == 1,
                  ["lock", "dataBinding", "temporary"].allSatisfy({ descendants(of: properties, named: $0).isEmpty }),
                  descendants(of: content, named: "sdt").isEmpty,
                  descendants(of: content, named: "p").count <= 1,
                  ["drawing", "pict", "object", "fldChar", "instrText", "hyperlink", "br", "tab", "cr"].allSatisfy({
                      descendants(of: content, named: $0).isEmpty
                  }) else { return nil }
            let texts = descendants(of: content, named: "t")
            guard !texts.isEmpty else { return nil }
            let text = texts.map { $0.stringValue ?? "" }.joined()
            guard !text.contains("{{"),
                  !descendants(of: properties, named: "showingPlcHdr").isEmpty
                    || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let labels = ["alias", "tag"].flatMap { descendants(of: properties, named: $0) }
            for labelNode in labels {
                guard let label = labelNode.attributes?.first(where: { ($0.localName ?? $0.name) == "val" })?.stringValue,
                      let key = wordKey(for: label) else { continue }
                return WordContentField(index: index, label: label, suggestedKey: key)
            }
            return nil
        }
    }

    private static func wordParagraphIsProtected(_ paragraph: XMLElement) -> Bool {
        var controls = descendants(of: paragraph, named: "sdt")
        var ancestor = paragraph.parent
        while let node = ancestor {
            if let element = node as? XMLElement, (element.localName ?? element.name) == "sdt" {
                controls.append(element)
            }
            ancestor = node.parent
        }
        return controls.contains { control in
            let properties = (control.children ?? []).compactMap { $0 as? XMLElement }
                .first { ($0.localName ?? $0.name) == "sdtPr" }
            guard let properties else { return true }
            return ["lock", "dataBinding"].contains { !descendants(of: properties, named: $0).isEmpty }
        }
    }

    static func wordUnderlineFields(at source: URL) throws -> [WordUnderlineField] {
        let archive = try extract(source)
        defer { try? FileManager.default.removeItem(at: archive.root) }
        let document = try XMLDocument(contentsOf: archive.root.appendingPathComponent("word/document.xml"), options: .nodePreserveAll)
        return try wordUnderlineFields(in: document)
    }

    private static func wordUnderlineFields(in document: XMLDocument) throws -> [WordUnderlineField] {
        let pattern = try NSRegularExpression(pattern: #"^\s*(.+?)\s*:\s*(_{3,})\s*$"#)
        return descendants(of: document, named: "p").enumerated().compactMap { index, paragraph in
            guard !wordParagraphIsProtected(paragraph),
                  ["sdt", "drawing", "pict", "object", "fldChar", "instrText", "hyperlink", "tab", "br", "cr"]
                    .allSatisfy({ descendants(of: paragraph, named: $0).isEmpty }) else { return nil }
            var ancestor = paragraph.parent
            while let node = ancestor {
                if (node.localName ?? node.name) == "sdt" { return nil }
                ancestor = node.parent
            }
            let text = descendants(of: paragraph, named: "t").map { $0.stringValue ?? "" }.joined()
            guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let labelRange = Range(match.range(at: 1), in: text) else { return nil }
            let label = String(text[labelRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let key = wordKey(for: label) else { return nil }
            return WordUnderlineField(index: index, label: label, suggestedKey: key)
        }
    }

    private static func replaceWordText(nodes: [XMLElement], range: NSRange, value: String) throws {
        let parts = nodes.map { $0.stringValue ?? "" }
        var offset = 0
        var first: Int?
        var last: Int?
        for (index, part) in parts.enumerated() {
            let end = offset + (part as NSString).length
            if first == nil && range.location < end { first = index }
            if range.location + range.length <= end && first != nil {
                last = index
                break
            }
            offset = end
        }
        guard let start = first, let end = last else {
            throw TenderError.unreadable("Nepavyko susieti Word teksto su fragmentais.")
        }
        let startOffset = parts[..<start].reduce(0) { $0 + ($1 as NSString).length }
        let endOffset = parts[..<end].reduce(0) { $0 + ($1 as NSString).length }
        let prefix = (parts[start] as NSString).substring(to: range.location - startOffset)
        let suffix = (parts[end] as NSString).substring(from: range.location + range.length - endOffset)
        nodes[start].stringValue = start == end ? prefix + value + suffix : prefix + value
        if start != end {
            for index in (start + 1)..<end { nodes[index].stringValue = "" }
            nodes[end].stringValue = suffix
        }
        if nodes[start].attribute(forName: "xml:space") == nil {
            nodes[start].addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
        }
    }

    static func wordTableFields(at source: URL) throws -> [WordTableField] {
        let archive = try extract(source)
        defer { try? FileManager.default.removeItem(at: archive.root) }
        let url = archive.root.appendingPathComponent("word/document.xml")
        let document = try XMLDocument(contentsOf: url, options: .nodePreserveAll)
        return wordTableFields(in: document)
    }

    private static func wordTableFields(in document: XMLDocument) -> [WordTableField] {
        func text(_ cell: XMLElement) -> String {
            descendants(of: cell, named: "t").map { $0.stringValue ?? "" }.joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var result: [WordTableField] = []
        for (rowIndex, row) in descendants(of: document, named: "tr").enumerated() {
            let cells = (row.children ?? []).compactMap { $0 as? XMLElement }
                .filter { ($0.localName ?? $0.name) == "tc" }
            guard cells.count >= 2 else { continue }
            for index in 1..<cells.count {
                let label = text(cells[index - 1])
                guard let key = wordKey(for: label) else { continue }
                let content = text(cells[index]).trimmingCharacters(in: CharacterSet(charactersIn: "_ \t\n\r"))
                guard content.isEmpty,
                      ["drawing", "pict", "object", "fldChar", "instrText", "sdt", "hyperlink"].allSatisfy({
                          descendants(of: cells[index], named: $0).isEmpty
                      }) else { continue }
                result.append(WordTableField(row: rowIndex, column: index, label: label, suggestedKey: key))
            }
        }
        return result
    }

    static func excelWorksheets(at source: URL) throws -> [ExcelWorksheet] {
        let archive = try extract(source)
        defer { try? FileManager.default.removeItem(at: archive.root) }
        return try excelWorksheets(in: archive.root)
    }

    private static func excelWorksheets(in root: URL) throws -> [ExcelWorksheet] {
        let workbookURL = root.appendingPathComponent("xl/workbook.xml")
        let relationshipsURL = root.appendingPathComponent("xl/_rels/workbook.xml.rels")
        let workbook = try XMLDocument(contentsOf: workbookURL, options: .nodePreserveAll)
        let relationships = try XMLDocument(contentsOf: relationshipsURL, options: .nodePreserveAll)
        var targets: [String: String] = [:]
        var otherRelationships = Set<String>()
        var otherSheets = Set<String>()
        for relationship in descendants(of: relationships, named: "Relationship") {
            guard let id = relationship.attribute(forName: "Id")?.stringValue,
                  let type = relationship.attribute(forName: "Type")?.stringValue,
                  targets[id] == nil, !otherRelationships.contains(id) else {
                throw TenderError.invalidInput("Netinkamas arba pasikartojantis Excel ryšys.")
            }
            guard type.hasSuffix("/worksheet") else {
                otherRelationships.insert(id)
                if ["/chartsheet", "/dialogsheet", "/macrosheet"].contains(where: type.hasSuffix) {
                    otherSheets.insert(id)
                }
                continue
            }
            guard relationship.attribute(forName: "TargetMode")?.stringValue?.lowercased() != "external",
                  let target = relationship.attribute(forName: "Target")?.stringValue,
                  let decoded = target.removingPercentEncoding,
                  !decoded.contains(where: { "\\?#[*]".contains($0) }) else {
                throw TenderError.invalidInput("Netinkamas Excel darbalapio ryšys.")
            }
            let base = root.standardizedFileURL.resolvingSymlinksInPath()
            let url = (decoded.hasPrefix("/")
                ? base.appendingPathComponent(String(decoded.dropFirst()))
                : base.appendingPathComponent("xl").appendingPathComponent(decoded)).standardizedFileURL
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            let directory = base.appendingPathComponent("xl/worksheets").standardizedFileURL
            guard directory.resolvingSymlinksInPath() == directory, resolved == url,
                  resolved.deletingLastPathComponent() == directory,
                  resolved.pathExtension.lowercased() == "xml",
                  try FileManager.default.attributesOfItem(atPath: resolved.path)[.type] as? FileAttributeType == .typeRegular else {
                throw TenderError.invalidInput("Excel darbalapio failas nerastas arba jo vieta nesaugi.")
            }
            targets[id] = "xl/worksheets/\(resolved.lastPathComponent)"
        }
        var sheets: [ExcelWorksheet] = []
        for sheet in descendants(of: workbook, named: "sheet") {
            guard let name = sheet.attribute(forName: "name")?.stringValue,
                  let id = sheet.attributes?.first(where: {
                      $0.localName == "id" && [
                          "http://schemas.openxmlformats.org/officeDocument/2006/relationships",
                          "http://purl.oclc.org/ooxml/officeDocument/relationships"
                      ].contains($0.uri ?? "")
                  })?.stringValue else {
                throw TenderError.invalidInput("Excel darbalapiui trūksta pavadinimo arba ryšio.")
            }
            if let path = targets[id] {
                guard !sheets.contains(where: { $0.path == path }) else {
                    throw TenderError.invalidInput("Keli Excel darbalapiai nurodo tą patį failą.")
                }
                sheets.append(ExcelWorksheet(path: path, name: name))
            } else if !otherSheets.contains(id) {
                throw TenderError.invalidInput("Nerastas Excel darbalapio ryšys „\(name)“.")
            }
        }
        guard !sheets.isEmpty else { throw TenderError.invalidInput("Excel faile nerasta darbalapių.") }
        return sheets
    }

    static func excelTableRows(at source: URL) throws -> [ExcelTableRow] {
        let archive = try extract(source)
        defer { try? FileManager.default.removeItem(at: archive.root) }
        let sheets = try excelWorksheets(in: archive.root)
        let stringsURL = archive.root.appendingPathComponent("xl/sharedStrings.xml")
        let shared: [String]
        if FileManager.default.fileExists(atPath: stringsURL.path) {
            let xml = try XMLDocument(contentsOf: stringsURL, options: .nodePreserveAll)
            shared = descendants(of: xml, named: "si").map {
                descendants(of: $0, named: "t").map { $0.stringValue ?? "" }.joined()
            }
        } else { shared = [] }
        let aliases: [String: Set<String>] = [
            "position": ["pozicija", "pozicijos nr", "pozicijos numeris", "nr", "eil nr", "eiles numeris"],
            "name": ["medziaga", "medziagos pavadinimas", "pavadinimas", "prekes pavadinimas",
                     "medziagos arba darbo pavadinimas", "darbo arba medziagos pavadinimas"],
            "spec": ["techninis aprasymas", "aprasymas", "specifikacija", "technine specifikacija", "techniniai duomenys"],
            "unit": ["vnt", "matavimo vienetas", "matavimo vnt", "mato vnt", "mato vienetas", "vienetas"],
            "quantity": ["kiekis", "kiekiai", "projektinis kiekis"],
            "price": ["vieneto kaina", "kaina uz vnt", "vnt kaina", "kaina",
                      "vieneto kaina eur be pvm", "vieneto kaina be pvm"],
            "total": ["suma", "bendra suma", "verte", "bendra kaina", "bendra suma eur be pvm"]
        ]
        func normalized(_ value: String) -> String {
            value.lowercased().folding(options: .diacriticInsensitive, locale: Locale(identifier: "lt_LT"))
                .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let normalizedAliases = aliases.mapValues { Set($0.map(normalized)) }
        var result: [ExcelTableRow] = []
        for sheet in sheets {
            let document = try XMLDocument(contentsOf: archive.root.appendingPathComponent(sheet.path), options: .nodePreserveAll)
            let rows = descendants(of: document, named: "row")
            var columns: [String: String] = [:]
            for row in rows {
                guard let numberText = row.attribute(forName: "r")?.stringValue, let number = Int(numberText) else { continue }
                var cells: [String: (value: String, formula: Bool)] = [:]
                for cell in descendants(of: row, named: "c") {
                    guard let address = cell.attribute(forName: "r")?.stringValue,
                          let end = address.firstIndex(where: { $0.isNumber }) else { continue }
                    let column = String(address[..<end])
                    let type = cell.attribute(forName: "t")?.stringValue
                    let raw = descendants(of: cell, named: "v").first?.stringValue ?? ""
                    let text: String
                    if type == "s", let i = Int(raw), shared.indices.contains(i) { text = shared[i] }
                    else if type == "inlineStr" { text = descendants(of: cell, named: "t").map { $0.stringValue ?? "" }.joined() }
                    else { text = raw }
                    cells[column] = (text, !descendants(of: cell, named: "f").isEmpty)
                }
                if columns.isEmpty {
                    var candidates: [String: [String]] = [:]
                    for (column, cell) in cells {
                        let label = normalized(cell.value)
                        for (key, labels) in normalizedAliases where labels.contains(label) {
                            candidates[key, default: []].append(column)
                        }
                    }
                    let required = ["position", "name", "spec", "unit", "quantity", "price"]
                    if required.allSatisfy({ candidates[$0]?.count == 1 }) {
                        columns = candidates.compactMapValues { $0.count == 1 ? $0[0] : nil }
                    }
                    continue
                }
                func value(_ field: String) -> String { columns[field].flatMap { cells[$0]?.value } ?? "" }
                guard !value("position").isEmpty, !value("name").isEmpty,
                      let priceColumn = columns["price"] else { continue }
                result.append(ExcelTableRow(
                    worksheet: sheet.path, sheetName: sheet.name, row: number,
                    position: value("position"), name: value("name"), specification: value("spec"),
                    unit: value("unit"), quantity: value("quantity"),
                    priceCell: "\(priceColumn)\(number)", price: value("price"),
                    priceCellExists: cells[priceColumn] != nil,
                    priceIsFormula: cells[priceColumn]?.formula ?? false, total: value("total")
                ))
            }
        }
        return result
    }

    static func wordPlaceholders(at source: URL) throws -> [String] {
        let archive = try extract(source)
        defer { try? FileManager.default.removeItem(at: archive.root) }
        let documentURL = archive.root.appendingPathComponent("word/document.xml")
        guard let xml = try? String(contentsOf: documentURL, encoding: .utf8) else {
            throw TenderError.unreadable("DOCX dokumente nerastas word/document.xml.")
        }
        let tokenPattern = try NSRegularExpression(pattern: #"\{\{([A-Za-z0-9_]+)\}\}"#)
        let document = try XMLDocument(xmlString: xml, options: .nodePreserveAll)
        var keys = Set<String>()
        for paragraph in descendants(of: document, named: "p") {
            guard !wordParagraphIsProtected(paragraph) else { continue }
            let text = descendants(of: paragraph, named: "t").map { $0.stringValue ?? "" }.joined()
            for token in tokenPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let keyRange = Range(token.range(at: 1), in: text) {
                    keys.insert(String(text[keyRange]))
                }
            }
        }
        return keys.sorted()
    }

    static func fillWord(
        source: URL,
        destination: URL,
        values: [String: String],
        tableMappings: [WordTableMapping] = [],
        contentMappings: [WordContentMapping] = [],
        underlineMappings: [WordUnderlineMapping] = []
    ) throws -> [String] {
        try ensureDistinctOutput(source: source, destination: destination, extension: "docx")
        let archive = try extract(source)
        defer { try? FileManager.default.removeItem(at: archive.root) }
        let documentURL = archive.root.appendingPathComponent("word/document.xml")
        guard let xml = try? String(contentsOf: documentURL, encoding: .utf8) else {
            throw TenderError.unreadable("DOCX dokumente nerastas word/document.xml.")
        }
        let document = try XMLDocument(xmlString: xml, options: .nodePreserveAll)
        let underlineFields = try wordUnderlineFields(in: document)
        let underlineParagraphs = descendants(of: document, named: "p")
        let tokenPattern = try NSRegularExpression(pattern: #"\{\{([A-Za-z0-9_]+)\}\}"#)
        var replaced = Set<String>()
        for paragraph in descendants(of: document, named: "p") {
            guard !wordParagraphIsProtected(paragraph) else { continue }
            let nodes = descendants(of: paragraph, named: "t")
            let original = nodes.map { $0.stringValue ?? "" }.joined()
            let matches = tokenPattern.matches(in: original, range: NSRange(original.startIndex..., in: original))
            for match in matches.reversed() {
                guard let keyRange = Range(match.range(at: 1), in: original) else { continue }
                let key = String(original[keyRange])
                guard let value = values[key] else { continue }
                try replaceWordText(nodes: nodes, range: match.range, value: value)
                replaced.insert(key)
            }
        }
        let availableFields = wordTableFields(in: document)
        let rows = descendants(of: document, named: "tr")
        guard Set(tableMappings.map { $0.field.id }).count == tableMappings.count else {
            throw TenderError.invalidInput("Tas pats Word lentelės laukas nurodytas kelis kartus.")
        }
        for mapping in tableMappings {
            guard !mapping.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  availableFields.contains(where: { $0.id == mapping.field.id && $0.label == mapping.field.label }),
                  rows.indices.contains(mapping.field.row) else {
                throw TenderError.invalidInput("Word lentelės laukas pasikeitė, yra netuščias arba jo reikšmė nenurodyta.")
            }
            let row = rows[mapping.field.row]
            let cells = (row.children ?? []).compactMap { $0 as? XMLElement }
                .filter { ($0.localName ?? $0.name) == "tc" }
            guard cells.indices.contains(mapping.field.column) else {
                throw TenderError.invalidInput("Word lentelės langelis nerastas.")
            }
            let cell = cells[mapping.field.column]
            let textNodes = descendants(of: cell, named: "t")
            if let first = textNodes.first {
                first.stringValue = mapping.value
                if first.attribute(forName: "xml:space") == nil {
                    first.addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
                }
                for node in textNodes.dropFirst() { node.stringValue = "" }
            } else {
                let paragraph = descendants(of: cell, named: "p").first ?? {
                    let p = XMLElement(name: qualifiedName("p", relativeTo: cell))
                    cell.addChild(p)
                    return p
                }()
                let run = XMLElement(name: qualifiedName("r", relativeTo: cell))
                let text = XMLElement(name: qualifiedName("t", relativeTo: cell), stringValue: mapping.value)
                text.addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
                run.addChild(text)
                paragraph.addChild(run)
            }
            replaced.insert(mapping.field.label)
        }
        let contentFields = wordContentFields(in: document)
        let controls = descendants(of: document, named: "sdt")
        guard Set(contentMappings.map { $0.field.id }).count == contentMappings.count else {
            throw TenderError.invalidInput("Tas pats Word turinio valdiklis nurodytas kelis kartus.")
        }
        for mapping in contentMappings {
            guard !mapping.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  contentFields.contains(where: {
                      $0.id == mapping.field.id && $0.label == mapping.field.label && $0.suggestedKey == mapping.field.suggestedKey
                  }), controls.indices.contains(mapping.field.index) else {
                throw TenderError.invalidInput("Word turinio valdiklis pasikeitė, yra užpildytas arba jo reikšmė nenurodyta.")
            }
            let control = controls[mapping.field.index]
            guard let content = (control.children ?? []).compactMap({ $0 as? XMLElement })
                .first(where: { ($0.localName ?? $0.name) == "sdtContent" }),
                  let first = descendants(of: content, named: "t").first else {
                throw TenderError.invalidInput("Word turinio valdiklio tekstas nerastas.")
            }
            let texts = descendants(of: content, named: "t")
            first.stringValue = mapping.value
            if first.attribute(forName: "xml:space") == nil {
                first.addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
            }
            for text in texts.dropFirst() { text.stringValue = "" }
            if let properties = (control.children ?? []).compactMap({ $0 as? XMLElement })
                .first(where: { ($0.localName ?? $0.name) == "sdtPr" }) {
                for placeholder in descendants(of: properties, named: "showingPlcHdr") { placeholder.detach() }
            }
            replaced.insert(mapping.field.label)
        }
        guard Set(underlineMappings.map { $0.field.id }).count == underlineMappings.count else {
            throw TenderError.invalidInput("Ta pati Word pabraukta vieta nurodyta kelis kartus.")
        }
        let underlinePattern = try NSRegularExpression(pattern: #"_{3,}(?=\s*$)"#)
        for mapping in underlineMappings {
            guard !mapping.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  underlineFields.contains(where: {
                      $0.id == mapping.field.id && $0.label == mapping.field.label && $0.suggestedKey == mapping.field.suggestedKey
                  }), underlineParagraphs.indices.contains(mapping.field.index) else {
                throw TenderError.invalidInput("Word pabraukta vieta pasikeitė, yra užpildyta arba jos reikšmė nenurodyta.")
            }
            let nodes = descendants(of: underlineParagraphs[mapping.field.index], named: "t")
            let text = nodes.map { $0.stringValue ?? "" }.joined()
            guard let match = underlinePattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
                throw TenderError.invalidInput("Word pabraukta vieta nerasta.")
            }
            try replaceWordText(nodes: nodes, range: match.range, value: mapping.value)
            replaced.insert(mapping.field.label)
        }
        guard !replaced.isEmpty else {
            throw TenderError.invalidInput("Word formoje nerasta patvirtintų žymeklių ar laukų. Originalus failas nepakeistas.")
        }
        try document.xmlData(options: .nodePreserveAll).write(to: documentURL, options: .atomic)
        try packageArchive(archive.root, destination: destination)
        return replaced.sorted()
    }

    static func fillExcel(
        source: URL,
        destination: URL,
        mappings: [ExcelCellMapping]
    ) throws -> [ExcelCellMapping] {
        try ensureDistinctOutput(source: source, destination: destination, extension: "xlsx")
        guard !mappings.isEmpty else { throw TenderError.invalidInput("Nurodykite bent vieną Excel langelio susiejimą.") }
        guard Set(mappings.map(\.id)).count == mappings.count else {
            throw TenderError.invalidInput("Tas pats Excel langelis nurodytas kelis kartus.")
        }
        let archive = try extract(source)
        defer { try? FileManager.default.removeItem(at: archive.root) }
        let workbookURL = archive.root.appendingPathComponent("xl/workbook.xml")
        let workbook: XMLDocument?
        if FileManager.default.fileExists(atPath: workbookURL.path) {
            workbook = try XMLDocument(contentsOf: workbookURL, options: .nodePreserveAll)
        } else {
            workbook = nil
        }
        let date1904 = workbook.flatMap { descendants(of: $0, named: "workbookPr").first }?
            .attribute(forName: "date1904")?.stringValue
        let uses1904Dates = date1904 == "1" || date1904 == "true"
        let worksheets = Set(try excelWorksheets(in: archive.root).map(\.path))
        var grouped: [String: [ExcelCellMapping]] = [:]
        for mapping in mappings {
            guard worksheets.contains(mapping.worksheet),
                  mapping.cell.range(of: #"^[A-Z]{1,3}[1-9][0-9]*$"#, options: .regularExpression) != nil else {
                throw TenderError.invalidInput("Excel lapas arba langelio adresas netinkamas.")
            }
            grouped[mapping.worksheet, default: []].append(mapping)
        }
        for (worksheet, sheetMappings) in grouped {
            let sheetURL = archive.root.appendingPathComponent(worksheet)
            guard FileManager.default.fileExists(atPath: sheetURL.path) else {
                throw TenderError.invalidInput("XLSX faile nerastas lapas \(worksheet).")
            }
            let document = try XMLDocument(contentsOf: sheetURL, options: .nodePreserveAll)
            for mapping in sheetMappings {
                try replaceExcelCell(mapping, in: document, uses1904Dates: uses1904Dates)
            }
            try document.xmlData(options: .nodePreserveAll).write(to: sheetURL, options: .atomic)
        }
        if let workbook, let root = workbook.rootElement() {
            let calc = descendants(of: root, named: "calcPr").first ?? {
                let element = XMLElement(name: qualifiedName("calcPr", relativeTo: root))
                let trailingNames = Set(["oleSize", "customWorkbookViews", "pivotCaches", "smartTagPr",
                                         "smartTagTypes", "webPublishing", "fileRecoveryPr", "webPublishObjects", "extLst"])
                if let children = root.children, let index = children.firstIndex(where: { child in
                    guard let node = child as? XMLElement else { return false }
                    return trailingNames.contains(node.localName ?? node.name ?? "")
                }) {
                    root.insertChild(element, at: index)
                } else {
                    root.addChild(element)
                }
                return element
            }()
            for (name, value) in [("calcMode", "auto"), ("fullCalcOnLoad", "1"), ("forceFullCalc", "1")] {
                calc.removeAttribute(forName: name)
                calc.addAttribute(XMLNode.attribute(withName: name, stringValue: value) as! XMLNode)
            }
            try workbook.xmlData(options: .nodePreserveAll).write(to: workbookURL, options: .atomic)
        }
        try packageArchive(archive.root, destination: destination)
        return mappings
    }

    static func pdfFields(at source: URL) throws -> [String] {
        guard let pdf = PDFDocument(url: source) else {
            throw TenderError.unreadable("PDF formos nepavyko atverti.")
        }
        var fields = Set<String>()
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else { continue }
            for annotation in page.annotations where annotation.widgetFieldType == .text || annotation.widgetFieldType == .choice {
                if let name = annotation.fieldName { fields.insert(name) }
            }
        }
        return fields.sorted()
    }

    static func suggestPDFPositions(at source: URL) throws -> PDFOCRScan {
        guard TesseractOCR.isAvailable else {
            throw TenderError.unreadable("Pildymo vietų paieškai reikalingas vietinis Tesseract OCR.")
        }
        guard let pdf = PDFDocument(url: source), pdf.pageCount > 0 else {
            throw TenderError.unreadable("PDF formos nepavyko atverti arba joje nėra puslapių.")
        }
        var suggestions: [PDFOCRSuggestion] = []
        var issues: [String] = []
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else {
                issues.append("Puslapio \(index + 1) nepavyko atverti.")
                continue
            }
            guard page.rotation % 360 == 0 else {
                issues.append("Puslapis \(index + 1) turi PDF pasukimą; jo OCR vietas nurodykite ranka.")
                continue
            }
            let crop = page.bounds(for: .cropBox)
            guard crop.width > 0, crop.height > 0, crop.width.isFinite, crop.height.isFinite else {
                issues.append("Puslapio \(index + 1) matmenys netinkami.")
                continue
            }
            let scale = min(3, 2200 / max(crop.width, crop.height))
            let width = Int(ceil(crop.width * scale))
            let height = Int(ceil(crop.height * scale))
            guard width > 0, height > 0,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw TenderError.unreadable("Nepavyko paruošti \(index + 1)-ojo PDF puslapio OCR paieškai.")
            }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: context)
            guard let image = context.makeImage(), let raw = context.data else {
                throw TenderError.unreadable("Nepavyko nuskaityti \(index + 1)-ojo PDF puslapio vaizdo.")
            }
            let lines: [OCRLine]
            do {
                lines = try TesseractOCR.recognizeLines(image)
            } catch {
                issues.append("Puslapis \(index + 1): \(error.localizedDescription)")
                continue
            }
            let pixels = raw.assumingMemoryBound(to: UInt8.self)
            for line in lines where line.warnings.isEmpty {
                var words = line.words
                while let last = words.last,
                      !last.text.isEmpty,
                      last.text.allSatisfy({ $0 == "_" || $0 == "-" || $0 == "—" }) {
                    words.removeLast()
                }
                guard let last = words.last, last.text.hasSuffix(":") else { continue }
                let label = words.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                guard let key = wordKey(for: label) else { continue }
                let minimumLength = max(40, Int(60 * scale))
                let startX = max(0, min(width, Int(last.bounds.maxX + max(4, line.bounds.height / 4))))
                let startY = max(0, Int(line.bounds.minY + line.bounds.height / 2))
                let endY = min(height - 1, Int(line.bounds.maxY + line.bounds.height))
                guard startX < width, startY <= endY else { continue }
                var best: (start: Int, end: Int, y: Int)?
                for y in startY...endY {
                    var runStart: Int?
                    for x in startX...width {
                        let dark = x < width && pixels[y * context.bytesPerRow + x] < 100
                        if dark && runStart == nil { runStart = x }
                        if !dark, let start = runStart {
                            if x - start >= minimumLength,
                               best.map({ x - start > $0.end - $0.start }) ?? true {
                                best = (start, x, y)
                            }
                            runStart = nil
                        }
                    }
                }
                guard let rule = best else { continue }
                let x = crop.minX + CGFloat(rule.start) / scale
                let y = crop.minY + CGFloat(height - rule.y) / scale + 1
                let h = min(max(14, line.bounds.height / scale * 1.5), crop.maxY - y)
                let rect = CGRect(x: x, y: y, width: CGFloat(rule.end - rule.start) / scale, height: h)
                guard h > 0, crop.contains(rect) else { continue }
                let top = max(0, rule.y - Int(ceil(h * scale)))
                let bottom = max(top, rule.y - max(3, Int(3 * scale)))
                let limit = max(5, (rule.end - rule.start) * (bottom - top) / 1000)
                var ink = 0
                if top < bottom {
                    for pixelY in top..<bottom {
                        for pixelX in rule.start..<rule.end where pixels[pixelY * context.bytesPerRow + pixelX] < 100 {
                            ink += 1
                            if ink > limit { break }
                        }
                        if ink > limit { break }
                    }
                }
                guard ink <= limit else { continue }
                suggestions.append(PDFOCRSuggestion(page: index + 1, bounds: rect, label: label, suggestedKey: key))
            }
        }
        return PDFOCRScan(suggestions: suggestions, issues: issues)
    }

    static func fillPDF(
        source: URL,
        destination: URL,
        values: [String: String],
        positioned: [PDFPositionedText] = []
    ) throws -> [String] {
        try ensureDistinctOutput(source: source, destination: destination, extension: "pdf")
        let (pdf, replaced) = try preparePDF(source: source, values: values, positioned: positioned)
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString)-\(destination.lastPathComponent)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard pdf.write(to: temporary) else {
            throw TenderError.database("Nepavyko išsaugoti užpildytos PDF kopijos.")
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
        return replaced
    }

    static func previewPDF(source: URL, values: [String: String], positioned: [PDFPositionedText]) throws -> PDFDocument {
        try preparePDF(source: source, values: values, positioned: positioned).0
    }

    private static func preparePDF(
        source: URL,
        values: [String: String],
        positioned: [PDFPositionedText]
    ) throws -> (PDFDocument, [String]) {
        guard let pdf = PDFDocument(url: source) else {
            throw TenderError.unreadable("PDF formos nepavyko atverti.")
        }
        var replaced = Set<String>()
        for pageIndex in 0..<pdf.pageCount {
            guard let page = pdf.page(at: pageIndex) else { continue }
            for annotation in page.annotations where annotation.widgetFieldType == .text || annotation.widgetFieldType == .choice {
                guard let name = annotation.fieldName, let value = values[name] else { continue }
                annotation.widgetStringValue = value
                replaced.insert(name)
            }
        }
        for item in positioned {
            guard item.page > 0, let page = pdf.page(at: item.page - 1),
                  !item.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  item.bounds.origin.x.isFinite, item.bounds.origin.y.isFinite,
                  item.bounds.width.isFinite, item.bounds.height.isFinite,
                  item.bounds.width > 0, item.bounds.height > 0,
                  page.bounds(for: .cropBox).contains(item.bounds) else {
                throw TenderError.invalidInput("Nurodykite esamą PDF puslapį, netuščią tekstą ir į puslapį telpančias koordinates.")
            }
            let annotation = PDFAnnotation(bounds: item.bounds, forType: .freeText, withProperties: nil)
            annotation.contents = item.value
            annotation.font = NSFont.systemFont(ofSize: 11)
            annotation.fontColor = .black
            annotation.color = .clear
            annotation.shouldPrint = true
            page.addAnnotation(annotation)
        }
        guard !replaced.isEmpty || !positioned.isEmpty else {
            throw TenderError.invalidInput("Nenurodytas nė vienas PDF formos laukas ar teksto pozicija.")
        }
        return (pdf, replaced.sorted() + positioned.indices.map { "Tekstas \($0 + 1)" })
    }

    private static func replaceExcelCell(_ mapping: ExcelCellMapping, in document: XMLDocument, uses1904Dates: Bool) throws {
        let cells = descendants(of: document, named: "c").filter { $0.attribute(forName: "r")?.stringValue == mapping.cell }
        guard cells.count == 1, let cell = cells.first else {
            throw TenderError.invalidInput("Excel lape langelis \(mapping.cell) nerastas arba kartojasi.")
        }
        guard descendants(of: cell, named: "f").isEmpty,
              try !isInFormulaRange(mapping.cell, document: document) else {
            throw TenderError.invalidInput("Langelyje \(mapping.cell) yra formulė; jos perrašyti negalima.")
        }
        let raw = mapping.value.trimmingCharacters(in: .whitespacesAndNewlines)
        var cellType = "n"
        let content: XMLElement
        switch mapping.valueType {
        case .text:
            cellType = "inlineStr"
            let text = XMLElement(name: qualifiedName("t", relativeTo: cell), stringValue: mapping.value)
            text.addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
            content = XMLElement(name: qualifiedName("is", relativeTo: cell))
            content.addChild(text)
        case .date:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)!
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.isLenient = false
            guard raw.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
                  let date = formatter.date(from: raw), formatter.string(from: date) == raw,
                  let epoch = formatter.date(from: uses1904Dates ? "1904-01-01" : "1899-12-31") else {
                throw TenderError.invalidInput("Langelyje \(mapping.cell) įrašykite datą MMMM-MM-DD formatu.")
            }
            var days = Int(date.timeIntervalSince(epoch) / 86400)
            guard days >= 0 else { throw TenderError.invalidInput("Data ankstesnė nei Excel datos sistemos pradžia.") }
            if !uses1904Dates && raw >= "1900-03-01" { days += 1 }
            content = XMLElement(name: qualifiedName("v", relativeTo: cell), stringValue: String(days))
        case .decimal, .integer, .currency, .percentage:
            let number = raw.replacingOccurrences(of: ",", with: ".")
            guard number.range(of: #"^[+-]?\d+(?:\.\d+)?$"#, options: .regularExpression) != nil,
                  mapping.valueType != .integer || !number.contains("."),
                  let decimal = Decimal(string: number, locale: Locale(identifier: "en_US_POSIX")),
                  !decimal.isNaN else {
                throw TenderError.invalidInput("Langelyje \(mapping.cell) įrašykite galiojančią skaitinę reikšmę.")
            }
            content = XMLElement(name: qualifiedName("v", relativeTo: cell), stringValue: NSDecimalNumber(decimal: decimal).stringValue)
        }
        cell.removeAttribute(forName: "t")
        cell.addAttribute(XMLNode.attribute(withName: "t", stringValue: cellType) as! XMLNode)
        for child in (cell.children ?? []).reversed() {
            if let element = child as? XMLElement, ["v", "is"].contains(element.localName ?? element.name ?? "") {
                child.detach()
            }
        }
        cell.insertChild(content, at: 0)
    }

    private static func descendants(of node: XMLNode, named name: String) -> [XMLElement] {
        var result: [XMLElement] = []
        for child in node.children ?? [] {
            if let element = child as? XMLElement, (element.localName ?? element.name) == name {
                result.append(element)
            }
            result.append(contentsOf: descendants(of: child, named: name))
        }
        return result
    }

    private static func qualifiedName(_ name: String, relativeTo element: XMLElement) -> String {
        guard let prefix = element.prefix, !prefix.isEmpty else { return name }
        return "\(prefix):\(name)"
    }

    private static func isInFormulaRange(_ address: String, document: XMLDocument) throws -> Bool {
        func coordinates(_ value: String) -> (Int, Int)? {
            let value = value.replacingOccurrences(of: "$", with: "")
            guard value.range(of: #"^[A-Z]{1,3}[1-9][0-9]*$"#, options: .regularExpression) != nil,
                  let split = value.firstIndex(where: { $0.isNumber }),
                  let row = Int(value[split...]), row <= 1_048_576 else { return nil }
            let column = value[..<split].utf8.reduce(0) { $0 * 26 + Int($1 - 64) }
            guard column <= 16_384 else { return nil }
            return (column, row)
        }
        guard let target = coordinates(address) else {
            throw TenderError.invalidInput("Excel langelio adresas \(address) nepatenka į leistinas ribas.")
        }
        for formula in descendants(of: document, named: "f") {
            guard let reference = formula.attribute(forName: "ref")?.stringValue else { continue }
            let parts = reference.split(separator: ":", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count),
                  let first = coordinates(String(parts[0])),
                  let last = coordinates(String(parts.last!)),
                  first.0 <= last.0, first.1 <= last.1 else {
                throw TenderError.unreadable("Nepavyko patikrinti formulės langelių intervalo \(reference).")
            }
            if (first.0...last.0).contains(target.0) && (first.1...last.1).contains(target.1) { return true }
        }
        return false
    }

    private static func extract(_ source: URL) throws -> (root: URL, temporary: URL) {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KonkursuAI-fill-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", source.path, temporary.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                try? FileManager.default.removeItem(at: temporary)
                throw TenderError.unreadable("DOCX/XLSX archyvo išskleisti nepavyko.")
            }
            return (temporary, temporary)
        } catch let error as TenderError {
            throw error
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw TenderError.unreadable("Nepavyko išskleisti dokumento: \(error.localizedDescription)")
        }
    }

    private static func packageArchive(_ root: URL, destination: URL) throws {
        let temporaryOutput = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString)-\(destination.lastPathComponent)")
        defer { try? FileManager.default.removeItem(at: temporaryOutput) }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-r", temporaryOutput.path, "."]
        zip.currentDirectoryURL = root
        zip.standardOutput = FileHandle.nullDevice
        zip.standardError = Pipe()
        do {
            try zip.run()
            zip.waitUntilExit()
        } catch {
            throw TenderError.database("Nepavyko sukurti dokumento kopijos: \(error.localizedDescription)")
        }
        guard zip.terminationStatus == 0 else {
            throw TenderError.database("Nepavyko supakuoti užpildyto dokumento.")
        }
        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        verify.arguments = ["-t", temporaryOutput.path]
        verify.standardOutput = FileHandle.nullDevice
        verify.standardError = Pipe()
        do {
            try verify.run()
            verify.waitUntilExit()
        } catch {
            throw TenderError.database("Nepavyko patikrinti sugeneruoto dokumento: \(error.localizedDescription)")
        }
        guard verify.terminationStatus == 0 else {
            throw TenderError.database("Sugeneruoto dokumento ZIP struktūra netaisyklinga.")
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            throw TenderError.invalidInput("Paskirties failas jau egzistuoja. Pasirinkite kitą pavadinimą.")
        }
        try FileManager.default.moveItem(at: temporaryOutput, to: destination)
    }

    private static func ensureDistinctOutput(source: URL, destination: URL, extension expected: String) throws {
        guard source.pathExtension.lowercased() == expected,
              destination.pathExtension.lowercased() == expected else {
            throw TenderError.invalidInput("Šis pildymo būdas skirtas .\(expected) dokumentams.")
        }
        guard source.standardizedFileURL != destination.standardizedFileURL else {
            throw TenderError.invalidInput("Originalas niekada neperrašomas. Pasirinkite atskirą kopijos failą.")
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw TenderError.invalidInput("Paskirties failas jau egzistuoja. Pasirinkite kitą pavadinimą.")
        }
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw TenderError.invalidInput("Pradinis dokumentas nerastas.")
        }
    }

}
