import Combine
import Foundation

enum PreparationStage: String, CaseIterable, Codable {
    case documents = "Dokumentų nuskaitymas"
    case analysis = "Konkurso laukų analizė"
    case materials = "Medžiagų ir reikalavimų ištraukimas"
    case prices = "Kainynų patikra"
    case estimate = "Sąmatos perskaičiavimas"
    case forms = "Pasiūlymo formų peržiūra"
    case complete = "Paruošta peržiūrėti"
    case partial = "Analizė dalinė"
    case failed = "Nepavyko užbaigti"
}

struct PreparationProgress: Equatable, Codable {
    var tenderID: String
    var stage: PreparationStage
    var detail: String
    var fraction: Double
}

struct PreparationSummary {
    var documentCount: Int
    var materialCount: Int
    var requirementCount: Int
    var exactPriceCandidateCount: Int
    var missingPriceCount: Int
    var totalEstimate: Decimal?
    var isEstimateComplete: Bool
    var estimateIssue: String?
    var priceSearchIssues: [String]
    var analysisIssues: [String]
}

@MainActor
final class TenderWorkflow: ObservableObject {
    @Published private(set) var preparationProgress: PreparationProgress?
    @Published private(set) var isPreparing = false
    private let store: TenderStore
    private var processingTasks: [String: Task<Void, Never>] = [:]

    init(store: TenderStore) {
        self.store = store
    }

    func importDocument(tenderID: String, from url: URL) throws {
        let document = try store.importDocument(tenderID: tenderID, sourceURL: url)
        startProcessing(document.id)
    }

    func resumePendingDocuments() {
        do {
            for document in try store.allDocumentsNeedingProcessing() {
                startProcessing(document.id)
            }
        } catch {
            store.setError(error)
        }
    }

    func analyzeAgain(documentID: String) {
        Task { await analyzeFields(documentID: documentID) }
    }

    func analyzeAndPrepare(tenderID: String) async throws -> PreparationSummary {
        guard !isPreparing else {
            throw TenderError.invalidInput("Konkurso analizė jau vykdoma.")
        }
        isPreparing = true
        defer { isPreparing = false }
        do {
            try update(.documents, "Nuskaitomi įkelti dokumentai.", 0.05, tenderID: tenderID)
            var documents = try store.documents(for: tenderID)
            guard !documents.isEmpty else {
                throw TenderError.invalidInput("Pirmiausia įkelkite konkurso dokumentus.")
            }
            func latestVersions(_ items: [DocumentRecord]) -> [DocumentRecord] {
                Dictionary(grouping: items, by: \.filename).values.compactMap {
                    $0.max(by: { $0.version < $1.version })
                }.sorted { $0.filename < $1.filename }
            }
            documents = latestVersions(documents)
            for document in documents where document.status == .processing {
                if processingTasks[document.id] == nil { startProcessing(document.id) }
                if let task = processingTasks[document.id] { await task.value }
            }
            let allDocuments = try store.documents(for: tenderID)
            documents = latestVersions(allDocuments)
            let readyDocuments = documents.filter { $0.status == .ready }
            guard !readyDocuments.isEmpty else {
                throw TenderError.unreadable("Nė vienas konkurso dokumentas nėra paruoštas analizei.")
            }
            var analysisIssues = documents.filter { $0.status != .ready }.map {
                "\($0.filename): dokumentas neparuoštas analizei (\($0.error ?? $0.status.rawValue))."
            }

            guard let client = try configuredModelClient() else {
                throw TenderError.modelUnavailable(
                    "Dokumentų tekstas paruoštas, tačiau AI analizė neprieinama. Nustatymuose importuokite llama.cpp ir GGUF modelį."
                )
            }
            let fields = try store.fields(forTenderID: tenderID)
            for (index, document) in readyDocuments.enumerated() {
                let fraction = 0.12 + 0.45 * Double(index) / Double(readyDocuments.count)
                try update(.analysis, "Analizuojamas „\(document.filename)“ (\(index + 1)/\(readyDocuments.count)).", fraction, tenderID: tenderID)
                let pages = try store.pages(for: document.id)
                guard pages.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    analysisIssues.append("\(document.filename): nėra išsaugoto analizuojamo teksto.")
                    continue
                }
                let suggestions: [FieldSuggestion]?
                do {
                    suggestions = try await Task.detached(priority: .userInitiated) {
                        try client.extractFields(document: document, pages: pages, fields: fields)
                    }.value
                } catch {
                    if error is CancellationError { throw error }
                    suggestions = nil
                    analysisIssues.append("\(document.filename): laukų analizė nepavyko (\(error.localizedDescription)).")
                }
                if let suggestions { try store.saveSuggestions(suggestions, tenderID: tenderID) }

                try update(.materials, "Ištraukiamos medžiagos ir reikalavimai iš „\(document.filename)“. ", fraction + 0.02, tenderID: tenderID)
                let materials: [MaterialCandidate]?
                do {
                    materials = try await Task.detached(priority: .userInitiated) {
                        try client.extractMaterials(document: document, pages: pages)
                    }.value
                } catch {
                    if error is CancellationError { throw error }
                    materials = nil
                    analysisIssues.append("\(document.filename): medžiagų analizė nepavyko (\(error.localizedDescription)).")
                }
                if let materials { try store.saveMaterialSuggestions(materials, documentID: document.id) }
                let requirements: [RequirementCandidate]?
                do {
                    requirements = try await Task.detached(priority: .userInitiated) {
                        try client.extractRequirements(pages: pages)
                    }.value
                } catch {
                    if error is CancellationError { throw error }
                    requirements = nil
                    analysisIssues.append("\(document.filename): reikalavimų analizė nepavyko (\(error.localizedDescription)).")
                }
                if let requirements { try store.saveRequirementSuggestions(requirements, documentID: document.id) }
            }

            try update(.prices, "Ieškomi tekstiniai ir vietinio AI kainyno atitikmenys; kainos nepatvirtinamos.", 0.68, tenderID: tenderID)
            let materials = try store.materials(for: tenderID)
            let date = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
            let priceItems = try store.priceItems()
            var exactPriceCandidateCount = 0
            var priceSearchIssues: [String] = []
            let unpriced = materials.filter { $0.unitCost == nil }
            for (index, material) in unpriced.enumerated() {
                try update(.prices, "Vietinis AI tikrina kainyną: \(index + 1)/\(unpriced.count), „\(material.name)“. Kainos nekeičiamos.",
                           0.68 + 0.12 * Double(index) / Double(max(unpriced.count, 1)), tenderID: tenderID)
                guard let unit = material.unit?.trimmingCharacters(in: .whitespacesAndNewlines), !unit.isEmpty else {
                    store.clearPriceCandidates(materialID: material.id)
                    priceSearchIssues.append("\(material.name): nenurodytas matavimo vienetas.")
                    continue
                }
                let currency = material.currency?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let eligible = priceItems.filter {
                    (currency == nil || currency == "" ||
                     $0.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == currency)
                        && ($0.validUntil.map { $0 >= date } ?? true)
                }
                let modelIDs: Set<String>
                do {
                    let modelItems = try await Task.detached(priority: .userInitiated) {
                        try client.suggestPriceCandidates(name: material.name, specification: material.specification,
                                                          unit: unit, items: eligible)
                    }.value
                    modelIDs = Set(modelItems.map(\.id))
                } catch {
                    modelIDs = []
                    priceSearchIssues.append("\(material.name): AI paieška nepavyko (\(error.localizedDescription)); rodomi tik taisyklių kandidatai.")
                }
                guard try store.materials(for: tenderID).contains(material), try store.priceItems() == priceItems else {
                    store.clearPriceCandidates(materialID: material.id)
                    priceSearchIssues.append("\(material.name): pozicija arba kainynas pasikeitė; pakartokite paiešką.")
                    continue
                }
                let matches = try eligible.compactMap {
                    try PriceComparison.candidate(for: $0, name: material.name,
                        specification: material.specification, unit: unit, suggestedByModel: modelIDs.contains($0.id))
                }
                store.setPriceCandidates(matches.map(\.item), material: material, modelIDs: modelIDs)
                exactPriceCandidateCount += matches.filter { $0.status == .exact }.count
            }

            try update(.estimate, "Sąmata skaičiuojama programos Decimal aritmetika.", 0.82, tenderID: tenderID)
            let currentMaterials = try store.materials(for: tenderID)
            let requirements = try store.requirements(for: tenderID)
            let currentFields = try store.fields(forTenderID: tenderID)
            let latestIDs = Set(documents.map(\.id))
            let olderIDs = Set(allDocuments.map(\.id)).subtracting(latestIDs)
            let staleMaterials = currentMaterials.filter {
                $0.status != .rejected && $0.source?.documentID.map(olderIDs.contains) == true
            }
            let staleRequirements = requirements.filter {
                $0.status != .rejected && $0.source.documentID.map(olderIDs.contains) == true
            }
            let staleFields = currentFields.filter {
                $0.status != .rejected && $0.source?.documentID.map(olderIDs.contains) == true
            }
            if !staleMaterials.isEmpty || !staleRequirements.isEmpty || !staleFields.isEmpty {
                func sourceLabel(_ evidence: Evidence?) -> String {
                    guard let evidence else { return "šaltinis nežinomas" }
                    return "\(evidence.filename), v\(evidence.version.map(String.init) ?? "?"), \(evidence.location)"
                }
                let affectedFields = staleFields.map { "Laukas „\($0.label)“ (\(sourceLabel($0.source)))" }
                let affectedMaterials = staleMaterials.map { "Pozicija „\($0.name)“ (\(sourceLabel($0.source)))" }
                let affectedRequirements = staleRequirements.map { "Reikalavimas „\($0.title)“ (\(sourceLabel($0.source)))" }
                analysisIssues.append("Yra senesnėmis dokumentų versijomis pagrįstų duomenų; juos būtina peržiūrėti. Patvirtintos reikšmės nepakeistos: " +
                    (affectedFields + affectedMaterials + affectedRequirements).joined(separator: "; ") + ".")
            }
            if latestVersions(try store.documents(for: tenderID)) != documents {
                analysisIssues.append("Analizės metu dokumentai pasikeitė; pakartokite analizę.")
            }
            let estimate: CostEstimate?
            let estimateIssue: String?
            if !analysisIssues.isEmpty {
                estimate = nil
                estimateIssue = "analizė dalinė, todėl visų pozicijų nustatyti negalima"
            } else {
                do {
                    estimate = try makeEstimate(materials: currentMaterials)
                    estimateIssue = nil
                } catch {
                    estimate = nil
                    estimateIssue = error.localizedDescription
                }
            }
            try update(.forms, "Dokumentų formos parenkamos ir užpildomos tik atskirame peržiūros lange; originalai neliečiami.", 0.94, tenderID: tenderID)
            let summary = PreparationSummary(
                documentCount: readyDocuments.count,
                materialCount: currentMaterials.count,
                requirementCount: requirements.count,
                exactPriceCandidateCount: exactPriceCandidateCount,
                missingPriceCount: currentMaterials.filter { $0.unitCost == nil }.count,
                totalEstimate: estimate?.total,
                isEstimateComplete: estimate?.total != nil,
                estimateIssue: estimateIssue,
                priceSearchIssues: priceSearchIssues,
                analysisIssues: analysisIssues
            )
            let estimateText = estimate?.total.map { "\(NSDecimalNumber(decimal: $0).stringValue) EUR" }
                ?? "neapskaičiuota – \(estimateIssue ?? "trūksta kainų")"
            let issueText = priceSearchIssues.isEmpty ? "" : " Kainų paieškos pastabos: " + priceSearchIssues.joined(separator: " ")
            let analysisText = analysisIssues.isEmpty ? "" : " Analizė dalinė: " + analysisIssues.joined(separator: " ")
            let stage: PreparationStage = analysisIssues.isEmpty && priceSearchIssues.isEmpty ? .complete : .partial
            try update(stage, "Dokumentų: \(summary.documentCount); medžiagų: \(summary.materialCount); reikalavimų: \(summary.requirementCount); tikslių kainų kandidatų: \(summary.exactPriceCandidateCount); be kainos: \(summary.missingPriceCount); vidinės sąmatos preliminari suma: \(estimateText). Tai nėra patvirtinta pasiūlymo kaina.\(analysisText)\(issueText)", 1, tenderID: tenderID)
            return summary
        } catch {
            let original = error
            do {
                try update(.failed, original.localizedDescription, preparationProgress?.fraction ?? 0, tenderID: tenderID)
            } catch {
                throw TenderError.database("Analizė nepavyko: \(original.localizedDescription). Nepavyko išsaugoti būsenos: \(error.localizedDescription)")
            }
            throw original
        }
    }

    func ask(_ question: String, tenderID: String) async throws -> ChatAnswer {
        let results = try store.search(question, tenderID: tenderID)
        guard !results.isEmpty else {
            return ChatAnswer(
                answer: "Dokumentuose neradau fragmento, kuriame būtų visi klausimo žodžiai.",
                citations: []
            )
        }
        guard let client = try configuredModelClient() else {
            let citations = results.map { document, page in
                ChatCitation(
                    documentID: document.id,
                    location: page.location,
                    quote: String(page.text.prefix(240))
                )
            }
            return ChatAnswer(
                answer: "Vietinė teksto paieška rado atitikmenų. AI atsakymui nustatymuose pasirinkite llama-cli ir GGUF modelį.",
                citations: citations
            )
        }
        return try await Task.detached(priority: .userInitiated) {
            try client.answer(question: question, documents: results)
        }.value
    }

    private func startProcessing(_ id: String) {
        guard processingTasks[id] == nil else { return }
        processingTasks[id] = Task { [weak self] in
            guard let self else { return }
            await self.processDocument(id)
            self.processingTasks[id] = nil
        }
    }

    private func processDocument(_ id: String) async {
        guard let document = try? store.documentRecord(id: id) else { return }
        let url = store.documentURL(document)
        do {
            let pages = try await Task.detached(priority: .utility) {
                try DocumentProcessor.read(url)
            }.value
            try store.updateDocumentContent(id, pages: pages)
            await analyzeFields(documentID: id)
        } catch {
            try? store.setDocumentStatus(id, status: .unreadable, error: error.localizedDescription)
            store.setError(error)
        }
    }

    func restoreProgress(tenderID: String?) throws {
        guard let tenderID, let json = try store.setting(key: "preparation_progress:\(tenderID)") else {
            preparationProgress = nil
            return
        }
        var saved = try JSONDecoder().decode(PreparationProgress.self, from: Data(json.utf8))
        if !isPreparing && saved.stage != .complete && saved.stage != .partial && saved.stage != .failed {
            saved.detail += " Paskutinė išsaugota būsena; paleiskite analizę iš naujo."
        }
        preparationProgress = saved
    }

    private func update(_ stage: PreparationStage, _ detail: String, _ fraction: Double, tenderID: String) throws {
        let progress = PreparationProgress(tenderID: tenderID, stage: stage, detail: detail, fraction: fraction)
        let data = try JSONEncoder().encode(progress)
        try store.saveSetting(key: "preparation_progress:\(tenderID)", value: String(decoding: data, as: UTF8.self))
        preparationProgress = progress
    }

    func makeEstimate(materials: [TenderMaterial]) throws -> CostEstimate {
        try CostCalculator.validateEstimateCurrencies(materials)
        let estimateMaterials = try materials.map { item -> EstimateMaterial in
            guard let quantityText = item.quantity,
                  let quantity = CostCalculator.parseDecimal(quantityText),
                  quantity > 0 else {
                throw TenderError.invalidInput("Nurodykite teigiamą kiekį pozicijai „\(item.name)“.")
            }
            return EstimateMaterial(id: item.id, name: item.name, quantity: quantity, unitCost: item.unitCost)
        }
        func setting(_ key: String, label: String) throws -> Decimal {
            guard let raw = try store.setting(key: key),
                  let value = CostCalculator.parseDecimal(raw), value >= 0 else {
                throw TenderError.invalidInput("Įveskite sąmatos parametrą „\(label)“; nežinoma reikšmė nelaikoma nuliu.")
            }
            return value
        }
        return try CostCalculator.calculate(CostingInput(
            materials: estimateMaterials,
            labor: try setting("cost_labor", label: "Darbo sąnaudos"),
            transport: try setting("cost_transport", label: "Transportas"),
            additional: try setting("cost_additional", label: "Papildomos išlaidos"),
            reservePercent: try setting("cost_reserve", label: "Rezervas (%)"),
            markupPercent: try setting("cost_markup", label: "Antkainis (%)"),
            vatPercent: try setting("cost_vat", label: "PVM (%)")
        ))
    }

    private func analyzeFields(documentID: String) async {
        do {
            guard let document = try store.documentRecord(id: documentID) else { return }
            let pages = try store.pages(for: documentID)
            let fields = try store.fields(forTenderID: document.tenderID)
            let client = try modelClient()
            let suggestions = try await Task.detached(priority: .utility) {
                try client.extractFields(document: document, pages: pages, fields: fields)
            }.value
            try store.saveSuggestions(suggestions, tenderID: document.tenderID)
            do {
                let materials = try await Task.detached(priority: .utility) {
                    try client.extractMaterials(document: document, pages: pages)
                }.value
                try store.saveMaterialSuggestions(materials, documentID: document.id)
            } catch {
                store.setError(error)
            }
            do {
                let requirements = try await Task.detached(priority: .utility) {
                    try client.extractRequirements(pages: pages)
                }.value
                try store.saveRequirementSuggestions(requirements, documentID: document.id)
            } catch {
                store.setError(error)
            }
        } catch {
            store.setError(error)
        }
    }

    private func modelClient() throws -> LocalModelClient {
        guard let client = try configuredModelClient() else {
            throw TenderError.modelUnavailable(
                "Vietinis dokumentų tekstas paruoštas. AI ištraukimui pasirinkite llama-cli ir GGUF modelį nustatymuose."
            )
        }
        return client
    }

    private func configuredModelClient() throws -> LocalModelClient? {
        try LocalModelClient.configured(store: store)
    }
}
