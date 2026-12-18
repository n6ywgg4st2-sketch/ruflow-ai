import Foundation
import CoreGraphics
import CoreText
import PDFKit
import XCTest
@testable import KonkursuAI

@MainActor
final class TenderWorkflowTests: XCTestCase {
    func testPriceListImportUsesExplicitColumnsAndRejectsBadPrices() throws {
        let columns = PriceListColumns(code: 0, name: 1, specification: 2, unit: 3, price: 4)
        let csv = "Kodas;Pavadinimas;Aprašymas;Vnt;Kaina\nA1;\"Kabelis; varinis\";3x2,5;m;1,50"
        let items = try PriceListImport.csv(csv, separator: ";", supplier: "Tiekėjas", columns: columns)
        XCTAssertEqual(items.first?.name, "Kabelis; varinis")
        XCTAssertEqual(items.first?.unitPrice, Decimal(string: "1.5"))
        XCTAssertThrowsError(try PriceListImport.csv(
            csv.replacingOccurrences(of: "1,50", with: "1,50eur"),
            separator: ";", supplier: "Tiekėjas", columns: columns
        ))
        XCTAssertThrowsError(try PriceListImport.parseCSV("a;\"neužbaigta", separator: ";"))
    }

    func testPriceListImportNormalizesValidityDateAndRejectsInvalidDate() throws {
        let columns = PriceListColumns(code: 0, name: 1, unit: 2, price: 3, validUntil: 4)
        let items = try PriceListImport.csv(
            "Kodas;Pavadinimas;Vnt;Kaina;Galioja iki\nA1;Jungiklis;vnt;2,40;31.12.2026",
            separator: ";",
            supplier: "Tiekėjas",
            columns: columns
        )
        XCTAssertEqual(items.first?.validUntil, "2026-12-31")
        XCTAssertThrowsError(try PriceListImport.csv(
            "Kodas;Pavadinimas;Vnt;Kaina;Galioja iki\nA1;Jungiklis;vnt;2,40;31.02.2026",
            separator: ";",
            supplier: "Tiekėjas",
            columns: columns
        ))
    }

    func testImportedPricesRequireExactSpecificationAndDoNotSelectAmbiguousSupplier() throws {
        let (store, _, sourceFile, database) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }
        let columns = PriceListColumns(code: 0, name: 1, specification: 2, unit: 3, price: 4)
        let csv = "Kodas;Pavadinimas;Aprašymas;Vnt;Kaina\nA;Kabelis;3x2,5;m;1,50"
        let first = try PriceListImport.csv(csv, separator: ";", supplier: "Vienas", columns: columns)
        let second = try PriceListImport.csv(csv, separator: ";", supplier: "Kitas", columns: columns)
        try store.loadPriceList(first + second)
        XCTAssertEqual(Set(try store.suppliers().map(\.name)), ["Vienas", "Kitas"])
        let supplier = try XCTUnwrap(try store.suppliers().first(where: { $0.name == "Vienas" }))
        try store.saveSupplier(SupplierRecord(
            id: supplier.id,
            name: supplier.name,
            contact: "Jonas",
            email: "jonas@example.test",
            phone: "+37060000000",
            website: "https://example.test"
        ))
        XCTAssertEqual(try store.suppliers().first(where: { $0.name == "Vienas" })?.contact, "Jonas")
        let exact = try store.exactPriceMatch(
            name: "Kabelis", specification: "3x2,5", unit: "m", currency: "EUR", date: "2026-01-01"
        )
        XCTAssertNil(exact.selected)
        XCTAssertEqual(exact.candidates.count, 2)
        let differentSpec = try store.exactPriceMatch(
            name: "Kabelis", specification: "3x4", unit: "m", currency: "EUR", date: "2026-01-01"
        )
        XCTAssertTrue(differentSpec.candidates.isEmpty)
    }

    func testCompanyProfilePersistsAndAllowsEditing() throws {
        let (store, _, sourceFile, database) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }
        var profile = try store.companyProfile()
        profile.name = "Pavyzdinė įmonė"
        profile.companyCode = "123456789"
        profile.certificates = "ISO 9001"
        try store.saveCompanyProfile(profile)

        var restored = try store.companyProfile()
        XCTAssertEqual(restored, profile)
        restored.address = "Vilnius"
        try store.saveCompanyProfile(restored)
        XCTAssertEqual(try store.companyProfile().address, "Vilnius")
        XCTAssertEqual(try store.companyProfile().companyCode, "123456789")
    }

    func testCSVReaderKeepsSourceTextAndLocation() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).csv")
        try "Pirkimo numeris;ABC-42".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }

        let pages = try DocumentProcessor.read(file)

        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].location, "CSV įrašas 1")
        XCTAssertTrue(pages[0].text.contains("ABC-42"))
    }

    func testWordAutofillCreatesFormattedCopyAndPreservesOriginal() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("forma.docx")
        let output = root.appendingPathComponent("forma_uzpildyta.docx")
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>{{company_name}}</w:t></w:r></w:p></w:body></w:document>
        """
        try makeArchive(root: root.appendingPathComponent("word-template", isDirectory: true),
                        destination: source, files: ["word/document.xml": xml])
        XCTAssertEqual(try DocumentFiller.wordPlaceholders(at: source), ["company_name"])

        let replaced = try DocumentFiller.fillWord(
            source: source,
            destination: output,
            values: ["company_name": "Įmonė & partneriai"]
        )

        XCTAssertEqual(replaced, ["company_name"])
        XCTAssertTrue(try archiveEntry(output, "word/document.xml").contains("Įmonė &amp; partneriai"))
        XCTAssertTrue(try archiveEntry(output, "word/document.xml").contains("<w:b/>"))
        XCTAssertTrue(try archiveEntry(source, "word/document.xml").contains("{{company_name}}"))
        XCTAssertFalse(try archiveEntry(output, "word/document.xml").contains("{{company_name}}"))
        try preserveDemoFile(source, as: "Word-proposal-template.docx")
        try preserveDemoFile(output, as: "Word-proposal-filled.docx")
    }

    func testWordContentControlsProtectLockedAndExistingValues() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("valdikliai.docx")
        let output = root.appendingPathComponent("uzpildyta.docx")
        let xml = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
        <w:sdt><w:sdtPr><w:alias w:val="Įmonės pavadinimas"/><w:text/><w:showingPlcHdr/></w:sdtPr><w:sdtContent><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>Įrašykite</w:t></w:r></w:p></w:sdtContent></w:sdt>
        <w:sdt><w:sdtPr><w:alias w:val="Įmonės kodas"/><w:text/></w:sdtPr><w:sdtContent><w:p><w:r><w:t>Esamas</w:t></w:r></w:p></w:sdtContent></w:sdt>
        <w:sdt><w:sdtPr><w:alias w:val="Įmonės kodas"/><w:text/><w:lock w:val="sdtContentLocked"/><w:showingPlcHdr/></w:sdtPr><w:sdtContent><w:p><w:r><w:t>{{company_name}}</w:t></w:r></w:p></w:sdtContent></w:sdt>
        <w:p><w:r><w:t>Įmonės kodas: </w:t></w:r><w:r><w:rPr><w:u w:val="single"/></w:rPr><w:t>__</w:t></w:r><w:r><w:t>___</w:t></w:r></w:p>
        <w:p><w:r><w:t>Deklaracija: ______</w:t></w:r></w:p>
        </w:body></w:document>
        """
        try makeArchive(root: root.appendingPathComponent("valdikliu-sablonas", isDirectory: true),
                        destination: source, files: ["word/document.xml": xml])
        let fields = try DocumentFiller.wordContentFields(at: source)
        let underlineFields = try DocumentFiller.wordUnderlineFields(at: source)
        XCTAssertEqual(fields.count, 1)
        XCTAssertEqual(underlineFields.count, 1)
        XCTAssertTrue(try DocumentFiller.wordPlaceholders(at: source).isEmpty)
        _ = try DocumentFiller.fillWord(source: source, destination: output, values: ["company_name": "Kita"],
                                       contentMappings: [WordContentMapping(field: try XCTUnwrap(fields.first), value: "Įmonė & Co")],
                                       underlineMappings: [WordUnderlineMapping(field: try XCTUnwrap(underlineFields.first), value: "123")])
        let result = try archiveEntry(output, "word/document.xml")
        XCTAssertTrue(result.contains("Įmonė &amp; Co"))
        XCTAssertTrue(result.contains("<w:b"))
        XCTAssertTrue(result.contains("Esamas"))
        XCTAssertTrue(result.contains("{{company_name}}"))
        XCTAssertTrue(result.contains("Deklaracija: ______"))
        XCTAssertTrue(result.contains(">123</w:t>"))
        XCTAssertTrue(try archiveEntry(source, "word/document.xml").contains("Įrašykite"))
        XCTAssertTrue(try DocumentFiller.wordContentFields(at: output).isEmpty)
    }

    func testExcelAutofillPreservesFormulaOtherSheetsAndOriginal() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("forma.xlsx")
        let output = root.appendingPathComponent("forma_uzpildyta.xlsx")
        let sheet = """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>Įmonė</t></is></c><c r="B1" s="3"><f>A1*2</f><v>4</v></c><c r="C1" s="4"/></row></sheetData></worksheet>
        """
        let secondSheet = "<worksheet><sheetData><row r=\"1\"><c r=\"A1\"><v>17</v></c></row></sheetData></worksheet>"
        try makeArchive(
            root: root.appendingPathComponent("xlsx-template", isDirectory: true),
            destination: source,
            files: [
                "xl/worksheets/sheet1.xml": sheet,
                "xl/worksheets/sheet2.xml": secondSheet
            ].merging(excelMetadata(sheetCount: 2)) { existing, _ in existing }
        )

        let changed = try DocumentFiller.fillExcel(
            source: source,
            destination: output,
            mappings: [ExcelCellMapping(
                worksheet: "xl/worksheets/sheet1.xml",
                cell: "C1",
                value: "UAB & Co"
            )]
        )

        XCTAssertEqual(changed.count, 1)
        let filledSheet = try archiveEntry(output, "xl/worksheets/sheet1.xml")
        XCTAssertTrue(filledSheet.contains("s=\"4\""))
        XCTAssertTrue(filledSheet.contains("A1*2"))
        XCTAssertTrue(filledSheet.contains("UAB &amp; Co"))
        XCTAssertEqual(try archiveEntry(output, "xl/worksheets/sheet2.xml"), secondSheet)
        XCTAssertEqual(try archiveEntry(source, "xl/worksheets/sheet1.xml"), sheet)
        try preserveDemoFile(source, as: "Excel-proposal-template.xlsx")
        try preserveDemoFile(output, as: "Excel-proposal-filled.xlsx")
    }

    func testExcelAutofillRefusesFormulaCellsAndDuplicateTargets() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("forma.xlsx")
        let output = root.appendingPathComponent("forma_uzpildyta.xlsx")
        let sheet = "<worksheet><sheetData><row r=\"1\"><c r=\"A1\"><f>1+1</f><v>2</v></c></row></sheetData></worksheet>"
        try makeArchive(
            root: root.appendingPathComponent("xlsx-template", isDirectory: true),
            destination: source,
            files: ["xl/worksheets/sheet1.xml": sheet]
                .merging(excelMetadata(sheetCount: 1)) { existing, _ in existing }
        )

        XCTAssertThrowsError(try DocumentFiller.fillExcel(
            source: source,
            destination: output,
            mappings: [ExcelCellMapping(worksheet: "xl/worksheets/sheet1.xml", cell: "A1", value: "neperrašyti")]
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try archiveEntry(source, "xl/worksheets/sheet1.xml"), sheet)
        XCTAssertThrowsError(try DocumentFiller.fillExcel(
            source: source,
            destination: output,
            mappings: [
                ExcelCellMapping(worksheet: "xl/worksheets/sheet1.xml", cell: "B1", value: "1"),
                ExcelCellMapping(worksheet: "xl/worksheets/sheet1.xml", cell: "B1", value: "2")
            ]
        ))
    }

    func testExcelAutofillWritesNumbersPreservesFormatsAndSetsRecalculation() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("forma.xlsx")
        let output = root.appendingPathComponent("kopija.xlsx")
        let sheet = """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
        <row r="12"><c r="D12"/></row><row r="13"><c r="D13" s="1"><v>5</v></c></row>
        <row r="14"><c r="D14" s="2"/></row><row r="15"><c r="D15" s="3"/></row>
        <row r="16"><c r="D16"><f>B12*C12</f></c></row></sheetData></worksheet>
        """
        try makeArchive(root: root.appendingPathComponent("template"), destination: source, files: [
            "xl/worksheets/sheet1.xml": sheet
        ].merging(excelMetadata(sheetCount: 1, calculation: #"<calcPr calcMode="manual"/>"#)) { existing, _ in existing })
        let sheetPath = "xl/worksheets/sheet1.xml"
        _ = try DocumentFiller.fillExcel(source: source, destination: output, mappings: [
            .init(worksheet: sheetPath, cell: "D12", value: "12,5", valueType: .decimal),
            .init(worksheet: sheetPath, cell: "D13", value: "7", valueType: .integer),
            .init(worksheet: sheetPath, cell: "D14", value: "0.21", valueType: .percentage),
            .init(worksheet: sheetPath, cell: "D15", value: "2026-12-17", valueType: .date)
        ])
        let outputXML = try XMLDocument(xmlString: archiveEntry(output, sheetPath))
        func cell(_ address: String) throws -> XMLElement {
            let nodes = try outputXML.nodes(forXPath: "//*[local-name()='c' and @r='\(address)']")
            return try XCTUnwrap(nodes.first as? XMLElement)
        }
        XCTAssertEqual(try cell("D12").stringValue, "12.5")
        XCTAssertEqual(try cell("D13").attribute(forName: "s")?.stringValue, "1")
        XCTAssertEqual(try cell("D14").stringValue, "0.21")
        XCTAssertEqual(try cell("D15").stringValue, "46373")
        XCTAssertEqual(try cell("D16").stringValue, "B12*C12")
        let calculation = try XMLDocument(xmlString: archiveEntry(output, "xl/workbook.xml"))
        let calc = try XCTUnwrap(try calculation.nodes(forXPath: "//*[local-name()='calcPr']").first as? XMLElement)
        XCTAssertEqual(calc.attribute(forName: "calcMode")?.stringValue, "auto")
        XCTAssertEqual(calc.attribute(forName: "fullCalcOnLoad")?.stringValue, "1")
        XCTAssertEqual(try archiveEntry(source, sheetPath), sheet)
        XCTAssertThrowsError(try DocumentFiller.fillExcel(
            source: source, destination: root.appendingPathComponent("netinkama.xlsx"),
            mappings: [.init(worksheet: sheetPath, cell: "D16", value: "1", valueType: .integer)]
        ))
    }

    func testPDFAcroFormFillCreatesSeparateCopy() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("forma.pdf")
        let output = root.appendingPathComponent("forma_uzpildyta.pdf")
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 500, height: 700), for: .mediaBox)
        let field = PDFAnnotation(
            bounds: CGRect(x: 40, y: 640, width: 280, height: 28),
            forType: .widget,
            withProperties: nil
        )
        field.widgetFieldType = .text
        field.fieldName = "company_name"
        field.widgetStringValue = ""
        page.addAnnotation(field)
        let pdf = PDFDocument()
        pdf.insert(page, at: 0)
        XCTAssertTrue(pdf.write(to: source))
        XCTAssertEqual(try DocumentFiller.pdfFields(at: source), ["company_name"])

        XCTAssertEqual(
            try DocumentFiller.fillPDF(source: source, destination: output, values: ["company_name": "UAB Pavyzdys"]),
            ["company_name"]
        )
        let filled = try XCTUnwrap(PDFDocument(url: output)?.page(at: 0)?.annotations.first)
        XCTAssertEqual(filled.widgetStringValue, "UAB Pavyzdys")
        let original = try XCTUnwrap(PDFDocument(url: source)?.page(at: 0)?.annotations.first)
        XCTAssertEqual(original.widgetStringValue, "")
        try preserveDemoFile(source, as: "PDF-proposal-template.pdf")
        try preserveDemoFile(output, as: "PDF-proposal-filled.pdf")
    }

    func testXLSXPriceListImportUsesSelectedColumnsAndSkipsFormulaCells() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("tiekejo.xlsx")
        let sheet = """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
        <row r="1"><c r="A1" t="inlineStr"><is><t>Kodas</t></is></c><c r="B1" t="inlineStr"><is><t>Pavadinimas</t></is></c><c r="C1" t="inlineStr"><is><t>Aprašymas</t></is></c><c r="D1" t="inlineStr"><is><t>Vnt</t></is></c><c r="E1" t="inlineStr"><is><t>Kaina</t></is></c></row>
        <row r="2"><c r="A2" t="inlineStr"><is><t>KB-01</t></is></c><c r="B2" t="inlineStr"><is><t>Kabelis</t></is></c><c r="C2" t="inlineStr"><is><t>3x2,5 mm²</t></is></c><c r="D2" t="inlineStr"><is><t>m</t></is></c><c r="E2"><v>1.50</v></c></row>
        <row r="3"><c r="A3" t="inlineStr"><is><t>KB-02</t></is></c><c r="B3" t="inlineStr"><is><t>Formulės kaina</t></is></c><c r="C3" t="inlineStr"><is><t>kita</t></is></c><c r="D3" t="inlineStr"><is><t>m</t></is></c><c r="E3"><f>1+1</f><v>2</v></c></row>
        <row r="4"><c r="B4" t="inlineStr"><is><t>Tuščia</t></is></c><c r="D4" t="inlineStr"><is><t>m</t></is></c></row>
        <row r="5"><c r="B5" t="inlineStr"><is><t>Netinkama</t></is></c><c r="D5" t="inlineStr"><is><t>m</t></is></c><c r="E5" t="inlineStr"><is><t>nežinoma</t></is></c></row>
        <row r="6"><c r="B6" t="inlineStr"><is><t>Tarpinė suma</t></is></c><c r="E6"><v>30</v></c></row>
        <row r="7"><c r="B7" t="inlineStr"><is><t>Bendra formulė</t></is></c><c r="D7" t="inlineStr"><is><t>m</t></is></c><c r="E7"><f t="shared" si="0"/><v>7</v></c></row>
        <row r="8"><c r="B8" t="inlineStr"><is><t>Vata</t></is></c><c r="D8" t="inlineStr"><is><t>m2</t></is></c><c r="E8"><v>5</v></c></row>
        <row r="9"><c r="B9" t="inlineStr"><is><t>Loginė reikšmė</t></is></c><c r="D9" t="inlineStr"><is><t>m</t></is></c><c r="E9" t="b"><v>1</v></c></row>
        </sheetData></worksheet>
        """
        try makeArchive(
            root: root.appendingPathComponent("supplier-xlsx", isDirectory: true),
            destination: source,
            files: ["xl/worksheets/sheet1.xml": sheet]
                .merging(excelMetadata(sheetCount: 1)) { existing, _ in existing }
        )
        let sheets = try PriceListImport.sheets(in: source)
        let report = try PriceListImport.xlsxReport(
            sheets,
            worksheet: 0,
            supplier: "Tiekėjas A",
            columns: PriceListColumns(code: 0, name: 1, specification: 2, unit: 3, price: 4)
        )

        XCTAssertEqual(report.items.count, 2)
        XCTAssertEqual(report.items[0].code, "KB-01")
        XCTAssertEqual(report.items[0].name, "Kabelis")
        XCTAssertEqual(report.items[0].unitPrice, Decimal(string: "1.5"))
        XCTAssertEqual(report.items[1].name, "Vata")
        XCTAssertEqual(report.skippedCount, 6)
        XCTAssertEqual(report.issues.map(\.cell), ["E3", "E4", "E5", "E6", "E7", "E9"])
        XCTAssertTrue(report.issues[0].reason.contains("Formulės"))
        XCTAssertTrue(report.issues[1].reason.contains("Tuščia"))
        XCTAssertTrue(report.issues[2].reason.contains("Netinkama"))
        XCTAssertTrue(report.issues[3].reason.contains("sumos"))
        XCTAssertTrue(report.issues[4].reason.contains("Formulės"))
        XCTAssertTrue(report.issues[5].reason.contains("Netinkama"))
        XCTAssertTrue(report.sheetName.contains("Darbalapis"))
        try preserveDemoFile(source, as: "Supplier-price-list.xlsx")
    }

    func testBundledTesseractReadsSyntheticTextWhenAvailable() throws {
        guard TesseractOCR.isAvailable else {
            if ProcessInfo.processInfo.environment["KONKURSUAI_REQUIRE_FULL_TESTS"] == "1" {
                XCTFail("Pilnam build trūksta supakuoto Tesseract ir lit/eng/osd duomenų.")
            } else {
                throw XCTSkip("Tesseract komponentas bandomajame build nėra privalomas.")
            }
            return
        }
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 2000,
            height: 220,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2000, height: 220))
        let font = CTFontCreateWithName("Helvetica" as CFString, 76, nil)
        let text = NSAttributedString(
            string: "KONKURSAS ABC42 ĄŽUOLAS",
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
            ]
        )
        context.textPosition = CGPoint(x: 40, y: 75)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        let image = try XCTUnwrap(context.makeImage())

        let pages = try TesseractOCR.recognize(image, location: "Sintetinis OCR puslapis")
        let recognized = pages.map(\.text).joined(separator: " ").uppercased()
        XCTAssertTrue(recognized.contains("KONKURSAS"))
        XCTAssertTrue(recognized.contains("ĄŽUOLAS"))
    }

    func testConfiguredLocalQwenExtractsCitedSyntheticValue() throws {
        guard let model = ProcessInfo.processInfo.environment["KONKURSUAI_TEST_GGUF"],
              !model.isEmpty else {
            if ProcessInfo.processInfo.environment["KONKURSUAI_REQUIRE_FULL_TESTS"] == "1" {
                XCTFail("Pilnam build nenurodytas vietinio Qwen GGUF modelio testas.")
            } else {
                throw XCTSkip("Tikras GGUF inferencijos testas paleidžiamas pilname CI build.")
            }
            return
        }
        let executable = ProcessInfo.processInfo.environment["KONKURSUAI_TEST_LLAMA_CLI"]
            ?? LocalModelClient.bundledExecutablePath
        let client = LocalModelClient(executablePath: try XCTUnwrap(executable), modelPath: model)

        XCTAssertTrue(try client.testModel().contains("tikslią dokumento citatą"))
    }

    func testUnverifiedQuoteCannotPopulateField() throws {
        let (store, tenderID, sourceFile, database) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }
        let pages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris: ABC-42")]
        let document = try store.importDocument(
            tenderID: tenderID,
            sourceURL: sourceFile,
            pages: pages,
            status: .ready
        )
        defer { try? FileManager.default.removeItem(at: store.documentURL(document)) }
        let field = try XCTUnwrap(store.fields.first(where: { $0.key == "pirkimo_numeris" }))

        try store.saveSuggestions([
            FieldSuggestion(
                key: field.key,
                documentID: document.id,
                pages: pages,
                candidates: [SuggestionCandidate(value: "ABC-42", location: "Eilutė 1", quote: "ABC-24")]
            )
        ], tenderID: tenderID)

        XCTAssertNil(store.fields.first(where: { $0.key == field.key })?.value)
        XCTAssertEqual(store.fields.first(where: { $0.key == field.key })?.status, .missing)

        let fabricated = SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris NETIKRAS")
        try store.saveSuggestions([
            FieldSuggestion(key: field.key, documentID: document.id, pages: [fabricated],
                            candidates: [SuggestionCandidate(value: "NETIKRAS", location: fabricated.location, quote: "NETIKRAS")])
        ], tenderID: tenderID)
        XCTAssertNil(store.fields.first(where: { $0.key == field.key })?.value)
    }

    func testChangedSuggestionDoesNotOverwriteManuallyConfirmedValue() throws {
        let (store, tenderID, sourceFile, database) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }
        let firstPages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris: ABC-42")]
        let firstDocument = try store.importDocument(
            tenderID: tenderID,
            sourceURL: sourceFile,
            pages: firstPages,
            status: .ready
        )
        defer { try? FileManager.default.removeItem(at: store.documentURL(firstDocument)) }
        let field = try XCTUnwrap(store.fields.first(where: { $0.key == "pirkimo_numeris" }))
        try store.saveSuggestions([
            FieldSuggestion(
                key: field.key,
                documentID: firstDocument.id,
                pages: firstPages,
                candidates: [SuggestionCandidate(value: "ABC-42", location: "Eilutė 1", quote: "ABC-42")]
            )
        ], tenderID: tenderID)
        let suggested = try XCTUnwrap(store.fields.first(where: { $0.key == field.key }))
        try store.confirmManualValue(suggested, value: "MANUAL-1")

        let secondFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).csv")
        try "Pirkimo numeris: XYZ-99".write(to: secondFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: secondFile) }
        let secondPages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris: XYZ-99")]
        let secondDocument = try store.importDocument(
            tenderID: tenderID,
            sourceURL: secondFile,
            pages: secondPages,
            status: .ready
        )
        defer { try? FileManager.default.removeItem(at: store.documentURL(secondDocument)) }
        let confirmed = try XCTUnwrap(store.fields.first(where: { $0.key == field.key }))
        try store.saveSuggestions([
            FieldSuggestion(
                key: field.key,
                documentID: secondDocument.id,
                pages: secondPages,
                candidates: [SuggestionCandidate(value: "XYZ-99", location: "Eilutė 1", quote: "XYZ-99")]
            )
        ], tenderID: tenderID)

        let result = try XCTUnwrap(store.fields.first(where: { $0.key == field.key }))
        XCTAssertEqual(result.value, "MANUAL-1")
        XCTAssertEqual(result.status, .confirmed)
        XCTAssertEqual(result.source?.kind, "manual")
        XCTAssertEqual(result.candidates.map(\.value), ["XYZ-99"])
    }

    func testDifferentVerifiedValuesAreMarkedAsConflict() throws {
        let (store, tenderID, sourceFile, database) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }
        let pages = [SourcePage(
            locationType: "row",
            location: "Eilutė 1",
            text: "Pirkimo numeris gali būti ABC-42, tačiau priede nurodyta XYZ-99."
        )]
        let document = try store.importDocument(
            tenderID: tenderID,
            sourceURL: sourceFile,
            pages: pages,
            status: .ready
        )
        defer { try? FileManager.default.removeItem(at: store.documentURL(document)) }
        let field = try XCTUnwrap(store.fields.first(where: { $0.key == "pirkimo_numeris" }))

        try store.saveSuggestions([
            FieldSuggestion(
                key: field.key,
                documentID: document.id,
                pages: pages,
                candidates: [SuggestionCandidate(value: "ABC-42", location: "Eilutė 1", quote: "ABC-42")]
            ),
            FieldSuggestion(
                key: field.key,
                documentID: document.id,
                pages: pages,
                candidates: [SuggestionCandidate(value: "XYZ-99", location: "Eilutė 1", quote: "XYZ-99")]
            )
        ], tenderID: tenderID)

        let result = try XCTUnwrap(store.fields.first(where: { $0.key == field.key }))
        XCTAssertNil(result.value)
        XCTAssertEqual(result.status, .conflict)
        XCTAssertEqual(Set(result.candidates.map(\.value)), ["ABC-42", "XYZ-99"])

        let nextFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).csv")
        try "Pirkimo numeris ABC-42".write(to: nextFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: nextFile) }
        let nextPages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris ABC-42")]
        let nextDocument = try store.importDocument(
            tenderID: tenderID, sourceURL: nextFile, pages: nextPages, status: .ready
        )
        defer { try? FileManager.default.removeItem(at: store.documentURL(nextDocument)) }
        try store.saveSuggestions([
            FieldSuggestion(
                key: field.key, documentID: nextDocument.id, pages: nextPages,
                candidates: [SuggestionCandidate(value: "ABC-42", location: "Eilutė 1", quote: "ABC-42")]
            )
        ], tenderID: tenderID)

        let unresolved = try XCTUnwrap(store.fields.first(where: { $0.key == field.key }))
        XCTAssertNil(unresolved.value)
        XCTAssertEqual(unresolved.status, .conflict)
        XCTAssertEqual(Set(unresolved.candidates.map(\.value)), ["ABC-42", "XYZ-99"])
    }

    func testAutoUpdateDoesNotHideConflictBetweenDocuments() throws {
        let (store, tenderID, sourceFile, database) = try makeStore()
        let secondFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).csv")
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: secondFile)
            try? FileManager.default.removeItem(at: database)
        }
        try "XYZ-99".write(to: secondFile, atomically: true, encoding: .utf8)
        let firstPages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "ABC-42")]
        let secondPages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "XYZ-99")]
        let first = try store.importDocument(tenderID: tenderID, sourceURL: sourceFile, pages: firstPages, status: .ready)
        let second = try store.importDocument(tenderID: tenderID, sourceURL: secondFile, pages: secondPages, status: .ready)
        defer {
            try? FileManager.default.removeItem(at: store.documentURL(first))
            try? FileManager.default.removeItem(at: store.documentURL(second))
        }
        let field = try XCTUnwrap(store.fields.first(where: { $0.key == "pirkimo_numeris" }))
        try store.setFieldAutoUpdate(field, enabled: true)
        for (document, pages, value) in [(first, firstPages, "ABC-42"), (second, secondPages, "XYZ-99")] {
            try store.saveSuggestions([
                FieldSuggestion(key: field.key, documentID: document.id, pages: pages,
                    candidates: [SuggestionCandidate(value: value, location: "Eilutė 1", quote: value)])
            ], tenderID: tenderID)
        }
        let result = try XCTUnwrap(store.fields.first(where: { $0.key == field.key }))
        XCTAssertNil(result.value)
        XCTAssertEqual(result.status, .conflict)
        XCTAssertEqual(Set(result.candidates.map(\.value)), ["ABC-42", "XYZ-99"])
    }

    func testManualValueMustMatchConfiguredDataType() throws {
        let (store, _, sourceFile, database) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }
        let field = try XCTUnwrap(store.fields.first(where: { $0.key == "pirkimo_numeris" }))
        try store.updateInstruction(field, instruction: field.instruction, dataType: "Skaičius")
        let numericField = try XCTUnwrap(store.fields.first(where: { $0.key == field.key }))

        XCTAssertThrowsError(try store.confirmManualValue(numericField, value: "ne skaičius"))
        try store.confirmManualValue(numericField, value: "12,5")

        XCTAssertEqual(store.fields.first(where: { $0.key == field.key })?.value, "12,5")
    }

    func testAutoUpdateKeepsPreviousSuggestionInHistory() throws {
        let (store, tenderID, sourceFile, database) = try makeStore()
        let versionRoot = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
            try? FileManager.default.removeItem(at: versionRoot)
        }
        let firstDirectory = versionRoot.appendingPathComponent("v1", isDirectory: true)
        let secondDirectory = versionRoot.appendingPathComponent("v2", isDirectory: true)
        let thirdDirectory = versionRoot.appendingPathComponent("v3", isDirectory: true)
        for directory in [firstDirectory, secondDirectory, thirdDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let firstFile = firstDirectory.appendingPathComponent("pirkimas.csv")
        try "Pirkimo numeris ABC-42".write(to: firstFile, atomically: true, encoding: .utf8)
        let firstPages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris ABC-42")]
        let firstDocument = try store.importDocument(
            tenderID: tenderID, sourceURL: firstFile, pages: firstPages, status: .ready
        )
        XCTAssertEqual(firstDocument.version, 1)
        defer { try? FileManager.default.removeItem(at: store.documentURL(firstDocument)) }
        let field = try XCTUnwrap(store.fields.first(where: { $0.key == "pirkimo_numeris" }))
        try store.saveSuggestions([
            FieldSuggestion(
                key: field.key, documentID: firstDocument.id, pages: firstPages,
                candidates: [SuggestionCandidate(value: "ABC-42", location: "Eilutė 1", quote: "ABC-42")]
            )
        ], tenderID: tenderID)
        let suggested = try XCTUnwrap(store.fields.first(where: { $0.key == field.key }))
        try store.setFieldAutoUpdate(suggested, enabled: true)

        let secondFile = secondDirectory.appendingPathComponent("pirkimas.csv")
        try "Pirkimo numeris XYZ-99".write(to: secondFile, atomically: true, encoding: .utf8)
        let secondPages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris XYZ-99")]
        let secondDocument = try store.importDocument(
            tenderID: tenderID, sourceURL: secondFile, pages: secondPages, status: .ready
        )
        XCTAssertEqual(secondDocument.version, 2)
        defer { try? FileManager.default.removeItem(at: store.documentURL(secondDocument)) }
        try store.saveSuggestions([
            FieldSuggestion(
                key: field.key, documentID: secondDocument.id, pages: secondPages,
                candidates: [SuggestionCandidate(value: "XYZ-99", location: "Eilutė 1", quote: "XYZ-99")]
            )
        ], tenderID: tenderID)

        let updated = try XCTUnwrap(store.fields.first(where: { $0.key == field.key }))
        let history = try store.fieldHistory(for: field.key, tenderID: tenderID)
        XCTAssertEqual(updated.value, "XYZ-99")
        XCTAssertEqual(updated.status, .suggested)
        XCTAssertTrue(history.contains { $0.value == "ABC-42" })
        let candidate = try XCTUnwrap(updated.candidates.first(where: { $0.value == "XYZ-99" }))
        try store.acceptCandidate(updated, candidate: candidate)
        let thirdFile = thirdDirectory.appendingPathComponent("pirkimas.csv")
        try "Pirkimo numeris NEW-33".write(to: thirdFile, atomically: true, encoding: .utf8)
        let thirdPages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris NEW-33")]
        let thirdDocument = try store.importDocument(tenderID: tenderID, sourceURL: thirdFile, pages: thirdPages, status: .ready)
        defer { try? FileManager.default.removeItem(at: store.documentURL(thirdDocument)) }
        XCTAssertEqual(thirdDocument.version, 3)
        try store.saveSuggestions([
            FieldSuggestion(key: field.key, documentID: thirdDocument.id, pages: thirdPages,
                            candidates: [SuggestionCandidate(value: "NEW-33", location: "Eilutė 1", quote: "NEW-33")])
        ], tenderID: tenderID)
        let confirmed = try XCTUnwrap(store.fields.first(where: { $0.key == field.key }))
        XCTAssertEqual(confirmed.value, "XYZ-99")
        XCTAssertEqual(confirmed.status, .confirmed)
        XCTAssertTrue(confirmed.candidates.contains { $0.value == "NEW-33" })
    }

    func testLockedFieldDoesNotAcceptNewSuggestion() throws {
        let (store, tenderID, sourceFile, database) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }
        let pages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris ABC-42")]
        let document = try store.importDocument(tenderID: tenderID, sourceURL: sourceFile, pages: pages, status: .ready)
        defer { try? FileManager.default.removeItem(at: store.documentURL(document)) }
        let field = try XCTUnwrap(store.fields.first(where: { $0.key == "pirkimo_numeris" }))
        try store.setFieldLock(field, locked: true)

        try store.saveSuggestions([
            FieldSuggestion(
                key: field.key, documentID: document.id, pages: pages,
                candidates: [SuggestionCandidate(value: "ABC-42", location: "Eilutė 1", quote: "ABC-42")]
            )
        ], tenderID: tenderID)

        let locked = try XCTUnwrap(store.fields.first(where: { $0.key == field.key }))
        XCTAssertNil(locked.value)
        XCTAssertTrue(locked.isLocked)
        XCTAssertEqual(locked.candidates.map(\.value), ["ABC-42"])
    }

    func testCustomFieldsAreCreatedWithUniqueNormalizedKeys() throws {
        let (store, _, sourceFile, database) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }

        let field = try store.createField(
            label: "Papildomas garantinis terminas",
            dataType: "Data",
            instruction: "Nurodyk dokumentuose pateiktą papildomą garantinį terminą."
        )

        XCTAssertEqual(field.key, "papildomas_garantinis_terminas")
        XCTAssertEqual(field.dataType, "Data")
        XCTAssertThrowsError(try store.createField(label: "Papildomas garantinis terminas", dataType: "Data", instruction: ""))
    }

    func testCostEstimateUsesDecimalAndRoundsConfiguredStages() throws {
        let estimate = try CostCalculator.calculate(CostingInput(
            materials: [EstimateMaterial(id: "m1", name: "Kabelis", quantity: 3, unitCost: Decimal(string: "1.25"))],
            labor: 2,
            transport: 1,
            additional: 1,
            reservePercent: 10,
            markupPercent: 20,
            vatPercent: 21
        ))

        XCTAssertEqual(estimate.materialCost, Decimal(string: "3.75"))
        XCTAssertEqual(estimate.reserve, Decimal(string: "0.78"))
        XCTAssertEqual(estimate.netPrice, Decimal(string: "10.24"))
        XCTAssertEqual(estimate.vat, Decimal(string: "2.15"))
        XCTAssertEqual(estimate.total, Decimal(string: "12.39"))
        XCTAssertTrue(estimate.missingPriceItems.isEmpty)
    }

    func testQuantityChangeDecisionCanBeReversedWithoutOverwritingLaterEdits() throws {
        let (store, tenderID, sourceFile, database) = try makeStore()
        let root = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
            try? FileManager.default.removeItem(at: root)
        }
        let file = root.appendingPathComponent("kiekiai.csv")
        let oldPage = SourcePage(locationType: "row", location: "Eilutė 1", text: "1 mineralinė vata 100 m2")
        let newPage = SourcePage(locationType: "row", location: "Eilutė 1", text: "1 mineralinė vata 150 m2")
        try oldPage.text.write(to: file, atomically: true, encoding: .utf8)
        let oldDocument = try store.importDocument(tenderID: tenderID, sourceURL: file, pages: [oldPage], status: .ready)
        try newPage.text.write(to: file, atomically: true, encoding: .utf8)
        let newDocument = try store.importDocument(tenderID: tenderID, sourceURL: file, pages: [newPage], status: .ready)
        var old = TenderMaterial(id: UUID().uuidString, tenderID: tenderID, lot: nil, position: "1",
            name: "mineralinė vata", specification: "", quantity: "100", unit: "m2", unitCost: 10,
            currency: "EUR", vatRate: nil, status: .confirmed,
            source: Evidence(documentID: oldDocument.id, filename: oldDocument.filename, version: 1,
                             location: oldPage.location, quote: oldPage.text))
        old.unitSellingPrice = 12
        let proposed = TenderMaterial(id: UUID().uuidString, tenderID: tenderID, lot: nil, position: "1",
            name: old.name, specification: "", quantity: "150", unit: "m2", unitCost: nil,
            currency: nil, vatRate: nil, status: .suggested,
            source: Evidence(documentID: newDocument.id, filename: newDocument.filename, version: 2,
                             location: newPage.location, quote: newPage.text))
        try store.saveMaterials([old], tenderID: tenderID, confirmSellingPrices: true)
        try store.saveMaterials([proposed], tenderID: tenderID)
        let change = try XCTUnwrap(MaterialVersionChange.find(documents: store.documents(for: tenderID),
                                                               materials: store.materials(for: tenderID)).first)
        try store.rejectMaterialQuantityChange(change)
        let rejected = try XCTUnwrap(store.materialChangeHistory(tenderID: tenderID).first)
        XCTAssertEqual(rejected.decision, "rejected")
        XCTAssertEqual(try store.materials(for: tenderID).first(where: { $0.id == old.id })?.quantity, "100")
        try store.restoreMaterialQuantityChange(tenderID: tenderID, historyID: rejected.id)
        try store.acceptMaterialQuantityChange(change)
        let accepted = try XCTUnwrap(store.materialChangeHistory(tenderID: tenderID).first(where: { $0.decision == "accepted" }))
        var current = try XCTUnwrap(store.materials(for: tenderID).first)
        XCTAssertEqual(current.quantity, "150")
        XCTAssertFalse(current.sellingPriceConfirmed)
        current.unitCost = 11
        try store.saveMaterials([current], tenderID: tenderID)
        XCTAssertThrowsError(try store.restoreMaterialQuantityChange(tenderID: tenderID, historyID: accepted.id))
        current.unitCost = 10
        try store.saveMaterials([current], tenderID: tenderID)
        try store.restoreMaterialQuantityChange(tenderID: tenderID, historyID: accepted.id)
        let restored = try store.materials(for: tenderID)
        XCTAssertEqual(restored.first(where: { $0.id == old.id })?.quantity, "100")
        XCTAssertEqual(restored.first(where: { $0.id == old.id })?.source?.documentID, oldDocument.id)
        XCTAssertEqual(restored.first(where: { $0.id == old.id })?.sellingPriceConfirmed, false)
        XCTAssertEqual(restored.first(where: { $0.id == proposed.id })?.status, .suggested)
        XCTAssertThrowsError(try store.restoreMaterialQuantityChange(tenderID: tenderID, historyID: accepted.id))
    }

    func testMissingMaterialPriceDoesNotProduceFinalEstimate() throws {
        let estimate = try CostCalculator.calculate(CostingInput(
            materials: [EstimateMaterial(id: "m1", name: "Neįkainota medžiaga", quantity: 2, unitCost: nil)],
            labor: 0,
            transport: 0,
            additional: 0,
            reservePercent: 0,
            markupPercent: 0,
            vatPercent: 21
        ))

        XCTAssertNil(estimate.netPrice)
        XCTAssertNil(estimate.total)
        XCTAssertEqual(estimate.missingPriceItems, ["Neįkainota medžiaga"])
    }

    func testMaterialSuggestionsRequireVerifiedQuotesAndDoNotDuplicate() throws {
        let (store, tenderID, sourceFile, database) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }
        let pages = [SourcePage(
            locationType: "row",
            location: "Eilutė 1",
            text: "Pozicija 2: Varinis kabelis, 3 x 2,5 mm², 1,5 m"
        )]
        let document = try store.importDocument(
            tenderID: tenderID, sourceURL: sourceFile, pages: pages, status: .ready
        )
        defer { try? FileManager.default.removeItem(at: store.documentURL(document)) }
        let candidate = MaterialCandidate(
            lot: "1",
            position: "2",
            name: "Varinis kabelis",
            specification: "3 x 2,5 mm²",
            quantity: "1,5",
            unit: "m",
            location: "Eilutė 1",
            quote: "Varinis kabelis, 3 x 2,5 mm², 1,5 m"
        )
        var unverified = candidate
        unverified.quote = "Kabelis 4 x 4 mm²"

        try store.saveMaterialSuggestions([candidate, candidate, unverified], documentID: document.id)
        try store.saveMaterialSuggestions([candidate], documentID: document.id)

        let material = try XCTUnwrap(store.materials.first)
        XCTAssertEqual(store.materials.count, 1)
        XCTAssertEqual(material.quantity, "1.5")
        XCTAssertEqual(material.status, .suggested)
        XCTAssertEqual(material.source?.quote, candidate.quote)
        XCTAssertNil(material.unitCost)
    }

    func testLocalizedDecimalParserRejectsAmbiguousSeparators() {
        XCTAssertEqual(CostCalculator.parseDecimal("1 234,50"), Decimal(string: "1234.50"))
        XCTAssertNil(CostCalculator.parseDecimal("1.234,50"))
        XCTAssertNil(CostCalculator.parseDecimal("12abc"))
        XCTAssertNil(CostCalculator.parseDecimal("1.2.3"))
    }

    func testOCRTSVParserPreservesLineLocationsAndTableSpacing() throws {
        let tsv = """
        level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext
        5\t1\t1\t1\t1\t1\t10\t10\t20\t10\t80\tVarinis
        5\t1\t1\t1\t1\t2\t80\t10\t30\t10\t80\tkabelis
        5\t1\t1\t1\t2\t1\t10\t30\t20\t10\t30\tmetras
        5\t1\t1\t1\t2\t2\t35\t30\t20\t10\t99\tpatikimai
        5\t1\t1\t1\t2\t3\t60\t30\t20\t10\t99\ttekstas
        """

        let pages = try TesseractOCR.pages(from: Data(tsv.utf8), location: "Puslapis 3")

        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages[0].location, "Puslapis 3, OCR eilutė 1")
        XCTAssertTrue(pages[0].text.contains("\t"))
        XCTAssertTrue(pages[1].warnings.first?.contains("patikimumas žemas") == true)
        XCTAssertTrue(pages[1].warnings.first?.contains("30 %") == true)
    }

    func testRequirementSuggestionsNeedExactQuotesAndCanBeReviewed() throws {
        let (store, tenderID, sourceFile, database) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }
        let pages = [SourcePage(
            locationType: "row",
            location: "Puslapis 2",
            text: "Tiekėjas privalo pateikti ISO 9001 sertifikatą."
        )]
        let document = try store.importDocument(
            tenderID: tenderID, sourceURL: sourceFile, pages: pages, status: .ready
        )
        defer { try? FileManager.default.removeItem(at: store.documentURL(document)) }
        let valid = RequirementCandidate(
            lot: "1",
            title: "Pateikti ISO 9001 sertifikatą",
            location: "Puslapis 2",
            quote: "privalo pateikti ISO 9001 sertifikatą"
        )
        var invalid = valid
        invalid.quote = "ISO 14001 sertifikatas"

        try store.saveRequirementSuggestions([valid, invalid, valid], documentID: document.id)
        XCTAssertEqual(store.requirements.count, 1)
        let requirement = try XCTUnwrap(store.requirements.first)
        XCTAssertEqual(requirement.status, .suggested)
        XCTAssertTrue(requirement.mandatory)
        try store.markRequirementReviewed(requirement, reviewed: true)
        XCTAssertEqual(store.requirements.first?.status, .confirmed)
    }

    func testBackgroundExtractionStaysWithDocumentWhenSelectionChanges() throws {
        let (store, originalTenderID, sourceFile, database) = try makeStore()
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }
        let pages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "Kabelis 2 m. Pateikti sertifikatą.")]
        let document = try store.importDocument(
            tenderID: originalTenderID, sourceURL: sourceFile, pages: pages, status: .ready
        )
        defer { try? FileManager.default.removeItem(at: store.documentURL(document)) }
        let otherTenderID = try store.createTender(title: "Kitas konkursas")
        try store.saveMaterialSuggestions([
            MaterialCandidate(lot: nil, position: nil, name: "Kabelis", specification: "", quantity: "2",
                              unit: "m", location: "Eilutė 1", quote: "Kabelis 2 m")
        ], documentID: document.id)
        try store.saveRequirementSuggestions([
            RequirementCandidate(lot: nil, title: "Pateikti sertifikatą", location: "Eilutė 1",
                                 quote: "Pateikti sertifikatą")
        ], documentID: document.id)

        XCTAssertTrue(try store.materials(for: otherTenderID).isEmpty)
        XCTAssertTrue(try store.requirements(for: otherTenderID).isEmpty)
        XCTAssertEqual(try store.materials(for: originalTenderID).count, 1)
        XCTAssertEqual(try store.requirements(for: originalTenderID).count, 1)
    }

    private func makeStore() throws -> (TenderStore, String, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = root.appendingPathComponent("test.sqlite3")
        let source = root.appendingPathComponent("source.csv")
        try "Pirkinio dokumento tekstas".write(to: source, atomically: true, encoding: .utf8)
        let store = try TenderStore(databaseURL: database)
        let tenderID = try store.createTender(title: "Testinis konkursas")
        return (store, tenderID, source, database)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func excelMetadata(sheetCount: Int, calculation: String = "") -> [String: String] {
        let sheets = (1...sheetCount).map {
            #"<sheet name="Lapas \#($0)" sheetId="\#($0)" r:id="rId\#($0)"/>"#
        }.joined()
        let relationships = (1...sheetCount).map {
            #"<Relationship Id="rId\#($0)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet\#($0).xml"/>"#
        }.joined()
        return [
            "xl/workbook.xml": #"<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\#(sheets)</sheets>\#(calculation)</workbook>"#,
            "xl/_rels/workbook.xml.rels": #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\#(relationships)</Relationships>"#
        ]
    }

    private func makeArchive(root: URL, destination: URL, files: [String: String]) throws {
        for (path, contents) in files {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try contents.write(to: file, atomically: true, encoding: .utf8)
        }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-r", destination.path, "."]
        zip.currentDirectoryURL = root
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
    }

    private func archiveEntry(_ archive: URL, _ entry: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", archive.path, entry]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    private func preserveDemoFile(_ source: URL, as name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["KONKURSUAI_DEMO_OUTPUT_DIR"] else { return }
        let outputDirectory = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: outputDirectory.appendingPathComponent(name))
    }
}
