import Foundation
import ImageIO
import PDFKit

enum DocumentProcessor {
    static func read(_ url: URL) throws -> [SourcePage] {
        switch url.pathExtension.lowercased() {
        case "pdf":
            return try readPDF(url)
        case "docx":
            return try readDOCX(url)
        case "xlsx":
            return try readXLSX(url)
        case "csv":
            return try readCSV(url)
        case "jpg", "jpeg", "png", "heic", "tif", "tiff":
            return try readImage(url)
        default:
            throw TenderError.unreadable("Nepalaikomas failo formatas: \(url.pathExtension).")
        }
    }

    private static func readPDF(_ url: URL) throws -> [SourcePage] {
        guard let pdf = PDFDocument(url: url) else {
            throw TenderError.unreadable("PDF failo nepavyko atverti.")
        }
        guard pdf.pageCount > 0 else {
            throw TenderError.unreadable("PDF dokumente nėra puslapių.")
        }
        var result: [SourcePage] = []
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else { continue }
            let text = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.isEmpty {
                let image = page.thumbnail(of: CGSize(width: 2400, height: 3200), for: .mediaBox)
                guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    throw TenderError.unreadable("Nepavyko paruošti \(index + 1)-ojo PDF puslapio OCR nuskaitymui.")
                }
                result.append(contentsOf: try TesseractOCR.recognize(cgImage, location: "Puslapis \(index + 1)"))
                continue
            }
            result.append(SourcePage(
                locationType: "page",
                location: "Puslapis \(index + 1)",
                text: text
            ))
        }
        if let unreadablePage = result.first(where: { $0.text.isEmpty }) {
            throw TenderError.unreadable(
                "\(unreadablePage.location) teksto nepavyko išgauti. Priedas nepažymėtas tuščiu."
            )
        }
        return result
    }

    private static func readImage(_ url: URL) throws -> [SourcePage] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(width, height)
              ] as CFDictionary) else {
            throw TenderError.unreadable("Nuotraukos nepavyko perskaityti.")
        }
        return try TesseractOCR.recognize(image, location: "Nuotrauka")
    }

    private static func readDOCX(_ url: URL) throws -> [SourcePage] {
        let xml = try unzip(url, entry: "word/document.xml")
        let parser = WordXMLReader()
        guard XMLParser(data: xml).parse(using: parser) else {
            throw TenderError.unreadable("DOCX XML struktūros nepavyko perskaityti.")
        }
        guard !parser.paragraphs.isEmpty else {
            throw TenderError.unreadable("DOCX dokumente nerasta tekstinių pastraipų.")
        }
        return parser.paragraphs.enumerated().map { index, text in
            SourcePage(locationType: "paragraph", location: "Pastraipa \(index + 1)", text: text)
        }
    }

    private static func readXLSX(_ url: URL) throws -> [SourcePage] {
        let entries = String(decoding: try unzip(url, list: true), as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        let sheetEntries = entries
            .filter { $0.range(of: #"^xl/worksheets/sheet\d+\.xml$"#, options: .regularExpression) != nil }
            .sorted {
                sheetNumber($0) < sheetNumber($1)
            }
        guard !sheetEntries.isEmpty else {
            throw TenderError.unreadable("XLSX dokumente nerasta darbalapių.")
        }
        let shared: [String]
        if entries.contains("xl/sharedStrings.xml") {
            let reader = SharedStringsXMLReader()
            let xml = try unzip(url, entry: "xl/sharedStrings.xml")
            guard XMLParser(data: xml).parse(using: reader) else {
                throw TenderError.unreadable("XLSX bendrų eilučių lentelės nepavyko perskaityti.")
            }
            shared = reader.values
        } else {
            shared = []
        }

        return try sheetEntries.map { entry in
            let reader = WorksheetXMLReader(sharedStrings: shared)
            let xml = try unzip(url, entry: entry)
            guard XMLParser(data: xml).parse(using: reader) else {
                throw TenderError.unreadable("XLSX darbalapio \(entry) nepavyko perskaityti.")
            }
            let number = sheetNumber(entry)
            guard !reader.cells.isEmpty else {
                return SourcePage(locationType: "sheet", location: "Darbalapis \(number)", text: "")
            }
            return SourcePage(
                locationType: "sheet",
                location: "Darbalapis \(number)",
                text: reader.cells.joined(separator: "\n")
            )
        }
    }

    private static func readCSV(_ url: URL) throws -> [SourcePage] {
        let text = try String(contentsOf: url, encoding: .utf8)
        guard !text.isEmpty else {
            throw TenderError.unreadable("CSV failas tuščias.")
        }
        return csvRows(text).enumerated().map { index, row in
            SourcePage(
                locationType: "row",
                location: "CSV įrašas \(index + 1)",
                text: row.joined(separator: " · ")
            )
        }
    }

    private static func csvRows(_ source: String) -> [[String]] {
        let firstLine = source.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let separator: Character = {
            let candidates: [(Character, Int)] = [(",", firstLine.filter { $0 == "," }.count),
                                                   (";", firstLine.filter { $0 == ";" }.count),
                                                   ("\t", firstLine.filter { $0 == "\t" }.count)]
            return candidates.max(by: { $0.1 < $1.1 })?.0 ?? ","
        }()

        var rows: [[String]] = []
        var row: [String] = []
        var cell = ""
        var quoted = false
        let characters = Array(source.replacingOccurrences(of: "\u{FEFF}", with: ""))
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\"" {
                if quoted, index + 1 < characters.count, characters[index + 1] == "\"" {
                    cell.append("\"")
                    index += 1
                } else {
                    quoted.toggle()
                }
            } else if character == separator, !quoted {
                row.append(cell)
                cell = ""
            } else if (character == "\n" || character == "\r"), !quoted {
                if character == "\r", index + 1 < characters.count, characters[index + 1] == "\n" {
                    index += 1
                }
                row.append(cell)
                if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
                row = []
                cell = ""
            } else {
                cell.append(character)
            }
            index += 1
        }
        row.append(cell)
        if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
        return rows
    }

    private static func unzip(_ url: URL, entry: String? = nil, list: Bool = false) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = list
            ? ["-Z1", url.path]
            : ["-p", url.path, entry ?? ""]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw TenderError.unreadable("DOCX/XLSX ZIP turinio nepavyko perskaityti.")
            }
            return data
        } catch let error as TenderError {
            throw error
        } catch {
            throw TenderError.unreadable("Nepavyko paleisti vietinio ZIP skaitytuvo: \(error.localizedDescription)")
        }
    }

    private static func sheetNumber(_ entry: String) -> Int {
        let digits = entry.split(separator: "t").last?.split(separator: ".").first
        return digits.flatMap { Int($0) } ?? 0
    }
}

private final class WordXMLReader: NSObject, XMLParserDelegate {
    private(set) var paragraphs: [String] = []
    private var insideParagraph = false
    private var insideText = false
    private var current = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch localName(elementName) {
        case "p":
            insideParagraph = true
            current = ""
        case "t":
            if insideParagraph { insideText = true }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideText { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch localName(elementName) {
        case "t":
            insideText = false
        case "p":
            let value = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { paragraphs.append(value) }
            insideParagraph = false
        default:
            break
        }
    }
}

private final class SharedStringsXMLReader: NSObject, XMLParserDelegate {
    private(set) var values: [String] = []
    private var insideItem = false
    private var insideText = false
    private var current = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if localName(elementName) == "si" {
            insideItem = true
            current = ""
        } else if localName(elementName) == "t", insideItem {
            insideText = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideText { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if localName(elementName) == "t" {
            insideText = false
        } else if localName(elementName) == "si" {
            values.append(current)
            insideItem = false
        }
    }
}

private final class WorksheetXMLReader: NSObject, XMLParserDelegate {
    private(set) var cells: [String] = []
    private let sharedStrings: [String]
    private var reference = ""
    private var cellType = ""
    private var value = ""
    private var formula = ""
    private var activeElement = ""

    init(sharedStrings: [String]) {
        self.sharedStrings = sharedStrings
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if localName(elementName) == "c" {
            reference = attributeDict["r"] ?? "?"
            cellType = attributeDict["t"] ?? ""
            value = ""
            formula = ""
        } else if ["v", "f", "t"].contains(localName(elementName)) {
            activeElement = localName(elementName)
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        switch activeElement {
        case "f": formula += string
        case "v", "t": value += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if ["f", "v", "t"].contains(localName(elementName)) {
            activeElement = ""
        } else if localName(elementName) == "c" {
            let cellValue: String
            if cellType == "s", let index = Int(value), sharedStrings.indices.contains(index) {
                cellValue = sharedStrings[index]
            } else {
                cellValue = value
            }
            guard !cellValue.isEmpty || !formula.isEmpty else { return }
            let formulaSuffix = formula.isEmpty ? "" : " [formulė: =\(formula)]"
            cells.append("\(reference): \(cellValue)\(formulaSuffix)")
        }
    }
}

private func localName(_ name: String) -> String {
    name.split(separator: ":").last.map(String.init) ?? name
}

private extension XMLParser {
    func parse(using delegate: XMLParserDelegate) -> Bool {
        self.delegate = delegate
        return parse()
    }
}
