import CryptoKit
import Foundation

enum DraftProposalPackage {
    @MainActor
    static func createLogged(store: TenderStore, tender: TenderRecord, in parent: URL) throws -> URL {
        let eventID = try store.startAgentAction(action: LocalTenderAction.generateProposalPackage.rawValue,
                                                 tenderID: tender.id)
        let destination: URL
        do {
            destination = try create(store: store, tender: tender, in: parent)
        } catch {
            let original = error
            do { try store.finishAgentAction(id: eventID, status: "failed", result: original.localizedDescription) }
            catch {
                throw TenderError.database("Juodraščio sukurti nepavyko: \(original.localizedDescription). Nepavyko išsaugoti klaidos žurnale: \(error.localizedDescription)")
            }
            throw original
        }
        do {
            try store.finishAgentAction(id: eventID, status: "completed",
                                        result: "Sukurtas vidinis juodraštis, ne galutinis pasiūlymas: \(destination.path)")
        } catch {
            throw TenderError.database("Juodraštis sukurtas: \(destination.path), tačiau nepavyko išsaugoti veiksmo žurnale: \(error.localizedDescription)")
        }
        return destination
    }

    @MainActor
    static func create(store: TenderStore, tender: TenderRecord, in parent: URL) throws -> URL {
        let documents = try store.documents(for: tender.id)
        let fields = try store.fields(forTenderID: tender.id)
        let materials = try store.materials(for: tender.id)
        let requirements = try store.requirements(for: tender.id)
        let actions = try store.agentActionHistory(tenderID: tender.id)
        let manager = FileManager.default
        let id = UUID().uuidString
        let staging = parent.appendingPathComponent(".KonkursuAI-\(id)", isDirectory: true)
        let destination = parent.appendingPathComponent("KonkursuAI-JUODRASTIS-\(id)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        do {
            let names = ["01_Originalai", "02_Konkurso_analize", "03_Vidine_samata",
                         "04_Uzpildytos_formos", "05_Kvalifikacijos_dokumentai",
                         "06_Pasiulymas_uzsakovui", "07_Trukstami_duomenys"]
            for name in names {
                try manager.createDirectory(at: staging.appendingPathComponent(name, isDirectory: true),
                                            withIntermediateDirectories: false)
            }
            func write(_ text: String, _ path: String) throws {
                try text.write(to: staging.appendingPathComponent(path), atomically: true, encoding: .utf8)
            }
            let warning = "JUODRAŠTIS – NE PATEIKIMUI. Turinys nepatikrintas, galutinis pasiūlymas neparuoštas.\n"
            try write(warning + "Visame pakete gali būti konfidencialių vidinių duomenų. Neperduokite jo užsakovui.\n", "SKAITYKITE.txt")
            for (index, document) in documents.enumerated() {
                let source = store.documentURL(document).standardizedFileURL.resolvingSymlinksInPath()
                let root = AppPaths.documents.standardizedFileURL.resolvingSymlinksInPath().path + "/"
                guard source.path.hasPrefix(root) else {
                    throw TenderError.invalidInput("Dokumento „\(document.filename)“ kelias yra už dokumentų saugyklos.")
                }
                let content = try Data(contentsOf: source, options: [.mappedIfSafe])
                let hash = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
                guard hash == document.contentHash else {
                    throw TenderError.unreadable("Dokumento „\(document.filename)“ turinys skiriasi nuo importuoto originalo.")
                }
                let filename = URL(fileURLWithPath: document.filename).lastPathComponent
                guard !filename.isEmpty, filename != ".", filename != ".." else {
                    throw TenderError.invalidInput("Netinkamas originalaus dokumento pavadinimas.")
                }
                let target = staging.appendingPathComponent("01_Originalai/\(index + 1)-v\(document.version)-\(filename)")
                try content.write(to: target, options: .withoutOverwriting)
            }
            func status(_ value: ReviewStatus) -> String {
                switch value {
                case .suggested: "pasiūlyta"
                case .confirmed: "patvirtinta"
                case .missing: "trūksta"
                case .conflict: "konfliktas"
                case .unreadable: "neperskaityta"
                case .rejected: "atmesta"
                case .processing: "apdorojama"
                case .ready: "paruošta"
                }
            }
            let fieldLines = fields.map { field in
                let source = field.source.map { "\($0.filename), \($0.location)" } ?? "šaltinis nenurodytas"
                return "\(field.label): \(field.value ?? "nežinoma") | būsena: \(status(field.status)) | \(source)"
            }
            let requirementLines = requirements.map {
                "\($0.title) | peržiūros būsena: \(status($0.status)) | \($0.source.filename), \($0.source.location)"
            }
            try write(warning + "Konkursas: \(tender.title)\n\nLaukai:\n"
                      + fieldLines.joined(separator: "\n") + "\n\nReikalavimai:\n"
                      + requirementLines.joined(separator: "\n") + "\n",
                      "02_Konkurso_analize/Analize.txt")
            let actionLines = actions.map { event in
                let action = LocalTenderAction(rawValue: event.action)?.description ?? event.action
                let state = event.status == "completed" ? "baigta" : event.status == "partial" ? "dalinė" : event.status == "failed" ? "klaida" : "vykdoma"
                let input = event.input.keys.sorted().map { "\($0): \(event.input[$0] ?? "")" }.joined(separator: ", ")
                return "\(event.createdAt) | \(action) | \(state)\(input.isEmpty ? "" : " | \(input)")\n\(event.result ?? "Rezultato dar nėra.")"
            }
            try write(warning + "VIDINIS AGENTO ŽURNALAS (būsena paketo kūrimo metu).\n\n"
                      + (actionLines.isEmpty ? "Užregistruotų veiksmų nėra." : actionLines.joined(separator: "\n\n"))
                      + "\n", "02_Konkurso_analize/Agento_veiksmai.txt")
            func amount(_ value: Decimal?) -> String {
                value.map { NSDecimalNumber(decimal: $0).stringValue } ?? "nežinoma"
            }
            let materialLines = materials.map { item in
                """
                \(item.position ?? "–") | \(item.name) | kiekis: \(item.quantity ?? "nežinomas") \(item.unit ?? "")
                Savikaina: \(amount(item.unitCost)); darbas: \(amount(item.laborCost)); transportas: \(amount(item.transportCost)); papildomos: \(amount(item.additionalCost)); pridėtinės: \(amount(item.overheadCost)); rizika: \(amount(item.riskReserve)); antkainis %: \(amount(item.markupPercent)).
                Pardavimo kaina: \(amount(item.unitSellingPrice)) \(item.currency ?? "valiuta nežinoma"); patvirtinta: \(item.sellingPriceConfirmed ? "taip" : "ne"); PVM %: \(amount(item.vatRate)).
                """
            }
            try write(warning + "VIDINĖ INFORMACIJA – NEPERDUOTI UŽSAKOVUI.\n\n"
                      + materialLines.joined(separator: "\n\n") + "\n",
                      "03_Vidine_samata/Vidine_samata.txt")
            let missingPrices = materials.filter {
                $0.status != .confirmed || !$0.sellingPriceConfirmed || $0.unitSellingPrice == nil
                    || ($0.quantity.flatMap(CostCalculator.parseDecimal).map { $0 <= 0 } ?? true)
                    || ($0.currency?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            }
            let conflicts = fields.filter { $0.status == .conflict }
            let unreviewedFields = fields.filter {
                $0.status != .confirmed || ($0.value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            }
            let missingText = missingPrices.map { "\($0.position ?? "–") | \($0.name)" }.joined(separator: "\n")
            let conflictText = conflicts.map(\.label).joined(separator: "\n")
            let latestDocuments = Dictionary(grouping: documents, by: \.filename).values.compactMap {
                $0.max(by: { $0.version < $1.version })
            }
            let latestIDs = Set(latestDocuments.map(\.id))
            let documentIDs = Set(documents.map(\.id))
            let olderIDs = documentIDs.subtracting(latestIDs)
            func hasDocument(_ source: Evidence?) -> Bool {
                guard let id = source?.documentID else { return false }
                return documentIDs.contains(id)
            }
            let unlinkedFields = fields.filter {
                $0.status != .rejected && $0.value != nil && !hasDocument($0.source)
            }.map { "Laukas „\($0.label)“" }
            let unlinkedMaterials = materials.filter {
                $0.status != .rejected && !hasDocument($0.source)
            }.map { "Pozicija „\($0.name)“" }
            let unlinkedRequirements = requirements.filter {
                $0.status != .rejected && !hasDocument($0.source)
            }.map { "Reikalavimas „\($0.title)“" }
            let unlinkedLines = (unlinkedFields + unlinkedMaterials + unlinkedRequirements).sorted()
            let unreadyDocuments = latestDocuments.filter { $0.status != .ready }
                .sorted { $0.filename < $1.filename }
            func sourceLabel(_ evidence: Evidence) -> String {
                "\(evidence.filename), v\(evidence.version.map(String.init) ?? "?"), \(evidence.location)"
            }
            let staleFields = fields.compactMap { field -> String? in
                guard field.status != .rejected, let source = field.source,
                      source.documentID.map(olderIDs.contains) == true else { return nil }
                return "Laukas „\(field.label)“ | \(sourceLabel(source))"
            }
            let staleMaterials = materials.compactMap { item -> String? in
                guard item.status != .rejected, let source = item.source,
                      source.documentID.map(olderIDs.contains) == true else { return nil }
                return "Pozicija „\(item.name)“ | \(sourceLabel(source))"
            }
            let staleRequirements = requirements.filter {
                $0.status != .rejected && $0.source.documentID.map(olderIDs.contains) == true
            }.map { "Reikalavimas „\($0.title)“ | \(sourceLabel($0.source))" }
            let staleLines = (staleFields + staleMaterials + staleRequirements).sorted()
            let materialChanges = MaterialVersionChange.find(documents: documents, materials: materials)
            let changeLines = materialChanges.map {
                "\($0.new.source?.filename ?? "Dokumentas nežinomas") | pozicija \($0.old.position ?? "–") | \($0.old.name) | kiekis: \($0.old.quantity ?? "nežinomas") → \($0.new.quantity ?? "nežinomas") | specifikacija: \($0.old.specification) → \($0.new.specification)"
            }
            let requirementChanges = RequirementVersionChange.find(documents: documents, requirements: requirements)
            let requirementChangeLines = requirementChanges.map {
                "\($0.document.filename), v\($0.document.version) | \($0.kind == .added ? "galimai naujas" : "naujoje versijoje nerastas") | \($0.requirement.title)"
            }
            let fieldChanges = FieldVersionChange.find(fields: fields, documents: documents,
                                                        history: try store.fieldHistories(for: tender.id))
            let fieldChangeLines = fieldChanges.map {
                "\($0.current.evidence.filename) | \($0.field.label) | \($0.previous.value) → \($0.current.value)"
            }
            try write(warning
                      + "Pozicijos be patvirtintos pardavimo kainos, kiekio arba valiutos (\(missingPrices.count)):\n\(missingText)\n"
                      + "\nKonfliktuojantys laukai (\(conflicts.count)):\n\(conflictText)\n"
                      + "\nNeužpildyti arba nepatvirtinti laukai (\(unreviewedFields.count)):\n"
                      + unreviewedFields.map(\.label).joined(separator: "\n") + "\n"
                      + "\nNeparuoštos naujausios dokumentų versijos (\(unreadyDocuments.count)):\n"
                      + unreadyDocuments.map { "\($0.filename), v\($0.version)" }.joined(separator: "\n") + "\n"
                      + "\nSenesniais šaltiniais pagrįsti duomenys (\(staleLines.count)):\n"
                      + staleLines.joined(separator: "\n") + "\n"
                      + "\nDuomenys be susieto įkelto dokumento (\(unlinkedLines.count)); ranka įvestų duomenų kilmę taip pat reikia patikrinti:\n"
                      + unlinkedLines.joined(separator: "\n") + "\n"
                      + "\nPeržiūrėtini medžiagų pokyčiai (\(materialChanges.count)):\n"
                      + changeLines.joined(separator: "\n") + "\n"
                      + "\nAptikti laukų pokyčiai (\(fieldChanges.count)):\n"
                      + fieldChangeLines.joined(separator: "\n") + "\n"
                      + "\nGalimi reikalavimų pokyčiai (\(requirementChanges.count)); jų nebuvimas naujoje ištraukoje neįrodo pašalinimo:\n"
                      + requirementChangeLines.joined(separator: "\n") + "\n"
                      + "\nFormų užpildymas, įmonės atitiktis, dokumentų galiojimas ir sumų sutapimas automatiškai nepatikrinti.\n",
                      "07_Trukstami_duomenys/Patikros.txt")
            try write(warning + "Užsakovo dokumentai automatiškai nesukuriami. Kopijas užpildykite ir patikrinkite atskirai.\n",
                      "04_Uzpildytos_formos/SKAITYKITE.txt")
            try write(warning + "Kvalifikacijos dokumentai automatiškai neparenkami ir jų galiojimas netikrinamas.\n",
                      "05_Kvalifikacijos_dokumentai/SKAITYKITE.txt")
            try write(warning + "Galutinio pasiūlymo eksporto nėra. Į šį aplanką niekas automatiškai neįdedama.\n",
                      "06_Pasiulymas_uzsakovui/SKAITYKITE.txt")
            try manager.moveItem(at: staging, to: destination)
            return destination
        } catch {
            let original = error
            do { try manager.removeItem(at: staging) }
            catch {
                throw TenderError.unreadable("Paketo sukurti nepavyko: \(original.localizedDescription). Nepavyko pašalinti laikino aplanko \(staging.path): \(error.localizedDescription)")
            }
            throw original
        }
    }
}
