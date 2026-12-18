import AppKit
import Combine
import CryptoKit
import CSQLite
import Foundation
import PDFKit
import Vision

enum ReviewStatus: String, Codable, CaseIterable {
    case suggested
    case confirmed
    case missing
    case conflict
    case unreadable
    case rejected
    case processing
    case ready
}

struct Evidence: Codable, Equatable, Identifiable {
    var id: String = UUID().uuidString
    var kind: String = "document"
    var documentID: String?
    var filename: String
    var version: Int?
    var location: String
    var quote: String
}

struct FieldCandidate: Codable, Equatable, Identifiable {
    var id: String = UUID().uuidString
    var value: String
    var evidence: Evidence
}

struct TenderField: Codable, Equatable, Identifiable {
    var id: String
    var key: String
    var label: String
    var dataType: String
    var instruction: String
    var value: String?
    var status: ReviewStatus
    var source: Evidence?
    var candidates: [FieldCandidate]
    var isLocked: Bool = false
    var autoUpdate: Bool = false
}

struct FieldHistory: Codable, Equatable, Identifiable {
    var id: String
    var value: String?
    var status: ReviewStatus
    var source: Evidence?
    var changedAt: String
}

struct FieldVersionChange: Identifiable {
    let field: TenderField
    let previous: FieldCandidate
    let current: FieldCandidate
    var id: String { "\(field.key):\(previous.evidence.documentID ?? ""):\(current.evidence.documentID ?? "")" }
    var canAccept: Bool {
        field.status != .conflict && field.status != .rejected &&
            field.value == previous.value && field.source == previous.evidence &&
            field.candidates.contains(current)
    }

    static func find(fields: [TenderField], documents: [DocumentRecord],
                     history: [String: [FieldHistory]] = [:]) -> [FieldVersionChange] {
        var result: [FieldVersionChange] = []
        for versions in Dictionary(grouping: documents, by: \.filename).values {
            let sorted = versions.sorted { $0.version < $1.version }
            guard sorted.count >= 2 else { continue }
            let old = sorted[sorted.count - 2], new = sorted[sorted.count - 1]
            guard old.status == .ready, new.status == .ready else { continue }
            for field in fields {
                var candidates = field.candidates
                if let value = field.value, let source = field.source {
                    candidates.append(FieldCandidate(value: value, evidence: source))
                }
                for entry in history[field.key] ?? [] {
                    if entry.status == .suggested, let value = entry.value, let source = entry.source {
                        candidates.append(FieldCandidate(value: value, evidence: source))
                    }
                }
                let previous = candidates.filter { $0.evidence.documentID == old.id }
                let current = candidates.filter { $0.evidence.documentID == new.id }
                let previousValues = Set(previous.map(\.value)), currentValues = Set(current.map(\.value))
                guard previousValues.count == 1, currentValues.count == 1,
                      previousValues != currentValues, let before = previous.first, let after = current.first else { continue }
                result.append(FieldVersionChange(field: field, previous: before, current: after))
            }
        }
        return result.sorted { ($0.current.evidence.filename, $0.field.label, $0.id) <
                               ($1.current.evidence.filename, $1.field.label, $1.id) }
    }
}

struct TenderMaterial: Codable, Equatable, Identifiable {
    var id: String
    var tenderID: String
    var lot: String?
    var position: String?
    var name: String
    var specification: String
    var quantity: String?
    var unit: String?
    var unitCost: Decimal?
    var currency: String?
    var vatRate: Decimal?
    var status: ReviewStatus
    var source: Evidence?
    var unitSellingPrice: Decimal? = nil
    var sellingPriceConfirmed: Bool = false
    var laborCost: Decimal? = nil
    var transportCost: Decimal? = nil
    var additionalCost: Decimal? = nil
    var overheadCost: Decimal? = nil
    var riskReserve: Decimal? = nil
    var markupPercent: Decimal? = nil
}

struct MaterialCandidate: Codable, Equatable {
    var lot: String?
    var position: String?
    var name: String
    var specification: String
    var quantity: String?
    var unit: String?
    var location: String
    var quote: String
}

private func materialVersionKey(_ material: TenderMaterial) -> String? {
    guard let position = material.position?.trimmingCharacters(in: .whitespacesAndNewlines),
          !position.isEmpty else { return nil }
    return (material.lot ?? "").trimmingCharacters(in: .whitespacesAndNewlines) + "\u{1f}" + position
}

struct MaterialVersionChange: Identifiable {
    var id: String { "\(old.id):\(new.id)" }
    let old: TenderMaterial
    let new: TenderMaterial

    var sameProduct: Bool {
        old.name == new.name && old.specification == new.specification && old.unit == new.unit
    }

    private static func hasNoPricing(_ item: TenderMaterial) -> Bool {
        item.unitCost == nil && item.unitSellingPrice == nil && !item.sellingPriceConfirmed &&
            item.currency == nil && item.vatRate == nil && item.laborCost == nil &&
            item.transportCost == nil && item.additionalCost == nil && item.overheadCost == nil &&
            item.riskReserve == nil && item.markupPercent == nil
    }

    var canAutoUpdateQuantity: Bool {
        canAcceptQuantity && old.status == .suggested && Self.hasNoPricing(old)
    }

    var canAcceptQuantity: Bool {
        sameProduct && old.quantity != new.quantity && old.tenderID == new.tenderID &&
            old.quantity.flatMap(CostCalculator.parseDecimal).map { $0 > 0 } == true &&
            new.quantity.flatMap(CostCalculator.parseDecimal).map { $0 > 0 } == true &&
            new.status == .suggested && Self.hasNoPricing(new)
    }

    func impact(unitPrice: Decimal?) -> (old: Decimal, new: Decimal, difference: Decimal)? {
        guard sameProduct, let price = unitPrice, price >= 0,
              let oldQuantity = old.quantity.flatMap(CostCalculator.parseDecimal), oldQuantity > 0,
              let newQuantity = new.quantity.flatMap(CostCalculator.parseDecimal), newQuantity > 0 else { return nil }
        let oldTotal = CostCalculator.round(oldQuantity * price, digits: 2)
        let newTotal = CostCalculator.round(newQuantity * price, digits: 2)
        return (oldTotal, newTotal, newTotal - oldTotal)
    }

    static func find(documents: [DocumentRecord], materials: [TenderMaterial]) -> [MaterialVersionChange] {
        var changes: [MaterialVersionChange] = []
        for versions in Dictionary(grouping: documents, by: \.filename).values {
            let sorted = versions.sorted { $0.version < $1.version }
            guard sorted.count >= 2 else { continue }
            let oldDocument = sorted[sorted.count - 2]
            let newDocument = sorted[sorted.count - 1]
            guard oldDocument.status == .ready, newDocument.status == .ready else { continue }
            let oldMaterials = materials.filter { $0.source?.documentID == oldDocument.id && $0.status != .rejected }
            let newMaterials = materials.filter { $0.source?.documentID == newDocument.id && $0.status != .rejected }
            let oldGroups = Dictionary(grouping: oldMaterials.filter { materialVersionKey($0) != nil }, by: { materialVersionKey($0)! })
            let newGroups = Dictionary(grouping: newMaterials.filter { materialVersionKey($0) != nil }, by: { materialVersionKey($0)! })
            for position in oldGroups.keys.sorted() {
                guard let old = oldGroups[position], old.count == 1,
                      let new = newGroups[position], new.count == 1 else { continue }
                let before = old[0], after = new[0]
                guard before.name != after.name || before.specification != after.specification
                        || before.quantity != after.quantity || before.unit != after.unit else { continue }
                changes.append(MaterialVersionChange(old: before, new: after))
            }
        }
        return changes.sorted { ($0.old.source?.filename ?? "", $0.old.position ?? "") <
                                 ($1.old.source?.filename ?? "", $1.old.position ?? "") }
    }
}

struct MaterialChangeHistory: Identifiable {
    let id: String
    let before: TenderMaterial
    let proposed: TenderMaterial
    let changedAt: String
    let decision: String
    let restoredAt: String?
}

struct MaterialInventoryChange: Identifiable {
    enum Kind { case added, removed }
    let kind: Kind
    let material: TenderMaterial
    let document: DocumentRecord
    var id: String { "\(kind == .added ? "added" : "removed"):\(material.id):\(document.id)" }

    static func find(documents: [DocumentRecord], materials: [TenderMaterial]) -> [MaterialInventoryChange] {
        var changes: [MaterialInventoryChange] = []
        for versions in Dictionary(grouping: documents, by: \.filename).values {
            let sorted = versions.sorted { $0.version < $1.version }
            guard sorted.count >= 2 else { continue }
            let oldDocument = sorted[sorted.count - 2], newDocument = sorted[sorted.count - 1]
            guard oldDocument.status == .ready, newDocument.status == .ready else { continue }
            let old = materials.filter { $0.source?.documentID == oldDocument.id && materialVersionKey($0) != nil }
            let new = materials.filter { $0.source?.documentID == newDocument.id && materialVersionKey($0) != nil }
            let oldGroups = Dictionary(grouping: old, by: { materialVersionKey($0)! })
            let newGroups = Dictionary(grouping: new, by: { materialVersionKey($0)! })
            for position in Set(oldGroups.keys).union(newGroups.keys).sorted() {
                let before = oldGroups[position] ?? [], after = newGroups[position] ?? []
                if before.isEmpty, after.count == 1 {
                    changes.append(MaterialInventoryChange(kind: .added, material: after[0], document: newDocument))
                } else if before.count == 1, after.isEmpty {
                    changes.append(MaterialInventoryChange(kind: .removed, material: before[0], document: newDocument))
                }
            }
        }
        return changes.sorted { ($0.document.filename, $0.material.position ?? "", $0.id) <
                                ($1.document.filename, $1.material.position ?? "", $1.id) }
    }
}

struct TenderRequirement: Codable, Equatable, Identifiable {
    var id: String
    var tenderID: String
    var lot: String?
    var title: String
    var mandatory: Bool
    var status: ReviewStatus
    var source: Evidence
}

struct RequirementVersionChange: Identifiable {
    enum Kind { case added, missing }
    let kind: Kind
    let requirement: TenderRequirement
    let document: DocumentRecord
    var id: String { "\(kind == .added ? "added" : "missing"):\(requirement.id):\(document.id)" }

    static func find(documents: [DocumentRecord], requirements: [TenderRequirement]) -> [RequirementVersionChange] {
        func key(_ requirement: TenderRequirement) -> String {
            let lot = (requirement.lot ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = requirement.title.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                                   locale: Locale(identifier: "lt_LT"))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return lot + "\u{1f}" + title
        }
        var changes: [RequirementVersionChange] = []
        for versions in Dictionary(grouping: documents, by: \.filename).values {
            let sorted = versions.sorted { $0.version < $1.version }
            guard sorted.count >= 2 else { continue }
            let previous = sorted[sorted.count - 2], latest = sorted[sorted.count - 1]
            guard previous.status == .ready, latest.status == .ready else { continue }
            let old = Dictionary(grouping: requirements.filter { $0.source.documentID == previous.id }, by: key)
            let new = Dictionary(grouping: requirements.filter { $0.source.documentID == latest.id }, by: key)
            for identity in Set(old.keys).union(new.keys).sorted() {
                let before = old[identity] ?? [], after = new[identity] ?? []
                if before.isEmpty, after.count == 1 {
                    changes.append(RequirementVersionChange(kind: .added, requirement: after[0], document: latest))
                } else if before.count == 1, after.isEmpty {
                    changes.append(RequirementVersionChange(kind: .missing, requirement: before[0], document: latest))
                }
            }
        }
        return changes.sorted { ($0.document.filename, $0.requirement.title, $0.id) <
                                ($1.document.filename, $1.requirement.title, $1.id) }
    }
}

struct RequirementCandidate: Codable, Equatable {
    var lot: String?
    var title: String
    var location: String
    var quote: String
}

struct TenderTask: Equatable, Identifiable {
    var id: String
    var tenderID: String
    var requirementID: String?
    var title: String
    var completed: Bool
}

struct TenderRecord: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var organization: String
    var status: String
    var dueDate: String?
    var updatedAt: String
}

struct CompanyProfile: Codable, Equatable {
    var name = ""
    var companyCode = ""
    var vatCode = ""
    var address = ""
    var bankDetails = ""
    var director = ""
    var contacts = ""
    var certificates = ""
    var insurance = ""
    var projects = ""
    var qualifications = ""
}

struct DocumentRecord: Codable, Equatable, Identifiable {
    var id: String
    var tenderID: String
    var filename: String
    var relativePath: String
    var contentHash: String
    var version: Int
    var documentType: String
    var status: ReviewStatus
    var error: String?
}

struct SourcePage: Codable, Equatable, Identifiable {
    var id: String { "\(locationType):\(location)" }
    var locationType: String
    var location: String
    var text: String
    var warnings: [String] = []
}

struct FieldSuggestion: Codable, Equatable {
    var key: String
    var documentID: String
    var pages: [SourcePage]
    var candidates: [SuggestionCandidate]
}

struct SuggestionCandidate: Codable, Equatable {
    var value: String
    var location: String
    var quote: String
}

struct ChatCitation: Codable, Equatable {
    var documentID: String
    var location: String
    var quote: String
}

struct ChatAnswer: Codable, Equatable {
    var answer: String
    var citations: [ChatCitation]
}

struct PriceItem: Codable, Equatable, Identifiable {
    var id: String
    var supplier: String
    var code: String
    var name: String
    var specification: String
    var unit: String
    var currency: String
    var unitPrice: Decimal
    var validUntil: String?
    var version: Int
}

struct SupplierRecord: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var contact: String
    var email: String
    var phone: String
    var website: String
}

struct PriceMatch: Equatable {
    var selected: PriceItem?
    var candidates: [PriceItem]
}

enum PriceCandidateStatus: String {
    case exact = "Tikslus tekstinis atitikmuo"
    case possible = "Galimas atitikmuo"
    case mismatch = "Techninis arba vieneto neatitikimas"
    case missing = "Trūksta informacijos"
}

struct PriceCandidate: Identifiable {
    var id: String { item.id }
    let item: PriceItem
    let status: PriceCandidateStatus
    let reason: String
    let canSelect: Bool
}

struct PriceCandidateSnapshot {
    let material: TenderMaterial
    let items: [PriceItem]
    let modelIDs: Set<String>
}

enum PriceComparison {
    private static let dimensionPattern = #"(?<![\p{L}\p{N}])([+-]?\d+(?:[.,]\d+)?)\s*(mm|cm|m)\b"#

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "lt_LT"))
            .lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func tokens(_ text: String) -> Set<String> {
        let words = normalized(text).map { $0.isLetter || $0.isNumber ? $0 : " " }
        return Set(String(words).split(whereSeparator: \.isWhitespace).compactMap { word in
            guard word.count >= 3, word.contains(where: \.isLetter) else { return nil }
            let ending = ["ais", "oms", "ius", "iai", "os", "as", "is", "us", "ai", "es", "a", "e", "o"]
                .first { word.hasSuffix($0) && word.count - $0.count >= 3 }
            return String((ending.map { word.dropLast($0.count) } ?? word[...]).prefix(5))
        })
    }

    private static func dimensions(_ text: String) throws -> Set<Decimal> {
        let regex = try NSRegularExpression(pattern: dimensionPattern, options: [.caseInsensitive])
        return Set(regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let numberRange = Range(match.range(at: 1), in: text),
                  let unitRange = Range(match.range(at: 2), in: text),
                  let value = CostCalculator.parseDecimal(String(text[numberRange])) else { return nil }
            let unit = text[unitRange].lowercased()
            return value * (unit == "m" ? 1000 : unit == "cm" ? 10 : 1)
        })
    }

    private static func otherNumbers(_ text: String) throws -> Set<Decimal> {
        let dimensions = try NSRegularExpression(pattern: dimensionPattern, options: [.caseInsensitive])
        let withoutDimensions = dimensions.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " "
        )
        let numbers = try NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])[+-]?\d+(?:[.,]\d+)?"#)
        return Set(numbers.matches(in: withoutDimensions, range: NSRange(withoutDimensions.startIndex..., in: withoutDimensions))
            .compactMap { match in
                guard let range = Range(match.range, in: withoutDimensions) else { return nil }
                return CostCalculator.parseDecimal(String(withoutDimensions[range]))
            })
    }

    private static func unit(_ text: String) -> String {
        let value = normalized(text).replacingOccurrences(of: ".", with: "")
        switch value {
        case "vnt", "vienetas", "vienetai": return "vnt"
        case "m2", "m²", "kv m": return "m2"
        case "m3", "m³", "kub m": return "m3"
        default: return value
        }
    }

    static func candidate(for item: PriceItem, name: String, specification: String, unit wantedUnit: String,
                          suggestedByModel: Bool = false) throws -> PriceCandidate? {
        let requestedName = normalized(name)
        guard !requestedName.isEmpty, !normalized(item.name).isEmpty else { return nil }
        let common = tokens(name).intersection(tokens(item.name))
        let sameName = requestedName == normalized(item.name)
        let code = normalized(item.code)
        let nameParts = normalized(name).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let sameCode = code.count >= 4 && nameParts.contains(code)
        guard suggestedByModel || sameName || sameCode || common.count >= 2 else { return nil }

        guard !unit(wantedUnit).isEmpty, unit(wantedUnit) == unit(item.unit) else {
            return PriceCandidate(item: item, status: .mismatch,
                                  reason: "Skiriasi arba nenurodytas kainos matavimo vienetas; kaina neperskaičiuojama.",
                                  canSelect: false)
        }
        let requestedDimensions = try dimensions(name + " " + specification)
        let candidateDimensions = try dimensions(item.name + " " + item.specification)
        if !requestedDimensions.isEmpty, !candidateDimensions.isEmpty,
           requestedDimensions != candidateDimensions {
            return PriceCandidate(item: item, status: .mismatch,
                                  reason: "Skiriasi atpažinti matmenys; patikrinkite visus techninius parametrus.",
                                  canSelect: false)
        }
        let requestedNumbers = try otherNumbers(name + " " + specification)
        let candidateNumbers = try otherNumbers(item.name + " " + item.specification)
        if !requestedNumbers.isEmpty, !candidateNumbers.isEmpty, requestedNumbers != candidateNumbers {
            return PriceCandidate(item: item, status: .mismatch,
                                  reason: "Skiriasi atpažinti skaitiniai techniniai duomenys.",
                                  canSelect: false)
        }
        let requestedSpec = normalized(specification)
        let itemSpec = normalized(item.specification)
        if requestedSpec.isEmpty || itemSpec.isEmpty ||
            (requestedDimensions.isEmpty != candidateDimensions.isEmpty) ||
            (requestedNumbers.isEmpty != candidateNumbers.isEmpty) {
            return PriceCandidate(item: item, status: .missing,
                                  reason: (suggestedByModel ? "Vietinio AI pasiūlymas; " : "")
                                    + "nepakanka techninių duomenų automatiniam palyginimui.",
                                  canSelect: true)
        }
        if sameName && requestedSpec == itemSpec {
            return PriceCandidate(item: item, status: .exact,
                                  reason: "Sutampa pavadinimas, techninis aprašymas ir matavimo vienetas.",
                                  canSelect: true)
        }
        return PriceCandidate(item: item, status: .possible,
                              reason: suggestedByModel
                                ? "Vietinio AI pasiūlymas gali būti klaidingas. Būtina patikrinti visą specifikaciją."
                                : "Panašūs pavadinimai ir palyginti atpažinti skaičiai. Būtina patikrinti visą specifikaciją.",
                              canSelect: true)
    }
}

struct AgentActionEvent: Equatable {
    var action: String
    var status: String
    var result: String?
    var createdAt: String
    var input: [String: String]
}

private struct AgentActionResult: Codable {
    var message: String
}

enum TenderError: LocalizedError {
    case database(String)
    case unreadable(String)
    case modelUnavailable(String)
    case invalidModel(String)
    case invalidInput(String)

    var errorDescription: String? {
        switch self {
        case .database(let message), .unreadable(let message),
             .modelUnavailable(let message), .invalidModel(let message),
             .invalidInput(let message):
            return message
        }
    }

}

enum AppPaths {
    static var root: URL {
        if let override = ProcessInfo.processInfo.environment["KONKURSUAI_DATA_DIR"], override.hasPrefix("/") {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/KonkursuAI", isDirectory: true)
    }

    static var documents: URL { root.appendingPathComponent("Sources", isDirectory: true) }
    static var models: URL { root.appendingPathComponent("Models", isDirectory: true) }
    static var logs: URL { root.appendingPathComponent("Logs", isDirectory: true) }
    static var database: URL { root.appendingPathComponent("konkursai.sqlite3") }

    static func prepare() throws {
        for directory in [root, documents, models, logs] {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
        }
    }
}

@MainActor
final class TenderStore: ObservableObject {
    @Published private(set) var tenders: [TenderRecord] = []
    @Published private(set) var fields: [TenderField] = []
    @Published private(set) var fieldHistories: [String: [FieldHistory]] = [:]
    @Published private(set) var documents: [DocumentRecord] = []
    @Published private(set) var materials: [TenderMaterial] = []
    @Published private(set) var materialChangeEvents: [MaterialChangeHistory] = []
    @Published private(set) var requirements: [TenderRequirement] = []
    @Published private(set) var tasks: [TenderTask] = []
    @Published private(set) var priceCandidatesByMaterial: [String: PriceCandidateSnapshot] = [:]
    @Published private(set) var selectedTenderID: String?
    @Published private(set) var selectedSource: Evidence?
    @Published private(set) var errorMessage: String?

    private var database: OpaquePointer?

    init(databaseURL: URL = AppPaths.database) throws {
        try AppPaths.prepare()
        try openDatabase(at: databaseURL)
        try migrate()
        try reload()
    }

    deinit {
        sqlite3_close(database)
    }

    private func openDatabase(at url: URL = AppPaths.database) throws {
        guard sqlite3_open_v2(
            url.path,
            &database,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        ) == SQLITE_OK else {
            throw TenderError.database("Nepavyko atverti vietinės duomenų bazės.")
        }
    }

    func selectTender(_ id: String?) {
        selectedTenderID = id
        selectedSource = nil
        do {
            try reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectSource(_ evidence: Evidence?) {
        selectedSource = evidence
    }

    @discardableResult
    func createTender(title: String, organization: String = "") throws -> String {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw TenderError.invalidInput("Įrašykite konkurso pavadinimą.") }
        let id = UUID().uuidString
        let now = ISO8601DateFormatter().string(from: Date())
        try execute(
            """
            INSERT INTO tenders(id,title,organization,status,created_at,updated_at)
            VALUES(\(literal(id)),\(literal(cleaned)),\(literal(organization)), 'Rengiama',\(literal(now)),\(literal(now)));
            """
        )
        for field in Self.defaultFields {
            try saveField(field, tenderID: id)
        }
        try reload()
        selectedTenderID = id
        try reload()
        return id
    }

    func importDocument(
        tenderID: String,
        sourceURL: URL,
        pages: [SourcePage] = [],
        status: ReviewStatus = .processing,
        error: String? = nil
    ) throws -> DocumentRecord {
        let content = try Data(contentsOf: sourceURL, options: [.mappedIfSafe])
        let hash = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        if let duplicate = try document(tenderID: tenderID, hash: hash) {
            return duplicate
        }
        let version = try nextDocumentVersion(tenderID: tenderID, filename: sourceURL.lastPathComponent)
        let safeName = "\(UUID().uuidString)-\(sourceURL.lastPathComponent)"
        let destination = AppPaths.documents.appendingPathComponent(safeName)
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        let relativePath = "Sources/\(safeName)"
        let id = UUID().uuidString
        let doc = DocumentRecord(
            id: id,
            tenderID: tenderID,
            filename: sourceURL.lastPathComponent,
            relativePath: relativePath,
            contentHash: hash,
            version: version,
            documentType: sourceURL.pathExtension.lowercased(),
            status: status,
            error: error
        )
        do {
            try execute("BEGIN IMMEDIATE;")
            let encodedPages = try JSONEncoder().encode(pages)
            try execute(
                """
                INSERT INTO documents(id,tender_id,filename,relative_path,content_hash,version,document_type,status,error,pages_json,created_at)
                VALUES(\(literal(id)),\(literal(tenderID)),\(literal(doc.filename)),\(literal(relativePath)),
                \(literal(hash)),\(version),\(literal(doc.documentType)),\(literal(status.rawValue)),
                \(nullableLiteral(error)),\(literal(String(decoding: encodedPages, as: UTF8.self))),
                \(literal(ISO8601DateFormatter().string(from: Date()))));
                """
            )
            let combinedText = pages.map(\.text).joined(separator: "\n")
            try execute(
                """
                INSERT INTO document_text(document_id,tender_id,content)
                VALUES(\(literal(id)),\(literal(tenderID)),\(literal(combinedText)));
                """
            )
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        try execute("UPDATE tenders SET updated_at=\(literal(now())) WHERE id=\(literal(tenderID));")
        try reload()
        return doc
    }

    func retryDocument(_ id: String) throws {
        try execute(
            """
            UPDATE documents SET status='processing', error=NULL
            WHERE id=\(literal(id)) AND status IN ('unreadable','missing');
            """
        )
        try reload()
    }

    func updateDocumentContent(_ id: String, pages: [SourcePage]) throws {
        let encodedPages = try JSONEncoder().encode(pages)
        let text = pages.map(\.text).joined(separator: "\n")
        try execute(
            """
            UPDATE documents SET pages_json=\(literal(String(decoding: encodedPages, as: UTF8.self))),
                status='ready',error=NULL WHERE id=\(literal(id));
            UPDATE document_text SET content=\(literal(text)) WHERE document_id=\(literal(id));
            """
        )
        try reload()
    }

    func documentsNeedingProcessing() -> [DocumentRecord] {
        documents.filter { $0.status == .processing }
    }

    func document(id: String) -> DocumentRecord? {
        documents.first(where: { $0.id == id })
    }

    func fields(forTenderID tenderID: String) throws -> [TenderField] {
        try fields(for: tenderID)
    }

    func materials(for tenderID: String) throws -> [TenderMaterial] {
        try query(
            """
            SELECT id,lot,position,name,specification,quantity,unit,unit_price,currency,vat_rate,status,source_json,
                   unit_selling_price,selling_price_confirmed,labor_cost,transport_cost,additional_cost,
                   overhead_cost,risk_reserve,markup_percent
            FROM materials WHERE tender_id=\(literal(tenderID)) ORDER BY lot,position,name;
            """
        ).compactMap { row in
            guard let id = row["id"], let name = row["name"] else { return nil }
            let source = row["source_json"].flatMap {
                try? JSONDecoder().decode(Evidence.self, from: Data($0.utf8))
            }
            return TenderMaterial(
                id: id,
                tenderID: tenderID,
                lot: row["lot"],
                position: row["position"],
                name: name,
                specification: row["specification"] ?? "",
                quantity: row["quantity"],
                unit: row["unit"],
                unitCost: row["unit_price"].flatMap(CostCalculator.parseDecimal),
                currency: row["currency"],
                vatRate: row["vat_rate"].flatMap(CostCalculator.parseDecimal),
                status: ReviewStatus(rawValue: row["status"] ?? "missing") ?? .missing,
                source: source,
                unitSellingPrice: row["unit_selling_price"].flatMap(CostCalculator.parseDecimal),
                sellingPriceConfirmed: row["selling_price_confirmed"] == "1",
                laborCost: row["labor_cost"].flatMap(CostCalculator.parseDecimal),
                transportCost: row["transport_cost"].flatMap(CostCalculator.parseDecimal),
                additionalCost: row["additional_cost"].flatMap(CostCalculator.parseDecimal),
                overheadCost: row["overhead_cost"].flatMap(CostCalculator.parseDecimal),
                riskReserve: row["risk_reserve"].flatMap(CostCalculator.parseDecimal),
                markupPercent: row["markup_percent"].flatMap(CostCalculator.parseDecimal)
            )
        }
    }

    func saveMaterials(_ items: [TenderMaterial], tenderID: String? = nil, confirmSellingPrices: Bool = false) throws {
        guard let targetTenderID = tenderID ?? selectedTenderID else {
            throw TenderError.invalidInput("Pirmiausia pasirinkite konkursą.")
        }
        let previousItems = try materials(for: targetTenderID)
        try execute("BEGIN IMMEDIATE;")
        do {
            for item in items {
                let quantityIsValid: Bool
                if let quantity = item.quantity {
                    quantityIsValid = CostCalculator.parseDecimal(quantity).map { $0 > 0 } ?? false
                } else {
                    quantityIsValid = true
                }
                guard item.tenderID == targetTenderID,
                      !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      quantityIsValid,
                      item.unitCost.map({ $0 >= 0 }) ?? true,
                      item.unitSellingPrice.map({ $0 >= 0 }) ?? true,
                      [item.laborCost, item.transportCost, item.additionalCost, item.overheadCost,
                       item.riskReserve, item.markupPercent].allSatisfy({ $0.map { $0 >= 0 } ?? true }),
                      item.vatRate.map({ (0...100).contains($0) }) ?? true,
                      !confirmSellingPrices || (item.unitSellingPrice != nil && item.status == .confirmed) else {
                    throw TenderError.invalidInput("Medžiagos eilutėje yra netinkamas konkursas, pavadinimas, kiekis arba kaina.")
                }
                let previous = previousItems.first { $0.id == item.id }
                let unchanged = previous.map {
                    $0.name == item.name && $0.position == item.position && $0.lot == item.lot
                        && $0.specification == item.specification && $0.quantity == item.quantity
                        && $0.unit == item.unit && $0.unitCost == item.unitCost && $0.currency == item.currency
                        && $0.vatRate == item.vatRate && $0.unitSellingPrice == item.unitSellingPrice
                        && $0.laborCost == item.laborCost && $0.transportCost == item.transportCost
                        && $0.additionalCost == item.additionalCost && $0.overheadCost == item.overheadCost
                        && $0.riskReserve == item.riskReserve && $0.markupPercent == item.markupPercent
                } ?? false
                let approved = item.unitSellingPrice != nil && item.status == .confirmed
                    && (confirmSellingPrices || (unchanged && previous?.sellingPriceConfirmed == true && item.sellingPriceConfirmed))
                let source = try item.source.map { try JSONEncoder().encode($0) }
                try execute(
                    """
                    INSERT INTO materials(id,tender_id,lot,position,name,specification,quantity,unit,unit_price,currency,vat_rate,status,source_json,unit_selling_price,selling_price_confirmed,labor_cost,transport_cost,additional_cost,overhead_cost,risk_reserve,markup_percent)
                    VALUES(\(literal(item.id)),\(literal(item.tenderID)),\(nullableLiteral(item.lot)),
                    \(nullableLiteral(item.position)),\(literal(item.name)),\(literal(item.specification)),
                    \(nullableLiteral(item.quantity)),\(nullableLiteral(item.unit)),
                    \(item.unitCost.map { literal(NSDecimalNumber(decimal: $0).stringValue) } ?? "NULL"),
                    \(nullableLiteral(item.currency)),
                    \(item.vatRate.map { literal(NSDecimalNumber(decimal: $0).stringValue) } ?? "NULL"),
                    \(literal(item.status.rawValue)),\(literal(source.map { String(decoding: $0, as: UTF8.self) } ?? "{}")),
                    \(item.unitSellingPrice.map { literal(NSDecimalNumber(decimal: $0).stringValue) } ?? "NULL"),\(approved ? 1 : 0),
                    \(item.laborCost.map { literal(NSDecimalNumber(decimal: $0).stringValue) } ?? "NULL"),
                    \(item.transportCost.map { literal(NSDecimalNumber(decimal: $0).stringValue) } ?? "NULL"),
                    \(item.additionalCost.map { literal(NSDecimalNumber(decimal: $0).stringValue) } ?? "NULL"),
                    \(item.overheadCost.map { literal(NSDecimalNumber(decimal: $0).stringValue) } ?? "NULL"),
                    \(item.riskReserve.map { literal(NSDecimalNumber(decimal: $0).stringValue) } ?? "NULL"),
                    \(item.markupPercent.map { literal(NSDecimalNumber(decimal: $0).stringValue) } ?? "NULL"))
                    ON CONFLICT(id) DO UPDATE SET lot=excluded.lot,position=excluded.position,
                    name=excluded.name,specification=excluded.specification,quantity=excluded.quantity,
                    unit=excluded.unit,unit_price=excluded.unit_price,currency=excluded.currency,
                    vat_rate=excluded.vat_rate,status=excluded.status,source_json=excluded.source_json,
                    unit_selling_price=excluded.unit_selling_price,selling_price_confirmed=excluded.selling_price_confirmed,
                    labor_cost=excluded.labor_cost,transport_cost=excluded.transport_cost,additional_cost=excluded.additional_cost,
                    overhead_cost=excluded.overhead_cost,risk_reserve=excluded.risk_reserve,markup_percent=excluded.markup_percent;
                    """
                )
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
        try reload()
    }

    func saveMaterialSuggestions(_ candidates: [MaterialCandidate], documentID: String) throws {
        guard let document = try documentRecord(id: documentID),
              document.status == .ready else { return }
        let tenderID = document.tenderID
        let pages = try pages(for: documentID)
        let existing = try materials(for: tenderID)
        var seen = Set(existing.compactMap { item -> [String]? in
            guard let source = item.source, source.documentID == document.id else { return nil }
            return [item.name, item.specification, source.location, source.quote]
        })
        let items = try candidates.compactMap { candidate -> TenderMaterial? in
            let name = candidate.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let page = pages.first(where: { $0.location == candidate.location }),
                  !candidate.quote.isEmpty,
                  page.text.contains(candidate.quote),
                  !name.isEmpty,
                  try Self.quoteSupports(value: name, dataType: "Tekstas", quote: candidate.quote) else { return nil }
            let specification = candidate.specification.trimmingCharacters(in: .whitespacesAndNewlines)
            let verifiedSpecification = try !specification.isEmpty &&
                Self.quoteSupports(value: specification, dataType: "Tekstas", quote: candidate.quote) ? specification : ""
            guard seen.insert([name, verifiedSpecification, candidate.location, candidate.quote]).inserted else { return nil }
            @MainActor func verified(_ value: String?, number: Bool = false) throws -> String? {
                guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                      try Self.quoteSupports(value: value, dataType: number ? "Skaičius" : "Tekstas", quote: candidate.quote) else { return nil }
                return value
            }
            let quantity: String?
            if let raw = candidate.quantity,
               let value = CostCalculator.parseDecimal(raw), value > 0,
               try verified(raw, number: true) != nil {
                quantity = NSDecimalNumber(decimal: value).stringValue
            } else {
                quantity = nil
            }
            return TenderMaterial(
                id: UUID().uuidString,
                tenderID: tenderID,
                lot: try verified(candidate.lot, number: candidate.lot.flatMap(CostCalculator.parseDecimal) != nil),
                position: try verified(candidate.position, number: candidate.position.flatMap(CostCalculator.parseDecimal) != nil),
                name: name,
                specification: verifiedSpecification,
                quantity: quantity,
                unit: try verified(candidate.unit),
                unitCost: nil,
                currency: nil,
                vatRate: nil,
                status: .suggested,
                source: Evidence(
                    documentID: document.id,
                    filename: document.filename,
                    version: document.version,
                    location: candidate.location,
                    quote: candidate.quote
                )
            )
        }
        try saveMaterials(items, tenderID: tenderID)
        let current = try materials(for: tenderID)
        let changes = MaterialVersionChange.find(documents: try documents(for: tenderID), materials: current)
        let reviewed = try materialChangeHistory(tenderID: tenderID)
        for change in changes where change.new.source?.documentID == documentID && change.canAutoUpdateQuantity {
            if reviewed.contains(where: {
                $0.before.id == change.old.id && $0.proposed.id == change.new.id &&
                    ($0.decision == "rejected" || $0.restoredAt != nil)
            }) { continue }
            try applyMaterialQuantityChange(change, automatic: true)
        }
    }

    func deleteMaterial(_ id: String) throws {
        try execute("DELETE FROM materials WHERE id=\(literal(id));")
        try reload()
    }

    func acceptMaterialQuantityChange(_ preview: MaterialVersionChange) throws {
        try applyMaterialQuantityChange(preview, automatic: false)
    }

    private func applyMaterialQuantityChange(_ preview: MaterialVersionChange, automatic: Bool) throws {
        guard preview.canAcceptQuantity, (!automatic || preview.canAutoUpdateQuantity), let source = preview.new.source,
              let newDocumentID = source.documentID, let quantity = preview.new.quantity else {
            throw TenderError.invalidInput("Galima patvirtinti tik vienareikšmį kiekio pokytį be kitų prekės ar kainos pakeitimų.")
        }
        let tenderID = preview.old.tenderID
        try execute("BEGIN IMMEDIATE;")
        do {
            let current = try materials(for: tenderID)
            let documents = try documents(for: tenderID)
            guard current.contains(preview.old), current.contains(preview.new),
                  MaterialVersionChange.find(documents: documents, materials: current).contains(where: {
                      $0.old == preview.old && $0.new == preview.new
                  }),
                  let document = documents.first(where: { $0.id == newDocumentID && $0.status == .ready }),
                  document.filename == source.filename, document.version == source.version,
                  let page = try pages(for: newDocumentID).first(where: { $0.location == source.location }),
                  !source.quote.isEmpty, page.text.contains(source.quote),
                  try Self.quoteSupports(value: quantity, dataType: "Skaičius", quote: source.quote) else {
                throw TenderError.invalidInput("Peržiūra paseno, atitikmuo nevienareikšmis arba naujo kiekio nepagrindžia dokumento citata.")
            }
            let before = String(decoding: try JSONEncoder().encode(preview.old), as: UTF8.self)
            let proposed = String(decoding: try JSONEncoder().encode(preview.new), as: UTF8.self)
            let encodedSource = String(decoding: try JSONEncoder().encode(source), as: UTF8.self)
            try execute("""
                INSERT INTO material_change_history(id,tender_id,material_id,before_json,proposal_json,changed_at,decision)
                VALUES(\(literal(UUID().uuidString)),\(literal(tenderID)),\(literal(preview.old.id)),
                       \(literal(before)),\(literal(proposed)),\(literal(now())),
                       \(literal(automatic ? "auto_updated" : "accepted")));
                UPDATE materials SET quantity=\(literal(quantity)),source_json=\(literal(encodedSource)),
                                     selling_price_confirmed=0
                WHERE id=\(literal(preview.old.id)) AND tender_id=\(literal(tenderID));
                DELETE FROM materials WHERE id=\(literal(preview.new.id)) AND tender_id=\(literal(tenderID));
                """)
            try execute("COMMIT;")
        } catch let originalError {
            do { try execute("ROLLBACK;") }
            catch {
                throw TenderError.database("Pakeitimo klaida: \(originalError.localizedDescription); atšaukimo klaida: \(error.localizedDescription)")
            }
            throw originalError
        }
        clearPriceCandidates(materialID: preview.old.id)
        clearPriceCandidates(materialID: preview.new.id)
        try reload()
    }

    func rejectMaterialQuantityChange(_ preview: MaterialVersionChange) throws {
        guard preview.canAcceptQuantity else {
            throw TenderError.invalidInput("Atmesti galima tik nepakitusį, neįkainotą kiekio pasiūlymą.")
        }
        let tenderID = preview.old.tenderID
        try execute("BEGIN IMMEDIATE;")
        do {
            let current = try materials(for: tenderID)
            let documents = try documents(for: tenderID)
            guard current.contains(preview.old), current.contains(preview.new),
                  MaterialVersionChange.find(documents: documents, materials: current).contains(where: {
                      $0.old == preview.old && $0.new == preview.new
                  }) else {
                throw TenderError.invalidInput("Peržiūra paseno arba atitikmuo nevienareikšmis.")
            }
            let before = String(decoding: try JSONEncoder().encode(preview.old), as: UTF8.self)
            let proposed = String(decoding: try JSONEncoder().encode(preview.new), as: UTF8.self)
            try execute("""
                INSERT INTO material_change_history(id,tender_id,material_id,before_json,proposal_json,changed_at,decision)
                VALUES(\(literal(UUID().uuidString)),\(literal(tenderID)),\(literal(preview.old.id)),
                       \(literal(before)),\(literal(proposed)),\(literal(now())),'rejected');
                UPDATE materials SET status='rejected'
                WHERE id=\(literal(preview.new.id)) AND tender_id=\(literal(tenderID));
                """)
            try execute("COMMIT;")
        } catch let originalError {
            do { try execute("ROLLBACK;") }
            catch {
                throw TenderError.database("Pakeitimo klaida: \(originalError.localizedDescription); atšaukimo klaida: \(error.localizedDescription)")
            }
            throw originalError
        }
        clearPriceCandidates(materialID: preview.new.id)
        try reload()
    }

    func materialChangeHistory(tenderID: String) throws -> [MaterialChangeHistory] {
        try query("""
            SELECT id,before_json,proposal_json,changed_at,decision,restored_at FROM material_change_history
            WHERE tender_id=\(literal(tenderID)) ORDER BY changed_at DESC,id;
            """).map { row in
            guard let id = row["id"], let before = row["before_json"], let proposed = row["proposal_json"],
                  let changedAt = row["changed_at"], let decision = row["decision"],
                  ["accepted", "rejected", "auto_updated"].contains(decision) else {
                throw TenderError.database("Kiekio pakeitimo istorijoje trūksta duomenų.")
            }
            return try MaterialChangeHistory(id: id,
                before: JSONDecoder().decode(TenderMaterial.self, from: Data(before.utf8)),
                proposed: JSONDecoder().decode(TenderMaterial.self, from: Data(proposed.utf8)),
                changedAt: changedAt, decision: decision, restoredAt: row["restored_at"])
        }
    }

    func restoreMaterialQuantityChange(tenderID: String, historyID: String) throws {
        try execute("BEGIN IMMEDIATE;")
        var oldID: String?
        var newID: String?
        do {
            guard let event = try materialChangeHistory(tenderID: tenderID).first(where: { $0.id == historyID }),
                  event.restoredAt == nil,
                  event.before.tenderID == tenderID, event.proposed.tenderID == tenderID,
                  MaterialVersionChange(old: event.before, new: event.proposed).canAcceptQuantity,
                  let previousSource = event.before.source,
                  let proposedSource = event.proposed.source,
                  let proposedDocumentID = proposedSource.documentID else {
                throw TenderError.invalidInput("Sprendimas jau atšauktas arba jo saugiai atkurti negalima.")
            }
            let documents = try documents(for: tenderID)
            guard let document = documents.first(where: { $0.id == proposedDocumentID && $0.status == .ready }),
                  document.filename == proposedSource.filename, document.version == proposedSource.version,
                  documents.filter({ $0.filename == document.filename }).allSatisfy({ $0.version <= document.version })
            else {
                throw TenderError.invalidInput("Dokumento versija paseno; sprendimą reikia peržiūrėti iš naujo.")
            }
            let current = try materials(for: tenderID)
            guard let live = current.first(where: { $0.id == event.before.id }) else {
                throw TenderError.invalidInput("Ankstesnė pozicija nebeegzistuoja.")
            }
            var expected = event.before
            if event.decision == "accepted" || event.decision == "auto_updated" {
                expected.quantity = event.proposed.quantity
                expected.source = proposedSource
                expected.sellingPriceConfirmed = live.sellingPriceConfirmed
                guard live == expected,
                      try query("SELECT id FROM materials WHERE id=\(literal(event.proposed.id));").isEmpty else {
                    throw TenderError.invalidInput("Po sprendimo pozicija pasikeitė; automatiškai atkurti negalima.")
                }
                let oldSource = String(decoding: try JSONEncoder().encode(previousSource), as: UTF8.self)
                let newSource = String(decoding: try JSONEncoder().encode(proposedSource), as: UTF8.self)
                try execute("""
                    UPDATE materials SET quantity=\(nullableLiteral(event.before.quantity)),source_json=\(literal(oldSource)),
                                         selling_price_confirmed=0
                    WHERE id=\(literal(event.before.id)) AND tender_id=\(literal(tenderID));
                    INSERT INTO materials(id,tender_id,lot,position,name,specification,quantity,unit,status,source_json)
                    VALUES(\(literal(event.proposed.id)),\(literal(tenderID)),\(nullableLiteral(event.proposed.lot)),
                           \(nullableLiteral(event.proposed.position)),\(literal(event.proposed.name)),
                           \(literal(event.proposed.specification)),\(nullableLiteral(event.proposed.quantity)),
                           \(nullableLiteral(event.proposed.unit)),\(literal(ReviewStatus.suggested.rawValue)),\(literal(newSource)));
                    """)
            } else {
                var rejected = event.proposed
                rejected.status = .rejected
                guard live == expected, current.contains(rejected) else {
                    throw TenderError.invalidInput("Po sprendimo pozicija pasikeitė; automatiškai atkurti negalima.")
                }
                try execute("""
                    UPDATE materials SET status=\(literal(ReviewStatus.suggested.rawValue))
                    WHERE id=\(literal(rejected.id)) AND tender_id=\(literal(tenderID));
                    """)
            }
            let restored = try materials(for: tenderID)
            guard MaterialVersionChange.find(documents: documents, materials: restored).contains(where: {
                $0.old.id == event.before.id && $0.new.id == event.proposed.id
            }) else {
                throw TenderError.invalidInput("Pakeitimo susiejimas tapo nevienareikšmis; atkūrimas atšauktas.")
            }
            try execute("UPDATE material_change_history SET restored_at=\(literal(now())) WHERE id=\(literal(historyID));")
            try execute("COMMIT;")
            oldID = event.before.id
            newID = event.proposed.id
        } catch let originalError {
            do { try execute("ROLLBACK;") }
            catch {
                throw TenderError.database("Atkūrimo klaida: \(originalError.localizedDescription); atšaukimo klaida: \(error.localizedDescription)")
            }
            throw originalError
        }
        if let oldID { clearPriceCandidates(materialID: oldID) }
        if let newID { clearPriceCandidates(materialID: newID) }
        try reload()
    }

    func requirements(for tenderID: String) throws -> [TenderRequirement] {
        try query(
            """
            SELECT id,lot,title,mandatory,status,source_json FROM requirements
            WHERE tender_id=\(literal(tenderID)) ORDER BY created_at,title;
            """
        ).map { row in
            guard let id = row["id"], let title = row["title"], let sourceJSON = row["source_json"],
                  let statusValue = row["status"], let status = ReviewStatus(rawValue: statusValue) else {
                throw TenderError.database("Neteisingas išsaugotas reikalavimas arba jo būsena.")
            }
            let source: Evidence
            do { source = try JSONDecoder().decode(Evidence.self, from: Data(sourceJSON.utf8)) }
            catch { throw TenderError.database("Nepavyko perskaityti reikalavimo „\(title)“ šaltinio: \(error.localizedDescription)") }
            return TenderRequirement(
                id: id,
                tenderID: tenderID,
                lot: row["lot"],
                title: title,
                mandatory: row["mandatory"] == "1",
                status: status,
                source: source
            )
        }
    }

    func saveRequirementSuggestions(_ candidates: [RequirementCandidate], documentID: String) throws {
        guard let document = try documentRecord(id: documentID),
              document.status == .ready else { return }
        let tenderID = document.tenderID
        let pages = try pages(for: documentID)
        let existing = try requirements(for: tenderID)
        var seen = Set(existing.map {
            [$0.title, $0.source.documentID ?? "", $0.source.location, $0.source.quote].joined(separator: "\u{1f}")
        })
        try execute("BEGIN IMMEDIATE;")
        do {
            for candidate in candidates {
                let title = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let sourceKey = [title, document.id, candidate.location, candidate.quote].joined(separator: "\u{1f}")
                guard !title.isEmpty,
                      let page = pages.first(where: { $0.location == candidate.location }),
                      !candidate.quote.isEmpty,
                      page.text.contains(candidate.quote),
                      seen.insert(sourceKey).inserted else { continue }
                let source = Evidence(
                    documentID: document.id,
                    filename: document.filename,
                    version: document.version,
                    location: candidate.location,
                    quote: candidate.quote
                )
                try execute(
                    """
                    INSERT INTO requirements(id,tender_id,lot,title,mandatory,status,source_json,created_at)
                    VALUES(\(literal(UUID().uuidString)),\(literal(tenderID)),\(nullableLiteral(candidate.lot)),
                    \(literal(title)),1,'suggested',
                    \(literal(String(decoding: try JSONEncoder().encode(source), as: UTF8.self))),\(literal(now())));
                    """
                )
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
        try reload()
    }

    func markRequirementReviewed(_ requirement: TenderRequirement, reviewed: Bool) throws {
        guard requirement.tenderID == selectedTenderID else {
            throw TenderError.invalidInput("Reikalavimas nepriklauso pasirinktam konkursui.")
        }
        try execute(
            """
            UPDATE requirements SET status=\(literal(reviewed ? ReviewStatus.confirmed.rawValue : ReviewStatus.suggested.rawValue))
            WHERE id=\(literal(requirement.id)) AND tender_id=\(literal(requirement.tenderID));
            """
        )
        try reload()
    }

    func documentRecord(id: String) throws -> DocumentRecord? {
        guard let row = try query("SELECT tender_id FROM documents WHERE id=\(literal(id)) LIMIT 1;").first,
              let tenderID = row["tender_id"] else { return nil }
        return try documents(for: tenderID).first(where: { $0.id == id })
    }

    func allDocumentsNeedingProcessing() throws -> [DocumentRecord] {
        let rows = try query("SELECT id FROM documents WHERE status='processing';")
        return try rows.compactMap { row in
            guard let id = row["id"] else { return nil }
            return try documentRecord(id: id)
        }
    }

    func setDocumentStatus(_ id: String, status: ReviewStatus, error: String? = nil) throws {
        try execute(
            """
            UPDATE documents SET status=\(literal(status.rawValue)),error=\(nullableLiteral(error))
            WHERE id=\(literal(id));
            """
        )
        try reload()
    }

    func updateField(
        _ field: TenderField,
        value: String?,
        status: ReviewStatus,
        source: Evidence? = nil,
        clearSource: Bool = false,
        candidates: [FieldCandidate]? = nil
    ) throws {
        if let value, !Self.isValid(value: value, dataType: field.dataType) {
            throw TenderError.invalidInput("Reikšmė neatitinka lauko duomenų tipo „\(field.dataType)“.")
        }
        var updated = field
        updated.value = value
        updated.status = status
        if clearSource { updated.source = nil }
        else if let source { updated.source = source }
        if let candidates { updated.candidates = candidates }
        guard let selectedTenderID else {
            throw TenderError.invalidInput("Pirmiausia pasirinkite konkursą.")
        }
        try saveField(updated, tenderID: selectedTenderID)
        try reload()
    }

    func updateInstruction(_ field: TenderField, instruction: String, dataType: String) throws {
        var updated = field
        updated.instruction = instruction
        updated.dataType = dataType
        guard let selectedTenderID else {
            throw TenderError.invalidInput("Pirmiausia pasirinkite konkursą.")
        }
        try saveField(updated, tenderID: selectedTenderID)
        try reload()
    }

    @discardableResult
    func createField(label: String, dataType: String, instruction: String) throws -> TenderField {
        guard let selectedTenderID else {
            throw TenderError.invalidInput("Pirmiausia pasirinkite konkursą.")
        }
        let cleanedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedLabel.isEmpty else { throw TenderError.invalidInput("Įrašykite lauko pavadinimą.") }
        let key = cleanedLabel
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "_" }
            .reduce(into: "") { result, character in
                if character != "_" || !result.hasSuffix("_") { result.append(character) }
            }
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        guard !key.isEmpty else { throw TenderError.invalidInput("Lauko pavadinime nėra tinkamų simbolių.") }
        guard try fields(for: selectedTenderID).allSatisfy({ $0.key != key }) else {
            throw TenderError.invalidInput("Laukas tokiu pavadinimu jau yra.")
        }
        let field = TenderField(
            id: UUID().uuidString,
            key: key,
            label: cleanedLabel,
            dataType: dataType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Tekstas" : dataType,
            instruction: instruction,
            value: nil,
            status: .missing,
            source: nil,
            candidates: []
        )
        try saveField(field, tenderID: selectedTenderID)
        try reload()
        return field
    }

    func setFieldLock(_ field: TenderField, locked: Bool) throws {
        var updated = field
        updated.isLocked = locked
        guard let selectedTenderID else {
            throw TenderError.invalidInput("Pirmiausia pasirinkite konkursą.")
        }
        try saveField(updated, tenderID: selectedTenderID)
        try reload()
    }

    func setFieldAutoUpdate(_ field: TenderField, enabled: Bool) throws {
        var updated = field
        updated.autoUpdate = enabled
        guard let selectedTenderID else {
            throw TenderError.invalidInput("Pirmiausia pasirinkite konkursą.")
        }
        try saveField(updated, tenderID: selectedTenderID)
        try reload()
    }

    func fieldHistory(for fieldKey: String, tenderID: String) throws -> [FieldHistory] {
        try query(
            """
            SELECT id,value,status,source_json,changed_at FROM field_history
            WHERE tender_id=\(literal(tenderID)) AND field_key=\(literal(fieldKey))
            ORDER BY changed_at DESC;
            """
        ).compactMap { row in
            guard let id = row["id"], let changedAt = row["changed_at"] else { return nil }
            let source = row["source_json"].flatMap {
                try? JSONDecoder().decode(Evidence.self, from: Data($0.utf8))
            }
            return FieldHistory(
                id: id,
                value: row["value"],
                status: ReviewStatus(rawValue: row["status"] ?? "missing") ?? .missing,
                source: source,
                changedAt: changedAt
            )
        }
    }

    func fieldHistories(for tenderID: String) throws -> [String: [FieldHistory]] {
        let rows = try query("""
            SELECT field_key,id,value,status,source_json,changed_at FROM field_history
            WHERE tender_id=\(literal(tenderID)) ORDER BY changed_at DESC;
            """)
        var result: [String: [FieldHistory]] = [:]
        for row in rows {
            guard let key = row["field_key"], let id = row["id"], let changedAt = row["changed_at"],
                  let statusValue = row["status"], let status = ReviewStatus(rawValue: statusValue) else {
                throw TenderError.database("Neteisingas laukų istorijos įrašas.")
            }
            let source: Evidence?
            if let value = row["source_json"] {
                do { source = try JSONDecoder().decode(Evidence.self, from: Data(value.utf8)) }
                catch { throw TenderError.database("Nepavyko perskaityti lauko istorijos šaltinio: \(error.localizedDescription)") }
            } else {
                source = nil
            }
            result[key, default: []].append(FieldHistory(id: id, value: row["value"], status: status,
                                                        source: source, changedAt: changedAt))
        }
        return result
    }

    func acceptCandidate(_ field: TenderField, candidate: FieldCandidate) throws {
        try updateField(
            field,
            value: candidate.value,
            status: .confirmed,
            source: candidate.evidence
        )
    }

    func acceptFieldVersionChange(_ preview: FieldVersionChange, tenderID: String) throws {
        guard selectedTenderID == tenderID, preview.canAccept else {
            throw TenderError.invalidInput("Lauko pakeitimo patvirtinti negalima.")
        }
        try execute("BEGIN IMMEDIATE;")
        do {
            let documents = try documents(for: tenderID)
            let currentFields = try fields(for: tenderID)
            guard let field = currentFields.first(where: { $0.key == preview.field.key }),
                  field == preview.field,
                  let change = FieldVersionChange.find(fields: [field], documents: documents,
                                                        history: try fieldHistories(for: tenderID))
                    .first(where: { $0.id == preview.id }),
                  change.canAccept, change.previous.value == preview.previous.value,
                  change.previous.evidence == preview.previous.evidence,
                  change.current == preview.current,
                  let sourceID = change.current.evidence.documentID,
                  let document = documents.first(where: { $0.id == sourceID && $0.status == .ready }),
                  document.filename == change.current.evidence.filename,
                  document.version == change.current.evidence.version,
                  documents.filter({ $0.filename == document.filename }).allSatisfy({ $0.version <= document.version }),
                  try pages(for: sourceID).contains(where: {
                      $0.location == change.current.evidence.location &&
                          $0.text.contains(change.current.evidence.quote)
                  }),
                  !change.current.evidence.quote.isEmpty,
                  try Self.quoteSupports(value: change.current.value, dataType: field.dataType,
                                         quote: change.current.evidence.quote) else {
                throw TenderError.invalidInput("Lauko pasiūlymas paseno arba jo šaltinio patikrinti nepavyko.")
            }
            var updated = field
            updated.value = change.current.value
            updated.status = .confirmed
            updated.source = change.current.evidence
            updated.candidates.removeAll { $0.value == change.current.value }
            try saveField(updated, tenderID: tenderID)
            try execute("COMMIT;")
        } catch {
            let original = error
            do { try execute("ROLLBACK;") }
            catch { throw TenderError.database("Lauko pakeitimo klaida: \(original.localizedDescription). Nepavyko atšaukti transakcijos: \(error.localizedDescription)") }
            throw original
        }
        do { try reload() }
        catch { throw TenderError.database("Lauko pakeitimas įrašytas, bet nepavyko atnaujinti rodinio: \(error.localizedDescription)") }
    }

    func rejectCandidate(_ field: TenderField) throws {
        try updateField(
            field,
            value: nil,
            status: .rejected,
            clearSource: true,
            candidates: []
        )
    }

    func confirmManualValue(_ field: TenderField, value: String) throws {
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw TenderError.invalidInput("Tuščios reikšmės patvirtinti negalima.") }
        guard Self.isValid(value: cleaned, dataType: field.dataType) else {
            throw TenderError.invalidInput("Reikšmė neatitinka lauko duomenų tipo „\(field.dataType)“.")
        }
        try updateField(
            field,
            value: cleaned,
            status: .confirmed,
            source: Evidence(
                kind: "manual",
                documentID: nil,
                filename: "Naudotojo įrašas",
                version: nil,
                location: "Rankiniu būdu",
                quote: "Reikšmę įvedė ir patvirtino naudotojas."
            )
        )
    }

    func saveSuggestions(_ suggestions: [FieldSuggestion], tenderID: String) throws {
        let existing = try fields(for: tenderID)
        let sourceDocuments = try documents(for: tenderID)
        var candidatesByField: [String: [FieldCandidate]] = [:]
        for suggestion in suggestions {
            guard
                let document = sourceDocuments.first(where: { $0.id == suggestion.documentID }),
                document.status == .ready
            else { continue }
            guard let field = existing.first(where: { $0.key == suggestion.key }) else { continue }
            let sourcePages = try pages(for: document.id)
            let candidates = try suggestion.candidates.filter { candidate in
                guard
                    let page = sourcePages.first(where: { $0.location == candidate.location }),
                    !candidate.quote.isEmpty,
                    !candidate.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    Self.isValid(value: candidate.value, dataType: field.dataType),
                    page.text.contains(candidate.quote)
                else {
                    return false
                }
                return try Self.quoteSupports(value: candidate.value, dataType: field.dataType, quote: candidate.quote)
            }.map { candidate in
                FieldCandidate(
                    value: candidate.value,
                    evidence: Evidence(
                        documentID: document.id,
                        filename: document.filename,
                        version: document.version,
                        location: candidate.location,
                        quote: candidate.quote
                    )
                )
            }
            candidatesByField[field.key, default: []].append(contentsOf: candidates)
        }

        for field in existing {
            guard let candidates = candidatesByField[field.key], !candidates.isEmpty else { continue }
            var updated = field
            if field.status == .confirmed || field.isLocked {
                updated.candidates = candidates.filter { $0.value != field.value }
            } else if field.status == .conflict {
                var merged = field.candidates
                for candidate in candidates where !merged.contains(where: {
                    $0.value == candidate.value
                        && $0.evidence.documentID == candidate.evidence.documentID
                        && $0.evidence.location == candidate.evidence.location
                        && $0.evidence.quote == candidate.evidence.quote
                }) {
                    merged.append(candidate)
                }
                updated.value = nil
                updated.status = .conflict
                updated.candidates = merged
            } else if Set(candidates.map(\.value)).count > 1 {
                updated.value = nil
                updated.status = .conflict
                updated.candidates = candidates
            } else if field.value != nil, field.value != candidates[0].value, field.autoUpdate,
                      let previous = field.source, let previousVersion = previous.version,
                      let nextVersion = candidates[0].evidence.version,
                      previous.filename == candidates[0].evidence.filename,
                      nextVersion > previousVersion {
                updated.value = candidates[0].value
                updated.status = .suggested
                updated.source = candidates[0].evidence
                updated.candidates = candidates
            } else if field.value != nil, field.value != candidates[0].value {
                updated.value = nil
                updated.status = .conflict
                updated.candidates = (field.source.map {
                    [FieldCandidate(value: field.value!, evidence: $0)]
                } ?? []) + candidates
            } else {
                updated.value = candidates[0].value
                updated.status = .suggested
                updated.source = candidates[0].evidence
                updated.candidates = candidates
            }
            try saveField(updated, tenderID: tenderID)
        }
        try reload()
    }

    func pages(for documentID: String) throws -> [SourcePage] {
        let rows = try query("SELECT pages_json FROM documents WHERE id=\(literal(documentID)) LIMIT 1;")
        guard let json = rows.first?["pages_json"] else { return [] }
        return try JSONDecoder().decode([SourcePage].self, from: Data(json.utf8))
    }

    func search(_ query: String, tenderID: String) throws -> [(DocumentRecord, SourcePage)] {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        let words = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
        let documents = try documents(for: tenderID)
        var results: [(DocumentRecord, SourcePage)] = []
        for document in documents {
            for page in try pages(for: document.id) {
                let haystack = page.text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                if words.allSatisfy({ haystack.contains($0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)) }) {
                    results.append((document, page))
                }
            }
        }
        return results
    }

    func saveSetting(key: String, value: String) throws {
        try execute(
            """
            INSERT INTO settings(key,value) VALUES(\(literal(key)),\(literal(value)))
            ON CONFLICT(key) DO UPDATE SET value=excluded.value;
            """
        )
    }

    func setting(key: String) throws -> String? {
        try query("SELECT value FROM settings WHERE key=\(literal(key)) LIMIT 1;").first?["value"]
    }

    func startAgentAction(action: String, tenderID: String, input: [String: String] = [:]) throws -> String {
        guard LocalTenderAction(rawValue: action) != nil else {
            throw TenderError.invalidInput("Veiksmas nėra registruotas.")
        }
        let id = UUID().uuidString
        let inputJSON = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
        try execute("""
            INSERT INTO agent_actions(id,tender_id,action,input_json,status,created_at)
            VALUES(\(literal(id)),\(literal(tenderID)),\(literal(action)),\(literal(inputJSON)),'running',\(literal(now())));
            """)
        return id
    }

    func finishAgentAction(id: String, status: String, result: String) throws {
        guard ["completed", "partial", "failed"].contains(status) else {
            throw TenderError.invalidInput("Neleistina veiksmo būsena.")
        }
        let json = try JSONEncoder().encode(AgentActionResult(message: result))
        try execute("""
            UPDATE agent_actions SET status=\(literal(status)),result_json=\(literal(String(decoding: json, as: UTF8.self)))
            WHERE id=\(literal(id)) AND status='running';
            """)
        guard try query("SELECT changes() AS count;").first?["count"] == "1" else {
            throw TenderError.database("Nerastas vykdomas agento veiksmas.")
        }
    }

    func agentActionHistory(tenderID: String) throws -> [AgentActionEvent] {
        try query("""
            SELECT action,status,input_json,result_json,created_at FROM agent_actions
            WHERE tender_id=\(literal(tenderID)) ORDER BY created_at,id;
            """).map { row in
                guard let action = row["action"], let status = row["status"], let createdAt = row["created_at"],
                      let inputJSON = row["input_json"] else {
                    throw TenderError.database("Agento žurnale trūksta veiksmo arba būsenos.")
                }
                let result = try row["result_json"].map {
                    try JSONDecoder().decode(AgentActionResult.self, from: Data($0.utf8)).message
                }
                let input = try JSONDecoder().decode([String: String].self, from: Data(inputJSON.utf8))
                return AgentActionEvent(action: action, status: status, result: result, createdAt: createdAt, input: input)
            }
    }

    func companyProfile() throws -> CompanyProfile {
        guard let value = try setting(key: "company_profile") else { return CompanyProfile() }
        do {
            return try JSONDecoder().decode(CompanyProfile.self, from: Data(value.utf8))
        } catch {
            throw TenderError.database("Nepavyko perskaityti įmonės duomenų: \(error.localizedDescription)")
        }
    }

    func saveCompanyProfile(_ profile: CompanyProfile) throws {
        let data = try JSONEncoder().encode(profile)
        try saveSetting(key: "company_profile", value: String(decoding: data, as: UTF8.self))
    }

    func loadPriceList(_ items: [PriceItem]) throws {
        try execute("BEGIN IMMEDIATE;")
        do {
            for item in items {
                guard !item.supplier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !item.unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      item.unitPrice >= 0 else {
                    throw TenderError.invalidInput("Kainyno įraše neteisingas tiekėjas, pavadinimas, vienetas arba kaina.")
                }
                try execute(
                    """
                    INSERT INTO suppliers(id,name) VALUES(\(literal(UUID().uuidString)),\(literal(item.supplier)))
                    ON CONFLICT(name) DO NOTHING;
                    """
                )
                try execute(
                    """
                    INSERT INTO price_items(id,supplier,code,name,specification,unit,currency,unit_price,valid_until,version)
                    VALUES(\(literal(item.id)),\(literal(item.supplier)),\(literal(item.code)),\(literal(item.name)),
                    \(literal(item.specification)),\(literal(item.unit)),\(literal(item.currency)),
                    \(literal(NSDecimalNumber(decimal: item.unitPrice).stringValue)),\(nullableLiteral(item.validUntil)),\(item.version));
                    """
                )
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    func suppliers() throws -> [SupplierRecord] {
        try query("SELECT id,name,contact,email,phone,website FROM suppliers ORDER BY name;")
            .compactMap { row in
                guard let id = row["id"], let name = row["name"] else { return nil }
                return SupplierRecord(
                    id: id,
                    name: name,
                    contact: row["contact"] ?? "",
                    email: row["email"] ?? "",
                    phone: row["phone"] ?? "",
                    website: row["website"] ?? ""
                )
            }
    }

    func saveSupplier(_ supplier: SupplierRecord) throws {
        let name = supplier.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw TenderError.invalidInput("Įrašykite tiekėjo pavadinimą.") }
        try execute(
            """
            INSERT INTO suppliers(id,name,contact,email,phone,website)
            VALUES(\(literal(supplier.id)),\(literal(name)),\(literal(supplier.contact)),
                \(literal(supplier.email)),\(literal(supplier.phone)),\(literal(supplier.website)))
            ON CONFLICT(name) DO UPDATE SET contact=excluded.contact,email=excluded.email,
                phone=excluded.phone,website=excluded.website;
            """
        )
    }

    func priceItems() throws -> [PriceItem] {
        try query(
            """
            SELECT id,supplier,code,name,specification,unit,currency,unit_price,valid_until,version
            FROM price_items ORDER BY supplier,name,version DESC;
            """
        ).compactMap { row in
            guard let id = row["id"], let supplier = row["supplier"], let name = row["name"],
                  let unit = row["unit"], let currency = row["currency"],
                  let raw = row["unit_price"], let price = CostCalculator.parseDecimal(raw) else { return nil }
            return PriceItem(
                id: id, supplier: supplier, code: row["code"] ?? "", name: name,
                specification: row["specification"] ?? "", unit: unit, currency: currency,
                unitPrice: price, validUntil: row["valid_until"], version: Int(row["version"] ?? "1") ?? 1
            )
        }
    }

    func exactPriceMatch(
        name: String,
        specification: String,
        unit: String,
        currency: String,
        date: String
    ) throws -> PriceMatch {
        let normalizedName = Self.normalize(name)
        let normalizedSpecification = Self.normalize(specification)
        let rows = try query(
            """
            SELECT id,supplier,code,name,specification,unit,currency,unit_price,valid_until,version
            FROM price_items WHERE lower(trim(unit))=lower(trim(\(literal(unit))))
            AND upper(trim(currency))=upper(trim(\(literal(currency))))
            AND (valid_until IS NULL OR valid_until >= \(literal(date)));
            """
        )
        let candidates = rows.compactMap { row -> PriceItem? in
            guard
                let id = row["id"], let supplier = row["supplier"], let code = row["code"],
                let itemName = row["name"], let itemSpecification = row["specification"],
                let itemUnit = row["unit"], let itemCurrency = row["currency"],
                let rawPrice = row["unit_price"], let price = Decimal(string: rawPrice)
            else { return nil }
            return PriceItem(
                id: id,
                supplier: supplier,
                code: code,
                name: itemName,
                specification: itemSpecification,
                unit: itemUnit,
                currency: itemCurrency,
                unitPrice: price,
                validUntil: row["valid_until"],
                version: Int(row["version"] ?? "1") ?? 1
            )
        }.filter {
            Self.normalize($0.name) == normalizedName
                && Self.normalize($0.specification) == normalizedSpecification
        }
        return PriceMatch(selected: candidates.count == 1 ? candidates[0] : nil, candidates: candidates)
    }

    func setPriceCandidates(_ candidates: [PriceItem], material: TenderMaterial, modelIDs: Set<String> = []) {
        priceCandidatesByMaterial[material.id] = PriceCandidateSnapshot(
            material: material, items: candidates, modelIDs: modelIDs
        )
    }

    func clearPriceCandidates(materialID: String) {
        priceCandidatesByMaterial.removeValue(forKey: materialID)
    }

    func priceCandidates(for material: TenderMaterial) -> PriceCandidateSnapshot? {
        guard let snapshot = priceCandidatesByMaterial[material.id], snapshot.material == material else { return nil }
        return snapshot
    }

    func backup(to destination: URL) throws {
        try execute("PRAGMA wal_checkpoint(FULL);")
        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appendingPathComponent("KonkursuAI-\(UUID().uuidString)", isDirectory: true)
        let bundle = staging.appendingPathComponent("KonkursuAI", isDirectory: true)
        try manager.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: AppPaths.database, to: bundle.appendingPathComponent("konkursai.sqlite3"))
        try manager.copyItem(at: AppPaths.documents, to: bundle.appendingPathComponent("Sources", isDirectory: true))
        try runDitto(["-c", "-k", "--sequesterRsrc", "--keepParent", bundle.path, destination.path])
    }

    func restore(from backup: URL) throws {
        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appendingPathComponent("KonkursuAI-restore-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        try runDitto(["-x", "-k", "--sequesterRsrc", backup.path, staging.path])
        let restoredBundle = staging.appendingPathComponent("KonkursuAI", isDirectory: true)
        let restoredDatabase = restoredBundle.appendingPathComponent("konkursai.sqlite3")
        let restoredSources = restoredBundle.appendingPathComponent("Sources", isDirectory: true)
        guard manager.fileExists(atPath: restoredDatabase.path), manager.fileExists(atPath: restoredSources.path) else {
            throw TenderError.database("Atsarginėje kopijoje trūksta duomenų bazės arba dokumentų aplanko.")
        }
        try Self.validateBackup(database: restoredDatabase, bundle: restoredBundle, manager: manager)

        try execute("PRAGMA wal_checkpoint(FULL);")
        let safetyCopy = staging.appendingPathComponent("previous", isDirectory: true)
        try manager.createDirectory(at: safetyCopy, withIntermediateDirectories: true)
        try manager.copyItem(at: AppPaths.database, to: safetyCopy.appendingPathComponent("konkursai.sqlite3"))
        try manager.copyItem(at: AppPaths.documents, to: safetyCopy.appendingPathComponent("Sources", isDirectory: true))
        guard let handle = database, sqlite3_close(handle) == SQLITE_OK else {
            throw TenderError.database("Prieš atkūrimą nepavyko uždaryti duomenų bazės.")
        }
        database = nil
        do {
            try replaceData(database: restoredDatabase, sources: restoredSources, with: manager)
            try openDatabase()
            try migrate()
            try reload()
        } catch {
            sqlite3_close(database)
            database = nil
            do {
                try replaceData(
                    database: safetyCopy.appendingPathComponent("konkursai.sqlite3"),
                    sources: safetyCopy.appendingPathComponent("Sources", isDirectory: true),
                    with: manager
                )
                try openDatabase()
                try migrate()
                try reload()
            } catch {
                throw TenderError.database(
                    "Atkurti atsarginę kopiją nepavyko. Taip pat nepavyko automatiškai grąžinti ankstesnės saugyklos: \(error.localizedDescription)"
                )
            }
            throw error
        }
    }

    func documentURL(_ document: DocumentRecord) -> URL {
        AppPaths.root.appendingPathComponent(document.relativePath)
    }

    func createTask(tenderID: String, title: String, requirementID: String?) throws {
        let dedupeKey = "\(tenderID):\(requirementID ?? Self.normalize(title))"
        try execute(
            """
            INSERT INTO tasks(id,tender_id,requirement_id,title,status,dedupe_key,created_at)
            VALUES(\(literal(UUID().uuidString)),\(literal(tenderID)),\(nullableLiteral(requirementID)),
            \(literal(title)), 'Atvira',\(literal(dedupeKey)),\(literal(now())))
            ON CONFLICT(dedupe_key) DO NOTHING;
            """
        )
    }

    func tasks(for tenderID: String) throws -> [TenderTask] {
        try query("""
            SELECT id,requirement_id,title,status FROM tasks
            WHERE tender_id=\(literal(tenderID)) ORDER BY created_at,title;
            """).map { row in
                guard let id = row["id"], let title = row["title"], let status = row["status"],
                      status == "Atvira" || status == "Atlikta" else {
                    throw TenderError.database("Neteisinga išsaugota užduotis arba jos būsena.")
                }
                return TenderTask(id: id, tenderID: tenderID, requirementID: row["requirement_id"],
                                  title: title, completed: status == "Atlikta")
            }
    }

    func createRequirementTasks(_ proposals: [TenderRequirement], tenderID: String) throws -> Int {
        guard !proposals.isEmpty, proposals.allSatisfy({ $0.tenderID == tenderID && $0.status != .rejected }),
              Set(proposals.map(\.id)).count == proposals.count else {
            throw TenderError.invalidInput("Nėra tinkamų užduočių pasiūlymų.")
        }
        try execute("BEGIN IMMEDIATE;")
        let count: Int
        do {
            let current = try requirements(for: tenderID)
            guard proposals.allSatisfy({ current.contains($0) }) else {
                throw TenderError.invalidInput("Reikalavimai pasikeitė. Atnaujinkite užduočių peržiūrą.")
            }
            let before = try tasks(for: tenderID).count
            for requirement in proposals {
                try createTask(tenderID: tenderID, title: "Patikrinti: \(requirement.title)", requirementID: requirement.id)
            }
            count = try tasks(for: tenderID).count - before
            try execute("COMMIT;")
        } catch {
            let original = error
            do { try execute("ROLLBACK;") }
            catch { throw TenderError.database("Užduočių kūrimo klaida: \(original.localizedDescription). Nepavyko atšaukti transakcijos: \(error.localizedDescription)") }
            throw original
        }
        do { try reload() }
        catch { throw TenderError.database("Užduotys įrašytos, bet nepavyko atnaujinti rodinio: \(error.localizedDescription)") }
        return count
    }

    func setTaskCompleted(_ task: TenderTask, completed: Bool) throws {
        guard task.tenderID == selectedTenderID, try tasks(for: task.tenderID).contains(task) else {
            throw TenderError.invalidInput("Užduotis pasikeitė arba nepriklauso pasirinktam konkursui.")
        }
        try execute("""
            UPDATE tasks SET status=\(literal(completed ? "Atlikta" : "Atvira"))
            WHERE id=\(literal(task.id)) AND tender_id=\(literal(task.tenderID));
            """)
        try reload()
    }

    func setError(_ error: Error) {
        errorMessage = error.localizedDescription
    }

    func clearError() {
        errorMessage = nil
    }

    private static let defaultFields: [TenderField] = [
        TenderField(id: "pirkimo_pavadinimas", key: "pirkimo_pavadinimas", label: "Pirkimo pavadinimas",
                    dataType: "Tekstas", instruction: "Nurodyk tik dokumente aiškiai pateiktą pirkimo pavadinimą.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "pirkimo_numeris", key: "pirkimo_numeris", label: "Pirkimo numeris",
                    dataType: "Tekstas", instruction: "Išrink oficialų pirkimo numerį.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "organizatorius", key: "organizatorius", label: "Organizatorius",
                    dataType: "Tekstas", instruction: "Išrink perkančiosios organizacijos pavadinimą.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "objektas", key: "objektas", label: "Pirkimo objektas",
                    dataType: "Tekstas", instruction: "Trumpai aprašyk pirkimo objektą pagal šaltinį.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "klausimu_terminas", key: "klausimu_terminas", label: "Klausimų terminas",
                    dataType: "Data ir laikas", instruction: "Atskirk klausimų terminą nuo pasiūlymo pateikimo termino.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "pasiulymo_terminas", key: "pasiulymo_terminas", label: "Pasiūlymo terminas",
                    dataType: "Data ir laikas", instruction: "Rask galutinį terminą konkrečiai daliai. Pateik laiką, laiko juostą, šaltinį ir citatą.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "galiojimas", key: "galiojimas", label: "Pasiūlymo galiojimas",
                    dataType: "Tekstas", instruction: "Išrink pasiūlymo galiojimo laikotarpį.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "garantija", key: "garantija", label: "Garantija",
                    dataType: "Tekstas", instruction: "Išrink aiškiai dokumente nurodytas garantijos sąlygas.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "objekto_adresas", key: "objekto_adresas", label: "Objekto adresas",
                    dataType: "Tekstas", instruction: "Išrink darbų ar tiekimo objekto adresą; atskirk jį nuo užsakovo adreso.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "kontaktiniai_asmenys", key: "kontaktiniai_asmenys", label: "Kontaktiniai asmenys",
                    dataType: "Tekstas", instruction: "Išrink dokumentuose nurodytus kontaktus, pareigas ir kontaktinius duomenis.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "darbu_pradzia", key: "darbu_pradzia", label: "Darbų pradžia",
                    dataType: "Data", instruction: "Išrink aiškiai nurodytą darbų pradžios sąlygą arba datą.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "darbu_pabaiga", key: "darbu_pabaiga", label: "Darbų pabaiga",
                    dataType: "Data", instruction: "Išrink darbų pabaigos terminą; neinterpretuok neapibrėžtų datų.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "darbu_trukme", key: "darbu_trukme", label: "Darbų trukmė",
                    dataType: "Tekstas", instruction: "Išrink darbų trukmę ir išsaugok jos vienetą bei skaičiavimo pradžios sąlygą.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "numatoma_verte", key: "numatoma_verte", label: "Numatoma vertė",
                    dataType: "Suma", instruction: "Išrink tik aiškiai paskelbtą numatomą vertę, valiutą ir PVM traktavimą.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "pasiulymo_uztikrinimas", key: "pasiulymo_uztikrinimas", label: "Pasiūlymo užtikrinimas",
                    dataType: "Tekstas", instruction: "Išrink sumą, formą, galiojimo terminą ir taikymo sąlygas.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "sutarties_uztikrinimas", key: "sutarties_uztikrinimas", label: "Sutarties užtikrinimas",
                    dataType: "Tekstas", instruction: "Išrink sutarties įvykdymo užtikrinimo dydį, formą ir pateikimo terminą.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "mokejimo_salygos", key: "mokejimo_salygos", label: "Mokėjimo sąlygos",
                    dataType: "Tekstas", instruction: "Išrink mokėjimo etapus, terminus ir sąlygas.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "baudos_delspinigiai", key: "baudos_delspinigiai", label: "Baudos ir delspinigiai",
                    dataType: "Tekstas", instruction: "Išrink netesybas ir jų skaičiavimo pagrindą, nurodydamas šaltinį.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "kvalifikaciniai_reikalavimai", key: "kvalifikaciniai_reikalavimai", label: "Kvalifikaciniai reikalavimai",
                    dataType: "Tekstas", instruction: "Išrink privalomus tiekėjo kvalifikacijos ir įrodymo reikalavimus.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "privalomi_dokumentai", key: "privalomi_dokumentai", label: "Privalomi dokumentai",
                    dataType: "Tekstas", instruction: "Išrink visus pateiktinus dokumentus ir jų pateikimo sąlygas.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "techniniai_reikalavimai", key: "techniniai_reikalavimai", label: "Techniniai reikalavimai",
                    dataType: "Tekstas", instruction: "Apibendrink tik aiškiai patvirtinamus techninius reikalavimus ir jų šaltinius.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "vertinimo_kriterijai", key: "vertinimo_kriterijai", label: "Vertinimo kriterijai",
                    dataType: "Tekstas", instruction: "Išrink kriterijus, svorius, formules ir taikomas dalis.",
                    value: nil, status: .missing, source: nil, candidates: []),
        TenderField(id: "rizikos", key: "rizikos", label: "Galimos rizikos",
                    dataType: "Tekstas", instruction: "Pažymėk dokumentuose pagrįstas neaiškias, prieštaringas ar finansiškai reikšmingas sąlygas.",
                    value: nil, status: .missing, source: nil, candidates: []),
    ]

    private func migrate() throws {
        try execute(
            """
            PRAGMA journal_mode=WAL;
            PRAGMA foreign_keys=ON;
            CREATE TABLE IF NOT EXISTS schema_migrations(version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS tenders(
                id TEXT PRIMARY KEY, title TEXT NOT NULL, organization TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL, due_date TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS documents(
                id TEXT PRIMARY KEY, tender_id TEXT NOT NULL REFERENCES tenders(id) ON DELETE CASCADE,
                filename TEXT NOT NULL, relative_path TEXT NOT NULL, content_hash TEXT NOT NULL,
                version INTEGER NOT NULL, document_type TEXT NOT NULL, status TEXT NOT NULL,
                error TEXT, pages_json TEXT NOT NULL, created_at TEXT NOT NULL,
                UNIQUE(tender_id, content_hash)
            );
            CREATE TABLE IF NOT EXISTS fields(
                id TEXT NOT NULL, tender_id TEXT NOT NULL REFERENCES tenders(id) ON DELETE CASCADE,
                key TEXT NOT NULL, label TEXT NOT NULL, data_type TEXT NOT NULL, instruction TEXT NOT NULL,
                value TEXT, status TEXT NOT NULL, source_json TEXT, candidates_json TEXT NOT NULL,
                updated_at TEXT NOT NULL, locked INTEGER NOT NULL DEFAULT 0,
                auto_update INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(tender_id,key)
            );
            CREATE TABLE IF NOT EXISTS field_history(
                id TEXT PRIMARY KEY, tender_id TEXT NOT NULL REFERENCES tenders(id) ON DELETE CASCADE,
                field_key TEXT NOT NULL, value TEXT, status TEXT NOT NULL, source_json TEXT,
                changed_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS requirements(
                id TEXT PRIMARY KEY, tender_id TEXT NOT NULL REFERENCES tenders(id) ON DELETE CASCADE,
                lot TEXT, title TEXT NOT NULL, mandatory INTEGER NOT NULL, status TEXT NOT NULL,
                source_json TEXT NOT NULL, created_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS materials(
                id TEXT PRIMARY KEY, tender_id TEXT NOT NULL REFERENCES tenders(id) ON DELETE CASCADE,
                lot TEXT, position TEXT, name TEXT NOT NULL, specification TEXT NOT NULL,
                quantity TEXT, unit TEXT, unit_price TEXT, currency TEXT, vat_rate TEXT,
                status TEXT NOT NULL, source_json TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS material_change_history(
                id TEXT PRIMARY KEY, tender_id TEXT NOT NULL REFERENCES tenders(id) ON DELETE CASCADE,
                material_id TEXT NOT NULL, before_json TEXT NOT NULL, proposal_json TEXT NOT NULL,
                changed_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS tasks(
                id TEXT PRIMARY KEY, tender_id TEXT NOT NULL REFERENCES tenders(id) ON DELETE CASCADE,
                requirement_id TEXT, title TEXT NOT NULL, status TEXT NOT NULL,
                dedupe_key TEXT NOT NULL UNIQUE, created_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS price_items(
                id TEXT PRIMARY KEY, supplier TEXT NOT NULL, code TEXT NOT NULL, name TEXT NOT NULL,
                specification TEXT NOT NULL, unit TEXT NOT NULL, currency TEXT NOT NULL,
                unit_price TEXT NOT NULL, valid_until TEXT, version INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS suppliers(
                id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE, contact TEXT NOT NULL DEFAULT '',
                email TEXT NOT NULL DEFAULT '', phone TEXT NOT NULL DEFAULT '', website TEXT NOT NULL DEFAULT ''
            );
            CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS agent_actions(
                id TEXT PRIMARY KEY, tender_id TEXT NOT NULL REFERENCES tenders(id) ON DELETE CASCADE,
                action TEXT NOT NULL, input_json TEXT NOT NULL, status TEXT NOT NULL,
                result_json TEXT, created_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS document_text(
                document_id TEXT PRIMARY KEY REFERENCES documents(id) ON DELETE CASCADE,
                tender_id TEXT NOT NULL REFERENCES tenders(id) ON DELETE CASCADE, content TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS documents_by_tender ON documents(tender_id,created_at);
            CREATE INDEX IF NOT EXISTS requirements_by_tender ON requirements(tender_id,status);
            CREATE INDEX IF NOT EXISTS materials_by_tender ON materials(tender_id,lot,position);
            CREATE INDEX IF NOT EXISTS field_history_by_field ON field_history(tender_id,field_key,changed_at);
            INSERT OR IGNORE INTO schema_migrations(version,applied_at)
                VALUES(1,\(literal(now())));
            """
        )
        let columns = Set(try query("PRAGMA table_info(fields);").compactMap { $0["name"] })
        if !columns.contains("locked") {
            try execute("ALTER TABLE fields ADD COLUMN locked INTEGER NOT NULL DEFAULT 0;")
        }
        if !columns.contains("auto_update") {
            try execute("ALTER TABLE fields ADD COLUMN auto_update INTEGER NOT NULL DEFAULT 0;")
        }
        let materialColumns = Set(try query("PRAGMA table_info(materials);").compactMap { $0["name"] })
        let historyColumns = Set(try query("PRAGMA table_info(material_change_history);").compactMap { $0["name"] })
        if !historyColumns.contains("decision") {
            try execute("ALTER TABLE material_change_history ADD COLUMN decision TEXT NOT NULL DEFAULT 'accepted';")
        }
        if !historyColumns.contains("restored_at") {
            try execute("ALTER TABLE material_change_history ADD COLUMN restored_at TEXT;")
        }
        if !materialColumns.contains("unit_selling_price") {
            try execute("ALTER TABLE materials ADD COLUMN unit_selling_price TEXT;")
        }
        if !materialColumns.contains("selling_price_confirmed") {
            try execute("ALTER TABLE materials ADD COLUMN selling_price_confirmed INTEGER NOT NULL DEFAULT 0;")
        }
        for column in ["labor_cost", "transport_cost", "additional_cost", "overhead_cost", "risk_reserve", "markup_percent"]
        where !materialColumns.contains(column) {
            try execute("ALTER TABLE materials ADD COLUMN \(column) TEXT;")
        }
        try execute(
            "INSERT OR IGNORE INTO schema_migrations(version,applied_at) VALUES(2,\(literal(now())));"
        )
        let tenderIDs = try query("SELECT id FROM tenders;").compactMap { $0["id"] }
        for tenderID in tenderIDs {
            let existingKeys = Set(try fields(for: tenderID).map(\.key))
            for field in Self.defaultFields where !existingKeys.contains(field.key) {
                try saveField(field, tenderID: tenderID)
            }
        }
        try execute(
            "INSERT OR IGNORE INTO schema_migrations(version,applied_at) VALUES(3,\(literal(now())));"
        )
        try execute(
            "INSERT OR IGNORE INTO schema_migrations(version,applied_at) VALUES(4,\(literal(now())));"
        )
        try execute(
            "INSERT OR IGNORE INTO schema_migrations(version,applied_at) VALUES(5,\(literal(now())));"
        )
        try execute(
            "INSERT OR IGNORE INTO schema_migrations(version,applied_at) VALUES(6,\(literal(now())));"
        )
        try execute(
            "INSERT OR IGNORE INTO schema_migrations(version,applied_at) VALUES(7,\(literal(now())));"
        )
        try execute(
            "INSERT OR IGNORE INTO schema_migrations(version,applied_at) VALUES(8,\(literal(now())));"
        )
        try execute(
            "INSERT OR IGNORE INTO schema_migrations(version,applied_at) VALUES(9,\(literal(now())));"
        )
        try execute(
            "INSERT OR IGNORE INTO schema_migrations(version,applied_at) VALUES(10,\(literal(now())));"
        )
    }

    private func reload() throws {
        tenders = try loadTenders()
        if let selectedTenderID, !tenders.contains(where: { $0.id == selectedTenderID }) {
            self.selectedTenderID = nil
        }
        if let selectedTenderID {
            fields = try fields(for: selectedTenderID)
            fieldHistories = try fieldHistories(for: selectedTenderID)
            documents = try documents(for: selectedTenderID)
        } else {
            fields = []
            fieldHistories = [:]
            documents = []
            materials = []
            materialChangeEvents = []
            requirements = []
            tasks = []
        }
        if let selectedTenderID {
            materials = try materials(for: selectedTenderID)
            materialChangeEvents = try materialChangeHistory(tenderID: selectedTenderID)
            requirements = try requirements(for: selectedTenderID)
            tasks = try tasks(for: selectedTenderID)
        }
    }

    private func loadTenders() throws -> [TenderRecord] {
        try query("SELECT id,title,organization,status,due_date,updated_at FROM tenders ORDER BY updated_at DESC;")
            .compactMap { row in
                guard let id = row["id"], let title = row["title"] else { return nil }
                return TenderRecord(
                    id: id, title: title, organization: row["organization"] ?? "",
                    status: row["status"] ?? "Rengiama", dueDate: row["due_date"],
                    updatedAt: row["updated_at"] ?? ""
                )
            }
    }

    private func fields(for tenderID: String) throws -> [TenderField] {
        try query(
            """
            SELECT id,key,label,data_type,instruction,value,status,source_json,candidates_json,locked,auto_update
            FROM fields WHERE tender_id=\(literal(tenderID)) ORDER BY label;
            """
        ).compactMap { row in
            guard let id = row["id"], let key = row["key"], let label = row["label"] else { return nil }
            let source = row["source_json"].flatMap { try? JSONDecoder().decode(Evidence.self, from: Data($0.utf8)) }
            let candidates = row["candidates_json"].flatMap { try? JSONDecoder().decode([FieldCandidate].self, from: Data($0.utf8)) } ?? []
            return TenderField(
                id: id, key: key, label: label, dataType: row["data_type"] ?? "Tekstas",
                instruction: row["instruction"] ?? "", value: row["value"],
                status: ReviewStatus(rawValue: row["status"] ?? "missing") ?? .missing,
                source: source, candidates: candidates,
                isLocked: row["locked"] == "1", autoUpdate: row["auto_update"] == "1"
            )
        }
    }

    func documents(for tenderID: String) throws -> [DocumentRecord] {
        try query(
            """
            SELECT id,tender_id,filename,relative_path,content_hash,version,document_type,status,error
            FROM documents WHERE tender_id=\(literal(tenderID)) ORDER BY created_at DESC;
            """
        ).compactMap { row in
            guard let id = row["id"], let tenderID = row["tender_id"],
                  let filename = row["filename"], let relativePath = row["relative_path"],
                  let hash = row["content_hash"] else { return nil }
            return DocumentRecord(
                id: id, tenderID: tenderID, filename: filename, relativePath: relativePath,
                contentHash: hash, version: Int(row["version"] ?? "1") ?? 1,
                documentType: row["document_type"] ?? "",
                status: ReviewStatus(rawValue: row["status"] ?? "missing") ?? .missing,
                error: row["error"]
            )
        }
    }

    private func document(tenderID: String, hash: String) throws -> DocumentRecord? {
        try documents(for: tenderID).first(where: { $0.contentHash == hash })
    }

    private func nextDocumentVersion(tenderID: String, filename: String) throws -> Int {
        let rows = try query(
            """
            SELECT COALESCE(MAX(version),0) AS version FROM documents
            WHERE tender_id=\(literal(tenderID)) AND filename=\(literal(filename));
            """
        )
        return (Int(rows.first?["version"] ?? "0") ?? 0) + 1
    }

    private func saveField(_ field: TenderField, tenderID: String) throws {
        let source = try field.source.map { try JSONEncoder().encode($0) }
        let candidates = try JSONEncoder().encode(field.candidates)
        let previous = try query(
            """
            SELECT value,status,source_json FROM fields
            WHERE tender_id=\(literal(tenderID)) AND key=\(literal(field.key)) LIMIT 1;
            """
        ).first
        let sourceText = source.map { String(decoding: $0, as: UTF8.self) }
        if let previous,
           previous["value"] != field.value
            || previous["status"] != field.status.rawValue
            || previous["source_json"] != sourceText {
            try execute(
                """
                INSERT INTO field_history(id,tender_id,field_key,value,status,source_json,changed_at)
                VALUES(\(literal(UUID().uuidString)),\(literal(tenderID)),\(literal(field.key)),
                \(nullableLiteral(previous["value"])),\(literal(previous["status"] ?? "missing")),
                \(nullableLiteral(previous["source_json"])),\(literal(now())));
                """
            )
        }
        try execute(
            """
            INSERT INTO fields(id,tender_id,key,label,data_type,instruction,value,status,source_json,candidates_json,updated_at,locked,auto_update)
            VALUES(\(literal(field.id)),\(literal(tenderID)),\(literal(field.key)),\(literal(field.label)),
            \(literal(field.dataType)),\(literal(field.instruction)),\(nullableLiteral(field.value)),
            \(literal(field.status.rawValue)),\(nullableLiteral(source.map { String(decoding: $0, as: UTF8.self) })),
            \(literal(String(decoding: candidates, as: UTF8.self))),\(literal(now())),
            \(field.isLocked ? 1 : 0),\(field.autoUpdate ? 1 : 0))
            ON CONFLICT(tender_id,key) DO UPDATE SET
                value=excluded.value,status=excluded.status,source_json=excluded.source_json,
                candidates_json=excluded.candidates_json,instruction=excluded.instruction,
                data_type=excluded.data_type,updated_at=excluded.updated_at,
                locked=excluded.locked,auto_update=excluded.auto_update;
            """
        )
    }

    private func execute(_ sql: String) throws {
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, sql, nil, nil, &message) == SQLITE_OK else {
            let detail = message.map { String(cString: $0) } ?? "SQLite klaida."
            sqlite3_free(message)
            throw TenderError.database(detail)
        }
    }

    private func query(_ sql: String) throws -> [[String: String]] {
        try Self.query(database: database, sql: sql)
    }

    private static func query(database: OpaquePointer?, sql: String) throws -> [[String: String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw TenderError.database(database.flatMap { sqlite3_errmsg($0) }.map(String.init(cString:)) ?? "SQLite užklausos klaida.")
        }
        defer { sqlite3_finalize(statement) }
        var output: [[String: String]] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else {
                let message = database.flatMap { sqlite3_errmsg($0) }.map(String.init(cString:)) ?? "SQLite užklausos klaida."
                throw TenderError.database(message)
            }
            var row: [String: String] = [:]
            for column in 0..<sqlite3_column_count(statement) {
                guard let name = sqlite3_column_name(statement, column) else { continue }
                if let text = sqlite3_column_text(statement, column) {
                    row[String(cString: name)] = String(cString: text)
                }
            }
            output.append(row)
        }
        return output
    }

    private func literal(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    private func nullableLiteral(_ value: String?) -> String {
        value.map(literal) ?? "NULL"
    }

    private func now() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func quoteSupports(value: String, dataType: String, quote: String) throws -> Bool {
        let type = normalize(dataType)
        if ["skaicius", "kiekis", "number", "quantity", "kaina", "suma", "amount", "price"].contains(type) {
            guard let expected = CostCalculator.parseDecimal(value) else { return false }
            let pattern = #"(?<![\p{L}\p{N}.,])[+-]?[0-9]+(?:[.,][0-9]+)?(?![\p{L}\p{N}]|[.,][0-9])"#
            let regex = try NSRegularExpression(pattern: pattern)
            return regex.matches(in: quote, range: NSRange(quote.startIndex..., in: quote)).contains { match in
                guard let range = Range(match.range, in: quote),
                      let actual = CostCalculator.parseDecimal(String(quote[range])) else { return false }
                return actual == expected
            }
        }
        func words(_ text: String) -> String {
            let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "lt_LT"))
            let characters: [Character] = folded.map { character in
                character.isLetter || character.isNumber ? character : " "
            }
            return String(characters).split(separator: " ").joined(separator: " ")
        }
        let wanted = words(value)
        return !wanted.isEmpty && (" " + words(quote) + " ").contains(" " + wanted + " ")
    }

    private static func isValid(value: String, dataType: String) -> Bool {
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        let type = normalize(dataType)
        if ["tekstas", "text", "string"].contains(type) { return true }
        if ["data", "data ir laikas", "date", "datetime"].contains(type) {
            return cleaned.rangeOfCharacter(from: .decimalDigits) != nil
        }
        if ["skaicius", "kiekis", "number", "quantity", "kaina", "suma", "amount", "price"].contains(type) {
            let normalizedNumber = cleaned
                .replacingOccurrences(of: "\u{00a0}", with: "")
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: ",", with: ".")
            return Decimal(string: normalizedNumber) != nil
        }
        if ["taip/ne", "taip arba ne", "boolean", "bool"].contains(type) {
            return ["taip", "ne", "yes", "no", "true", "false"].contains(normalize(cleaned))
        }
        return true
    }

    private func replaceData(database sourceDatabase: URL, sources sourceSources: URL, with manager: FileManager) throws {
        for url in [
            AppPaths.database,
            AppPaths.database.appendingPathExtension("wal"),
            AppPaths.database.appendingPathExtension("shm"),
            AppPaths.documents
        ] where manager.fileExists(atPath: url.path) {
            try manager.removeItem(at: url)
        }
        try manager.copyItem(at: sourceDatabase, to: AppPaths.database)
        try manager.copyItem(at: sourceSources, to: AppPaths.documents)
    }

    private func runDitto(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        let errorPipe = Pipe()
        process.standardError = errorPipe
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw TenderError.database("Nepavyko paleisti vietinės atsarginės kopijos priemonės: \(error.localizedDescription)")
        }
        guard process.terminationStatus == 0 else {
            let detail = String(
                data: errorPipe.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw TenderError.database("Atsarginės kopijos operacija nepavyko. \(detail)")
        }
    }

    private static func validateBackup(database url: URL, bundle: URL, manager: FileManager) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw TenderError.database("Atsarginės kopijos duomenų bazės atverti nepavyko.")
        }
        defer { sqlite3_close(handle) }
        let rows = try query(database: handle, sql: "PRAGMA integrity_check;")
        guard rows.first?["integrity_check"] == "ok" else {
            throw TenderError.database("Atsarginė kopija pažeista; esami duomenys nepakeisti.")
        }
        let foreignKeyErrors = try query(database: handle, sql: "PRAGMA foreign_key_check;")
        guard foreignKeyErrors.isEmpty else {
            throw TenderError.database("Atsarginės kopijos ryšiai pažeisti; esami duomenys nepakeisti.")
        }
        for row in try query(database: handle, sql: "SELECT relative_path FROM documents;") {
            guard let path = row["relative_path"],
                  manager.fileExists(atPath: bundle.appendingPathComponent(path).path) else {
                throw TenderError.database("Atsarginėje kopijoje trūksta vieno ar daugiau dokumentų; esami duomenys nepakeisti.")
            }
        }
    }
}
