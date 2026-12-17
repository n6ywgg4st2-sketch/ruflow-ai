import CryptoKit
import Foundation

struct ApprovedTemplateMapping: Codable, Equatable {
    let target: String
    let key: String
    let worksheet: String
    let valueType: ExcelValueType
}

private struct ApprovedTemplateMappings: Codable {
    let version: Int
    let fileType: String
    let mappings: [ApprovedTemplateMapping]
}

enum TemplateMappings {
    static func fingerprint(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    static func save(_ mappings: [ApprovedTemplateMapping], fileType: String,
                     fingerprint: String, allowedKeys: Set<String>, store: TenderStore) throws {
        try validate(mappings, fileType: fileType, fingerprint: fingerprint, allowedKeys: allowedKeys)
        let data = try JSONEncoder().encode(ApprovedTemplateMappings(version: 1, fileType: fileType, mappings: mappings))
        try store.saveSetting(key: "template_mappings:\(fingerprint)", value: String(decoding: data, as: UTF8.self))
    }

    @MainActor
    static func load(fileType: String, fingerprint: String, allowedKeys: Set<String>,
                     store: TenderStore) throws -> [ApprovedTemplateMapping]? {
        guard let json = try store.setting(key: "template_mappings:\(fingerprint)") else { return nil }
        let record = try JSONDecoder().decode(ApprovedTemplateMappings.self, from: Data(json.utf8))
        guard record.version == 1, record.fileType == fileType else {
            throw TenderError.invalidInput("Išsaugotų šablono susiejimų tipas arba versija netinkami.")
        }
        try validate(record.mappings, fileType: fileType, fingerprint: fingerprint, allowedKeys: allowedKeys)
        return record.mappings
    }

    private static func validate(_ mappings: [ApprovedTemplateMapping], fileType: String,
                                 fingerprint: String, allowedKeys: Set<String>) throws {
        guard ["xlsx", "docx", "pdf"].contains(fileType),
              fingerprint.count == 64, fingerprint.allSatisfy({ "0123456789abcdef".contains($0) }),
              !mappings.isEmpty else {
            throw TenderError.invalidInput("Nenurodytas tinkamas šablonas arba nėra susiejimų.")
        }
        var targets = Set<String>()
        for mapping in mappings {
            guard !mapping.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !mapping.key.isEmpty, allowedKeys.contains(mapping.key),
                  CustomerDocumentPolicy.canAutofillField(key: mapping.key, label: ""),
                  (fileType == "xlsx" ? !mapping.worksheet.isEmpty : mapping.worksheet.isEmpty),
                  (fileType != "xlsx" ||
                   mapping.target.range(of: #"^[A-Z]+[1-9][0-9]*$"#, options: .regularExpression) != nil),
                  targets.insert("\(mapping.worksheet)\u{0}\(mapping.target)").inserted else {
                throw TenderError.invalidInput("Susiejimas tuščias, pasikartojantis, nepatvirtintas arba nurodo vidinį lauką.")
            }
        }
    }
}
