import Foundation

enum LocalTenderAction: String, CaseIterable {
    case detectMissingInformation
    case compareSupplierPrices

    var description: String {
        switch self {
        case .detectMissingInformation: "Surasti pozicijas be patvirtintos pardavimo kainos."
        case .compareSupplierPrices: "Palyginti tikslius vietinių tiekėjų kainyno atitikmenis."
        }
    }

    var inputSchema: String { #"{"type":"object","properties":{},"additionalProperties":false}"# }
    var resultSchema: String { #"{"type":"object","properties":{"message":{"type":"string"}},"required":["message"],"additionalProperties":false}"# }
    var requiresConfirmation: Bool { false }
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
        if normalized.hasPrefix("palygink") && normalized.contains("tiekej") { return .compareSupplierPrices }
        return nil
    }

    func run(_ action: LocalTenderAction, tenderID: String) throws -> String {
        let eventID = try store.startAgentAction(action: action.rawValue, tenderID: tenderID)
        do {
            let result: String
            switch action {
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
                var lines: [String] = []
                for item in materials {
                    guard let unit = item.unit, !unit.isEmpty, !item.specification.isEmpty,
                          let currency = item.currency, !currency.isEmpty else {
                        lines.append("\(item.name): trūksta specifikacijos, vieneto arba valiutos.")
                        continue
                    }
                    let match = try store.exactPriceMatch(name: item.name, specification: item.specification,
                                                          unit: unit, currency: currency, date: date)
                    if match.candidates.isEmpty {
                        lines.append("\(item.name): tikslių kainyno atitikmenų nerasta.")
                    } else {
                        let candidates = match.candidates.map {
                            "\($0.supplier): \(NSDecimalNumber(decimal: $0.unitPrice).stringValue) \($0.currency)/\($0.unit)"
                        }.joined(separator: ", ")
                        lines.append("\(item.name): \(candidates).")
                    }
                }
                result = lines.isEmpty ? "Konkurse nėra medžiagų pozicijų." :
                    "Tikslūs kainyno kandidatai, kuriuos būtina patikrinti; kainos nekeistos:\n" + lines.joined(separator: "\n")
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
}
