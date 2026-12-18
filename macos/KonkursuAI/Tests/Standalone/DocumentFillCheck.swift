import Foundation
import PDFKit
import CoreText
import CSQLite

extension Bundle {
    static var module: Bundle { .main }
}

@main
@MainActor
struct DocumentFillCheck {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else {
            throw TenderError.invalidInput("Nurodykite testinių failų aplanką.")
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
        try DocumentFiller.validateDraftFilename(file("pasiulymas_JUODRAŠTIS.xlsx"))
        for name in ["pasiulymas.xlsx", "juodrastis_galutinis.pdf"] {
            do {
                try DocumentFiller.validateDraftFilename(file(name))
                throw TenderError.unreadable("Nepažymėtas juodraščio failas neturėjo būti leistas.")
            } catch TenderError.invalidInput { }
        }
        let excel = file("Kiekiu_ziniarastis.xlsx")
        let word = file("Pasiulymo_forma.docx")
        let originalExcel = try Data(contentsOf: excel)
        let originalWord = try Data(contentsOf: word)
        let rows = try DocumentFiller.excelTableRows(at: excel)
        guard rows.count == 50, rows[0].position == "1", rows[0].priceCell == "G2",
              rows[49].name == "Medžiaga 50", rows.allSatisfy(\.priceCellExists) else {
            throw TenderError.invalidInput("Nepavyko atpažinti 50 lentelės pozicijų.")
        }
        for key in ["unit_cost", "tiekėjo_pavadinimas", "offer_total", "pasiūlymo_suma", "material_price", "markup"] {
            guard !CustomerDocumentPolicy.canAutofillField(key: key, label: "") else {
                throw TenderError.unreadable("Vidinis ar nepatikrintas kainos laukas pasiūlytas automatiniam pildymui: \(key)")
            }
        }
        guard CustomerDocumentPolicy.canAutofillField(key: "company_code", label: "Įmonės kodas") else {
            throw TenderError.unreadable("Užblokuotas nesusijęs įmonės rekvizitų laukas.")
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
        let templateHash = try TemplateMappings.fingerprint(excel)
        guard let templateSheet = try DocumentFiller.excelWorksheets(at: excel).first(where: { $0.name == "Tipai" }) else {
            throw TenderError.unreadable("Nerastas bandomasis šablono darbalapis.")
        }
        let templateMapping = ApprovedTemplateMapping(target: "D16", key: "company_code",
                                                       worksheet: templateSheet.path, valueType: .text)
        try TemplateMappings.save([templateMapping], fileType: "xlsx", fingerprint: templateHash,
                                  allowedKeys: ["company_code"], store: store)
        let reopenedMappingStore = try TenderStore(databaseURL: file("Duomenu_baze.sqlite3"))
        guard try TemplateMappings.load(fileType: "xlsx", fingerprint: templateHash,
                                        allowedKeys: ["company_code"], store: reopenedMappingStore) == [templateMapping],
              try TemplateMappings.load(fileType: "xlsx", fingerprint: String(repeating: "0", count: 64),
                                        allowedKeys: ["company_code"], store: reopenedMappingStore) == nil else {
            throw TenderError.unreadable("Šablono susiejimas neišsaugotas arba pritaikytas kitam šablonui.")
        }
        let restricted = ApprovedTemplateMapping(target: "G3", key: "unit_cost",
                                                  worksheet: "xl/worksheets/sheet1.xml", valueType: .currency)
        var unsafeMappingRejected = false
        do {
            try TemplateMappings.save([restricted], fileType: "xlsx", fingerprint: templateHash,
                                      allowedKeys: ["unit_cost"], store: store)
        } catch TenderError.invalidInput { unsafeMappingRejected = true }
        guard unsafeMappingRejected,
              try TemplateMappings.load(fileType: "xlsx", fingerprint: templateHash,
                                        allowedKeys: ["company_code"], store: store) == [templateMapping] else {
            throw TenderError.unreadable("Nesaugus šablono laukas nebuvo atmestas arba pakeitė patvirtintą susiejimą.")
        }
        var absentSourceRejected = false
        do {
            _ = try TemplateMappings.load(fileType: "xlsx", fingerprint: templateHash, allowedKeys: [], store: store)
        } catch TenderError.invalidInput { absentSourceRejected = true }
        guard absentSourceRejected else {
            throw TenderError.unreadable("Atkurtas šablono susiejimas be patvirtinto reikšmės šaltinio.")
        }
        let currentValue = "SYN-IMONE-2026"
        guard let restored = try TemplateMappings.load(fileType: "xlsx", fingerprint: templateHash,
                                                        allowedKeys: ["company_code"], store: reopenedMappingStore) else {
            throw TenderError.unreadable("Nepavyko atkurti šablono susiejimų.")
        }
        let restoredExcel = file("Atkurto_sablono_perziura.xlsx")
        _ = try DocumentFiller.fillExcel(source: excel, destination: restoredExcel, mappings: restored.map {
            ExcelCellMapping(worksheet: $0.worksheet, cell: $0.target, value: currentValue, valueType: $0.valueType)
        })
        guard try DocumentProcessor.read(restoredExcel).contains(where: { $0.text.contains("D16: \(currentValue)") }),
              try Data(contentsOf: excel) == originalExcel else {
            throw TenderError.unreadable("Atkurtas susiejimas nepritaikė naujos reikšmės arba pakeitė šabloną.")
        }
        let wordHash = try TemplateMappings.fingerprint(word)
        let wordTemplateMapping = ApprovedTemplateMapping(target: "{{company_name}}", key: "company_name",
                                                           worksheet: "", valueType: .text)
        try TemplateMappings.save([wordTemplateMapping], fileType: "docx", fingerprint: wordHash,
                                  allowedKeys: ["company_name"], store: store)
        guard let restoredWord = try TemplateMappings.load(fileType: "docx", fingerprint: wordHash,
                                                            allowedKeys: ["company_name"], store: reopenedMappingStore),
              restoredWord == [wordTemplateMapping] else {
            throw TenderError.unreadable("Nepavyko atkurti Word šablono susiejimo.")
        }
        let restoredWordURL = file("Atkurto_sablono_perziura.docx")
        _ = try DocumentFiller.fillWord(source: word, destination: restoredWordURL,
                                        values: [restoredWord[0].key: currentValue])
        guard try DocumentProcessor.read(restoredWordURL).contains(where: { $0.text.contains(currentValue) }),
              try Data(contentsOf: word) == originalWord else {
            throw TenderError.unreadable("Atkurtas Word susiejimas neužpildė kopijos arba pakeitė originalą.")
        }
        let pendingTender = try store.createTender(title: "Apdorojimo atkūrimo testas")
        let pendingDocument = try store.importDocument(tenderID: pendingTender, sourceURL: excel)
        let workflow = TenderWorkflow(store: store)
        do {
            _ = try await workflow.analyzeAndPrepare(tenderID: pendingTender)
            throw TenderError.invalidInput("Analizė be modelio neturėjo pasisekti.")
        } catch TenderError.modelUnavailable { }
        guard try store.documentRecord(id: pendingDocument.id)?.status == .ready,
              try !store.pages(for: pendingDocument.id).isEmpty,
              workflow.preparationProgress?.stage == .failed else {
            throw TenderError.unreadable("Nepaleistas apdorojimo laukiantis dokumentas arba neišsaugota klaidos būsena.")
        }
        let restoredWorkflow = TenderWorkflow(store: store)
        try restoredWorkflow.restoreProgress(tenderID: pendingTender)
        guard restoredWorkflow.preparationProgress?.stage == .failed,
              restoredWorkflow.preparationProgress?.tenderID == pendingTender else {
            throw TenderError.database("Nepavyko atkurti išsaugotos analizės būsenos.")
        }
        guard LocalTenderAgent.action(for: "Išanalizuok visą konkursą.") == .analyzeTender else {
            throw TenderError.invalidInput("Agentas neatpažino analizės komandos.")
        }
        do {
            _ = try await LocalTenderAgent(store: store).runInteractive(.analyzeTender, tenderID: pendingTender, workflow: workflow)
            throw TenderError.unreadable("Agento analizė be modelio neturėjo pasisekti.")
        } catch TenderError.modelUnavailable { }
        guard try store.agentActionHistory(tenderID: pendingTender).contains(where: {
            $0.action == LocalTenderAction.analyzeTender.rawValue && $0.status == "failed"
        }) else {
            throw TenderError.database("Agento analizės klaida neišsaugota žurnale.")
        }
        let extractionCommands: [(String, LocalTenderAction)] = [
            ("Surask kiekius", .extractQuantities),
            ("Ištrauk reikalavimus", .extractRequirements),
            ("Užpildyk konkurso laukus", .extractTenderFields)
        ]
        for (command, expected) in extractionCommands {
            guard LocalTenderAgent.action(for: command) == expected else {
                throw TenderError.invalidInput("Agentas neatpažino analizės komandos: \(command)")
            }
            do {
                _ = try await LocalTenderAgent(store: store).runInteractive(expected, tenderID: pendingTender, workflow: workflow, command: command)
                throw TenderError.unreadable("Analizės komanda be modelio neturėjo pasisekti.")
            } catch TenderError.modelUnavailable { }
            guard try store.agentActionHistory(tenderID: pendingTender).contains(where: {
                $0.action == expected.rawValue && $0.status == "failed"
            }) else {
                throw TenderError.database("Analizės komandos klaida neišsaugota.")
            }
        }
        let partialTender = try store.createTender(title: "Dalinės analizės testas")
        let partialPage = SourcePage(locationType: "row", location: "Eilutė 1", text: "Būtinas sertifikatas.")
        let partialDocument = try store.importDocument(tenderID: partialTender, sourceURL: excel,
                                                         pages: [partialPage], status: .ready)
        let emptyDocument = try store.importDocument(tenderID: partialTender, sourceURL: customExcel,
                                                       pages: [], status: .ready)
        let unreadableSource = file("Neperskaitytas_sintetinis.txt")
        try "Sintetinis neparuoštas dokumentas".write(to: unreadableSource, atomically: true, encoding: .utf8)
        _ = try store.importDocument(tenderID: partialTender, sourceURL: unreadableSource,
                                     status: .unreadable, error: "Sintetinė skaitymo klaida")
        let fakeModel = file("sintetinis-testinis-modelis.gguf")
        try Data().write(to: fakeModel)
        let fakeExecutable = file("sintetinis-testinis-llama.sh")
        let fakeScript = """
        #!/bin/bash
        case "$*" in
          *'"materials"'*) echo "Sintetinė medžiagų klaida" >&2; exit 1 ;;
          *'"requirements"'*) echo '{"requirements":[{"lot":null,"title":"Būtinas sertifikatas","location":"Eilutė 1","quote":"Būtinas sertifikatas."}]}' ;;
          *) echo '{"fields":[]}' ;;
        esac
        """
        try fakeScript.write(to: fakeExecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeExecutable.path)
        let previousExecutable = try store.setting(key: "llama_cli_path") ?? ""
        let previousModel = try store.setting(key: "gguf_model_path") ?? ""
        try store.saveSetting(key: "llama_cli_path", value: fakeExecutable.path)
        try store.saveSetting(key: "gguf_model_path", value: fakeModel.path)
        let partialResponse = try await LocalTenderAgent(store: store).runInteractive(
            .analyzeTender, tenderID: partialTender, workflow: workflow, command: "Išanalizuok visą konkursą")
        let partialRequirements = try store.requirements(for: partialTender)
        guard partialResponse.message.contains("Analizė dalinė"),
              partialResponse.message.contains("medžiagų analizė nepavyko"),
              partialResponse.message.contains("Neperskaitytas_sintetinis.txt"),
              partialResponse.message.contains("\(emptyDocument.filename): nėra išsaugoto analizuojamo teksto"),
              partialResponse.message.contains("Vidinė sąmata nebaigta"),
              partialRequirements.contains(where: {
                  $0.title == "Būtinas sertifikatas" && $0.source.documentID == partialDocument.id
              }),
              workflow.preparationProgress?.detail.contains("Analizė dalinė") == true,
              workflow.preparationProgress?.stage == .partial,
              try store.agentActionHistory(tenderID: partialTender).contains(where: {
                  $0.action == LocalTenderAction.analyzeTender.rawValue && $0.status == "partial"
                      && $0.result?.contains("Analizė dalinė") == true
              }) else {
            throw TenderError.unreadable("Dalinė analizė neparodė klaidų arba nesurinko nepriklausomo reikalavimo.")
        }
        let versionTender = try store.createTender(title: "Naujausios versijos analizė")
        let latestVersionFile = file("Naujausia_versija.csv")
        try "Senas dokumento turinys".write(to: latestVersionFile, atomically: true, encoding: .utf8)
        let versionPage = SourcePage(locationType: "row", location: "Eilutė 1",
                                     text: "Būtinas sertifikatas. Garantija 24 mėnesiai. Pirkimo numeris ABC-123. Organizatorius Alfa.")
        let oldVersion = try store.importDocument(tenderID: versionTender, sourceURL: latestVersionFile,
                                                   pages: [versionPage], status: .ready)
        store.selectTender(versionTender)
        guard let numberField = store.fields.first(where: { $0.key == "pirkimo_numeris" }) else {
            throw TenderError.database("Nerastas pirkimo numerio laukas.")
        }
        try store.setFieldAutoUpdate(numberField, enabled: true)
        try store.saveSuggestions([
            FieldSuggestion(key: "pirkimo_numeris", documentID: oldVersion.id, pages: [versionPage],
                            candidates: [SuggestionCandidate(value: "ABC-123", location: versionPage.location,
                                                             quote: "Pirkimo numeris ABC-123.")]),
            FieldSuggestion(key: "organizatorius", documentID: oldVersion.id, pages: [versionPage],
                            candidates: [SuggestionCandidate(value: "Alfa", location: versionPage.location,
                                                             quote: "Organizatorius Alfa.")])
        ], tenderID: versionTender)
        guard let oldOrganizer = store.fields.first(where: { $0.key == "organizatorius" }),
              oldOrganizer.value == "Alfa" else {
            throw TenderError.database("Nerastas senasis organizatorius.")
        }
        try store.updateField(oldOrganizer, value: "Alfa", status: .confirmed)
        try store.saveRequirementSuggestions([
            RequirementCandidate(lot: nil, title: "Būtinas sertifikatas",
                                 location: versionPage.location, quote: "Būtinas sertifikatas."),
            RequirementCandidate(lot: nil, title: "Garantija 24 mėnesiai",
                                 location: versionPage.location, quote: "Garantija 24 mėnesiai.")
        ], documentID: oldVersion.id)
        guard let oldRequirement = try store.requirements(for: versionTender).first(where: { $0.title == "Būtinas sertifikatas" }),
              let oldWarranty = try store.requirements(for: versionTender).first(where: { $0.title == "Garantija 24 mėnesiai" }) else {
            throw TenderError.database("Nerastas senos versijos reikalavimas.")
        }
        try store.markRequirementReviewed(oldRequirement, reviewed: true)
        try store.markRequirementReviewed(oldWarranty, reviewed: true)
        try "Naujas dokumento turinys".write(to: latestVersionFile, atomically: true, encoding: .utf8)
        let newerVersionPage = SourcePage(locationType: "row", location: "Eilutė 1",
                                          text: "Būtinas sertifikatas. Garantija 36 mėnesiai. Pirkimo numeris XYZ-99. Organizatorius Beta.")
        let newVersion = try store.importDocument(tenderID: versionTender, sourceURL: latestVersionFile,
                                                   pages: [newerVersionPage], status: .ready)
        try store.saveSuggestions([
            FieldSuggestion(key: "pirkimo_numeris", documentID: newVersion.id, pages: [newerVersionPage],
                            candidates: [SuggestionCandidate(value: "XYZ-99", location: newerVersionPage.location,
                                                             quote: "Pirkimo numeris XYZ-99.")]),
            FieldSuggestion(key: "organizatorius", documentID: newVersion.id, pages: [newerVersionPage],
                            candidates: [SuggestionCandidate(value: "Beta", location: newerVersionPage.location,
                                                             quote: "Organizatorius Beta.")])
        ], tenderID: versionTender)
        let updatedField = try store.fields(forTenderID: versionTender).first { $0.key == "pirkimo_numeris" }
        guard updatedField?.value == "XYZ-99", updatedField?.status == .suggested else {
            throw TenderError.unreadable("Nauja lauko versija nebuvo automatiškai atnaujinta.")
        }
        let savedChanges = FieldVersionChange.find(fields: store.fields, documents: store.documents,
                                                    history: store.fieldHistories)
        guard savedChanges.contains(where: {
            $0.field.key == "pirkimo_numeris" && $0.previous.value == "ABC-123" && $0.current.value == "XYZ-99"
                && $0.previous.evidence.documentID == oldVersion.id && $0.current.evidence.documentID == newVersion.id
        }) else {
            throw TenderError.unreadable("Išsaugota ankstesnė lauko reikšmė nerodoma versijų palyginime.")
        }
        var ambiguousHistory = store.fieldHistories
        let numberEvidence = Evidence(documentID: oldVersion.id, filename: oldVersion.filename, version: 1,
                                      location: versionPage.location, quote: "Pirkimo numeris ABC-123.")
        ambiguousHistory["pirkimo_numeris", default: []].append(
            FieldHistory(id: "ambiguous", value: "OTHER", status: .suggested,
                         source: numberEvidence, changedAt: "test"))
        guard !FieldVersionChange.find(fields: store.fields, documents: store.documents,
                                       history: ambiguousHistory).contains(where: { $0.field.key == "pirkimo_numeris" }) else {
            throw TenderError.unreadable("Dviprasmiškos istorijos reikšmės neturi būti automatiškai suporuotos.")
        }
        guard let organizerChange = savedChanges.first(where: { $0.field.key == "organizatorius" }),
              organizerChange.canAccept, organizerChange.field.value == "Alfa",
              organizerChange.field.status == .confirmed else {
            throw TenderError.unreadable("Patvirtintas laukas buvo pakeistas be naudotojo sprendimo.")
        }
        try store.updateInstruction(organizerChange.field, instruction: "Pakeista instrukcija", dataType: organizerChange.field.dataType)
        do {
            try store.acceptFieldVersionChange(organizerChange, tenderID: versionTender)
            throw TenderError.unreadable("Pasikeitus laukui pasenusi peržiūra neturėjo būti priimta.")
        } catch TenderError.invalidInput { }
        guard let changedOrganizer = store.fields.first(where: { $0.key == "organizatorius" }),
              changedOrganizer.value == "Alfa", changedOrganizer.status == .confirmed else {
            throw TenderError.unreadable("Atmetus pasenusią peržiūrą pasikeitė patvirtintas laukas.")
        }
        try store.updateInstruction(changedOrganizer, instruction: organizerChange.field.instruction,
                                    dataType: organizerChange.field.dataType)
        try store.acceptFieldVersionChange(organizerChange, tenderID: versionTender)
        guard let updatedOrganizer = store.fields.first(where: { $0.key == "organizatorius" }),
              updatedOrganizer.value == "Beta", updatedOrganizer.status == .confirmed,
              updatedOrganizer.source?.documentID == newVersion.id,
              try store.fieldHistory(for: "organizatorius", tenderID: versionTender).contains(where: {
                  $0.value == "Alfa" && $0.status == .confirmed && $0.source?.documentID == oldVersion.id
              }) else {
            throw TenderError.unreadable("Lauko pakeitimas neįrašytas su šaltiniu ir ankstesne patvirtinta reikšme.")
        }
        do {
            try store.acceptFieldVersionChange(organizerChange, tenderID: versionTender)
            throw TenderError.unreadable("Pasenusi lauko peržiūra neturėjo būti priimta pakartotinai.")
        } catch TenderError.invalidInput { }
        try store.saveRequirementSuggestions([
            RequirementCandidate(lot: nil, title: "Garantija 36 mėnesiai",
                                 location: newerVersionPage.location, quote: "Garantija 36 mėnesiai.")
        ], documentID: newVersion.id)
        store.selectTender(partialTender)
        let versionResponse = try await LocalTenderAgent(store: store).runInteractive(
            .analyzeTender, tenderID: versionTender, workflow: workflow)
        let versionRequirements = try store.requirements(for: versionTender)
        guard versionResponse.message.contains("Paruoštų analizei dokumentų: 1"),
              versionResponse.message.contains("senesnėmis dokumentų versijomis"),
              versionResponse.message.contains("Reikalavimas „Būtinas sertifikatas“"),
              versionResponse.message.contains("Naujausia_versija.csv, v1, Eilutė 1"),
              versionRequirements.contains(where: {
                  $0.id == oldRequirement.id && $0.status == .confirmed && $0.source.documentID == oldVersion.id
              }),
              versionRequirements.contains(where: { $0.id == oldWarranty.id && $0.status == .confirmed }),
              versionRequirements.contains(where: { $0.source.documentID == newVersion.id }),
              workflow.preparationProgress?.stage == .partial else {
            throw TenderError.unreadable("Naujos versijos analizė neapsaugojo senų patvirtintų duomenų arba nepažymėjo jų peržiūrai.")
        }
        let detectedRequirements = RequirementVersionChange.find(documents: try store.documents(for: versionTender),
                                                                  requirements: versionRequirements)
        guard detectedRequirements.contains(where: { $0.kind == .missing && $0.requirement.id == oldWarranty.id }),
              detectedRequirements.contains(where: { $0.kind == .added && $0.requirement.title == "Garantija 36 mėnesiai" }) else {
            throw TenderError.unreadable("Neparodytas tikras išsaugotų reikalavimų pokytis.")
        }
        guard let versionTenderRecord = store.tenders.first(where: { $0.id == versionTender }) else {
            throw TenderError.database("Nerastas versijų scenarijaus konkursas.")
        }
        let versionDraft = try DraftProposalPackage.create(store: store, tender: versionTenderRecord, in: directory)
        let versionDraftReport = try String(contentsOf: versionDraft.appendingPathComponent("07_Trukstami_duomenys/Patikros.txt"), encoding: .utf8)
        guard versionDraftReport.contains("Reikalavimas „Garantija 24 mėnesiai“"),
              versionDraftReport.contains("naujoje versijoje nerastas | Garantija 24 mėnesiai"),
              versionDraftReport.contains("galimai naujas | Garantija 36 mėnesiai"),
              versionDraftReport.contains("ABC-123 → XYZ-99"),
              versionDraftReport.contains("neįrodo pašalinimo") else {
            throw TenderError.unreadable("Juodraščio patikroje nenurodyti reikalavimų pokyčiai ir jų neapibrėžtumas.")
        }
        let failedVersionTender = try store.createTender(title: "Neperskaitytos naujos versijos testas")
        try "Sena skaitoma versija".write(to: latestVersionFile, atomically: true, encoding: .utf8)
        let superseded = try store.importDocument(tenderID: failedVersionTender, sourceURL: latestVersionFile,
                                                   pages: [versionPage], status: .ready)
        try "Nauja neperskaityta versija".write(to: latestVersionFile, atomically: true, encoding: .utf8)
        _ = try store.importDocument(tenderID: failedVersionTender, sourceURL: latestVersionFile,
                                     status: .unreadable, error: "Sintetinė klaida")
        let independent = try store.importDocument(tenderID: failedVersionTender, sourceURL: customExcel,
                                                    pages: [versionPage], status: .ready)
        let failedVersionResponse = try await LocalTenderAgent(store: store).runInteractive(
            .analyzeTender, tenderID: failedVersionTender, workflow: workflow)
        let failedVersionRequirements = try store.requirements(for: failedVersionTender)
        guard failedVersionResponse.message.contains("Naujausia_versija.csv: dokumentas neparuoštas"),
              failedVersionRequirements.contains(where: { $0.source.documentID == independent.id }),
              !failedVersionRequirements.contains(where: { $0.source.documentID == superseded.id }),
              workflow.preparationProgress?.stage == .partial else {
            throw TenderError.unreadable("Neperskaičius naujos versijos panaudota sena versija arba sustabdyta nepriklausoma analizė.")
        }
        guard let failedVersionRecord = store.tenders.first(where: { $0.id == failedVersionTender }) else {
            throw TenderError.database("Nerastas neperskaitytos versijos konkursas.")
        }
        let failedDraft = try DraftProposalPackage.create(store: store, tender: failedVersionRecord, in: directory)
        let failedDraftReport = try String(contentsOf: failedDraft.appendingPathComponent("07_Trukstami_duomenys/Patikros.txt"), encoding: .utf8)
        guard failedDraftReport.contains("Neparuoštos naujausios dokumentų versijos (1)"),
              failedDraftReport.contains("Naujausia_versija.csv, v2") else {
            throw TenderError.unreadable("Juodraščio patikroje nepranešta apie neperskaitytą naujausią versiją.")
        }
        let costTender = try store.createTender(title: "Kiekio poveikio peržiūra")
        try "1 mineralinė vata lambda 0,035 100 m2".write(to: latestVersionFile, atomically: true, encoding: .utf8)
        let oldPage = SourcePage(locationType: "row", location: "Eilutė 1", text: "1 mineralinė vata lambda 0,035 100 m2")
        let oldCostDocument = try store.importDocument(tenderID: costTender, sourceURL: latestVersionFile,
                                                        pages: [oldPage], status: .ready)
        try "1 mineralinė vata lambda 0,035 150 m2".write(to: latestVersionFile, atomically: true, encoding: .utf8)
        let newPage = SourcePage(locationType: "row", location: "Eilutė 1", text: "1 mineralinė vata lambda 0,035 150 m2")
        let newCostDocument = try store.importDocument(tenderID: costTender, sourceURL: latestVersionFile,
                                                        pages: [newPage], status: .ready)
        var oldCostMaterial = TenderMaterial(id: UUID().uuidString, tenderID: costTender, lot: nil, position: "1",
            name: "mineralinė vata", specification: "lambda 0,035", quantity: "100", unit: "m2", unitCost: 10,
            currency: "EUR", vatRate: nil, status: .confirmed,
            source: Evidence(documentID: oldCostDocument.id, filename: oldCostDocument.filename, version: 1,
                             location: oldPage.location, quote: oldPage.text))
        oldCostMaterial.unitSellingPrice = 12
        let newCostMaterial = TenderMaterial(id: UUID().uuidString, tenderID: costTender, lot: nil, position: "1",
            name: "mineralinė vata", specification: "lambda 0,035", quantity: "150", unit: "m2", unitCost: nil,
            currency: nil, vatRate: nil, status: .suggested,
            source: Evidence(documentID: newCostDocument.id, filename: newCostDocument.filename, version: 2,
                             location: newPage.location, quote: newPage.text))
        try store.saveMaterials([oldCostMaterial], tenderID: costTender, confirmSellingPrices: true)
        try store.saveMaterials([newCostMaterial], tenderID: costTender)
        let originalMaterials = try store.materials(for: costTender)
        let changes = MaterialVersionChange.find(documents: try store.documents(for: costTender), materials: originalMaterials)
        guard changes.count == 1, let costImpact = changes[0].impact(unitPrice: changes[0].old.unitCost),
              let saleImpact = changes[0].impact(unitPrice: changes[0].old.unitSellingPrice),
              costImpact.old == 1000, costImpact.new == 1500,
              saleImpact.old == 1200, saleImpact.new == 1800, saleImpact.difference == 600,
              try store.materials(for: costTender) == originalMaterials else {
            throw TenderError.unreadable("Versijų kiekio peržiūra neteisingai apskaičiavo poveikį arba pakeitė duomenis.")
        }
        guard let costTenderRecord = store.tenders.first(where: { $0.id == costTender }) else {
            throw TenderError.database("Nerastas kiekio scenarijaus konkursas.")
        }
        let beforeChangeDraft = try DraftProposalPackage.create(store: store, tender: costTenderRecord, in: directory)
        let beforeChangeReport = try String(contentsOf: beforeChangeDraft.appendingPathComponent("07_Trukstami_duomenys/Patikros.txt"), encoding: .utf8)
        guard beforeChangeReport.contains("Senesniais šaltiniais pagrįsti duomenys (1)"),
              beforeChangeReport.contains("Peržiūrėtini medžiagų pokyčiai (1)"),
              beforeChangeReport.contains("Duomenys be susieto įkelto dokumento (0)"),
              beforeChangeReport.contains("kiekis: 100 → 150"),
              beforeChangeReport.contains("JUODRAŠTIS") else {
            throw TenderError.unreadable("Juodraščio patikroje nenurodytas senas šaltinis ar kiekio pakeitimas.")
        }
        var removedCandidate = oldCostMaterial
        removedCandidate.id = UUID().uuidString
        removedCandidate.position = "2"
        var addedCandidate = newCostMaterial
        addedCandidate.id = UUID().uuidString
        addedCandidate.position = "3"
        var ambiguous = newCostMaterial
        ambiguous.id = UUID().uuidString
        ambiguous.position = "4"
        var ambiguousDuplicate = ambiguous
        ambiguousDuplicate.id = UUID().uuidString
        let inventoryChanges = MaterialInventoryChange.find(
            documents: try store.documents(for: costTender),
            materials: originalMaterials + [removedCandidate, addedCandidate, ambiguous, ambiguousDuplicate])
        guard inventoryChanges.count == 2,
              inventoryChanges.contains(where: { $0.kind == .removed && $0.material.id == removedCandidate.id }),
              inventoryChanges.contains(where: { $0.kind == .added && $0.material.id == addedCandidate.id }) else {
            throw TenderError.unreadable("Galimi pridėjimai, pašalinimai arba nevienareikšmiai atitikmenys nustatyti neteisingai.")
        }
        let oldEvidence = Evidence(documentID: oldCostDocument.id, filename: oldCostDocument.filename, version: 1,
                                   location: oldPage.location, quote: oldPage.text)
        let newEvidence = Evidence(documentID: newCostDocument.id, filename: newCostDocument.filename, version: 2,
                                   location: newPage.location, quote: newPage.text)
        let oldGuarantee = TenderRequirement(id: UUID().uuidString, tenderID: costTender, lot: nil,
            title: "Garantija 24 mėnesiai", mandatory: true, status: .confirmed, source: oldEvidence)
        let newGuarantee = TenderRequirement(id: UUID().uuidString, tenderID: costTender, lot: nil,
            title: "Garantija 36 mėnesiai", mandatory: true, status: .suggested, source: newEvidence)
        let sameRequirementOld = TenderRequirement(id: UUID().uuidString, tenderID: costTender, lot: nil,
            title: "Būtinas sertifikatas", mandatory: true, status: .confirmed, source: oldEvidence)
        let sameRequirementNew = TenderRequirement(id: UUID().uuidString, tenderID: costTender, lot: nil,
            title: "būtinas  sertifikatas", mandatory: true, status: .suggested, source: newEvidence)
        let requirementChanges = RequirementVersionChange.find(
            documents: try store.documents(for: costTender),
            requirements: [oldGuarantee, newGuarantee, sameRequirementOld, sameRequirementNew])
        guard requirementChanges.count == 2,
              requirementChanges.contains(where: { $0.kind == .missing && $0.requirement.id == oldGuarantee.id }),
              requirementChanges.contains(where: { $0.kind == .added && $0.requirement.id == newGuarantee.id }),
              oldGuarantee.status == .confirmed else {
            throw TenderError.unreadable("Reikalavimų pokyčių peržiūra neteisinga arba pakeitė patvirtintus duomenis.")
        }
        let changedDeadline = TenderField(id: UUID().uuidString, key: "pasiulymo_terminas", label: "Pasiūlymo terminas",
            dataType: "Data", instruction: "", value: "2026-01-10", status: .confirmed, source: oldEvidence,
            candidates: [FieldCandidate(value: "2026-01-20", evidence: newEvidence)])
        let fieldChanges = FieldVersionChange.find(fields: [changedDeadline], documents: try store.documents(for: costTender))
        guard fieldChanges.count == 1, fieldChanges[0].previous.value == "2026-01-10",
              fieldChanges[0].current.value == "2026-01-20", fieldChanges[0].field.status == .confirmed else {
            throw TenderError.unreadable("Patvirtinto termino pakeitimo peržiūra neteisinga.")
        }
        var ambiguousDeadline = changedDeadline
        ambiguousDeadline.candidates.append(FieldCandidate(value: "2026-01-21", evidence: newEvidence))
        guard FieldVersionChange.find(fields: [ambiguousDeadline], documents: try store.documents(for: costTender)).isEmpty else {
            throw TenderError.unreadable("Dviprasmis termino pasiūlymas neturėjo būti pasirinktas automatiškai.")
        }
        var changedSpecification = newCostMaterial
        changedSpecification.specification = "100 mm"
        let changedProduct = MaterialVersionChange(old: oldCostMaterial, new: changedSpecification)
        guard changedProduct.impact(unitPrice: 12) == nil,
              MaterialVersionChange.find(documents: try store.documents(for: costTender),
                                         materials: originalMaterials + [newCostMaterial]).isEmpty else {
            throw TenderError.unreadable("Dviprasmiškam ar techniškai pasikeitusiam atitikmeniui netinkamai apskaičiuotas poveikis.")
        }
        guard var staleMaterial = originalMaterials.first(where: { $0.id == oldCostMaterial.id }) else {
            throw TenderError.database("Nerasta ankstesnė medžiaga.")
        }
        staleMaterial.unitCost = 11
        try store.saveMaterials([staleMaterial], tenderID: costTender)
        do {
            try store.acceptMaterialQuantityChange(changes[0])
            throw TenderError.unreadable("Pasenusi kiekio peržiūra neturėjo būti patvirtinta.")
        } catch TenderError.invalidInput { }
        let unchangedAfterRejection = try store.materials(for: costTender)
        guard unchangedAfterRejection.count == 2,
              try store.materialChangeHistory(tenderID: costTender).isEmpty else {
            throw TenderError.database("Atmetus pasenusią peržiūrą duomenys arba istorija pasikeitė.")
        }
        try store.saveMaterials([oldCostMaterial], tenderID: costTender, confirmSellingPrices: true)
        let freshChanges = MaterialVersionChange.find(documents: try store.documents(for: costTender),
                                                       materials: try store.materials(for: costTender))
        var duplicate = newCostMaterial
        duplicate.id = UUID().uuidString
        try store.saveMaterials([duplicate], tenderID: costTender)
        do {
            try store.acceptMaterialQuantityChange(freshChanges[0])
            throw TenderError.unreadable("Dviprasmis kiekio pakeitimas neturėjo būti patvirtintas.")
        } catch TenderError.invalidInput { }
        try store.deleteMaterial(duplicate.id)

        try store.rejectMaterialQuantityChange(freshChanges[0])
        let rejectionStore = try TenderStore(databaseURL: file("Duomenu_baze.sqlite3"))
        let rejectedItems = try rejectionStore.materials(for: costTender)
        let rejectionHistory = try rejectionStore.materialChangeHistory(tenderID: costTender)
        guard rejectedItems.contains(freshChanges[0].old),
              rejectedItems.contains(where: { $0.id == freshChanges[0].new.id && $0.status == .rejected }),
              rejectionHistory.count == 1, rejectionHistory[0].decision == "rejected",
              MaterialVersionChange.find(documents: try store.documents(for: costTender),
                                         materials: rejectedItems).isEmpty else {
            throw TenderError.database("Atmetimas neišsaugotas arba pakeitė patvirtintus duomenis.")
        }
        do {
            try store.acceptMaterialQuantityChange(freshChanges[0])
            throw TenderError.unreadable("Atmesto pasiūlymo pasenusi peržiūra neturėjo būti patvirtinta.")
        } catch TenderError.invalidInput { }
        try store.saveMaterials([duplicate], tenderID: costTender)
        do {
            try store.restoreMaterialQuantityChange(tenderID: costTender, historyID: rejectionHistory[0].id)
            throw TenderError.unreadable("Dviprasmis pasiūlymas neturėjo būti atkurtas.")
        } catch TenderError.invalidInput { }
        guard try store.materials(for: costTender).contains(where: { $0.id == newCostMaterial.id && $0.status == .rejected }),
              try store.materialChangeHistory(tenderID: costTender).first?.restoredAt == nil else {
            throw TenderError.database("Nepavykęs atkūrimas iš dalies pakeitė duomenis.")
        }
        try store.deleteMaterial(duplicate.id)
        try store.restoreMaterialQuantityChange(tenderID: costTender, historyID: rejectionHistory[0].id)
        guard try store.materialChangeHistory(tenderID: costTender).first?.restoredAt != nil,
              try store.materials(for: costTender).contains(freshChanges[0].new) else {
            throw TenderError.database("Nepavyko grąžinti atmesto pasiūlymo peržiūrai.")
        }

        var injectionDB: OpaquePointer?
        guard sqlite3_open(file("Duomenu_baze.sqlite3").path, &injectionDB) == SQLITE_OK else {
            throw TenderError.database("Nepavyko paruošti transakcijos klaidos bandymo.")
        }
        defer { sqlite3_close(injectionDB) }
        guard sqlite3_exec(injectionDB, """
            CREATE TRIGGER test_quantity_rollback BEFORE DELETE ON materials
            BEGIN SELECT RAISE(ABORT, 'synthetic rollback test'); END;
            """, nil, nil, nil) == SQLITE_OK else {
            throw TenderError.database("Nepavyko paruošti transakcijos klaidos bandymo.")
        }
        do {
            try store.acceptMaterialQuantityChange(freshChanges[0])
            throw TenderError.unreadable("SQLite klaida neturėjo būti ignoruojama.")
        } catch TenderError.database { }
        let rolledBack = try store.materials(for: costTender)
        guard rolledBack.count == 2, rolledBack.contains(freshChanges[0].old),
              rolledBack.contains(freshChanges[0].new),
              try store.materialChangeHistory(tenderID: costTender).count == 1,
              sqlite3_exec(injectionDB, "DROP TRIGGER test_quantity_rollback;", nil, nil, nil) == SQLITE_OK else {
            throw TenderError.database("Nepavyko atšaukti dalinės SQLite transakcijos.")
        }
        try store.acceptMaterialQuantityChange(freshChanges[0])
        let accepted = try store.materials(for: costTender)
        let changeHistory = try store.materialChangeHistory(tenderID: costTender)
        guard accepted.count == 1, var updatedMaterial = accepted.first,
              updatedMaterial.id == oldCostMaterial.id, updatedMaterial.quantity == "150",
              updatedMaterial.source?.documentID == newCostDocument.id,
              updatedMaterial.unitCost == 10, updatedMaterial.unitSellingPrice == 12,
              !updatedMaterial.sellingPriceConfirmed,
              CostCalculator.confirmedCustomerTotal(accepted) == nil,
              changeHistory.count == 2,
              let acceptedHistory = changeHistory.first(where: { $0.decision == "accepted" }),
              acceptedHistory.before.quantity == "100", acceptedHistory.before.sellingPriceConfirmed,
              acceptedHistory.proposed.quantity == "150",
              changeHistory.contains(where: { $0.decision == "rejected" }) else {
            throw TenderError.database("Kiekio patvirtinimas neapsaugojo kainos ar neišsaugojo istorijos.")
        }
        guard MaterialInventoryChange.find(
            documents: try store.documents(for: costTender),
            materials: accepted + changeHistory.filter { $0.decision != "rejected" && $0.restoredAt == nil }.map(\.before)
        ).isEmpty else {
            throw TenderError.unreadable("Priimtas kiekio pakeitimas neturi atrodyti kaip nauja pozicija.")
        }
        let afterChangeDraft = try DraftProposalPackage.create(store: store, tender: costTenderRecord, in: directory)
        let afterChangeReport = try String(contentsOf: afterChangeDraft.appendingPathComponent("07_Trukstami_duomenys/Patikros.txt"), encoding: .utf8)
        guard afterChangeReport.contains("Senesniais šaltiniais pagrįsti duomenys (0)"),
              afterChangeReport.contains("Peržiūrėtini medžiagų pokyčiai (0)"),
              afterChangeReport.contains("Pozicijos be patvirtintos pardavimo kainos, kiekio arba valiutos (1)") else {
            throw TenderError.unreadable("Po pakeitimo priėmimo juodraščio patikra neatnaujinta arba neprašoma patvirtinti kainos.")
        }
        updatedMaterial.sellingPriceConfirmed = true
        try store.saveMaterials([updatedMaterial], tenderID: costTender, confirmSellingPrices: true)
        let confirmedTotal = CostCalculator.confirmedCustomerTotal(try store.materials(for: costTender))
        guard let confirmedTotal, confirmedTotal.net == 1800 else {
            throw TenderError.unreadable("Pakartotinai patvirtinus pardavimo kainą sąmatos suma neatitinka 1800 EUR.")
        }
        let changeExcel = file("Kiekio_pokycio_ziniarastis.xlsx")
        let changeRows = try DocumentFiller.excelTableRows(at: changeExcel)
        let changePriceMappings = CustomerPriceMappings.suggestions(rows: changeRows,
                                                                       materials: try store.materials(for: costTender))
        guard changePriceMappings.count == 1, changePriceMappings[0].value == "12" else {
            throw TenderError.unreadable("Patvirtinta atnaujinto kiekio pardavimo kaina nesusieta su Excel eilute.")
        }
        _ = try DocumentFiller.fillExcel(source: changeExcel, destination: file("Kiekio_pokycio_juodrastis.xlsx"),
                                          mappings: changePriceMappings)
        let changedTotalText = "\(NSDecimalNumber(decimal: confirmedTotal.net).stringValue) \(confirmedTotal.currency) be PVM"
        _ = try DocumentFiller.fillWord(source: word, destination: file("Kiekio_pokycio_juodrastis.docx"),
                                        values: ["offer_total": changedTotalText])
        updatedMaterial.unitCost = 11
        try store.saveMaterials([updatedMaterial], tenderID: costTender)
        do {
            try store.restoreMaterialQuantityChange(tenderID: costTender, historyID: acceptedHistory.id)
            throw TenderError.unreadable("Pasikeitusias sąnaudas turinčios pozicijos atkurti nebuvo galima.")
        } catch TenderError.invalidInput { }
        updatedMaterial.unitCost = 10
        try store.saveMaterials([updatedMaterial], tenderID: costTender, confirmSellingPrices: true)
        try store.restoreMaterialQuantityChange(tenderID: costTender, historyID: acceptedHistory.id)
        let restoredItems = try store.materials(for: costTender)
        guard restoredItems.count == 2,
              restoredItems.contains(where: {
                  $0.id == oldCostMaterial.id && $0.quantity == "100"
                      && $0.source?.documentID == oldCostDocument.id && !$0.sellingPriceConfirmed
              }), restoredItems.contains(freshChanges[0].new),
              try store.materialChangeHistory(tenderID: costTender).first(where: { $0.id == acceptedHistory.id })?.restoredAt != nil else {
            throw TenderError.database("Atkurtas neteisingas kiekis, šaltinis arba patvirtinimo būsena.")
        }
        do {
            try store.restoreMaterialQuantityChange(tenderID: costTender, historyID: acceptedHistory.id)
            throw TenderError.unreadable("To paties sprendimo negalima atšaukti du kartus.")
        } catch TenderError.invalidInput { }
        let autoTender = try store.createTender(title: "Nepatvirtinto kiekio atnaujinimas")
        try oldPage.text.write(to: latestVersionFile, atomically: true, encoding: .utf8)
        let autoOldDocument = try store.importDocument(tenderID: autoTender, sourceURL: latestVersionFile,
                                                        pages: [oldPage], status: .ready)
        try newPage.text.write(to: latestVersionFile, atomically: true, encoding: .utf8)
        let autoNewDocument = try store.importDocument(tenderID: autoTender, sourceURL: latestVersionFile,
                                                        pages: [newPage], status: .ready)
        let autoOld = TenderMaterial(id: UUID().uuidString, tenderID: autoTender, lot: nil, position: "1",
            name: "mineralinė vata", specification: "lambda 0,035", quantity: "100", unit: "m2", unitCost: nil,
            currency: nil, vatRate: nil, status: .suggested,
            source: Evidence(documentID: autoOldDocument.id, filename: autoOldDocument.filename, version: 1,
                             location: oldPage.location, quote: oldPage.text))
        let autoCandidate = MaterialCandidate(lot: nil, position: "1", name: autoOld.name,
                                               specification: autoOld.specification, quantity: "150", unit: "m2",
                                               location: newPage.location, quote: newPage.text)
        try store.saveMaterials([autoOld], tenderID: autoTender)
        try store.saveMaterialSuggestions([autoCandidate], documentID: autoNewDocument.id)
        let autoItems = try store.materials(for: autoTender)
        let autoHistory = try store.materialChangeHistory(tenderID: autoTender)
        guard autoItems.count == 1, autoItems[0].id == autoOld.id, autoItems[0].quantity == "150",
              autoItems[0].status == .suggested, autoItems[0].source?.documentID == autoNewDocument.id,
              autoHistory.count == 1, autoHistory[0].decision == "auto_updated" else {
            throw TenderError.database("Nepatvirtintas kiekis neatnaujintas arba neišsaugota jo istorija.")
        }
        try store.restoreMaterialQuantityChange(tenderID: autoTender, historyID: autoHistory[0].id)
        try store.saveMaterialSuggestions([autoCandidate], documentID: autoNewDocument.id)
        guard try store.materials(for: autoTender).contains(where: { $0.id == autoOld.id && $0.quantity == "100" }),
              try store.materialChangeHistory(tenderID: autoTender).count == 1 else {
            throw TenderError.database("Pakartotinė analizė perrašė naudotojo atšauktą automatinį pakeitimą.")
        }
        print("GERAI: nepatvirtintas kiekis atnaujintas automatiškai; naudotojo atšaukimas išsaugotas")
        print("GERAI: patvirtintas kiekio pokytis įrašytas atomiškai, istorija išsaugota, o pardavimo kainą reikia patvirtinti iš naujo")
        print("GERAI: versijų peržiūra parodo 1000 → 1500 savikainą ir 1200 → 1800 pardavimo prognozę nepakeisdama patvirtintų duomenų")
        print("GERAI: analizuojama tik naujausia dokumento versija, senas patvirtintas reikalavimas išsaugomas ir pažymimas peržiūrai")
        try store.saveSetting(key: "llama_cli_path", value: previousExecutable)
        try store.saveSetting(key: "gguf_model_path", value: previousModel)
        print("GERAI: dalinė analizė tęsia nepriklausomus etapus ir nerodo nepilnos sąmatos kaip pilnos")
        print("GERAI: laukęs dokumentas nuskaitytas, trūkstamo modelio klaida ir analizės eiga išsaugotos")
        let complianceTender = try store.createTender(title: "Įmonės duomenų patikros testas")
        let compliancePage = SourcePage(locationType: "row", location: "Eilutė 2",
            text: "Reikalaujamas ISO 9001 sertifikatas ir civilinės atsakomybės draudimas.")
        let complianceDocument = try store.importDocument(tenderID: complianceTender, sourceURL: excel,
                                                            pages: [compliancePage], status: .ready)
        try store.saveRequirementSuggestions([
            RequirementCandidate(lot: nil, title: "ISO 9001 sertifikatas",
                                 location: compliancePage.location, quote: compliancePage.text),
            RequirementCandidate(lot: nil, title: "Civilinės atsakomybės draudimas",
                                 location: compliancePage.location, quote: compliancePage.text)
        ], documentID: complianceDocument.id)
        let priorProfile = try store.companyProfile()
        var complianceProfile = priorProfile
        complianceProfile.certificates = "ISO 9001, galiojimas netikrintas"
        complianceProfile.insurance = ""
        try store.saveCompanyProfile(complianceProfile)
        guard let complianceAction = LocalTenderAgent.action(for: "Patikrink, ar įmonė atitinka reikalavimus."),
              complianceAction == .checkCompanyCompliance,
              LocalTenderAgent.action(for: "Kokių dokumentų dar trūksta?") == .checkCompanyCompliance else {
            throw TenderError.invalidInput("Agentas neatpažino įmonės atitikties patikros komandos.")
        }
        let complianceRequirements = try store.requirements(for: complianceTender)
        let complianceReport = try LocalTenderAgent(store: store).run(complianceAction, tenderID: complianceTender)
        guard complianceReport.contains("Atitiktis nenustatyta"),
              complianceReport.contains("ISO 9001, galiojimas netikrintas"),
              complianceReport.contains("Draudimas: profilyje neįrašyta"),
              complianceReport.contains("\(complianceDocument.filename), Eilutė 2"),
              complianceReport.contains("automatiškai nustatyti negalima"),
              try store.requirements(for: complianceTender) == complianceRequirements,
              try store.companyProfile() == complianceProfile,
              try store.agentActionHistory(tenderID: complianceTender).contains(where: {
                  $0.action == complianceAction.rawValue && $0.status == "completed"
              }) else {
            throw TenderError.unreadable("Įmonės duomenų patikra nepateikė šaltinio ir apribojimų arba pakeitė duomenis.")
        }
        guard let tasksAction = LocalTenderAgent.action(for: "Sukurk užduotis."),
              tasksAction == .createTasks, tasksAction.requiresConfirmation else {
            throw TenderError.invalidInput("Agentas neatpažino užduočių kūrimo komandos.")
        }
        let taskPreview = try await LocalTenderAgent(store: store).runInteractive(
            tasksAction, tenderID: complianceTender, workflow: workflow, command: "Sukurk užduotis.")
        guard taskPreview.taskRequirements == complianceRequirements,
              try store.tasks(for: complianceTender).isEmpty else {
            throw TenderError.unreadable("Užduočių peržiūra pakeitė duomenis be patvirtinimo.")
        }
        try store.markRequirementReviewed(complianceRequirements[0], reviewed: true)
        do {
            _ = try store.createRequirementTasks(complianceRequirements, tenderID: complianceTender)
            throw TenderError.unreadable("Pasenusi užduočių peržiūra buvo priimta.")
        } catch TenderError.invalidInput { }
        guard try store.tasks(for: complianceTender).isEmpty else {
            throw TenderError.unreadable("Atmesta peržiūra paliko dalines užduotis.")
        }
        let updatedRequirements = try store.requirements(for: complianceTender)
        guard try store.createRequirementTasks(updatedRequirements, tenderID: complianceTender) == 2,
              try store.createRequirementTasks(updatedRequirements, tenderID: complianceTender) == 0,
              let firstTask = try store.tasks(for: complianceTender).first else {
            throw TenderError.unreadable("Užduotys nesukurtos arba dubliuojamos.")
        }
        try store.setTaskCompleted(firstTask, completed: true)
        guard try store.createRequirementTasks(updatedRequirements, tenderID: complianceTender) == 0,
              try store.tasks(for: complianceTender).first(where: { $0.id == firstTask.id })?.completed == true,
              try reopenedMappingStore.tasks(for: complianceTender).count == 2 else {
            throw TenderError.unreadable("Užduočių būsena neišsaugota arba perrašyta pakartotinai kuriant.")
        }
        print("GERAI: agento užduotys kuriamos po patvirtinimo, nedubliuojamos ir atmetama pasenusi peržiūra")
        try store.saveCompanyProfile(priorProfile)
        print("GERAI: įmonės profilio duomenys palyginti su reikalavimais, atitiktis ir dokumentų galiojimas nebuvo išgalvoti")
        let tenderID = try store.createTender(title: "Šaltinių patikros konkursas")
        let page1 = SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris ABC-42. Kabelis 2 m. Laidas 2 m. Suma 12,5 EUR.")
        let page2 = SourcePage(locationType: "row", location: "Eilutė 1", text: "Pirkimo numeris XYZ-99.")
        let document1 = try store.importDocument(tenderID: tenderID, sourceURL: excel, pages: [page1], status: .ready)
        let document2 = try store.importDocument(tenderID: tenderID, sourceURL: customExcel, pages: [page2], status: .ready)
        guard let field = try store.fields(forTenderID: tenderID).first(where: { $0.key == "pirkimo_numeris" }) else {
            throw TenderError.database("Nerastas konkurso numerio laukas.")
        }
        let invented = SourcePage(locationType: "row", location: "Eilutė 1", text: "Išgalvota citata.")
        try store.saveSuggestions([
            FieldSuggestion(key: field.key, documentID: document1.id, pages: [invented],
                            candidates: [SuggestionCandidate(value: "Išgalvota", location: invented.location, quote: invented.text)])
        ], tenderID: tenderID)
        guard try store.fields(forTenderID: tenderID).first(where: { $0.key == field.key })?.value == nil else {
            throw TenderError.unreadable("Priimta duomenų bazėje neegzistuojanti citata.")
        }
        try store.saveSuggestions([
            FieldSuggestion(key: field.key, documentID: document1.id, pages: [page1],
                            candidates: [SuggestionCandidate(value: "NETIKRAS", location: page1.location, quote: "ABC-42")])
        ], tenderID: tenderID)
        guard try store.fields(forTenderID: tenderID).first(where: { $0.key == field.key })?.value == nil else {
            throw TenderError.unreadable("Priimta citatoje nepagrįsta lauko reikšmė.")
        }
        let amount = try store.createField(label: "Bandomoji suma", dataType: "Suma", instruction: "Nurodyk sumą.")
        try store.saveSuggestions([
            FieldSuggestion(key: amount.key, documentID: document1.id, pages: [page1],
                            candidates: [SuggestionCandidate(value: "2", location: page1.location, quote: "Suma 12,5 EUR.")])
        ], tenderID: tenderID)
        guard try store.fields(forTenderID: tenderID).first(where: { $0.key == amount.key })?.value == nil else {
            throw TenderError.unreadable("Didesnio skaičiaus dalis palaikyta citatoje esančia suma.")
        }
        try store.saveSuggestions([
            FieldSuggestion(key: amount.key, documentID: document1.id, pages: [page1],
                            candidates: [SuggestionCandidate(value: "12.50", location: page1.location, quote: "Suma 12,5 EUR.")])
        ], tenderID: tenderID)
        guard try store.fields(forTenderID: tenderID).first(where: { $0.key == amount.key })?.value == "12.50" else {
            throw TenderError.unreadable("Atmesta citatoje esanti skirtingai užrašyta skaitinė reikšmė.")
        }
        try store.saveSuggestions([
            FieldSuggestion(key: field.key, documentID: document1.id, pages: [page1],
                            candidates: [SuggestionCandidate(value: "ABC-42", location: page1.location, quote: "ABC-42")]),
            FieldSuggestion(key: field.key, documentID: document2.id, pages: [page2],
                            candidates: [SuggestionCandidate(value: "XYZ-99", location: page2.location, quote: "XYZ-99")])
        ], tenderID: tenderID)
        guard let conflict = try store.fields(forTenderID: tenderID).first(where: { $0.key == field.key }),
              conflict.status == .conflict, conflict.value == nil,
              Set(conflict.candidates.map(\.value)) == Set(["ABC-42", "XYZ-99"]) else {
            throw TenderError.unreadable("Vienoje analizėje pateiktos prieštaringos reikšmės nepažymėtos konfliktu.")
        }
        let autoField = try store.createField(label: "Automatiškai atnaujinamas numeris", dataType: "Tekstas", instruction: "Nurodyk numerį.")
        try store.setFieldAutoUpdate(autoField, enabled: true)
        try store.saveSuggestions([
            FieldSuggestion(key: autoField.key, documentID: document1.id, pages: [page1],
                            candidates: [SuggestionCandidate(value: "ABC-42", location: page1.location, quote: "ABC-42")])
        ], tenderID: tenderID)
        try store.saveSuggestions([
            FieldSuggestion(key: autoField.key, documentID: document2.id, pages: [page2],
                            candidates: [SuggestionCandidate(value: "XYZ-99", location: page2.location, quote: "XYZ-99")])
        ], tenderID: tenderID)
        guard let autoConflict = try store.fields(forTenderID: tenderID).first(where: { $0.key == autoField.key }),
              autoConflict.status == .conflict, autoConflict.value == nil,
              Set(autoConflict.candidates.map(\.value)) == Set(["ABC-42", "XYZ-99"]) else {
            throw TenderError.unreadable("Automatinis atnaujinimas paslėpė skirtingų dokumentų konfliktą.")
        }
        let versionField = try store.createField(label: "Versijos numeris", dataType: "Tekstas", instruction: "Nurodyk numerį.")
        try store.setFieldAutoUpdate(versionField, enabled: true)
        let versionFile = file("versijos.csv")
        try page1.text.write(to: versionFile, atomically: true, encoding: .utf8)
        let version1 = try store.importDocument(tenderID: tenderID, sourceURL: versionFile, pages: [page1], status: .ready)
        try store.saveSuggestions([
            FieldSuggestion(key: versionField.key, documentID: version1.id, pages: [page1],
                            candidates: [SuggestionCandidate(value: "ABC-42", location: page1.location, quote: "ABC-42")])
        ], tenderID: tenderID)
        let lockedVersionField = try store.createField(label: "Patvirtintas versijos numeris", dataType: "Tekstas", instruction: "Nurodyk numerį.")
        try store.saveSuggestions([
            FieldSuggestion(key: lockedVersionField.key, documentID: version1.id, pages: [page1],
                            candidates: [SuggestionCandidate(value: "ABC-42", location: page1.location, quote: "ABC-42")])
        ], tenderID: tenderID)
        guard let toConfirm = try store.fields(forTenderID: tenderID).first(where: { $0.key == lockedVersionField.key }),
              let candidate = toConfirm.candidates.first else {
            throw TenderError.unreadable("Nerastas pirminės versijos kandidatas.")
        }
        try store.acceptCandidate(toConfirm, candidate: candidate)
        try page2.text.write(to: versionFile, atomically: true, encoding: .utf8)
        let version2 = try store.importDocument(tenderID: tenderID, sourceURL: versionFile, pages: [page2], status: .ready)
        try store.saveSuggestions([
            FieldSuggestion(key: versionField.key, documentID: version2.id, pages: [page2],
                            candidates: [SuggestionCandidate(value: "XYZ-99", location: page2.location, quote: "XYZ-99")]),
            FieldSuggestion(key: lockedVersionField.key, documentID: version2.id, pages: [page2],
                            candidates: [SuggestionCandidate(value: "XYZ-99", location: page2.location, quote: "XYZ-99")])
        ], tenderID: tenderID)
        guard let updatedVersion = try store.fields(forTenderID: tenderID).first(where: { $0.key == versionField.key }),
              updatedVersion.status == .suggested, updatedVersion.value == "XYZ-99",
              let preserved = try store.fields(forTenderID: tenderID).first(where: { $0.key == lockedVersionField.key }),
              preserved.status == .confirmed, preserved.value == "ABC-42",
              preserved.candidates.contains(where: { $0.value == "XYZ-99" }),
              try store.fields(forTenderID: tenderID).first(where: { $0.key == amount.key })?.value == "12.50" else {
            throw TenderError.unreadable("Nauja versija neteisingai atnaujinta arba pakeitė patvirtintus ir nepaveiktus duomenis.")
        }
        let row = rows[0]
        var saleItem = TenderMaterial(
            id: UUID().uuidString, tenderID: tenderID, lot: nil, position: row.position,
            name: row.name, specification: row.specification, quantity: row.quantity, unit: row.unit,
            unitCost: 10, currency: "EUR", vatRate: 21, status: .confirmed, source: nil
        )
        try store.saveMaterials([saleItem], tenderID: tenderID)
        guard CustomerPriceMappings.suggestions(rows: [row], materials: try store.materials(for: tenderID)).isEmpty else {
            throw TenderError.unreadable("Savikaina pasiūlyta užsakovo dokumentui.")
        }
        saleItem.unitSellingPrice = 12
        try store.saveMaterials([saleItem], tenderID: tenderID)
        guard CustomerPriceMappings.suggestions(rows: [row], materials: try store.materials(for: tenderID)).isEmpty else {
            throw TenderError.unreadable("Nepatvirtinta pardavimo kaina pasiūlyta užsakovo dokumentui.")
        }
        try store.saveMaterials([saleItem], tenderID: tenderID, confirmSellingPrices: true)
        let reopenedStore = try TenderStore(databaseURL: file("Duomenu_baze.sqlite3"))
        let savedSaleItem = try reopenedStore.materials(for: tenderID).first { $0.id == saleItem.id }
        guard let savedSaleItem, savedSaleItem.sellingPriceConfirmed, savedSaleItem.unitSellingPrice == 12,
              savedSaleItem.unitCost == 10 else {
            throw TenderError.database("Patvirtinta pardavimo kaina arba savikaina neišsaugota atskirai.")
        }
        let sellingMappings = CustomerPriceMappings.suggestions(rows: [row], materials: [savedSaleItem])
        guard sellingMappings.count == 1, sellingMappings[0].value == "12" else {
            throw TenderError.unreadable("Dokumentui pasiūlyta ne patvirtinta pardavimo kaina.")
        }
        let customerExcel = file("Pardavimo_kaina_uzpildyta.xlsx")
        _ = try DocumentFiller.fillExcel(source: excel, destination: customerExcel, mappings: sellingMappings)
        guard try DocumentFiller.excelTableRows(at: customerExcel).first?.price == "12",
              try Data(contentsOf: excel) == originalExcel else {
            throw TenderError.unreadable("Pardavimo kaina neįrašyta į kopiją arba pakeistas originalas.")
        }
        var changed = savedSaleItem
        changed.unitCost = 11
        try store.saveMaterials([changed], tenderID: tenderID)
        guard let invalidated = try store.materials(for: tenderID).first(where: { $0.id == saleItem.id }),
              !invalidated.sellingPriceConfirmed,
              CustomerPriceMappings.suggestions(rows: [row], materials: [invalidated]).isEmpty else {
            throw TenderError.unreadable("Pasikeitus savikainai pardavimo kainos patvirtinimas nebuvo panaikintas.")
        }
        var incompleteRejected = false
        do { _ = try CostCalculator.completeUnitSellingPrice(invalidated) }
        catch TenderError.invalidInput { incompleteRejected = true }
        guard incompleteRejected else {
            throw TenderError.unreadable("Nežinomos išlaidos buvo laikomos nulinėmis.")
        }
        var emptyEstimateRejected = false
        do {
            _ = try CostCalculator.calculate(CostingInput(materials: [], labor: 0, transport: 0,
                                                            additional: 0, reservePercent: 0,
                                                            markupPercent: 0, vatPercent: 21))
        } catch TenderError.invalidInput {
            emptyEstimateRejected = true
        }
        guard emptyEstimateRejected else {
            throw TenderError.unreadable("Tuščio konkurso sąmata buvo palaikyta žinoma nuline suma.")
        }
        var absentSettingsRejected = false
        do { _ = try workflow.makeEstimate(materials: [savedSaleItem]) }
        catch TenderError.invalidInput { absentSettingsRejected = true }
        guard absentSettingsRejected else {
            throw TenderError.unreadable("Neįvesti sąmatos parametrai buvo laikomi žinomais.")
        }
        for key in ["cost_labor", "cost_transport", "cost_additional", "cost_reserve", "cost_markup", "cost_vat"] {
            try store.saveSetting(key: key, value: "0")
        }
        guard try workflow.makeEstimate(materials: [savedSaleItem]).total != nil else {
            throw TenderError.unreadable("Aiškiai įvestos nulinės išlaidos nepriimtos.")
        }
        var foreignCurrency = savedSaleItem
        foreignCurrency.currency = "USD"
        var foreignCurrencyRejected = false
        do { _ = try workflow.makeEstimate(materials: [savedSaleItem, foreignCurrency]) }
        catch TenderError.invalidInput { foreignCurrencyRejected = true }
        guard foreignCurrencyRejected else {
            throw TenderError.unreadable("Skirtingų valiutų išlaidos buvo susumuotos kaip EUR.")
        }
        var completeCosts = invalidated
        completeCosts.unitCost = 10
        completeCosts.laborCost = 2
        completeCosts.transportCost = 3
        completeCosts.additionalCost = 4
        completeCosts.overheadCost = 5
        completeCosts.riskReserve = 6
        completeCosts.markupPercent = 20
        completeCosts.unitSellingPrice = try CostCalculator.completeUnitSellingPrice(completeCosts)
        guard completeCosts.unitSellingPrice == 36 else {
            throw TenderError.unreadable("Neteisingai apskaičiuota pilnų vieneto išlaidų pardavimo kaina.")
        }
        try store.saveMaterials([completeCosts], tenderID: tenderID, confirmSellingPrices: true)
        let migratedStore = try TenderStore(databaseURL: file("Duomenu_baze.sqlite3"))
        guard let persisted = try migratedStore.materials(for: tenderID).first(where: { $0.id == saleItem.id }),
              persisted.sellingPriceConfirmed, persisted.laborCost == 2, persisted.transportCost == 3,
              persisted.additionalCost == 4, persisted.overheadCost == 5,
              persisted.riskReserve == 6, persisted.markupPercent == 20,
              CostCalculator.confirmedCustomerTotal([persisted])?.net == 36,
              CostCalculator.confirmedInternalProfit([persisted])?.amount == 6,
              CostCalculator.confirmedInternalProfit([savedSaleItem]) == nil else {
            throw TenderError.unreadable("Pilnų išlaidų duomenys neišsaugoti arba pardavimo suma neteisinga.")
        }
        do {
            let profitAgent = LocalTenderAgent(store: store)
            guard LocalTenderAgent.action(for: "Parodyk mano planuojamą pelną.") == .calculateEstimate,
                  try profitAgent.run(.calculateEstimate, tenderID: tenderID).contains("6 EUR") else {
                throw TenderError.unreadable("Agentas neteisingai apskaičiavo planuojamą pelną.")
            }
        }
        var revisedCosts = persisted
        revisedCosts.overheadCost = 7
        try store.saveMaterials([revisedCosts], tenderID: tenderID)
        guard let revised = try store.materials(for: tenderID).first(where: { $0.id == saleItem.id }),
              !revised.sellingPriceConfirmed else {
            throw TenderError.unreadable("Pakeitus pridėtines išlaidas patvirtinimas nepanaikintas.")
        }
        try store.deleteMaterial(saleItem.id)
        print("GERAI: savikaina nenaudojama užsakovo Excel; tik patvirtinta pardavimo kaina įrašyta į kopiją")
        let material = MaterialCandidate(lot: nil, position: nil, name: "Kabelis", specification: "", quantity: "2",
                                         unit: "m", location: page1.location, quote: "Kabelis 2 m")
        try store.saveMaterialSuggestions([material, material], documentID: document1.id)
        try store.saveMaterialSuggestions([material], documentID: document1.id)
        guard try store.materials(for: tenderID).count == 1 else {
            throw TenderError.unreadable("Pasikartojantis vieno šaltinio medžiagos pasiūlymas išsaugotas kelis kartus.")
        }
        let unsupported = MaterialCandidate(lot: "4", position: "9", name: "Laidas", specification: "3x4",
                                            quantity: "10", unit: "vnt", location: page1.location, quote: "Laidas 2 m")
        var inventedMaterial = unsupported
        inventedMaterial.name = "Išgalvota medžiaga"
        try store.saveMaterialSuggestions([unsupported, inventedMaterial], documentID: document1.id)
        let savedMaterials = try store.materials(for: tenderID)
        guard savedMaterials.count == 2, let saved = savedMaterials.first(where: { $0.name == "Laidas" }),
              saved.specification.isEmpty, saved.lot == nil, saved.position == nil,
              saved.quantity == nil, saved.unit == nil else {
            throw TenderError.unreadable("Nepagrįsti medžiagos požymiai buvo išsaugoti kaip žinomi.")
        }
        print("GERAI: citatos tikrinamos pagal išsaugotą dokumentą, konfliktai ir medžiagų pasikartojimai aptikti")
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
        let reportFixture = PriceListSheet(name: "Darbalapis „Kainos“", rows: [
            ["Pavadinimas", "Vienetas", "Kaina"],
            ["Vata", "m2", "10"],
            ["Formulė", "m2", ""],
            ["Tuščia", "m2", ""],
            ["Netinkama", "m2", "nežinoma"],
            ["Tarpinė suma", "", "30"],
            ["Bendroji formulė", "m2", ""],
            ["Kabelis", "m", "2"]
        ], formulaCells: ["C3", "C7"])
        let report = try PriceListImport.xlsxReport([reportFixture], worksheet: 0, supplier: "Tiekėjas",
                                                     columns: PriceListColumns(code: nil, name: 0, specification: nil, unit: 1, price: 2))
        guard report.items.count == 2, report.items[0].unitPrice == 10, report.items[1].unitPrice == 2,
              report.skippedCount == 5, report.issues.map(\.cell) == ["C3", "C4", "C5", "C6", "C7"],
              report.issues[0].reason.contains("Formulės"), report.issues[1].reason.contains("Tuščia"),
              report.issues[2].reason.contains("Netinkama"), report.issues[3].reason.contains("sumos") else {
            throw TenderError.unreadable("Kainyno importas nepraleido probleminių eilučių arba nepateikė tikslios ataskaitos.")
        }
        let actualSheets = try PriceListImport.sheets(in: file("Kainyno_klaidos.xlsx"))
        let actualReport = try PriceListImport.xlsxReport(actualSheets, worksheet: 0, supplier: "Tiekėjas",
            columns: PriceListColumns(code: nil, name: 0, specification: nil, unit: 1, price: 2))
        guard actualReport.sheetName.contains("Kainos"), actualReport.items.count == 2,
              actualReport.issues.map(\.cell) == ["C3", "C4", "C5", "C6", "C8"],
              actualReport.issues[0].reason.contains("Formulės"),
              actualReport.issues[4].reason.contains("Netinkama") else {
            throw TenderError.unreadable("XLSX skaitytuvas neišsaugojo formulės, eilučių numerių arba darbalapio pavadinimo.")
        }
        print("GERAI: tikras XLSX importas atskiria formulę, tuščią ir netinkamą kainą bei tarpinę sumą")
        let items = try PriceListImport.xlsx(priceSheets, worksheet: 0, supplier: "Sintetinis tiekėjas",
            columns: PriceListColumns(code: 0, name: 1, specification: 2, unit: 3, price: 4))
        let customPriceSheets = try PriceListImport.sheets(in: file("Nestandartinis_kainynas.xlsx"))
        let customItems = try PriceListImport.xlsx(customPriceSheets, worksheet: 0, supplier: "Sintetinis tiekėjas",
            columns: PriceListColumns(code: 0, name: 1, specification: 2, unit: 3, price: 4))
        guard customItems.count == 45, customItems.first?.name == items.first?.name else {
            throw TenderError.unreadable("Nepavyko importuoti kainyno su nestandartiniu darbalapio ryšiu.")
        }
        var wool = PriceItem(id: "wool", supplier: "Tiekėjas", code: "W123", name: "Akmens vatos plokštė 10 cm",
                             specification: "lambda 0.035", unit: "m2", currency: "EUR", unitPrice: 12,
                             validUntil: nil, version: 1)
        func woolCandidate() throws -> PriceCandidate? {
            try PriceComparison.candidate(for: wool, name: "Mineralinė akmens vata 100 mm",
                                          specification: "lambda 0.035", unit: "m²")
        }
        var savedWool = saleItem
        savedWool.name = "Mineralinė akmens vata 100 mm"
        savedWool.specification = "lambda 0.035"
        savedWool.unit = "m2"
        store.setPriceCandidates([wool], material: savedWool, modelIDs: [wool.id])
        guard let snapshot = store.priceCandidates(for: savedWool),
              snapshot.modelIDs == [wool.id], snapshot.items == [wool] else {
            throw TenderError.unreadable("Neišsaugotas AI pasiūlymo šaltinis.")
        }
        var updatedWool = savedWool
        updatedWool.specification = "lambda 0.100"
        guard store.priceCandidates(for: updatedWool) == nil else {
            throw TenderError.unreadable("Pakeitus poziciją pasiūlytas pasenęs kainyno atitikmuo.")
        }
        store.clearPriceCandidates(materialID: savedWool.id)
        guard store.priceCandidates(for: savedWool) == nil else {
            throw TenderError.unreadable("Nepašalintas pasenęs kainyno pasiūlymas.")
        }
        guard let possible = try woolCandidate(), possible.status == .possible, possible.canSelect else {
            throw TenderError.unreadable("Neatpažintas galimas 100 mm ir 10 cm medžiagų atitikmuo.")
        }
        wool.name = "Akmens vatos plokštė 12 cm"
        guard let differentSize = try woolCandidate(), differentSize.status == .mismatch, !differentSize.canSelect else {
            throw TenderError.unreadable("Neužblokuotas skirtingų matmenų atitikmuo.")
        }
        wool.name = "Šiluminės izoliacijos plokštė 12 cm"
        guard let aiMismatch = try PriceComparison.candidate(for: wool, name: "Mineralinė akmens vata 100 mm",
            specification: "lambda 0.035", unit: "m²", suggestedByModel: true),
            aiMismatch.status == .mismatch, !aiMismatch.canSelect else {
            throw TenderError.unreadable("AI pasiūlymas neturi apeiti techninių matmenų patikros.")
        }
        wool.name = "Akmens vatos plokštė 10 cm"
        wool.specification = "lambda 0.040"
        guard let differentProperty = try woolCandidate(), differentProperty.status == .mismatch, !differentProperty.canSelect else {
            throw TenderError.unreadable("Neužblokuotas skirtingų techninių skaičių atitikmuo.")
        }
        wool.specification = ""
        guard let missingSpec = try woolCandidate(), missingSpec.status == .missing else {
            throw TenderError.unreadable("Nepažymėta trūkstama specifikacija.")
        }
        wool.unit = "vnt."
        guard let differentUnit = try woolCandidate(), differentUnit.status == .mismatch, !differentUnit.canSelect else {
            throw TenderError.unreadable("Neužblokuotas nesuderinamas kainos vienetas.")
        }
        try store.loadPriceList(items)
        var mappings: [ExcelCellMapping] = []
        var saleMaterials: [TenderMaterial] = []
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
            saleMaterials.append(TenderMaterial(
                id: UUID().uuidString, tenderID: tenderID, lot: nil, position: row.position,
                name: row.name, specification: row.specification, quantity: row.quantity, unit: row.unit,
                unitCost: match.selected?.unitPrice, currency: "EUR", vatRate: 21, status: .confirmed, source: nil,
                unitSellingPrice: try match.selected.map {
                    try CostCalculator.sellingPrice(unitCost: $0.unitPrice, markupPercent: 20)
                }
            ))
        }
        guard mappings.count == 45, missing == 5, total == Decimal(string: "31912.5") else {
            throw TenderError.invalidInput("Kainų rezultatas neteisingas: \(mappings.count), trūksta \(missing), suma \(total).")
        }
        let proposedBatch = try CostCalculator.proposeSellingPrices(saleMaterials, markupPercent: 20)
        guard proposedBatch.count == 45, proposedBatch.allSatisfy({ !$0.sellingPriceConfirmed }),
              proposedBatch.allSatisfy({ proposed in
                  saleMaterials.first(where: { $0.id == proposed.id })?.unitSellingPrice == proposed.unitSellingPrice
              }) else {
            throw TenderError.unreadable("Masinis antkainis neteisingai apskaičiuotas arba patvirtintas.")
        }
        var protected = saleMaterials[0]
        protected.sellingPriceConfirmed = true
        let withProtected = [protected] + Array(saleMaterials.dropFirst())
        guard try CostCalculator.proposeSellingPrices(withProtected, markupPercent: 20).count == 44 else {
            throw TenderError.unreadable("Masinis antkainis pakeitė patvirtintą kainą.")
        }
        let markupTenderID = try store.createTender(title: "Agento antkainio testas")
        var proposedItem = saleMaterials[0]
        proposedItem.id = UUID().uuidString
        proposedItem.tenderID = markupTenderID
        proposedItem.unitCost = 10
        proposedItem.laborCost = 2
        proposedItem.transportCost = 3
        proposedItem.additionalCost = 4
        proposedItem.overheadCost = 5
        proposedItem.riskReserve = 6
        proposedItem.unitSellingPrice = nil
        proposedItem.sellingPriceConfirmed = false
        var confirmedItem = saleMaterials[1]
        confirmedItem.id = UUID().uuidString
        confirmedItem.tenderID = markupTenderID
        var incompleteItem = saleMaterials[2]
        incompleteItem.id = UUID().uuidString
        incompleteItem.tenderID = markupTenderID
        incompleteItem.unitSellingPrice = nil
        try store.saveMaterials([proposedItem, confirmedItem, incompleteItem], tenderID: markupTenderID)
        try store.saveMaterials([confirmedItem], tenderID: markupTenderID, confirmSellingPrices: true)
        let originalMarkupMaterials = try store.materials(for: markupTenderID)
        let markupCommand = "Pritaikyk 20 procentų antkainį."
        guard let markupAction = LocalTenderAgent.action(for: markupCommand),
              markupAction == .calculateSellingPrices, markupAction.requiresConfirmation,
              try LocalTenderAgent.markupPercent(for: "Pritaikyk 20,5% antkainį") == Decimal(string: "20.5") else {
            throw TenderError.invalidInput("Agentas neteisingai atpažino antkainio komandą.")
        }
        let markupAgent = LocalTenderAgent(store: store)
        let markupPreview = try await markupAgent.runInteractive(markupAction, tenderID: markupTenderID,
                                                                  workflow: workflow, command: markupCommand)
        guard markupPreview.markupPercent == 20,
              try store.materials(for: markupTenderID) == originalMarkupMaterials,
              try store.agentActionHistory(tenderID: markupTenderID).contains(where: {
                  $0.action == markupAction.rawValue && $0.status == "completed" && $0.input["markup_percent"] == "20"
              }) else {
            throw TenderError.unreadable("Agento peržiūra pakeitė kainas arba neišsaugojo antkainio žurnale.")
        }
        let invalidMarkupCommands = ["Pritaikyk -20% antkainį", "Pritaikyk - 20% antkainį",
                                     "Pritaikyk 20 ir 30% antkainį", "Pritaikyk 1e3% antkainį",
                                     "Pritaikyk antkainį"]
        for invalidCommand in invalidMarkupCommands {
            do {
                _ = try await markupAgent.runInteractive(markupAction, tenderID: markupTenderID,
                                                          workflow: workflow, command: invalidCommand)
                throw TenderError.unreadable("Neteisinga antkainio komanda buvo priimta: \(invalidCommand)")
            } catch TenderError.invalidInput { }
        }
        let markupEvents = try store.agentActionHistory(tenderID: markupTenderID)
        guard markupEvents.filter({ $0.action == markupAction.rawValue && $0.status == "failed" }).count == invalidMarkupCommands.count,
              try store.materials(for: markupTenderID) == originalMarkupMaterials else {
            throw TenderError.unreadable("Neteisingos komandos pakeitė kainas arba nebuvo užregistruotos.")
        }
        let approvedProposals = try CostCalculator.proposeCompleteSellingPrices(originalMarkupMaterials, markupPercent: 20)
        guard approvedProposals.count == 1, approvedProposals[0].id == proposedItem.id else {
            throw TenderError.unreadable("Nepilnas arba jau patvirtintas pozicijas pasiūlyta perskaičiuoti.")
        }
        try store.saveMaterials(approvedProposals, tenderID: markupTenderID)
        let savedMarkupMaterials = try store.materials(for: markupTenderID)
        guard let savedProposal = savedMarkupMaterials.first(where: { $0.id == proposedItem.id }),
              savedProposal.unitSellingPrice == 36, !savedProposal.sellingPriceConfirmed,
              savedMarkupMaterials.first(where: { $0.id == confirmedItem.id }) ==
                  originalMarkupMaterials.first(where: { $0.id == confirmedItem.id }) else {
            throw TenderError.unreadable("Antkainio patvirtinimas pakeitė patvirtintą kainą arba neteisingai išsaugojo pasiūlymą.")
        }
        print("GERAI: agento antkainio peržiūra kainų nekeičia, klaidos registruojamos, patvirtinta kaina apsaugota")
        print("GERAI: importuotas XLSX kainynas; 45 tikslūs SQLite atitikmenys, 5 trūkstami, suma 31912,50 EUR")
        try store.saveMaterials(saleMaterials, tenderID: tenderID)
        try store.saveMaterials(saleMaterials.filter { $0.unitSellingPrice != nil }, tenderID: tenderID, confirmSellingPrices: true)
        let partialSales = try store.materials(for: tenderID).filter { item in saleMaterials.contains { $0.id == item.id } }
        guard CostCalculator.confirmedCustomerTotal(partialSales) == nil,
              CustomerPriceMappings.suggestions(rows: rows, materials: partialSales).count == 45 else {
            throw TenderError.unreadable("Nepilna suma arba nepatvirtintos kainos pateiktos kaip patvirtintos.")
        }
        let draftTenderID = try store.createTender(title: "Juodraščio saugos testas")
        guard let draftTender = store.tenders.first(where: { $0.id == draftTenderID }) else {
            throw TenderError.database("Nerastas juodraščio konkursas.")
        }
        let draftDocument = try store.importDocument(tenderID: draftTenderID, sourceURL: excel, pages: [], status: .ready)
        let draftMaterials = partialSales.map { item -> TenderMaterial in
            var copy = item
            copy.id = UUID().uuidString
            copy.tenderID = draftTenderID
            return copy
        }
        try store.saveMaterials(draftMaterials, tenderID: draftTenderID)
        try store.saveMaterials(draftMaterials.filter { $0.unitSellingPrice != nil }, tenderID: draftTenderID, confirmSellingPrices: true)
        let draftAction = try store.startAgentAction(action: LocalTenderAction.detectMissingInformation.rawValue, tenderID: draftTenderID)
        try store.finishAgentAction(id: draftAction, status: "completed", result: "Sintetinis žurnalo įrašas")
        let package = try DraftProposalPackage.createLogged(store: store, tender: draftTender, in: directory)
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: package.path))
        guard names.contains("01_Originalai"), names.contains("02_Konkurso_analize"),
              names.contains("03_Vidine_samata"), names.contains("04_Uzpildytos_formos"),
              names.contains("05_Kvalifikacijos_dokumentai"), names.contains("06_Pasiulymas_uzsakovui"),
              names.contains("07_Trukstami_duomenys") else {
            throw TenderError.unreadable("Juodraščio aplankų struktūra nepilna.")
        }
        let missingDraft = try String(contentsOf: package.appendingPathComponent("07_Trukstami_duomenys/Patikros.txt"), encoding: .utf8)
        let clientFolder = package.appendingPathComponent("06_Pasiulymas_uzsakovui", isDirectory: true)
        let internalDraft = try String(contentsOf: package.appendingPathComponent("03_Vidine_samata/Vidine_samata.txt"), encoding: .utf8)
        let actionLog = try String(contentsOf: package.appendingPathComponent("02_Konkurso_analize/Agento_veiksmai.txt"), encoding: .utf8)
        let originalsFolder = package.appendingPathComponent("01_Originalai", isDirectory: true)
        let originalCopies = try FileManager.default.contentsOfDirectory(at: originalsFolder, includingPropertiesForKeys: nil)
        let packagePermissions = try FileManager.default.attributesOfItem(atPath: package.path)[.posixPermissions] as? NSNumber
        guard missingDraft.contains("(5)"), missingDraft.contains("JUODRAŠTIS"),
              missingDraft.contains("Duomenys be susieto įkelto dokumento (50)"),
              try FileManager.default.contentsOfDirectory(atPath: clientFolder.path) == ["SKAITYKITE.txt"],
              packagePermissions?.intValue == 0o700,
              internalDraft.contains("Savikaina:"), actionLog.contains("Sintetinis žurnalo įrašas"),
              try store.agentActionHistory(tenderID: draftTenderID).contains(where: {
                  $0.action == LocalTenderAction.generateProposalPackage.rawValue && $0.status == "completed"
              }),
              originalCopies.count == 1, try Data(contentsOf: originalCopies[0]) == originalExcel,
              try Data(contentsOf: excel) == originalExcel else {
            throw TenderError.unreadable("Juodraštyje neatskirta savikaina, neteisingai nurodyti trūkumai arba pakeistas originalas.")
        }
        let storedOriginal = store.documentURL(draftDocument)
        try Data("pakeistas".utf8).write(to: storedOriginal)
        var tamperingRejected = false
        do { _ = try DraftProposalPackage.createLogged(store: store, tender: draftTender, in: directory) }
        catch TenderError.unreadable { tamperingRejected = true }
        try originalExcel.write(to: storedOriginal)
        let temporaryPackages = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(".KonkursuAI-") }
        guard tamperingRejected, temporaryPackages.isEmpty,
              try store.agentActionHistory(tenderID: draftTenderID).contains(where: {
                  $0.action == LocalTenderAction.generateProposalPackage.rawValue && $0.status == "failed"
              }) else {
            throw TenderError.unreadable("Juodraščio eksportas neaptiko pakeisto šaltinio arba paliko dalinį paketą.")
        }
        var completedDraftItems = draftMaterials.filter { $0.unitSellingPrice == nil }
        for index in completedDraftItems.indices {
            completedDraftItems[index].unitCost = 100
            completedDraftItems[index].unitSellingPrice = 120
        }
        try store.saveMaterials(completedDraftItems, tenderID: draftTenderID, confirmSellingPrices: true)
        let completeDraft = try DraftProposalPackage.create(store: store, tender: draftTender, in: directory)
        let completeDraftReport = try String(contentsOf: completeDraft.appendingPathComponent("07_Trukstami_duomenys/Patikros.txt"), encoding: .utf8)
        let completeClient = completeDraft.appendingPathComponent("06_Pasiulymas_uzsakovui", isDirectory: true)
        guard completeDraftReport.contains("valiutos (0)"), completeDraftReport.contains("JUODRAŠTIS"),
              try FileManager.default.contentsOfDirectory(atPath: completeClient.path) == ["SKAITYKITE.txt"] else {
            throw TenderError.unreadable("Visos kainos palaikytos leidimu eksportuoti galutinį pasiūlymą.")
        }
        print("GERAI: 45/50 kainų juodraštyje pažymėti 5 trūkumai, savikaina atskirta, originalo kontrolinė suma patikrinta")
        let agent = LocalTenderAgent(store: store)
        guard let missingAction = LocalTenderAgent.action(for: "Surask visas trūkstamas kainas."),
              let compareAction = LocalTenderAgent.action(for: "Palygink visų tiekėjų pasiūlymus."),
              LocalTenderAgent.action(for: "Ištrink visus duomenis") == nil,
              !missingAction.requiresConfirmation, !compareAction.requiresConfirmation else {
            throw TenderError.invalidInput("Agentas neteisingai atpažino leistinus veiksmus.")
        }
        let missingReport = try agent.run(missingAction, tenderID: tenderID)
        let comparisonReport = try agent.run(compareAction, tenderID: tenderID)
        let events = try store.agentActionHistory(tenderID: tenderID)
        guard missingReport.contains("Medžiaga 50"), comparisonReport.contains("Sintetinis tiekėjas"),
              Set(events.map(\.action)) == Set([missingAction.rawValue, compareAction.rawValue, LocalTenderAction.calculateEstimate.rawValue]),
              events.allSatisfy({ $0.status == "completed" && $0.result != nil }),
              try store.materials(for: tenderID).filter({ item in saleMaterials.contains { $0.id == item.id } }) == partialSales else {
            throw TenderError.unreadable("Agentas nepateikė kainų duomenų, neišsaugojo žurnalo arba pakeitė pozicijas.")
        }
        guard let versionAction = LocalTenderAgent.action(for: "Kas pasikeitė naujuose dokumentuose?"),
              versionAction == .compareDocumentVersions else {
            throw TenderError.invalidInput("Agentas neatpažino versijų palyginimo komandos.")
        }
        let versionReport = try agent.run(versionAction, tenderID: tenderID)
        guard versionReport.contains("versijos.csv"), versionReport.contains("ABC-42"),
              versionReport.contains("XYZ-99"),
              let stillConfirmed = try store.fields(forTenderID: tenderID).first(where: { $0.key == lockedVersionField.key }),
              stillConfirmed.status == .confirmed, stillConfirmed.value == "ABC-42",
              try store.agentActionHistory(tenderID: tenderID).contains(where: {
                  $0.action == versionAction.rawValue && $0.status == "completed"
              }) else {
            throw TenderError.unreadable("Versijų palyginimas nepateikė skirtumų arba pakeitė patvirtintus duomenis.")
        }
        guard let previewAction = LocalTenderAgent.action(for: "Užpildyk Excel dokumentą"),
              previewAction == .prepareExcel, previewAction.requiresConfirmation else {
            throw TenderError.invalidInput("Agento Excel peržiūros veiksmas neteisingas.")
        }
        let agentPreview = try await agent.runInteractive(previewAction, tenderID: tenderID, workflow: workflow)
        guard agentPreview.openFormPreview,
              try store.agentActionHistory(tenderID: tenderID).contains(where: {
                  $0.action == previewAction.rawValue && $0.status == "completed"
              }) else {
            throw TenderError.unreadable("Agento dokumentų peržiūros veiksmas neįrašytas.")
        }
        guard let packageAction = LocalTenderAgent.action(for: "Paruošk pasiūlymą užsakovui."),
              packageAction == .generateProposalPackage, packageAction.requiresConfirmation else {
            throw TenderError.invalidInput("Agentas neatpažino juodraščio paketo patvirtinimo.")
        }
        let packagePreview = try await agent.runInteractive(packageAction, tenderID: tenderID, workflow: workflow)
        guard packagePreview.openDraftPackage, !packagePreview.openFormPreview,
              try store.agentActionHistory(tenderID: tenderID).contains(where: {
                  $0.action == packageAction.rawValue && $0.status == "completed"
              }) else {
            throw TenderError.unreadable("Agento juodraščio patvirtinimo užklausa neįrašyta.")
        }
        print("GERAI: agentas pateikė trūkstamas kainas, palygino tiekėjus ir įrašė veiksmų žurnalą nekeisdamas pozicijų")
        var missingSales = partialSales.filter { $0.unitSellingPrice == nil }
        for index in missingSales.indices {
            missingSales[index].unitCost = 100
            missingSales[index].unitSellingPrice = try CostCalculator.sellingPrice(unitCost: 100, markupPercent: 20)
        }
        try store.saveMaterials(missingSales, tenderID: tenderID, confirmSellingPrices: true)
        let completedSales = try store.materials(for: tenderID).filter { item in saleMaterials.contains { $0.id == item.id } }
        guard completedSales.count == 50,
              let customerTotal = CostCalculator.confirmedCustomerTotal(completedSales),
              customerTotal.currency == "EUR",
              customerTotal.net == Decimal(string: "67095.00"),
              customerTotal.vat == Decimal(string: "14090.04"),
              customerTotal.total == Decimal(string: "81185.04") else {
            throw TenderError.unreadable("Nepavyko apskaičiuoti 50 patvirtintų pardavimo kainų.")
        }
        var noVAT = completedSales
        noVAT[0].vatRate = nil
        guard let withoutVAT = CostCalculator.confirmedCustomerTotal(noVAT),
              withoutVAT.net == customerTotal.net, withoutVAT.vat == nil, withoutVAT.total == nil,
              CostCalculator.confirmedCustomerTotal([]) == nil else {
            throw TenderError.unreadable("Nežinomas PVM arba tuščias pozicijų sąrašas palaikytas galutine suma.")
        }
        let completeMappings = CustomerPriceMappings.suggestions(rows: rows, materials: completedSales)
        guard completeMappings.count == 50 else {
            throw TenderError.unreadable("Ne visos patvirtintos pardavimo kainos susietos su Excel.")
        }
        let completeExcel = file("Pardavimo_kainos_50.xlsx")
        _ = try DocumentFiller.fillExcel(source: excel, destination: completeExcel, mappings: completeMappings)
        guard try DocumentFiller.excelTableRows(at: completeExcel).filter({ !$0.price.isEmpty }).count == 50 else {
            throw TenderError.unreadable("Į Excel kopiją įrašytos ne visos pardavimo kainos.")
        }
        print("GERAI: 45/50 patvirtintų kainų sumos nėra; papildžius 5 kainas, 50 pardavimo kainų įrašytos į kopiją; be PVM 67095,00, PVM 14090,04, su PVM 81185,04 EUR")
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
        let netText = "\(NSDecimalNumber(decimal: customerTotal.net).stringValue) EUR be PVM"
        _ = try DocumentFiller.fillWord(source: word, destination: file("Pardavimo_kainos_50.docx"), values: [
            "company_name": savedCompany.name, "offer_total": netText
        ])
        _ = try DocumentFiller.fillWord(source: word, destination: file("Pasiulymo_forma_uzpildyta.docx"), values: [
            "company_name": savedCompany.name, "offer_total": "JUODRAŠTIS – suma nenurodyta, trūksta 5 kainų"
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
        let pdfTemplateURL = file("Konkursas.pdf")
        _ = try DocumentFiller.fillPDF(source: pdfTemplateURL, destination: file("Kiekio_pokycio_juodrastis.pdf"),
                                      values: [:], positioned: [
                                        PDFPositionedText(page: 1, bounds: CGRect(x: 50, y: 600, width: 250, height: 25),
                                                          value: changedTotalText)
                                      ])
        guard PDFDocument(url: file("Kiekio_pokycio_juodrastis.pdf"))?.page(at: 0)?.annotations.contains(where: {
            $0.contents == changedTotalText
        }) == true else {
            throw TenderError.unreadable("Atnaujinta pardavimo suma nerasta pakartotinai atidarytame PDF.")
        }
        print("GERAI: po kiekio patvirtinimo į Excel, Word ir PDF kopijas įrašytos patvirtintos 150 × 12 EUR reikšmės")
        let pdfHash = try TemplateMappings.fingerprint(pdfTemplateURL)
        let pdfMapping = ApprovedTemplateMapping(target: "company", key: "company_name",
                                                  worksheet: "", valueType: .text)
        try TemplateMappings.save([pdfMapping], fileType: "pdf", fingerprint: pdfHash,
                                  allowedKeys: ["company_name"], store: store)
        guard let restoredPDF = try TemplateMappings.load(fileType: "pdf", fingerprint: pdfHash,
                                                           allowedKeys: ["company_name"], store: reopenedMappingStore),
              restoredPDF == [pdfMapping] else {
            throw TenderError.unreadable("Nepavyko atkurti PDF šablono susiejimo.")
        }
        let restoredPDFURL = file("Atkurto_sablono_perziura.pdf")
        _ = try DocumentFiller.fillPDF(source: pdfTemplateURL, destination: restoredPDFURL,
                                       values: [restoredPDF[0].target: currentValue])
        guard PDFDocument(url: restoredPDFURL)?.page(at: 0)?.annotations.contains(where: {
            $0.widgetStringValue == currentValue
        }) == true else {
            throw TenderError.unreadable("Atkurtas PDF susiejimas neužpildė formos kopijos.")
        }
        print("GERAI: išsaugoti ir atkurti Excel, Word bei PDF šablonų susiejimai, kopijose panaudotos dabartinės reikšmės")
        let positioned = PDFPositionedText(page: 1, bounds: CGRect(x: 50, y: 600, width: 250, height: 25), value: "JUODRAŠTIS – trūksta 5 kainų")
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
        let fullPosition = PDFPositionedText(page: 1, bounds: CGRect(x: 50, y: 600, width: 250, height: 25), value: netText)
        _ = try DocumentFiller.fillPDF(source: file("Konkursas.pdf"), destination: file("Pardavimo_kainos_50.pdf"),
                                       values: ["company": savedCompany.name], positioned: [fullPosition])
        guard PDFDocument(url: file("Pardavimo_kainos_50.pdf"))?.page(at: 0)?.annotations.contains(where: { $0.contents == netText }) == true else {
            throw TenderError.database("Pakartotinai atidarytame PDF nerasta patvirtintų kainų sumos.")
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
