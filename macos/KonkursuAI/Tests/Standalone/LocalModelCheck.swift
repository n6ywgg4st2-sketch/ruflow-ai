import Foundation

extension Bundle {
    static var module: Bundle { .main }
}

@main
struct LocalModelCheck {
    static func main() {
        do {
            guard (3...4).contains(CommandLine.arguments.count) else {
                throw TenderError.invalidInput("Nurodykite llama-cli, GGUF modelio ir pasirinktinai testinio PDF kelius.")
            }
            let client = LocalModelClient(executablePath: CommandLine.arguments[1], modelPath: CommandLine.arguments[2])
            print(try client.testModel())
            if CommandLine.arguments.count == 4 {
                let url = URL(fileURLWithPath: CommandLine.arguments[3])
                let pages = try DocumentProcessor.read(url)
                let document = DocumentRecord(id: "pdf-test", tenderID: "pdf-test", filename: url.lastPathComponent,
                    relativePath: "", contentHash: "", version: 1, documentType: "pdf", status: .ready, error: nil)
                let field = TenderField(id: "tender_number", key: "tender_number", label: "Konkurso numeris",
                    dataType: "Tekstas", instruction: "Ištrauk tik konkurso numerį ir tikslią citatą.",
                    value: nil, status: .missing, source: nil, candidates: [])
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
                print("Iš PDF ištrauktas konkurso numeris KAI-2026 su patikrinta šaltinio citata.")
            }
        } catch {
            FileHandle.standardError.write(Data("AI testas nepavyko: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
