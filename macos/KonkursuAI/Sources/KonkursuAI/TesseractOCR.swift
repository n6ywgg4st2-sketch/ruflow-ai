import AppKit
import Foundation

struct OCRWord {
    let text: String
    let bounds: CGRect
}

struct OCRLine {
    let text: String
    let bounds: CGRect
    let words: [OCRWord]
    let warnings: [String]
}

enum TesseractOCR {
    static var isAvailable: Bool {
        guard let resources = Bundle.module.resourceURL?.appendingPathComponent("OCR", isDirectory: true) else {
            return false
        }
        return FileManager.default.isExecutableFile(atPath: resources.appendingPathComponent("bin/tesseract").path)
            && ["lit", "eng", "osd"].allSatisfy {
                FileManager.default.fileExists(atPath: resources.appendingPathComponent("tessdata/\($0).traineddata").path)
            }
    }

    private struct Word {
        var page: Int
        var block: Int
        var paragraph: Int
        var line: Int
        var order: Int
        var left: Int
        var top: Int
        var width: Int
        var height: Int
        var confidence: Double
        var text: String
    }

    static func recognize(_ image: CGImage, location: String) throws -> [SourcePage] {
        return try sourcePages(from: recognizeLines(image), location: location)
    }

    static func recognizeLines(_ image: CGImage) throws -> [OCRLine] {
        guard let resources = Bundle.module.resourceURL?.appendingPathComponent("OCR", isDirectory: true) else {
            throw TenderError.unreadable("Programoje nerastas vietinio lietuviško OCR išteklių katalogas.")
        }
        let executable = resources.appendingPathComponent("bin/tesseract")
        let tessdata = resources.appendingPathComponent("tessdata", isDirectory: true)
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              FileManager.default.fileExists(atPath: tessdata.appendingPathComponent("lit.traineddata").path),
              FileManager.default.fileExists(atPath: tessdata.appendingPathComponent("eng.traineddata").path),
              FileManager.default.fileExists(atPath: tessdata.appendingPathComponent("osd.traineddata").path) else {
            throw TenderError.unreadable(
                "Programoje trūksta supakuoto Tesseract vykdomojo failo arba lit/eng/osd kalbų duomenų."
            )
        }

        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KonkursuAI-OCR-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let input = temporary.appendingPathComponent("page.tiff")
        guard let imageData = NSBitmapImageRep(cgImage: image).representation(using: .tiff, properties: [:]) else {
            throw TenderError.unreadable("Nepavyko paruošti vaizdo Tesseract OCR nuskaitymui.")
        }
        try imageData.write(to: input, options: .atomic)

        let process = Process()
        process.executableURL = executable
        process.arguments = [
            input.path,
            "stdout",
            "--tessdata-dir", tessdata.path,
            "-l", "lit+eng",
            "--oem", "1",
            "--psm", "1",
            "-c", "tessedit_create_tsv=1"
        ]
        let output = Pipe()
        let errorFile = temporary.appendingPathComponent("tesseract.log")
        guard FileManager.default.createFile(atPath: errorFile.path, contents: nil) else {
            throw TenderError.unreadable("Nepavyko sukurti laikino OCR žurnalo.")
        }
        let errorHandle = try FileHandle(forWritingTo: errorFile)
        process.standardOutput = output
        process.standardError = errorHandle
        do {
            try process.run()
            let tsv = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try errorHandle.close()
            guard process.terminationStatus == 0 else {
                let detail = String(
                    data: try Data(contentsOf: errorFile),
                    encoding: .utf8
                )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw TenderError.unreadable("Tesseract OCR nepavyko. \(detail)")
            }
            return try lines(from: tsv)
        } catch let error as TenderError {
            throw error
        } catch {
            throw TenderError.unreadable("Nepavyko paleisti į programą įtraukto OCR: \(error.localizedDescription)")
        }
    }

    static func pages(from tsv: Data, location: String) throws -> [SourcePage] {
        try sourcePages(from: lines(from: tsv), location: location)
    }

    private static func sourcePages(from lines: [OCRLine], location: String) -> [SourcePage] {
        lines.enumerated().map { index, line in
            SourcePage(locationType: "ocr-line", location: "\(location), OCR eilutė \(index + 1)",
                       text: line.text, warnings: line.warnings)
        }
    }

    static func lines(from tsv: Data) throws -> [OCRLine] {
        guard let text = String(data: tsv, encoding: .utf8) else {
            throw TenderError.unreadable("Tesseract OCR grąžino netinkamą UTF-8 išvestį.")
        }
        var grouped: [String: [Word]] = [:]
        for line in text.split(whereSeparator: \.isNewline).dropFirst() {
            let columns = line.split(separator: "\t", maxSplits: 11, omittingEmptySubsequences: false)
            guard columns.count == 12, columns[0] == "5",
                  let page = Int(columns[1]), let block = Int(columns[2]),
                  let paragraph = Int(columns[3]), let lineNumber = Int(columns[4]),
                  let order = Int(columns[5]), let left = Int(columns[6]), let top = Int(columns[7]),
                  let width = Int(columns[8]), let height = Int(columns[9]),
                  let confidence = Double(columns[10]), confidence >= 0 else { continue }
            let word = String(columns[11]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            let key = "\(page):\(block):\(paragraph):\(lineNumber)"
            grouped[key, default: []].append(Word(
                page: page, block: block, paragraph: paragraph, line: lineNumber,
                order: order, left: left, top: top, width: width, height: height,
                confidence: confidence, text: word
            ))
        }
        let lines = grouped.values.sorted {
            guard let first = $0.first, let second = $1.first else { return false }
            return (first.page, first.block, first.paragraph, first.line)
                < (second.page, second.block, second.paragraph, second.line)
        }
        guard !lines.isEmpty else {
            throw TenderError.unreadable("Tesseract nerado įskaitomo lietuviško arba angliško teksto.")
        }
        return lines.compactMap { words in
            let ordered = words.sorted { $0.order < $1.order }
            guard !ordered.isEmpty else { return nil }
            var output = ""
            var previous: Word?
            for word in ordered {
                if let previous {
                    let gap = word.left - (previous.left + previous.width)
                    output += gap > max(previous.height, word.height) * 2 ? " \t " : " "
                }
                output += word.text
                previous = word
            }
            let averageConfidence = ordered.map(\.confidence).reduce(0, +) / Double(ordered.count)
            let lowestConfidence = ordered.map(\.confidence).min() ?? averageConfidence
            let warnings = lowestConfidence < 65
                ? ["OCR žodžio patikimumas žemas (\(Int(lowestConfidence)) %, eilutės vidurkis \(Int(averageConfidence)) %); reikšmę būtina patikrinti originale."]
                : []
            let bounds = ordered.map {
                CGRect(x: $0.left, y: $0.top, width: $0.width, height: $0.height)
            }.dropFirst().reduce(CGRect(x: ordered[0].left, y: ordered[0].top,
                                      width: ordered[0].width, height: ordered[0].height)) {
                $0.union($1)
            }
            return OCRLine(text: output, bounds: bounds,
                           words: ordered.map { OCRWord(text: $0.text, bounds: CGRect(x: $0.left, y: $0.top, width: $0.width, height: $0.height)) },
                           warnings: warnings)
        }
    }
}
