import Foundation

public final class TranscriptionClient {
    static let endpoint = URL(string: "https://chatgpt.com/backend-api/transcribe")!
    static let maximumAudioBytes = 20_000_000
    static let maximumResponseBytes = 1_048_576
    private let session: URLSession
    private let ownsSession: Bool

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 110
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
        ownsSession = true
    }

    init(session: URLSession) { self.session = session; ownsSession = false }

    deinit { if ownsSession { session.invalidateAndCancel() } }

    public func transcribe(file: URL, language: String? = nil) async throws -> String {
        let types = ["wav": "audio/wav", "m4a": "audio/mp4", "mp4": "audio/mp4", "mp3": "audio/mpeg",
                     "webm": "audio/webm", "ogg": "audio/ogg", "flac": "audio/flac"]
        guard let contentType = types[file.pathExtension.lowercased()] else { throw DictationError.invalidAudio }
        let audio = try Self.readAudio(file)
        let multipart = MultipartAudio(audio: audio, filename: "dictation.\(file.pathExtension.lowercased())",
                                       contentType: contentType, language: language)
        let current = try CodexCredentials.load()
        let credentials = current.needsRefresh ? try await CodexTokenRefresh.refresh() : current
        do {
            return try await request(multipart, credentials: credentials)
        } catch DictationError.service(401) {
            try Task.checkCancellation()
            return try await request(multipart, credentials: CodexTokenRefresh.refresh())
        }
    }

    /// Stat is only a preflight: enforce the bound while reading too, including an import that grows.
    static func readAudio(_ file: URL) throws -> Data {
        try Task.checkCancellation()
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue > 0 else { throw DictationError.invalidAudio }
        guard size.intValue < maximumAudioBytes else { throw DictationError.audioTooLarge }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            try Task.checkCancellation()
            guard data.count + chunk.count < maximumAudioBytes else { throw DictationError.audioTooLarge }
            data.append(chunk)
        }
        guard !data.isEmpty else { throw DictationError.invalidAudio }
        return data
    }

    func request(_ multipart: MultipartAudio, credentials: CodexCredentials) async throws -> String {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(credentials.accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        request.setValue("multipart/form-data; boundary=\(multipart.boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("GPTVoice", forHTTPHeaderField: "User-Agent")
        request.setValue("codex_dictation", forHTTPHeaderField: "originator")
        request.httpBody = multipart.body
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse else { throw DictationError.invalidResponse }
        guard response.statusCode == 200 else { throw DictationError.service(response.statusCode) }
        guard response.expectedContentLength <= Int64(Self.maximumResponseBytes) else { throw DictationError.invalidResponse }
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.maximumResponseBytes else { throw DictationError.invalidResponse }
            data.append(byte)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = object["text"] as? String else { throw DictationError.invalidResponse }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DictationError.emptyTranscript }
        return text
    }
}
