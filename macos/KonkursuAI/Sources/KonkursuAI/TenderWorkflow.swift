import Combine
import Foundation

@MainActor
final class TenderWorkflow: ObservableObject {
    private let store: TenderStore

    init(store: TenderStore) {
        self.store = store
    }

    func importDocument(tenderID: String, from url: URL) throws {
        let document = try store.importDocument(tenderID: tenderID, sourceURL: url)
        Task { await processDocument(document.id) }
    }

    func resumePendingDocuments() {
        do {
            for document in try store.allDocumentsNeedingProcessing() {
                Task { await processDocument(document.id) }
            }
        } catch {
            store.setError(error)
        }
    }

    func analyzeAgain(documentID: String) {
        Task { await analyzeFields(documentID: documentID) }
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
        let configuredPath = try store.setting(key: "llama_cli_path") ?? ""
        let executable = configuredPath.isEmpty ? (LocalModelClient.bundledExecutablePath ?? "") : configuredPath
        let model = try store.setting(key: "gguf_model_path") ?? ""
        guard !executable.isEmpty, !model.isEmpty else { return nil }
        return LocalModelClient(executablePath: executable, modelPath: model)
    }
}
