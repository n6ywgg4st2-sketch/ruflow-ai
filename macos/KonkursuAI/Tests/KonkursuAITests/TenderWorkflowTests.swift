import Foundation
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
                candidates: [
                    SuggestionCandidate(value: "ABC-42", location: "Eilutė 1", quote: "ABC-42"),
                    SuggestionCandidate(value: "XYZ-99", location: "Eilutė 1", quote: "XYZ-99")
                ]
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
        defer {
            try? FileManager.default.removeItem(at: sourceFile)
            try? FileManager.default.removeItem(at: database)
        }
        let firstPages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris ABC-42")]
        let firstDocument = try store.importDocument(
            tenderID: tenderID, sourceURL: sourceFile, pages: firstPages, status: .ready
        )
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

        let secondFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).csv")
        try "Pirkimo numeris XYZ-99".write(to: secondFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: secondFile) }
        let secondPages = [SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris XYZ-99")]
        let secondDocument = try store.importDocument(
            tenderID: tenderID, sourceURL: secondFile, pages: secondPages, status: .ready
        )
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

        try store.saveMaterialSuggestions([candidate, unverified], documentID: document.id)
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
        """

        let pages = try TesseractOCR.pages(from: Data(tsv.utf8), location: "Puslapis 3")

        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages[0].location, "Puslapis 3, OCR eilutė 1")
        XCTAssertTrue(pages[0].text.contains("\t"))
        XCTAssertTrue(pages[1].warnings.first?.contains("patikimumas žemas") == true)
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
}
