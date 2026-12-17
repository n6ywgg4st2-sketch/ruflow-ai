import Combine
import CryptoKit
import Foundation

struct LocalModelPreset: Identifiable {
    let id: String
    let name: String
    let repository: String
    let filename: String
    let size: UInt64
    let sha256: String
    let memoryNote: String

    var downloadURL: URL {
        URL(string: "https://huggingface.co/\(repository)/resolve/main/\(filename)?download=true")!
    }

    var repositoryURL: URL {
        URL(string: "https://huggingface.co/\(repository)")!
    }

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file)
    }

    static let qwen3_8B = LocalModelPreset(
        id: "qwen3-8b-q4km",
        name: "Qwen3-8B Q4_K_M",
        repository: "Qwen/Qwen3-8B-GGUF",
        filename: "Qwen3-8B-Q4_K_M.gguf",
        size: 5_027_783_488,
        sha256: "d98cdcbd03e17ce47681435b5150e34c1417f50b5c0019dd560e4882c5745785",
        memoryNote: "16 GB atmintyje veikia su ribotu kontekstu; 4B variantas palieka daugiau vietos kitoms programoms."
    )

    static let qwen3_4B = LocalModelPreset(
        id: "qwen3-4b-q4km",
        name: "Qwen3-4B Q4_K_M",
        repository: "Qwen/Qwen3-4B-GGUF",
        filename: "Qwen3-4B-Q4_K_M.gguf",
        size: 2_497_280_256,
        sha256: "7485fe6f11af29433bc51cab58009521f205840f5b4ae3a32fa7f92e8534fdf5",
        memoryNote: "Rekomenduojamas variantas 16 GB Mac: mažesnis atminties poreikis, trumpesnis atsakas."
    )

    static let all = [qwen3_4B, qwen3_8B]
}

@MainActor
final class ModelDownloader: ObservableObject {
    @Published private(set) var progress = 0.0
    @Published private(set) var isDownloading = false

    private var session: URLSession?
    private var delegate: ModelDownloadDelegate?

    func download(_ preset: LocalModelPreset) async throws -> URL {
        guard !isDownloading else {
            throw TenderError.invalidInput("Modelio atsisiuntimas jau vyksta.")
        }
        try AppPaths.prepare()
        let destination = AppPaths.models.appendingPathComponent(preset.filename)
        if FileManager.default.fileExists(atPath: destination.path) {
            guard try Self.sha256(of: destination) == preset.sha256 else {
                throw TenderError.invalidModel("Esamo \(preset.name) failo SHA-256 neatitinka oficialaus failo.")
            }
            return destination
        }

        let partial = AppPaths.models.appendingPathComponent(".\(preset.filename).download")
        try? FileManager.default.removeItem(at: partial)
        progress = 0
        isDownloading = true
        defer {
            isDownloading = false
            session?.invalidateAndCancel()
            session = nil
            delegate = nil
        }

        let downloadDelegate = ModelDownloadDelegate(
            destination: partial,
            expectedBytes: preset.size,
            progressHandler: { [weak self] value in
                Task { @MainActor in self?.progress = value }
            }
        )
        delegate = downloadDelegate
        session = URLSession(configuration: .default, delegate: downloadDelegate, delegateQueue: nil)
        let downloaded = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            downloadDelegate.completion = { result in continuation.resume(with: result) }
            session?.downloadTask(with: preset.downloadURL).resume()
        }
        do {
            let actualSize = try FileManager.default.attributesOfItem(atPath: downloaded.path)[.size] as? NSNumber
            guard actualSize?.uint64Value == preset.size else {
                throw TenderError.invalidModel("Atsiųsto \(preset.name) failo dydis neatitinka oficialaus modelio.")
            }
            guard try Self.sha256(of: downloaded) == preset.sha256 else {
                throw TenderError.invalidModel("Atsiųsto \(preset.name) failo SHA-256 neatitinka oficialaus modelio.")
            }
            try FileManager.default.moveItem(at: downloaded, to: destination)
            progress = 1
            return destination
        } catch {
            try? FileManager.default.removeItem(at: downloaded)
            throw error
        }
    }

    func importFile(_ source: URL) async throws -> URL {
        guard !isDownloading else {
            throw TenderError.invalidInput("Modelio importas arba atsisiuntimas jau vyksta.")
        }
        guard source.pathExtension.lowercased() == "gguf" else {
            throw TenderError.invalidInput("Importuoti galima tik GGUF modelio failą.")
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        guard size >= 1024 * 1024, size <= MacHardwareProfile.current.recommendedModelMemory else {
            throw TenderError.modelUnavailable("Modelio dydis tuščias arba viršija šiam Mac rekomenduojamą \(ByteCountFormatter.string(fromByteCount: Int64(clamping: MacHardwareProfile.current.recommendedModelMemory), countStyle: .memory)) atminties ribą.")
        }
        let input = try FileHandle(forReadingFrom: source)
        let magic = try input.read(upToCount: 4)
        try input.close()
        guard magic == Data("GGUF".utf8) else {
            throw TenderError.invalidModel("Pasirinktas failas neturi galiočios GGUF antraštės.")
        }
        try AppPaths.prepare()
        let destination = AppPaths.models.appendingPathComponent(source.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw TenderError.invalidInput("Toks modelis jau yra programos vietinėje saugykloje.")
        }
        let partial = AppPaths.models.appendingPathComponent(".\(UUID().uuidString).gguf")
        isDownloading = true
        progress = 0
        defer { isDownloading = false }
        do {
            try await Task.detached(priority: .utility) {
                try FileManager.default.copyItem(at: source, to: partial)
            }.value
            let copiedSize = (try FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? NSNumber)?.uint64Value
            guard copiedSize == size else {
                throw TenderError.invalidModel("Importuoto GGUF failo dydis pasikeitė kopijavimo metu.")
            }
            try FileManager.default.moveItem(at: partial, to: destination)
            progress = 1
            return destination
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    private static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private final class ModelDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let destination: URL
    let expectedBytes: UInt64
    let progressHandler: (Double) -> Void
    var completion: ((Result<URL, Error>) -> Void)?

    init(destination: URL, expectedBytes: UInt64, progressHandler: @escaping (Double) -> Void) {
        self.destination = destination
        self.expectedBytes = expectedBytes
        self.progressHandler = progressHandler
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : Int64(clamping: expectedBytes)
        progressHandler(min(1, Double(totalBytesWritten) / Double(expected)))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            completion?(.success(destination))
        } catch {
            completion?(.failure(TenderError.modelUnavailable(
                "Nepavyko laikinai išsaugoti atsisiųsto modelio: \(error.localizedDescription)"
            )))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { completion?(.failure(error)) }
    }
}
