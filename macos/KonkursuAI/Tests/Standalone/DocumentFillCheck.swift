import Foundation
import PDFKit
import CoreText

extension Bundle {
    static var module: Bundle { .main }
}

@main
@MainActor
struct DocumentFillCheck {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            throw TenderError.invalidInput("Nurodykite testinių failų aplanką.")
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
        let excel = file("Kiekiu_ziniarastis.xlsx")
        let word = file("Pasiulymo_forma.docx")
        let originalExcel = try Data(contentsOf: excel)
        let originalWord = try Data(contentsOf: word)
        let rows = try DocumentFiller.excelTableRows(at: excel)
        guard rows.count == 50, rows[0].position == "1", rows[0].priceCell == "G2",
              rows[49].name == "Medžiaga 50", rows.allSatisfy(\.priceCellExists) else {
            throw TenderError.invalidInput("Nepavyko atpažinti 50 lentelės pozicijų.")
        }
        let customExcel = file("darbalapiu_rysiai.xlsx")
        let customSheets = try DocumentFiller.excelWorksheets(at: customExcel)
        let customRows = try DocumentFiller.excelTableRows(at: customExcel)
        guard customSheets.map(\.name) == ["Žiniaraštis", "Tipai"],
              customSheets.first?.path == "xl/worksheets/straipsnis.xml",
              customRows.count == 50, customRows.first?.sheetName == "Žiniaraštis" else {
            throw TenderError.invalidInput("Netiksliai perskaityti Excel darbalapių pavadinimai ar ryšiai.")
        }
        let customPages = try DocumentProcessor.read(customExcel)
        guard customPages.map(\.location) == ["Darbalapis „Žiniaraštis“", "Darbalapis „Tipai“"],
              customPages[0].text.contains("B2: Medžiaga 01") else {
            throw TenderError.unreadable("Dokumentų analizė neperskaitė susietų Excel darbalapių.")
        }
        _ = try DocumentFiller.fillExcel(source: customExcel, destination: file("darbalapiu_rysiai_uzpildytas.xlsx"), mappings: [
            ExcelCellMapping(worksheet: "xl/worksheets/straipsnis.xml", cell: "G2", value: "13.75", valueType: .currency)
        ])
        do {
            _ = try DocumentFiller.fillExcel(source: customExcel, destination: file("nesusietas_lapas.xlsx"), mappings: [
                ExcelCellMapping(worksheet: "xl/worksheets/sheet99.xml", cell: "G2", value: "1", valueType: .currency)
            ])
            throw TenderError.unreadable("Nesusietas darbalapis neturėjo būti pildomas.")
        } catch TenderError.invalidInput { }
        do {
            _ = try DocumentFiller.excelWorksheets(at: file("nesaugus_rysys.xlsx"))
            throw TenderError.unreadable("Nesaugus Excel darbalapio ryšys neturėjo būti priimtas.")
        } catch TenderError.invalidInput { }
        do {
            _ = try DocumentFiller.excelWorksheets(at: file("simboline_nuoroda.xlsx"))
            throw TenderError.unreadable("Simbolinė Excel darbalapio nuoroda neturėjo būti priimta.")
        } catch TenderError.invalidInput { }
        print("GERAI: išsaugoti tikrieji lapų pavadinimai, nestandartiniai OOXML ryšiai ir atmestas nesusietas lapas")
        print("GERAI: atpažinta 50 XLSX lentelės pozicijų")
        setenv("KONKURSUAI_DATA_DIR", file("Duomenu_baze").path, 1)
        let store = try TenderStore(databaseURL: file("Duomenu_baze.sqlite3"))
        var company = try store.companyProfile()
        company.name = "UAB Ąžuolas & partneriai"
        company.companyCode = "123456789"
        try store.saveCompanyProfile(company)
        let savedCompany = try store.companyProfile()
        guard savedCompany.name == company.name, savedCompany.companyCode == company.companyCode else {
            throw TenderError.database("Nepavyko išsaugoti įmonės profilio.")
        }
        try "Įmonė: \(savedCompany.name)\nĮmonės kodas: \(savedCompany.companyCode)\n"
            .write(to: file("Imones_profilis.txt"), atomically: true, encoding: .utf8)
        let priceSheets = try PriceListImport.sheets(in: file("Tiekejo_kainynas.xlsx"))
        let items = try PriceListImport.xlsx(priceSheets, worksheet: 0, supplier: "Sintetinis tiekėjas",
            columns: PriceListColumns(code: 0, name: 1, specification: 2, unit: 3, price: 4))
        let customPriceSheets = try PriceListImport.sheets(in: file("Nestandartinis_kainynas.xlsx"))
        let customItems = try PriceListImport.xlsx(customPriceSheets, worksheet: 0, supplier: "Sintetinis tiekėjas",
            columns: PriceListColumns(code: 0, name: 1, specification: 2, unit: 3, price: 4))
        guard customItems.count == 45, customItems.first?.name == items.first?.name else {
            throw TenderError.unreadable("Nepavyko importuoti kainyno su nestandartiniu darbalapio ryšiu.")
        }
        try store.loadPriceList(items)
        var mappings: [ExcelCellMapping] = []
        var total = Decimal.zero
        var missing = 0
        for row in rows {
            let match = try store.exactPriceMatch(name: row.name, specification: row.specification,
                                                  unit: row.unit, currency: "EUR", date: "2026-12-17")
            guard match.candidates.count <= 1 else { throw TenderError.invalidInput("Dviprasmis kainos atitikmuo.") }
            if let price = match.selected {
                guard let quantity = CostCalculator.parseDecimal(row.quantity) else {
                    throw TenderError.invalidInput("Neteisingas pozicijos kiekis.")
                }
                total += quantity * price.unitPrice
                // This runner explicitly approves the exact match, as a user would in the app.
                mappings.append(ExcelCellMapping(worksheet: row.worksheet, cell: row.priceCell,
                    value: NSDecimalNumber(decimal: price.unitPrice).stringValue, valueType: .currency))
            } else {
                missing += 1
            }
        }
        guard mappings.count == 45, missing == 5, total == Decimal(string: "31912.5") else {
            throw TenderError.invalidInput("Kainų rezultatas neteisingas: \(mappings.count), trūksta \(missing), suma \(total).")
        }
        print("GERAI: importuotas XLSX kainynas; 45 tikslūs SQLite atitikmenys, 5 trūkstami, suma 31912,50 EUR")
        mappings += [
            ExcelCellMapping(worksheet: "xl/worksheets/sheet2.xml", cell: "D12", value: "12,5", valueType: .decimal),
            ExcelCellMapping(worksheet: "xl/worksheets/sheet2.xml", cell: "D13", value: "7", valueType: .integer),
            ExcelCellMapping(worksheet: "xl/worksheets/sheet2.xml", cell: "D14", value: "0.21", valueType: .percentage),
            ExcelCellMapping(worksheet: "xl/worksheets/sheet2.xml", cell: "D15", value: "2026-12-17", valueType: .date),
            ExcelCellMapping(worksheet: "xl/worksheets/sheet2.xml", cell: "D16", value: "Ąžuolas & Co", valueType: .text)
        ]
        let blocked = file("negalima.xlsx")
        do {
            _ = try DocumentFiller.fillExcel(source: excel, destination: blocked, mappings: [
                ExcelCellMapping(worksheet: "xl/worksheets/sheet2.xml", cell: "D17", value: "1", valueType: .integer)
            ])
            throw TenderError.invalidInput("Formulė buvo perrašyta.")
        } catch TenderError.invalidInput(let message) where message.contains("formulė") {
            print("GERAI: formulės langelis atmestas")
        }
        guard !FileManager.default.fileExists(atPath: blocked.path) else {
            throw TenderError.invalidInput("Atmetus formulę sukurtas išvesties failas.")
        }
        do {
            _ = try DocumentFiller.fillExcel(source: excel, destination: file("netinkamas_skaicius.xlsx"), mappings: [
                ExcelCellMapping(worksheet: "xl/worksheets/sheet2.xml", cell: "D13", value: "12eur", valueType: .currency)
            ])
            throw TenderError.invalidInput("Neteisinga skaitinė reikšmė buvo priimta.")
        } catch TenderError.invalidInput(let message) where message.contains("skaitinę") {
            print("GERAI: netaisyklinga skaitinė reikšmė atmesta")
        }
        do {
            _ = try DocumentFiller.fillExcel(source: excel, destination: file("masyvo_formule.xlsx"), mappings: [
                ExcelCellMapping(worksheet: "xl/worksheets/sheet2.xml", cell: "D19", value: "1", valueType: .integer)
            ])
            throw TenderError.invalidInput("Masyvo formulės dalis buvo perrašyta.")
        } catch TenderError.invalidInput(let message) where message.contains("formulė") {
            print("GERAI: masyvo formulės intervalas apsaugotas")
        }
        _ = try DocumentFiller.fillExcel(source: file("1904.xlsx"), destination: file("1904_uzpildytas.xlsx"), mappings: [
            ExcelCellMapping(worksheet: "xl/worksheets/sheet2.xml", cell: "D15", value: "2026-12-17", valueType: .date)
        ])
        _ = try DocumentFiller.fillExcel(source: file("vardu_sritis.xlsx"), destination: file("vardu_sritis_uzpildytas.xlsx"), mappings: [
            ExcelCellMapping(worksheet: "xl/worksheets/sheet2.xml", cell: "D12", value: "12.5", valueType: .decimal)
        ])
        for variant in ["tuscias", "skaicius", "formule"] {
            let source = file("D12_\(variant).xlsx")
            let destination = file("D12_\(variant)_uzpildytas.xlsx")
            let mapping = ExcelCellMapping(worksheet: "xl/worksheets/sheet2.xml", cell: "D12", value: "12.5", valueType: .decimal)
            if variant == "formule" {
                do {
                    _ = try DocumentFiller.fillExcel(source: source, destination: destination, mappings: [mapping])
                    throw TenderError.invalidInput("D12 formulė buvo perrašyta.")
                } catch TenderError.invalidInput(let message) where message.contains("formulė") {
                    print("GERAI: D12 formulė apsaugota")
                }
            } else {
                _ = try DocumentFiller.fillExcel(source: source, destination: destination, mappings: [mapping])
            }
        }
        _ = try DocumentFiller.fillExcel(source: excel, destination: file("Kiekiu_ziniarastis_uzpildytas.xlsx"), mappings: mappings)
        let keys = try DocumentFiller.wordPlaceholders(at: word)
        guard keys.contains("company_name"), keys.contains("offer_total") else {
            throw TenderError.invalidInput("Nerasti išskaidyti Word žymekliai: \(keys)")
        }
        _ = try DocumentFiller.fillWord(source: word, destination: file("Pasiulymo_forma_uzpildyta.docx"), values: [
            "company_name": savedCompany.name, "offer_total": "31912,50 EUR"
        ])
        let wordWithoutMarkers = file("Pasiulymo_forma_be_zymekliu.docx")
        let originalWordWithoutMarkers = try Data(contentsOf: wordWithoutMarkers)
        guard try DocumentFiller.wordPlaceholders(at: wordWithoutMarkers).isEmpty else {
            throw TenderError.invalidInput("Užrakinto Word valdiklio žymeklis neturi būti siūlomas.")
        }
        let tableFields = try DocumentFiller.wordTableFields(at: wordWithoutMarkers)
        guard tableFields.count == 2, Set(tableFields.map(\.suggestedKey)) == ["company_name", "company_code"] else {
            throw TenderError.invalidInput("Word dokumente be žymeklių nerasti įmonės lentelės laukai.")
        }
        let companyValues = ["company_name": savedCompany.name, "company_code": savedCompany.companyCode]
        let wordMappings = try tableFields.map { field in
            guard let value = companyValues[field.suggestedKey] else {
                throw TenderError.invalidInput("Nerasta Word lentelės lauko reikšmė.")
            }
            return WordTableMapping(field: field, value: value)
        }
        let contentFields = try DocumentFiller.wordContentFields(at: wordWithoutMarkers)
        guard contentFields.count == 2, Set(contentFields.map(\.suggestedKey)) == ["company_name", "company_code"] else {
            throw TenderError.invalidInput("Word teksto valdiklių atpažinimas neatitiko saugių laukų.")
        }
        let contentMappings = try contentFields.map { field in
            guard let value = companyValues[field.suggestedKey] else {
                throw TenderError.invalidInput("Nerasta Word teksto valdiklio reikšmė.")
            }
            return WordContentMapping(field: field, value: value)
        }
        let underlineFields = try DocumentFiller.wordUnderlineFields(at: wordWithoutMarkers)
        guard underlineFields.count == 1, underlineFields[0].suggestedKey == "company_code" else {
            throw TenderError.invalidInput("Word pabrauktos vietos atpažintos neteisingai.")
        }
        do {
            _ = try DocumentFiller.fillWord(source: wordWithoutMarkers, destination: file("kartotinis_valdiklis.docx"),
                                            values: [:], contentMappings: [contentMappings[0], contentMappings[0]])
            throw TenderError.invalidInput("Pasikartojantis Word valdiklis buvo priimtas.")
        } catch TenderError.invalidInput(let message) where message.contains("kelis kartus") {
            print("GERAI: pasikartojantis Word valdiklio susiejimas atmestas")
        }
        _ = try DocumentFiller.fillWord(source: wordWithoutMarkers, destination: file("Pasiulymo_forma_be_zymekliu_uzpildyta.docx"),
                                        values: ["company_name": savedCompany.name], tableMappings: wordMappings,
                                        contentMappings: contentMappings,
                                        underlineMappings: [WordUnderlineMapping(field: underlineFields[0], value: savedCompany.companyCode)])
        let remainingContentFields = try DocumentFiller.wordContentFields(at: file("Pasiulymo_forma_be_zymekliu_uzpildyta.docx"))
        guard remainingContentFields.isEmpty else {
            throw TenderError.invalidInput("Užpildyti Word valdikliai neteisingai laikomi tuščiais.")
        }
        print("GERAI: užpildyti Word lentelės laukai, teksto valdikliai ir pabraukta vieta be žymeklių")
        guard try Data(contentsOf: excel) == originalExcel, try Data(contentsOf: word) == originalWord,
              try Data(contentsOf: wordWithoutMarkers) == originalWordWithoutMarkers else {
            throw TenderError.invalidInput("Pakeistas originalus dokumentas.")
        }
        var bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let context = CGContext(file("Konkursas.pdf") as CFURL, mediaBox: &bounds, nil) else {
            throw TenderError.database("Nepavyko sukurti PDF konteksto.")
        }
        context.beginPDFPage(nil)
        let text = NSAttributedString(string: "Konkursas KAI-2026: medžiagų tiekimas. Pasiūlymą pateikti iki 2026-12-31.", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        ])
        context.textPosition = CGPoint(x: 50, y: 760)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        context.endPDFPage()
        context.closePDF()
        guard let document = PDFDocument(url: file("Konkursas.pdf")), let page = document.page(at: 0) else {
            throw TenderError.database("Nepavyko atidaryti PDF.")
        }
        guard page.string?.contains("KAI-2026") == true else {
            throw TenderError.database("Nepavyko perskaityti sintetinio PDF teksto.")
        }
        let annotation = PDFAnnotation(bounds: CGRect(x: 50, y: 700, width: 300, height: 30), forType: .widget, withProperties: nil)
        annotation.widgetFieldType = .text
        annotation.fieldName = "company"
        annotation.widgetStringValue = ""
        page.addAnnotation(annotation)
        guard document.write(to: file("Konkursas.pdf")) else { throw TenderError.database("Nepavyko sukurti PDF.") }
        let positioned = PDFPositionedText(page: 1, bounds: CGRect(x: 50, y: 600, width: 250, height: 25), value: "Pasiūlymo suma: 31912,50 EUR")
        let preview = try DocumentFiller.previewPDF(source: file("Konkursas.pdf"), values: ["company": "UAB Ąžuolas"], positioned: [positioned])
        guard preview.page(at: 0)?.annotations.contains(where: { $0.contents == positioned.value }) == true else {
            throw TenderError.database("PDF peržiūroje nėra pridėto teksto.")
        }
        _ = try DocumentFiller.fillPDF(source: file("Konkursas.pdf"), destination: file("Konkursas_uzpildytas.pdf"),
                                       values: ["company": "UAB Ąžuolas"], positioned: [positioned])
        guard PDFDocument(url: file("Konkursas_uzpildytas.pdf"))?.page(at: 0)?.annotations.first?.widgetStringValue == "UAB Ąžuolas" else {
            throw TenderError.database("Pakartotinai atidarius PDF reikšmė nerasta.")
        }
        guard PDFDocument(url: file("Konkursas_uzpildytas.pdf"))?.page(at: 0)?.annotations.contains(where: { $0.contents == positioned.value }) == true,
              PDFDocument(url: file("Konkursas.pdf"))?.page(at: 0)?.annotations.contains(where: { $0.contents == positioned.value }) == false else {
            throw TenderError.database("PDF teksto kopija arba originalas neatitinka lūkesčių.")
        }
        let positionedOnly = try DocumentFiller.previewPDF(source: file("Konkursas.pdf"), values: [:], positioned: [positioned])
        guard let originalPDF = PDFDocument(url: file("Konkursas.pdf")),
              let before = originalPDF.page(at: 0)?
                .thumbnail(of: CGSize(width: 595, height: 842), for: .cropBox).tiffRepresentation,
              let after = positionedOnly.page(at: 0)?
                .thumbnail(of: CGSize(width: 595, height: 842), for: .cropBox).tiffRepresentation,
              before != after else {
            throw TenderError.database("PDF peržiūros vaizde nesimato pridėto teksto.")
        }
        do {
            _ = try DocumentFiller.previewPDF(source: file("Konkursas.pdf"), values: [:], positioned: [
                PDFPositionedText(page: 1, bounds: CGRect(x: -10, y: 0, width: 100, height: 20), value: "Neteisinga")
            ])
            throw TenderError.invalidInput("Netinkama PDF teksto padėtis buvo priimta.")
        } catch TenderError.invalidInput(let message) where message.contains("koordinates") {
            print("GERAI: netinkamos PDF koordinatės atmestos")
        }
        print("GERAI: 45 skaitinės kainos, tipizuotos reikšmės, išskaidyti Word žymekliai ir PDF forma")
    }
}
