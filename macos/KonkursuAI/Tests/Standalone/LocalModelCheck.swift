import Foundation

extension Bundle {
    static var module: Bundle { .main }
}

@main
@MainActor
struct LocalModelCheck {
    static func main() async {
        do {
            guard (3...4).contains(CommandLine.arguments.count) else {
                throw TenderError.invalidInput("Nurodykite llama-cli, GGUF modelio ir pasirinktinai testinio PDF kelius.")
            }
            let client = LocalModelClient(executablePath: CommandLine.arguments[1], modelPath: CommandLine.arguments[2])
            print(try client.testModel())
            let priceItem = PriceItem(id: "test-item", supplier: "Sintetinis tiekėjas", code: "W123",
                                      name: "Akmens vatos plokštė 10 cm", specification: "lambda 0.035",
                                      unit: "m2", currency: "EUR", unitPrice: 12, validUntil: nil, version: 1)
            let suggestions = try client.suggestPriceCandidates(name: "Mineralinė akmens vata 100 mm",
                                                                 specification: "lambda 0.035",
                                                                 unit: "m2", items: [priceItem])
            guard suggestions.map(\.id) == [priceItem.id],
                  let verified = try PriceComparison.candidate(for: priceItem,
                      name: "Mineralinė akmens vata 100 mm", specification: "lambda 0.035",
                      unit: "m2", suggestedByModel: true),
                  verified.status == .possible, verified.canSelect else {
                throw TenderError.invalidModel("Vietinis modelis nepasiūlė patikrinamo sintetinio kainyno kandidato.")
            }
            print("Vietinis AI pasiūlė akmens vatos kainyno kandidatą; 100 mm ir 10 cm patikrinti atskirai.")
            if CommandLine.arguments.count == 4 {
                let url = URL(fileURLWithPath: CommandLine.arguments[3])
                let pages = try DocumentProcessor.read(url)
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("KonkursuAI-model-test-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: root) }
                setenv("KONKURSUAI_DATA_DIR", root.path, 1)
                let store = try TenderStore(databaseURL: root.appendingPathComponent("test.sqlite3"))
                let tenderID = try store.createTender(title: "Sintetinis AI bandymas")
                let document = try store.importDocument(tenderID: tenderID, sourceURL: url, pages: pages, status: .ready)
                guard let field = try store.fields(forTenderID: tenderID).first(where: { $0.key == "pirkimo_numeris" }) else {
                    throw TenderError.database("Nerastas konkurso numerio laukas.")
                }
                let results = try client.extractFields(document: document, pages: pages, fields: [field])
                guard results.contains(where: { result in
                    result.key == field.key && result.candidates.contains(where: { candidate in
                        candidate.value == "KAI-2026" && !candidate.quote.isEmpty && pages.contains {
                            $0.location == candidate.location && $0.text.contains(candidate.quote)
                        }
                    })
                }) else {
                    throw TenderError.invalidModel("Nepavyko iš PDF ištraukti KAI-2026 su tikslia šaltinio citata.")
                }
                try store.saveSuggestions(results, tenderID: tenderID)
                guard let saved = try store.fields(forTenderID: tenderID).first(where: { $0.key == field.key }),
                      saved.value == "KAI-2026", saved.status == .suggested, saved.source?.documentID == document.id else {
                    throw TenderError.invalidModel("Modelio rezultatas neatitiko patikros arba neišsaugotas su PDF šaltiniu.")
                }
                print("Iš PDF ištrauktas ir su patikrinta šaltinio citata išsaugotas konkurso numeris KAI-2026.")
                let materialText = "Pozicija 1: Varinis kabelis 3 x 2,5 mm², kiekis 4 m."
                let materialURL = root.appendingPathComponent("medziaga.csv")
                try materialText.write(to: materialURL, atomically: true, encoding: .utf8)
                let materialPage = SourcePage(locationType: "row", location: "Eilutė 1", text: materialText)
                let materialDocument = try store.importDocument(tenderID: tenderID, sourceURL: materialURL,
                    pages: [materialPage], status: .ready)
                let candidates = try client.extractMaterials(document: materialDocument, pages: [materialPage])
                try store.saveMaterialSuggestions(candidates, documentID: materialDocument.id)
                let savedMaterials = try store.materials(for: tenderID)
                guard savedMaterials.contains(where: {
                    $0.name.localizedCaseInsensitiveContains("kabelis")
                        && $0.quantity == "4" && $0.unit == "m"
                        && $0.source?.documentID == materialDocument.id
                }) else {
                    throw TenderError.invalidModel("Nepavyko ištraukti kabelio kiekio ir vieneto su patikrinta citata. Pasiūlyta: \(candidates); išsaugota: \(savedMaterials)")
                }
                print("Iš sintetinio dokumento ištrauktas kabelis, kiekis ir vienetas išsaugoti su citata.")
                if ProcessInfo.processInfo.environment["KONKURSUAI_TEST_PREPARATION"] == "1" {
                    try store.saveSetting(key: "llama_cli_path", value: CommandLine.arguments[1])
                    try store.saveSetting(key: "gguf_model_path", value: CommandLine.arguments[2])
                    let incomplete = TenderMaterial(
                        id: UUID().uuidString, tenderID: tenderID, lot: nil, position: nil,
                        name: "Sintetinė pozicija be kiekio", specification: "", quantity: nil, unit: nil,
                        unitCost: nil, currency: nil, vatRate: nil, status: .suggested, source: nil
                    )
                    let wool = TenderMaterial(
                        id: UUID().uuidString, tenderID: tenderID, lot: nil, position: "2",
                        name: "Mineralinė akmens vata 100 mm", specification: "lambda 0.035",
                        quantity: "1", unit: "m2", unitCost: nil, currency: nil, vatRate: nil,
                        status: .confirmed, source: nil
                    )
                    try store.saveMaterials([incomplete, wool], tenderID: tenderID)
                    try store.loadPriceList([priceItem])
                    let workflow = TenderWorkflow(store: store)
                    let preparation = try await LocalTenderAgent(store: store).runInteractive(
                        .extractQuantities, tenderID: tenderID, workflow: workflow, command: "Surask kiekius")
                    guard let persistedWool = try store.materials(for: tenderID).first(where: { $0.id == wool.id }),
                          persistedWool.unitCost == nil, persistedWool.currency == nil, !persistedWool.sellingPriceConfirmed,
                          let matches = store.priceCandidates(for: persistedWool),
                          matches.items.contains(where: { $0.id == priceItem.id }),
                          matches.modelIDs.contains(priceItem.id),
                          preparation.message.contains(incomplete.name),
                          try store.agentActionHistory(tenderID: tenderID).contains(where: {
                              $0.action == LocalTenderAction.extractQuantities.rawValue && $0.status == "partial"
                          }) else {
                        throw TenderError.invalidModel("Bendra analizė neišsaugojo saugaus AI pasiūlymo arba nutylėjo trūkstamą vienetą.")
                    }
                    var changed = persistedWool
                    changed.specification = "lambda 0.100"
                    guard store.priceCandidates(for: changed) == nil else {
                        throw TenderError.invalidModel("Pakeitus poziciją pateiktas pasenęs kainyno pasiūlymas.")
                    }
                    guard preparation.message.contains("Paruoštų analizei dokumentų: 2"),
                          preparation.message.contains("Vidinė sąmata nebaigta"),
                          preparation.message.contains("kiekį"),
                          workflow.preparationProgress?.stage == .partial else {
                        throw TenderError.invalidModel("Nesant kiekio nepratęsta dokumentų peržiūros eiga arba neparodyta sąmatos klaida.")
                    }
                    print("Tikra AI eiga tęsė nepriklausomus etapus, o trūkstamą kiekį aiškiai pažymėjo.")
                    print("Bendra analizė pasiūlė AI kainyno kandidatą, neįrašė kainos ar nežinomos valiutos ir atmetė pasenusį pasiūlymą.")
                }
            }
        } catch {
            FileHandle.standardError.write(Data("AI testas nepavyko: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
