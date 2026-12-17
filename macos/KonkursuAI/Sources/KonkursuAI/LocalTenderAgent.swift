import Foundation

enum LocalTenderAction: String, CaseIterable {
    case analyzeTender
    case extractMaterials
    case extractQuantities
    case extractRequirements
    case extractTenderFields
    case prepareExcel
    case prepareWord
    case preparePDF
    case prepareFormsPreview
    case detectMissingInformation
    case compareSupplierPrices
    case compareDocumentVersions
    case calculateEstimate
    case generateProposalPackage
    case calculateSellingPrices
    case checkCompanyCompliance
    case createTasks

    var description: String {
        switch self {
        case .analyzeTender: "Išanalizuoti įkeltą konkursą."
        case .extractMaterials: "Išanalizuoti konkursą ir ištraukti medžiagas."
        case .extractQuantities: "Išanalizuoti konkursą ir pasiūlyti pozicijų kiekius."
        case .extractRequirements: "Išanalizuoti konkursą ir pasiūlyti reikalavimus su šaltiniais."
        case .extractTenderFields: "Išanalizuoti konkursą ir pasiūlyti laukų reikšmes su šaltiniais."
        case .prepareExcel: "Atverti Excel kopijos pildymo peržiūrą."
        case .prepareWord: "Atverti Word kopijos pildymo peržiūrą."
        case .preparePDF: "Atverti PDF kopijos pildymo peržiūrą."
        case .prepareFormsPreview: "Atverti dokumentų kopijų pildymo peržiūrą."
        case .detectMissingInformation: "Surasti pozicijas be patvirtintos pardavimo kainos."
        case .compareSupplierPrices: "Palyginti vietinių tiekėjų kainyno kandidatus."
        case .compareDocumentVersions: "Palyginti paskutinių dokumentų versijų teksto eilutes."
        case .calculateEstimate: "Apskaičiuoti patvirtintų pozicijų sumą ir planuojamą pelną po rezervo."
        case .generateProposalPackage: "Atverti vidinio pasiūlymo paketo juodraščio patvirtinimą."
        case .calculateSellingPrices: "Parengti antkainio pasiūlymų peržiūrą."
        case .checkCompanyCompliance: "Palyginti reikalavimus su nepatvirtintais įmonės profilio duomenimis."
        case .createTasks: "Parengti užduočių pagal reikalavimus peržiūrą."
        }
    }

    var inputSchema: String {
        self == .calculateSellingPrices
            ? #"{"type":"object","properties":{"markup_percent":{"type":"string"}},"required":["markup_percent"],"additionalProperties":false}"#
            : #"{"type":"object","properties":{},"additionalProperties":false}"#
    }
    var resultSchema: String { #"{"type":"object","properties":{"message":{"type":"string"}},"required":["message"],"additionalProperties":false}"# }
    var requiresConfirmation: Bool {
        switch self {
        case .prepareExcel, .prepareWord, .preparePDF, .prepareFormsPreview, .generateProposalPackage, .calculateSellingPrices, .createTasks: true
        default: false
        }
    }
}

struct LocalTenderActionResponse {
    let message: String
    let openFormPreview: Bool
    var openDraftPackage: Bool = false
    var markupPercent: Decimal? = nil
    var taskRequirements: [TenderRequirement]? = nil
    var isPartial: Bool = false
}

@MainActor
struct LocalTenderAgent {
    let store: TenderStore

    static func action(for command: String) -> LocalTenderAction? {
        let normalized = command.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "lt_LT"))
        if normalized.hasPrefix("surask") && normalized.contains("trukstam") && normalized.contains("kain") {
            return .detectMissingInformation
        }
        if normalized.hasPrefix("isanalizuok") && normalized.contains("konkurs") { return .analyzeTender }
        if normalized.hasPrefix("surask") && normalized.contains("medziag") { return .extractMaterials }
        if (normalized.hasPrefix("surask") || normalized.hasPrefix("istrauk")) && normalized.contains("kiek") {
            return .extractQuantities
        }
        if (normalized.hasPrefix("surask") || normalized.hasPrefix("istrauk")) && normalized.contains("reikalavim") {
            return .extractRequirements
        }
        if (normalized.hasPrefix("uzpildyk") || normalized.hasPrefix("istrauk"))
            && normalized.contains("konkurs") && normalized.contains("lauk") {
            return .extractTenderFields
        }
        if normalized.hasPrefix("pritaikyk") && normalized.contains("antkain") { return .calculateSellingPrices }
        if normalized.hasPrefix("sukurk") && normalized.contains("uzduot") { return .createTasks }
        if normalized.contains("reikalavim") && (normalized.contains("imone") || normalized.contains("atitink")) {
            return .checkCompanyCompliance
        }
        if normalized.contains("dokument") && normalized.contains("trukst") { return .checkCompanyCompliance }
        if normalized.contains("paruosk pasiulym") { return .generateProposalPackage }
        if normalized.contains("uzpildyk") {
            if normalized.contains("excel") { return .prepareExcel }
            if normalized.contains("word") { return .prepareWord }
            if normalized.contains("pdf") { return .preparePDF }
            if normalized.contains("dokument") || normalized.contains("form") { return .prepareFormsPreview }
        }
        if normalized.hasPrefix("palygink") && normalized.contains("tiekej") { return .compareSupplierPrices }
        if normalized.contains("pasikeit") && normalized.contains("dokument") { return .compareDocumentVersions }
        if normalized.contains("peln") && (normalized.contains("parodyk") || normalized.contains("apskaiciuok")) {
            return .calculateEstimate
        }
        return nil
    }

    static func markupPercent(for command: String) throws -> Decimal {
        let normalized = command.lowercased()
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "lt_LT"))
        let regex = try NSRegularExpression(pattern: #"(?<![\d.,-])(\d+(?:[.,]\d+)?)\s*(?:%|procent(?:u|ais|ai|as)?)(?!\p{L})"#)
        let numbers = try NSRegularExpression(pattern: #"\d+(?:[.,]\d+)?"#)
        let negative = try NSRegularExpression(pattern: #"[-−]\s*\d"#)
        let fullRange = NSRange(normalized.startIndex..., in: normalized)
        let matches = regex.matches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized))
        guard matches.count == 1, numbers.numberOfMatches(in: normalized, range: fullRange) == 1,
              negative.firstMatch(in: normalized, range: fullRange) == nil,
              let range = Range(matches[0].range(at: 1), in: normalized),
              let value = CostCalculator.parseDecimal(String(normalized[range])), value >= 0 else {
            throw TenderError.invalidInput("Nurodykite vieną neneigiamą antkainį procentais, pavyzdžiui, „20 procentų“.")
        }
        return value
    }

    func run(_ action: LocalTenderAction, tenderID: String) throws -> String {
        let eventID = try store.startAgentAction(action: action.rawValue, tenderID: tenderID)
        do {
            let result: String
            switch action {
            case .analyzeTender, .extractMaterials, .extractQuantities, .extractRequirements, .extractTenderFields,
                 .prepareExcel, .prepareWord, .preparePDF, .prepareFormsPreview, .generateProposalPackage, .calculateSellingPrices, .createTasks:
                throw TenderError.invalidInput("Šis veiksmas vykdomas per interaktyvią darbo eigą.")
            case .detectMissingInformation:
                let materials = try store.materials(for: tenderID)
                guard !materials.isEmpty else {
                    result = "Konkurse nėra medžiagų pozicijų; trūkstamų kainų nustatyti negalima."
                    break
                }
                let missing = materials.filter {
                    $0.status != .confirmed || !$0.sellingPriceConfirmed || $0.unitSellingPrice == nil
                }
                result = missing.isEmpty
                    ? "Visos \(materials.count) pozicijų turi patvirtintą pardavimo kainą."
                    : "Be patvirtintos pardavimo kainos (\(missing.count)): "
                        + missing.map { ($0.position.map { "\($0). " } ?? "") + $0.name }.joined(separator: "; ")
            case .compareSupplierPrices:
                let materials = try store.materials(for: tenderID)
                let date = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
                let priceItems = try store.priceItems()
                var lines: [String] = []
                for item in materials {
                    guard let unit = item.unit, !unit.isEmpty,
                          let currency = item.currency, !currency.isEmpty else {
                        lines.append("\(item.name): trūksta vieneto arba valiutos.")
                        continue
                    }
                    let matches = try priceItems.filter {
                        $0.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                            == currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                            && ($0.validUntil.map { $0 >= date } ?? true)
                    }.compactMap {
                        try PriceComparison.candidate(for: $0, name: item.name,
                                                      specification: item.specification, unit: unit)
                    }
                    if matches.isEmpty {
                        lines.append("\(item.name): panašių kainyno atitikmenų nerasta.")
                    } else {
                        let candidates = matches.map {
                            "\($0.status.rawValue) – \($0.item.supplier): \(NSDecimalNumber(decimal: $0.item.unitPrice).stringValue) \($0.item.currency)/\($0.item.unit); \($0.reason)"
                        }.joined(separator: ", ")
                        lines.append("\(item.name): \(candidates).")
                    }

                }
                result = lines.isEmpty ? "Konkurse nėra medžiagų pozicijų." :
                    "Kainyno kandidatai, kuriuos būtina patikrinti; kainos nekeistos:\n" + lines.joined(separator: "\n")
            case .compareDocumentVersions:
                let grouped = Dictionary(grouping: try store.documents(for: tenderID), by: \.filename)
                var sections: [String] = []
                for filename in grouped.keys.sorted() {
                    guard let versions = grouped[filename]?.sorted(by: { $0.version < $1.version }),
                          versions.count >= 2 else { continue }
                    let old = versions[versions.count - 2]
                    let new = versions[versions.count - 1]
                    guard old.status == .ready, new.status == .ready else {
                        sections.append("\(filename): abi paskutinės versijos dar neapdorotos.")
                        continue
                    }
                    func lines(_ pages: [SourcePage]) -> Set<String> {
                        Set(pages.flatMap { page in
                            page.text.components(separatedBy: .newlines).compactMap { line in
                                let cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
                                return cleaned.isEmpty ? nil : "\(page.location): \(cleaned)"
                            }
                        })
                    }
                    let previous = lines(try store.pages(for: old.id))
                    let current = lines(try store.pages(for: new.id))
                    guard !previous.isEmpty, !current.isEmpty else {
                        sections.append("\(filename): bent vienos versijos teksto nėra, palyginti negalima.")
                        continue
                    }
                    let removed = previous.subtracting(current).sorted()
                    let added = current.subtracting(previous).sorted()
                    var report = "\(filename), v\(old.version) → v\(new.version): pašalinta skirtingų eilučių \(removed.count), pridėta \(added.count)."
                    if removed.isEmpty && added.isEmpty {
                        report += " Eilučių rinkinyje skirtumų nerasta; formatavimo, eiliškumo ir pasikartojimų tai nepatikrina."
                    }
                    if !removed.isEmpty { report += "\nPašalinta:\n" + removed.prefix(20).joined(separator: "\n") }
                    if !added.isEmpty { report += "\nPridėta:\n" + added.prefix(20).joined(separator: "\n") }
                    if removed.count > 20 || added.count > 20 { report += "\nParodyta ne daugiau kaip 20 kiekvieno tipo eilučių." }
                    sections.append(report)
                }
                result = sections.isEmpty ? "Nėra dviejų to paties pavadinimo dokumento versijų." :
                    "Palygintos tik paskutinės dvi kiekvieno dokumento versijos; patvirtintos reikšmės nekeistos:\n"
                        + sections.joined(separator: "\n\n")
            case .calculateEstimate:
                let materials = try store.materials(for: tenderID)
                if let profit = CostCalculator.confirmedInternalProfit(materials) {
                    result = "Planuojamas pelnas pagal pozicijų išlaidas po rizikos rezervo, be PVM: \(NSDecimalNumber(decimal: profit.amount).stringValue) \(profit.currency). Į pozicijas neįtrauktos išlaidos neįskaičiuotos. Tai vidinė informacija."
                } else {
                    result = "Planuojamo pelno nustatyti negalima: reikia visų patvirtintų pardavimo kainų, kiekių, vienodos valiutos ir kiekvienos pozicijos visų vieneto išlaidų."
                }
            case .checkCompanyCompliance:
                let requirements = try store.requirements(for: tenderID).filter { $0.status != .rejected }
                let profile = try store.companyProfile()
                let categories: [(label: String, keywords: [String], value: String)] = [
                    ("Sertifikatai", ["sertifikat", "atestat"], profile.certificates),
                    ("Draudimas", ["draudim"], profile.insurance),
                    ("Patirtis ir projektai", ["patirt", "projekt"], profile.projects),
                    ("Kvalifikacija", ["kvalifik", "specialist"], profile.qualifications)
                ]
                let header = "Atitiktis nenustatyta. Įmonės profilio įrašai nėra patikrinti dokumentai; dokumentų buvimas, galiojimas ir atitikimas sąlygoms nepatikrinti. Kurie dokumentai iš tikrųjų trūksta, automatiškai nustatyti negalima."
                guard !requirements.isEmpty else {
                    result = header + " Konkurse išsaugotų reikalavimų nėra; tai nereiškia, kad jų nėra dokumentuose."
                    break
                }
                let lines = requirements.map { requirement -> String in
                    let text = (requirement.title + " " + requirement.source.quote)
                        .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "lt_LT"))
                    let relevant = categories.filter { category in category.keywords.contains { text.contains($0) } }
                    let information: String
                    if relevant.isEmpty {
                        information = "Automatiškai susieti su įmonės profiliu nepavyko; būtina patikrinti rankiniu būdu."
                    } else {
                        information = relevant.map { category in
                            let value = category.value.trimmingCharacters(in: .whitespacesAndNewlines)
                            return value.isEmpty
                                ? "\(category.label): profilyje neįrašyta."
                                : "\(category.label), nepatikrintas profilio įrašas: \(value)"
                        }.joined(separator: " ")
                    }
                    let review = requirement.status == .confirmed ? "reikalavimas peržiūrėtas" : "reikalavimas nepatvirtintas"
                    let source = "\(requirement.source.filename), \(requirement.source.location)"
                    return "\(requirement.title) (\(review); šaltinis: \(source)): \(information)"
                }
                result = header + "\n" + lines.joined(separator: "\n")
            }
            try store.finishAgentAction(id: eventID, status: "completed", result: result)
            return result
        } catch {
            let original = error
            do {
                try store.finishAgentAction(id: eventID, status: "failed", result: original.localizedDescription)
            } catch {
                throw TenderError.database("Veiksmas nepavyko: \(original.localizedDescription). Nepavyko išsaugoti klaidos žurnale: \(error.localizedDescription)")
            }
            throw original
        }
    }

    func runInteractive(_ action: LocalTenderAction, tenderID: String,
                        workflow: TenderWorkflow, command: String = "") async throws -> LocalTenderActionResponse {
        switch action {
        case .detectMissingInformation, .compareSupplierPrices, .compareDocumentVersions, .calculateEstimate, .checkCompanyCompliance:
            return LocalTenderActionResponse(message: try run(action, tenderID: tenderID), openFormPreview: false)
        default:
            break
        }
        let markupResult: Result<Decimal, Error>? = action == .calculateSellingPrices
            ? Result { try Self.markupPercent(for: command) } : nil
        let input = markupResult.flatMap { try? $0.get() }
            .map { ["markup_percent": NSDecimalNumber(decimal: $0).stringValue] } ?? [:]
        let eventID = try store.startAgentAction(action: action.rawValue, tenderID: tenderID, input: input)
        do {
            let markup = try markupResult?.get()
            let response: LocalTenderActionResponse
            switch action {
            case .analyzeTender, .extractMaterials, .extractQuantities, .extractRequirements, .extractTenderFields:
                let summary = try await workflow.analyzeAndPrepare(tenderID: tenderID)
                let issues = summary.priceSearchIssues.isEmpty ? "" :
                    " Kainų paieškos pastabos: " + summary.priceSearchIssues.joined(separator: " ")
                let analysisIssues = summary.analysisIssues.isEmpty ? "" :
                    " Analizė dalinė: " + summary.analysisIssues.joined(separator: " ")
                let estimate = summary.isEstimateComplete ? "" :
                    " Vidinė sąmata nebaigta: \(summary.estimateIssue ?? "trūksta duomenų")."
                response = LocalTenderActionResponse(
                    message: "Paruoštų analizei dokumentų: \(summary.documentCount); medžiagų: \(summary.materialCount); reikalavimų: \(summary.requirementCount). Tikslių kainyno kandidatų: \(summary.exactPriceCandidateCount); be savikainos: \(summary.missingPriceCount). Kainos nepatvirtintos automatiškai.\(analysisIssues)\(estimate)\(issues)",
                    openFormPreview: false, isPartial: !summary.analysisIssues.isEmpty || !summary.priceSearchIssues.isEmpty
                )
            case .prepareExcel, .prepareWord, .preparePDF, .prepareFormsPreview:
                response = LocalTenderActionResponse(
                    message: "Atverta dokumento kopijos peržiūra. Pasirinkite šabloną ir patikrinkite susiejimus; eksportą patvirtinate atskirai. Galutinio pasiūlymo paketas automatiškai nesukuriamas.",
                    openFormPreview: true
                )
            case .generateProposalPackage:
                response = LocalTenderActionResponse(
                    message: "Galutinis pasiūlymas dar neeksportuojamas. Atveriamas vidinio juodraščio patvirtinimas; be jūsų pasirinkimo failai nesukuriami.",
                    openFormPreview: false, openDraftPackage: true
                )
            case .calculateSellingPrices:
                guard let markup else { throw TenderError.invalidInput("Antkainis nenurodytas.") }
                let proposals = try CostCalculator.proposeCompleteSellingPrices(store.materials(for: tenderID), markupPercent: markup)
                guard !proposals.isEmpty else {
                    throw TenderError.invalidInput("Nėra nepatvirtintų pozicijų su visomis žinomomis išlaidų dedamosiomis.")
                }
                response = LocalTenderActionResponse(
                    message: "Parengta \(proposals.count) pozicijų peržiūra. Antkainis skaičiuojamas nuo visų įvestų išlaidų; pozicijos su trūkstamomis išlaidomis praleistos. Pakeitimus reikia patvirtinti.",
                    openFormPreview: false, markupPercent: markup
                )
            case .createTasks:
                let requirements = try store.requirements(for: tenderID).filter { $0.status != .rejected }
                guard !requirements.isEmpty else {
                    throw TenderError.invalidInput("Nėra išsaugotų reikalavimų, pagal kuriuos galima pasiūlyti užduotis.")
                }
                response = LocalTenderActionResponse(
                    message: "Parengta \(requirements.count) reikalavimų užduočių peržiūra. Užduotys kuriamos tik patvirtinus; esamos nedubliuojamos.",
                    openFormPreview: false, taskRequirements: requirements
                )
            case .detectMissingInformation, .compareSupplierPrices, .compareDocumentVersions, .calculateEstimate, .checkCompanyCompliance:
                throw TenderError.invalidInput("Šis veiksmas turi būti vykdomas skaitymo režimu.")
            }
            try store.finishAgentAction(id: eventID, status: response.isPartial ? "partial" : "completed", result: response.message)
            return response
        } catch {
            let original = error
            do {
                try store.finishAgentAction(id: eventID, status: "failed", result: original.localizedDescription)
            } catch {
                throw TenderError.database("Veiksmas nepavyko: \(original.localizedDescription). Nepavyko išsaugoti klaidos žurnale: \(error.localizedDescription)")
            }
            throw original
        }
    }
}
