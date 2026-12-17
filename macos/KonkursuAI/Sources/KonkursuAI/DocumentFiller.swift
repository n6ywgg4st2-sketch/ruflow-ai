import Foundation
import PDFKit

struct ExcelCellMapping: Equatable, Identifiable {
    var id: String { "\(worksheet):\(cell)" }
    var worksheet: String
    var cell: String
    var value: String
}

enum DocumentFiller {
    static func wordPlaceholders(at source: URL) throws -> [String] {
        let archive = try extract(source)
        defer { try? FileManager.default.removeItem(at: archive.root) }
        let documentURL = archive.root.appendingPathComponent("word/document.xml")
        guard let xml = try? String(contentsOf: documentURL, encoding: .utf8) else {
            throw TenderError.unreadable("DOCX dokumente nerastas word/document.xml.")
        }
        let textPattern = try NSRegularExpression(pattern: #"<w:t\b[^>]*>[\s\S]*?</w:t>"#)
        let tokenPattern = try NSRegularExpression(pattern: #"\{\{([A-Za-z0-9_]+)\}\}"#)
        let matches = textPattern.matches(in: xml, range: NSRange(xml.startIndex..., in: xml))
        var keys = Set<String>()
        for match in matches {
            guard let range = Range(match.range, in: xml) else { continue }
            let text = String(xml[range])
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
        values: [String: String]
    ) throws -> [String] {
        try ensureDistinctOutput(source: source, destination: destination, extension: "docx")
        let archive = try extract(source)
        defer { try? FileManager.default.removeItem(at: archive.root) }
        let documentURL = archive.root.appendingPathComponent("word/document.xml")
        guard var xml = try? String(contentsOf: documentURL, encoding: .utf8) else {
            throw TenderError.unreadable("DOCX dokumente nerastas word/document.xml.")
        }
        let textRange = NSRange(xml.startIndex..., in: xml)
        let textPattern = try NSRegularExpression(pattern: #"<w:t\b[^>]*>[\s\S]*?</w:t>"#)
        var replaced = Set<String>()
        let matches = textPattern.matches(in: xml, range: textRange)
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: xml),
                  let innerRange = Range(match.range, in: xml),
                  let openEnd = xml[innerRange].firstIndex(of: ">"),
                  let closeStart = xml[innerRange].range(of: "</w:t>", options: .backwards)?.lowerBound else { continue }
            let contentStart = xml.index(after: openEnd)
            let content = String(xml[contentStart..<closeStart])
            var updated = content
            for (key, value) in values where !key.isEmpty {
                let token = "{{\(key)}}"
                if updated.contains(token) {
                    updated = updated.replacingOccurrences(of: token, with: escapeXML(value))
                    replaced.insert(key)
                }
            }
            if updated != content {
                xml.replaceSubrange(fullRange, with: String(xml[innerRange.lowerBound..<contentStart]) + updated + "</w:t>")
            }
        }
        guard !replaced.isEmpty else {
            throw TenderError.invalidInput("Word formoje nerasta palaikomų {{laukas}} žymeklių. Originalus failas nepakeistas.")
        }
        try Data(xml.utf8).write(to: documentURL, options: .atomic)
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
        var grouped: [String: [ExcelCellMapping]] = [:]
        for mapping in mappings {
            guard mapping.worksheet.range(of: #"^xl/worksheets/sheet[1-9][0-9]*\.xml$"#, options: .regularExpression) != nil,
                  mapping.cell.range(of: #"^[A-Z]{1,3}[1-9][0-9]*$"#, options: .regularExpression) != nil else {
                throw TenderError.invalidInput("Excel lapas arba langelio adresas netinkamas.")
            }
            grouped[mapping.worksheet, default: []].append(mapping)
        }
        for (worksheet, sheetMappings) in grouped {
            let sheetURL = archive.root.appendingPathComponent(worksheet)
            guard var xml = try? String(contentsOf: sheetURL, encoding: .utf8) else {
                throw TenderError.invalidInput("XLSX faile nerastas lapas \(worksheet).")
            }
            for mapping in sheetMappings {
                xml = try replaceExcelCell(mapping.cell, with: mapping.value, in: xml)
            }
            try Data(xml.utf8).write(to: sheetURL, options: .atomic)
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

    static func fillPDF(
        source: URL,
        destination: URL,
        values: [String: String]
    ) throws -> [String] {
        try ensureDistinctOutput(source: source, destination: destination, extension: "pdf")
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
        guard !replaced.isEmpty else {
            throw TenderError.invalidInput("PDF formoje nerasta susietų teksto laukų. Originalus failas nepakeistas.")
        }
        guard pdf.write(to: destination) else {
            throw TenderError.database("Nepavyko išsaugoti užpildytos PDF kopijos.")
        }
        return replaced.sorted()
    }

    private static func replaceExcelCell(_ address: String, with value: String, in xml: String) throws -> String {
        let escapedAddress = NSRegularExpression.escapedPattern(for: address)
        let pattern = #"<c\b(?=[^>]*\br="\#(escapedAddress)"\b)([^>]*?)(?:\s*/>|>([\s\S]*?)</c>)"#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(xml.startIndex..., in: xml)
        guard let match = regex.firstMatch(in: xml, range: range),
              let whole = Range(match.range, in: xml),
              let attributesRange = Range(match.range(at: 1), in: xml) else {
            throw TenderError.invalidInput("Excel lape nerastas langelis \(address). Įrašykite reikšmę tik į esamą formos langelį.")
        }
        let attributes = String(xml[attributesRange])
        let contents: String
        if match.range(at: 2).location != NSNotFound,
           let contentsRange = Range(match.range(at: 2), in: xml) {
            contents = String(xml[contentsRange])
        } else {
            contents = ""
        }
        guard contents.range(of: #"<(?:[A-Za-z0-9_]+:)?f(?:\s|>)"#, options: .regularExpression) == nil else {
            throw TenderError.invalidInput("Langelyje \(address) yra formulė; jos perrašyti negalima.")
        }
        let withoutType = attributes.replacingOccurrences(
            of: #"\s+t="[^"]*""#,
            with: "",
            options: .regularExpression
        )
        let replacement = "<c\(withoutType) t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escapeXML(value))</t></is></c>"
        var result = xml
        result.replaceSubrange(whole, with: replacement)
        return result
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
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw TenderError.invalidInput("Pradinis dokumentas nerastas.")
        }
    }

    private static func escapeXML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
