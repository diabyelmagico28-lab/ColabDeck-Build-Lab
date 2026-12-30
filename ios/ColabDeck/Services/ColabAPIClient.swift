import Foundation
import CryptoKit

enum ColabAPIError: LocalizedError {
    case invalidURL
    case unauthorized
    case serverError(Int, String)
    case decodingError(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "رابط الخادم غير صالح."
        case .unauthorized:
            return "رمز الجلسة (Token) غير صحيح أو منتهي الصلاحية."
        case .serverError(let code, let detail):
            return "خطأ من الخادم (\(code)): \(detail)"
        case .decodingError(let detail):
            return "تعذر قراءة استجابة الخادم: \(detail)"
        case .emptyResponse:
            return "لم يتم استلام بيانات من الخادم."
        }
    }
}

private final class DeckRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let source = task.originalRequest?.url, let next = request.url,
              source.scheme?.lowercased() == next.scheme?.lowercased(),
              source.host?.lowercased() == next.host?.lowercased(), source.port == next.port else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

final class ColabAPIClient {
    let baseURLString: String
    let token: String
    private let session: URLSession

    init(baseURL: String, token: String) {
        self.baseURLString = Self.normalizeBaseURL(baseURL)
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 1800
        self.session = URLSession(configuration: config, delegate: DeckRedirectDelegate(), delegateQueue: nil)
    }

    static func normalizeBaseURL(_ raw: String) -> String {
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasSuffix("/") {
            clean.removeLast()
        }
        if clean.lowercased().hasSuffix("/v1") {
            clean = String(clean.dropLast(3))
        }
        while clean.hasSuffix("/") {
            clean.removeLast()
        }
        if !clean.isEmpty && !clean.lowercased().hasPrefix("http://") && !clean.lowercased().hasPrefix("https://") {
            let scheme = Self.isLocalHost(clean) ? "http" : "https"
            clean = "\(scheme)://\(clean)"
        }
        return clean
    }

    private static func isLocalHost(_ rawHostAndPort: String) -> Bool {
        let authority = rawHostAndPort.split(separator: "/", maxSplits: 1).first.map(String.init) ?? rawHostAndPort
        let host: String
        if authority.hasPrefix("["), let endBracket = authority.firstIndex(of: "]") {
            host = String(authority[authority.index(after: authority.startIndex)..<endBracket]).lowercased()
        } else {
            host = (authority.split(separator: ":", maxSplits: 1).first.map(String.init) ?? authority).lowercased()
        }
        if host == "localhost" || host == "::1" || host.hasPrefix("127.") || host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasSuffix(".local") {
            return true
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }

    private func encodePathSegment(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    deinit { session.invalidateAndCancel() }

    func invalidate() {
        session.finishTasksAndInvalidate()
    }

    private func makeURL(path: String, queryItems: [URLQueryItem]? = nil) throws -> URL {
        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        guard var components = URLComponents(string: baseURLString + cleanPath) else {
            throw ColabAPIError.invalidURL
        }
        if let queryItems = queryItems, !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw ColabAPIError.invalidURL
        }
        if url.scheme?.lowercased() == "http", let host = url.host, !Self.isLocalHost(host) {
            throw ColabAPIError.serverError(0, "يُسمح باتصال HTTP للشبكة المحلية فقط. استخدم HTTPS للخوادم البعيدة.")
        }
        return url
    }

    private func makeRequest(
        path: String,
        method: String = "GET",
        body: Data? = nil,
        contentType: String? = "application/json",
        timeoutInterval: TimeInterval? = nil,
        queryItems: [URLQueryItem]? = nil
    ) throws -> URLRequest {
        var req = URLRequest(url: try makeURL(path: path, queryItems: queryItems))
        req.httpMethod = method
        req.setValue(UUID().uuidString, forHTTPHeaderField: "X-Request-ID")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType = contentType, body != nil {
            req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if let timeoutInterval = timeoutInterval {
            req.timeoutInterval = timeoutInterval
        }
        req.httpBody = body
        return req
    }

    private func validateHTTPResponse(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw ColabAPIError.emptyResponse
        }
        if http.statusCode == 401 {
            throw ColabAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String
            let text = detail ?? String(data: data, encoding: .utf8) ?? "خطأ غير معروف"
            throw ColabAPIError.serverError(http.statusCode, text)
        }
    }

    func setPushDevice(_ device: String, enabled: Bool) async throws {
        guard URL(string: baseURLString)?.scheme == "https" else { throw URLError(.secureConnectionFailed) }
        let body = try JSONSerialization.data(withJSONObject: ["device":device, "enabled":enabled])
        let req = try makeRequest(path: "/api/push/device", method: "POST", body: body, timeoutInterval: 10)
        let (data,response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
    }

    func exchangePairing(_ code: String) async throws -> String {
        guard let url = URL(string: baseURLString), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              code.range(of: #"^[a-zA-Z0-9_-]{43}$"#, options: .regularExpression) != nil else {
            throw ColabAPIError.invalidURL
        }
        var request = try makeRequest(path: "/api/pair/exchange", method: "POST", timeoutInterval: 15)
        request.setValue("Pair " + code, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)
        struct Result: Decodable { let token: String }
        let value = try JSONDecoder().decode(Result.self, from: data).token
        guard !value.isEmpty else { throw ColabAPIError.emptyResponse }
        return value
    }

    struct TunnelBinding: Codable {
        let workspace: String
        let origins: [String]
    }

    static func validTunnelOrigin(_ origin: String) -> Bool {
        guard origin.range(of: #"^https://[a-z0-9.-]+(?::[0-9]{1,5})?$"#, options: .regularExpression) != nil,
              let url = URL(string: origin), let host = url.host, !host.isEmpty else { return false }
        return (1...65535).contains(url.port ?? 443)
    }

    private var routeKey: String {
        let digest = SHA256.hash(data: Data((baseURLString + "|" + token).utf8))
        return "deck.routes." + Data(digest).base64EncodedString()
    }

    var tunnelBinding: TunnelBinding? {
        guard let data = UserDefaults.standard.data(forKey: routeKey) else { return nil }
        return try? JSONDecoder().decode(TunnelBinding.self, from: data)
    }

    func forgetRoutes() { UserDefaults.standard.removeObject(forKey: routeKey) }

    func rememberRoutes(_ health: HealthResponse) {
        guard let id = health.workspaceID, let configured = health.tunnelOrigins,
              baseURLString.hasPrefix("https://") else { return }
        let origins = Array(configured.filter(Self.validTunnelOrigin).prefix(6))
        let binding = TunnelBinding(workspace: id, origins: origins)
        if let data = try? JSONEncoder().encode(binding) {
            UserDefaults.standard.set(data, forKey: routeKey)
        }
    }

    static func tunnelProof(nonce: String, token: String) -> String {
        let key = SymmetricKey(data: Data(token.utf8))
        let signature = HMAC<SHA256>.authenticationCode(for: Data(("colabdeck-route-v1:" + nonce).utf8), using: key)
        return signature.map { String(format: "%02x", $0) }.joined()
    }

    func verifyTunnel() async throws {
        guard Self.validTunnelOrigin(baseURLString) else { throw ColabAPIError.invalidURL }
        let nonce = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        var req = try makeRequest(path: "/api/tunnel/probe", timeoutInterval: 5,
                                  queryItems: [URLQueryItem(name: "nonce", value: nonce)])
        req.setValue(nil, forHTTPHeaderField: "Authorization")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.httpShouldHandleCookies = false
        let (data,response) = try await session.data(for: req)
        struct Probe: Decodable { let proof: String }
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 512,
              try JSONDecoder().decode(Probe.self, from: data).proof == Self.tunnelProof(nonce: nonce, token: token)
        else { throw ColabAPIError.unauthorized }
    }

    func fetchHealth() async throws -> HealthResponse {
        let req = try makeRequest(path: "/api/health", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        do {
            return try JSONDecoder().decode(HealthResponse.self, from: data)
        } catch {
            throw ColabAPIError.decodingError(error.localizedDescription)
        }
    }

    func fetchCatalog() async throws -> CatalogResponse {
        let req = try makeRequest(path: "/api/catalog", timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        do {
            return try JSONDecoder().decode(CatalogResponse.self, from: data)
        } catch {
            throw ColabAPIError.decodingError(error.localizedDescription)
        }
    }

    func unloadModels() async throws -> UnloadResponse {
        let req = try makeRequest(path: "/api/models/unload", method: "POST")
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(UnloadResponse.self, from: data)
    }

    func deleteModel(modelID: String) async throws -> DeleteModelResponse {
        let body = try JSONSerialization.data(withJSONObject: ["model_id": modelID])
        let req = try makeRequest(path: "/api/models/delete", method: "POST", body: body)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(DeleteModelResponse.self, from: data)
    }

    func startInstallJob(modelID: String, category: String? = nil) async throws -> ServerJobItem {
        var payload: [String: String] = ["model_id": modelID]
        if let category = category {
            payload["category"] = category
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let req = try makeRequest(path: "/api/models/install/job", method: "POST", body: body)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(ServerJobItem.self, from: data)
    }

    func fetchJobs() async throws -> [ServerJobItem] {
        let req = try makeRequest(path: "/api/jobs", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(JobsListResponse.self, from: data).jobs
    }

    func submitStudio(_ id: String, prompt: String, seed: Int?, audio: Data?, language: String) async throws -> VideoJobResponse {
        struct Payload: Encodable {
            let model_id: String
            let prompt: String
            let seed: Int?
            let audio_base64: String
            let language: String
        }
        let payload = Payload(model_id: id, prompt: prompt, seed: seed,
                              audio_base64: audio?.base64EncodedString() ?? "", language: language)
        let req = try makeRequest(path: "/api/studio/jobs", method: "POST",
                                  body: JSONEncoder().encode(payload), timeoutInterval: 120)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(VideoJobResponse.self, from: data)
    }

    func studioData(_ id: String) async throws -> Data {
        guard id.range(of: "^studio_[a-f0-9]{32}$", options: .regularExpression) != nil else { throw ColabAPIError.invalidURL }
        let req = try makeRequest(path: "/api/media/" + id, timeoutInterval: 60)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return data
    }

    func sourceArchive(_ name: String) async throws -> URL {
        guard name.range(of: "^sources_[a-f0-9]{32}[.]zip$", options: .regularExpression) != nil else { throw ColabAPIError.invalidURL }
        let req = try makeRequest(path: "/api/workspace/archive/" + name, timeoutInterval: 60)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try data.write(to: file, options: [.atomic,.completeFileProtection])
        return file
    }

    func pollJob(jobID: String) async throws -> VideoJobResponse {
        let safeID = encodePathSegment(jobID)
        let req = try makeRequest(path: "/api/jobs/\(safeID)", timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(VideoJobResponse.self, from: data)
    }

    func cleanupServerMedia() async throws -> Int {
        struct Resp: Decodable { let deleted_files: Int }
        let req = try makeRequest(path: "/api/media/cleanup", method: "POST")
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        do {
            return try JSONDecoder().decode(Resp.self, from: data).deleted_files
        } catch {
            print("[ColabDeck] Failed to decode cleanupServerMedia response: \(error.localizedDescription)")
            return 0
        }
    }

    func cancelChat(requestID: String) async {
        guard let body = try? JSONSerialization.data(withJSONObject: ["request_id": requestID]),
              let req = try? makeRequest(path: "/api/chat/cancel", method: "POST", body: body, timeoutInterval: 10) else {
            return
        }
        _ = try? await session.data(for: req)
    }

    func streamChat(
        model: String,
        messages: [OutgoingChatMessage],
        systemPrompt: String?,
        temperature: Double = 0.7,
        numCtx: Int? = nil,
        requestID: String? = nil,
        images: [String]? = nil,
        projectID: String? = nil,
        useMemory: Bool = false
    ) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    struct Payload: Encodable {
                        let model: String
                        let messages: [OutgoingChatMessage]
                        let system_prompt: String?
                        let temperature: Double
                        let num_ctx: Int?
                        let request_id: String?
                        let images: [String]?
                        let project_id: String?
                        let use_memory: Bool
                    }
                    let body = try JSONEncoder().encode(
                        Payload(
                            model: model,
                            messages: messages,
                            system_prompt: systemPrompt,
                            temperature: temperature,
                            num_ctx: numCtx,
                            request_id: requestID,
                            images: images,
                            project_id: projectID,
                            use_memory: useMemory
                        )
                    )
                    var req = try self.makeRequest(path: "/api/chat", method: "POST", body: body)
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")

                    let (bytes, response) = try await self.session.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        throw ColabAPIError.emptyResponse
                    }
                    if http.statusCode == 401 {
                        throw ColabAPIError.unauthorized
                    }
                    guard (200...299).contains(http.statusCode) else {
                        var errBytes: [UInt8] = []
                        errBytes.reserveCapacity(512)
                        for try await byte in bytes {
                            errBytes.append(byte)
                            if errBytes.count >= 512 { break }
                        }
                        let detail = String(bytes: errBytes, encoding: .utf8) ?? "Chat request failed"
                        throw ColabAPIError.serverError(http.statusCode, detail)
                    }

                    guard http.mimeType?.lowercased() == "text/event-stream" else {
                        throw ColabAPIError.decodingError("توقّعنا بث رسائل من الخادم. راجع رابط الجلسة.")
                    }
                    let decoder = JSONDecoder()
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        // Ignore SSE keep-alive comments (": ping")
                        guard trimmed.hasPrefix("data:") else { continue }
                        let jsonPart = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        let event = try decoder.decode(ChatStreamEvent.self, from: Data(jsonPart.utf8))
                        continuation.yield(event)
                        if event.done || event.error != nil {
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func translatePromptToEnglish(model: String, arabicPrompt: String) async -> String? {
        struct Msg: Encodable {
            let role: String
            let content: String
        }
        struct Payload: Encodable {
            let model: String
            let messages: [Msg]
            let temperature: Double
            let stream: Bool
            let max_tokens: Int
        }
        struct ChoiceMsg: Decodable { let content: String }
        struct Choice: Decodable { let message: ChoiceMsg }
        struct Resp: Decodable { let choices: [Choice] }

        let messages = [
            Msg(
                role: "system",
                content: "Translate and enhance the user's Arabic video scene description into a concise English visual prompt for 2.5D video generation. Output ONLY the English prompt with no explanation or quotes."
            ),
            Msg(role: "user", content: arabicPrompt)
        ]
        guard let body = try? JSONEncoder().encode(
            Payload(model: model, messages: messages, temperature: 0.3, stream: false, max_tokens: 400)
        ),
              let req = try? makeRequest(path: "/v1/chat/completions", method: "POST", body: body, timeoutInterval: 45) else {
            return nil
        }
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }
        let decoded: Resp
        do {
            decoded = try JSONDecoder().decode(Resp.self, from: data)
        } catch {
            print("[ColabDeck] Failed to decode chat completions response: \(error.localizedDescription)")
            return nil
        }
        guard let rawText = decoded.choices.first?.message.content else {
            return nil
        }
        var cleaned = rawText
        while let startRange = cleaned.range(of: "<think>") {
            if let endRange = cleaned.range(of: "</think>", range: startRange.upperBound..<cleaned.endIndex) {
                cleaned.removeSubrange(startRange.lowerBound..<endRange.upperBound)
            } else {
                cleaned.removeSubrange(startRange.lowerBound..<cleaned.endIndex)
                break
            }
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”"))
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    func startParallax25DJob(
        imageData: Data,
        motion: ParallaxMotion,
        durationSec: Double,
        fps: Int = 16,
        intensity: Double = 0.04,
        maxDim: Int = 640
    ) async throws -> VideoJobResponse {
        struct Payload: Encodable {
            let image_base64: String
            let motion: String
            let duration_sec: Double
            let fps: Int
            let intensity: Double
            let max_dim: Int
        }
        let body = try JSONEncoder().encode(
            Payload(
                image_base64: imageData.base64EncodedString(),
                motion: motion.rawValue,
                duration_sec: durationSec,
                fps: fps,
                intensity: intensity,
                max_dim: maxDim
            )
        )
        let req = try makeRequest(path: "/api/video/parallax25d/job", method: "POST", body: body)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(VideoJobResponse.self, from: data)
    }

    func startFilm(script: String, minutes: Int, hd: Bool, engine: String) async throws -> VideoJobResponse {
        struct Payload: Encodable { let script: String; let seconds: Int; let hd: Bool; let engine: String }
        let data = try JSONEncoder().encode(Payload(script: script, seconds: minutes * 60, hd: hd, engine: engine))
        // An older server silently ignores the engine field on the geometry endpoint.
        let path = engine == "geometry" ? "/api/video/long3d" : "/api/video/long3d/generate"
        return try await filmRequest(path: path, data: data)
    }

    func cancelFilm(id: String) async throws -> VideoJobResponse {
        try await filmRequest(path: "/api/video/long3d/\(id)/cancel", data: nil)
    }

    private func filmRequest(path: String, data: Data?) async throws -> VideoJobResponse {
        let req = try makeRequest(path: path, method: "POST", body: data)
        let (result, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: result)
        return try JSONDecoder().decode(VideoJobResponse.self, from: result)
    }

    func startVideoGeneration(
        modelID: String,
        prompt: String,
        stylePreset: VideoStylePreset,
        numFrames: Int = 25,
        width: Int = 512,
        height: Int = 320,
        steps: Int = 20,
        negativePrompt: String? = nil,
        seed: Int? = nil,
        imageBase64: String? = nil
    ) async throws -> VideoJobResponse {
        struct Payload: Encodable {
            let model_id: String
            let prompt: String
            let negative_prompt: String?
            let style_preset: String
            let image_base64: String?
            let num_frames: Int
            let width: Int
            let height: Int
            let steps: Int
            let seed: Int?
        }
        let cleanNeg = negativePrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONEncoder().encode(
            Payload(
                model_id: modelID,
                prompt: prompt,
                negative_prompt: (cleanNeg?.isEmpty == false) ? cleanNeg : nil,
                style_preset: stylePreset.rawValue,
                image_base64: imageBase64,
                num_frames: numFrames,
                width: width,
                height: height,
                steps: steps,
                seed: seed
            )
        )
        let req = try makeRequest(path: "/api/video/generate", method: "POST", body: body)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(VideoJobResponse.self, from: data)
    }

    func downloadMedia(mediaPath: String, fileName: String) async throws -> URL {
        let req = try makeRequest(path: mediaPath, method: "GET", body: nil, contentType: nil)
        let (tempURL, response) = try await session.download(for: req)
        guard let http = response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: tempURL)
            throw ColabAPIError.emptyResponse
        }
        if http.statusCode == 401 {
            try? FileManager.default.removeItem(at: tempURL)
            throw ColabAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tempURL)
            throw ColabAPIError.serverError(http.statusCode, "Media download failed")
        }

        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var videosDir = docs.appendingPathComponent("Videos", isDirectory: true)
        try fm.createDirectory(at: videosDir, withIntermediateDirectories: true)
        var backupFlags = URLResourceValues()
        backupFlags.isExcludedFromBackup = true
        try? videosDir.setResourceValues(backupFlags)

        defer { try? fm.removeItem(at: tempURL) }
        if let lenHeader = http.value(forHTTPHeaderField: "Content-Length"),
           let expectedLen = Int64(lenHeader), expectedLen > 0 {
            let actualSize = (try? fm.attributesOfItem(atPath: tempURL.path)[.size] as? NSNumber)?.int64Value ?? -1
            guard actualSize == expectedLen else {
                throw ColabAPIError.decodingError("اكتمل التنزيل بحجم ناقص (\(actualSize)/\(expectedLen) بايت).")
            }
        }
        let file = try FileHandle(forReadingFrom: tempURL)
        let header = try file.read(upToCount: 16) ?? Data()
        try file.close()
        let isMP4 = header.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8)
        let isGIF = header.starts(with: "GIF8".utf8)
        let expected = isMP4 ? "video/mp4" : "image/gif"
        guard (isMP4 || isGIF), [expected, "application/octet-stream"].contains(http.mimeType ?? "application/octet-stream") else {
            throw ColabAPIError.decodingError("ملف الوسائط غير صالح أو نوعه غير متطابق.")
        }
        let stem = ((fileName as NSString).lastPathComponent as NSString).deletingPathExtension
        let safeName = stem + (isMP4 ? ".mp4" : ".gif")
        var targetURL = videosDir.appendingPathComponent(safeName)
        if fm.fileExists(atPath: targetURL.path) {
            _ = try fm.replaceItemAt(targetURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: targetURL)
        }
        try? targetURL.setResourceValues(backupFlags)
        return targetURL
    }

    // MARK: - Skills, Multi-Agent & Workspace API

    func fetchSkills() async throws -> [SkillItem] {
        let req = try makeRequest(path: "/api/skills", timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(SkillsListResponse.self, from: data).skills
    }

    func saveSkill(
        id: String? = nil,
        name: String,
        description: String,
        instructions: String,
        recommendedTools: [String]
    ) async throws -> SkillItem {
        struct Payload: Encodable {
            let id: String?
            let name: String
            let description: String
            let instructions: String
            let recommended_tools: [String]
        }
        let body = try JSONEncoder().encode(
            Payload(id: id, name: name, description: description, instructions: instructions, recommended_tools: recommendedTools)
        )
        let req = try makeRequest(path: "/api/skills", method: "POST", body: body)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(SingleSkillResponse.self, from: data).skill
    }

    func deleteSkill(id: String) async throws {
        let safeID = encodePathSegment(id)
        let req = try makeRequest(path: "/api/skills/\(safeID)", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
    }

    func fetchSpecialistAgents() async throws -> [SpecialistAgentItem] {
        let req = try makeRequest(path: "/api/agent/specialists", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(SpecialistsListResponse.self, from: data).agents
    }

    func routeChatMessage(
        message: String,
        recentMessages: [[String: String]] = [],
        model: String? = nil,
        installedModels: [String] = [],
        taskRunIDs: [String] = [],
        localOnly: Bool = false,
        useLLM: Bool = false
    ) async throws -> ChatRouteDecision {
        struct Payload: Encodable {
            let message: String
            let recent_messages: [[String: String]]
            let model: String?
            let installed_models: [String]
            let task_run_ids: [String]
            let local_only: Bool
            let use_llm: Bool
        }
        let body = try JSONEncoder().encode(
            Payload(
                message: message,
                recent_messages: recentMessages,
                model: model,
                installed_models: installedModels,
                task_run_ids: Array(taskRunIDs.suffix(64)),
                local_only: localOnly,
                use_llm: useLLM
            )
        )
        let req = try makeRequest(path: "/api/agent/route", method: "POST", body: body, timeoutInterval: 8)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(ChatRouteDecision.self, from: data)
    }

    func fetchAgentRuns() async throws -> [AgentRunResponse] {
        let req = try makeRequest(path: "/api/agent/runs", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AgentRunsListResponse.self, from: data).runs
    }

    @MainActor
    func startAgentRun(
        requestScope: String,
        planOnly: Bool = false,
        goal: String,
        model: String,
        mode: AgentModeType,
        enabledSkills: [String],
        enabledTools: [String],
        requireApproval: Bool,
        githubToken: String?,
        maxSteps: Int = 6,
        selectedAgents: [String] = [],
        repoSubdir: String? = nil,
        development: Bool = false,
        autoECCGuardrails: Bool = true,
        buildLog: String? = nil,
        priorRunID: String? = nil,
        autoContinueBatches: Int = 0,
        sandboxAutoApprove: Bool = false,
        tokenBudget: Int = 128000,
        fallbackModel: String? = nil,
        executionMode: AgentExecutionMode = .custom,
        timeBudgetSeconds: Int = 1800,
        onReceipt: ((AgentRunResponse) -> Void)? = nil
    ) async throws -> AgentRunResponse {
        struct Payload: Encodable {
            let goal: String
            let model: String
            let mode: String
            let enabled_skills: [String]
            let enabled_tools: [String]
            let require_approval: Bool
            let auto_ecc_guardrails: Bool
            let build_log: String?
            let prior_run_id: String?
            let github_token: String?
            let max_steps: Int
            let execution_mode: String
            let time_budget_seconds: Int
            let token_budget: Int
            let fallback_model: String?
            let auto_continue_batches: Int
            let sandbox_auto_approve: Bool
            let selected_agents: [String]
            let repo_subdir: String?
        }
        let cleanGH = githubToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSubdir = repoSubdir?.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedSteps = max(1, min(80, maxSteps))
        let clampedBatches = max(0, min(3, autoContinueBatches))
        let body = try JSONEncoder().encode(
            Payload(
                goal: goal,
                model: model,
                mode: mode.rawValue,
                enabled_skills: enabledSkills,
                enabled_tools: enabledTools,
                require_approval: requireApproval || mode == .team,
                auto_ecc_guardrails: autoECCGuardrails,
                build_log: buildLog,
                prior_run_id: priorRunID,
                github_token: (cleanGH?.isEmpty == false) ? cleanGH : nil,
                max_steps: clampedSteps,
                execution_mode: executionMode.rawValue,
                time_budget_seconds: max(30, min(7200, timeBudgetSeconds)),
                token_budget: tokenBudget,
                fallback_model: fallbackModel,
                auto_continue_batches: clampedBatches,
                sandbox_auto_approve: sandboxAutoApprove,
                selected_agents: selectedAgents,
                repo_subdir: (cleanSubdir?.isEmpty == false) ? cleanSubdir : nil
            )
        )
        let mobile = model.hasPrefix("gemini:") || enabledTools.contains("browser_edit")
        if development, (cleanGH?.isEmpty == false || buildLog != nil), !permitsDevelopmentToken {
            throw URLError(.secureConnectionFailed)
        }
        let path = development ? "/api/agent/develop" : (mobile ? "/api/agent/mobile-run" : "/api/agent/run")
        // Keep only an opaque retry ID and a digest, never the prompt or credentials.
        guard var fields = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        fields.removeValue(forKey: "github_token")
        if planOnly { fields["access_mode"] = "plan" }
        let canonical = try JSONSerialization.data(withJSONObject: [requestScope, path, fields], options: [.sortedKeys])
        let key = "deck.pendingStart." + Data(SHA256.hash(data: canonical)).base64EncodedString()
        let defaults = UserDefaults.standard
        let requestID = defaults.string(forKey: key) ?? UUID().uuidString
        defaults.set(requestID, forKey: key)
        fields["request_id"] = requestID
        if let cleanGH, !cleanGH.isEmpty { fields["github_token"] = cleanGH }
        let req = try makeRequest(path: path, method: "POST", body: JSONSerialization.data(withJSONObject: fields))
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        let run = try JSONDecoder().decode(AgentRunResponse.self, from: data)
        onReceipt?(run)
        if defaults.string(forKey: key) == requestID { defaults.removeObject(forKey: key) }
        return run
    }

    var permitsDevelopmentToken: Bool {
        guard let url = URL(string: baseURLString) else { return false }
        return url.scheme?.lowercased() == "https" || ["localhost", "127.0.0.1", "::1"].contains(url.host ?? "")
    }

    func developmentPatch(runID: String) async throws -> URL {
        let request = try makeRequest(path: "/api/agent/runs/\(encodePathSegment(runID))/patch", method: "GET")
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ColabDeck-\(UUID().uuidString).patch")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    func pollAgentRun(runID: String, previous: AgentRunResponse? = nil) async throws -> AgentRunResponse {
        struct Cursor: Decodable { let after_step: String? }
        let safeID = encodePathSegment(runID)
        let cursor = previous?.runID == runID ? previous?.steps.last?.id : nil
        var query = cursor.map { [URLQueryItem(name: "after_step", value: $0)] } ?? []
        let eventKey = "deck.event." + runID
        if let event = previous?.eventCursor ?? UserDefaults.standard.string(forKey: eventKey) {
            query.append(URLQueryItem(name: "after_event", value: event))
        }
        let req = try makeRequest(path: "/api/agent/runs/\(safeID)", timeoutInterval: 20, queryItems: query)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        var next = try JSONDecoder().decode(AgentRunResponse.self, from: data)
        guard next.runID == runID else { throw URLError(.cannotParseResponse) }
        if let echoed = try JSONDecoder().decode(Cursor.self, from: data).after_step {
            guard let previous, cursor == echoed, previous.workspaceID == next.workspaceID else {
                throw URLError(.cannotParseResponse)
            }
            if next.progress?.operationCount != previous.steps.count + next.steps.count {
                return try await pollAgentRun(runID: runID)
            }
            next.steps = next.steps.isEmpty ? previous.steps : previous.steps + next.steps
        }
        if let value = next.eventCursor, let workspace = next.workspaceID,
           previous?.workspaceID == nil || previous?.workspaceID == workspace {
            UserDefaults.standard.set(value, forKey: eventKey)
        }
        return next
    }

    func claimGeminiAction(runID: String, actionID: String) async throws {
        struct Claim: Encodable { let action_id: String }
        let req = try makeRequest(path: "/api/agent/runs/\(encodePathSegment(runID))/claim-gemini",
                                  method: "POST", body: JSONEncoder().encode(Claim(action_id: actionID)))
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
    }

    func approveAgentAction(runID: String, approved: Bool, note: String = "", actionID: String? = nil, usageTokens: Int? = nil) async throws {
        struct PermissionReply: Encodable {
            let jsonrpc = "2.0"
            let id: String
            let result: [String: [String: String]]
        }
        struct Payload: Encodable {
            let approved: Bool
            let note: String
            let action_id: String?
            let usage_tokens: Int?
            let acp_response: PermissionReply?
        }
        let safeID = encodePathSegment(runID)
        let reply = actionID.map { PermissionReply(id: $0, result: [
            "outcome": ["outcome": "selected", "optionId": approved ? "allow" : "reject"]
        ]) }
        let body = try JSONEncoder().encode(Payload(approved: approved, note: note, action_id: actionID,
                                                    usage_tokens: usageTokens, acp_response: reply))
        let req = try makeRequest(path: "/api/agent/runs/\(safeID)/approve", method: "POST", body: body)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
    }

    func pauseAgentRun(runID: String) async throws {
        let safeID = encodePathSegment(runID)
        let req = try makeRequest(path: "/api/agent/runs/\(safeID)/pause", method: "POST", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
    }

    func resumeAgentRun(runID: String, githubToken: String? = nil, instruction: String? = nil, addTokens: Int = 0) async throws -> AgentRunResponse {
        struct Payload: Encodable {
            let github_token: String?
            let instruction: String?
            let add_tokens: Int
        }
        let safeID = encodePathSegment(runID)
        let cleanGH = githubToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONEncoder().encode(Payload(github_token: (cleanGH?.isEmpty == false) ? cleanGH : nil, instruction: instruction, add_tokens: addTokens))
        let req = try makeRequest(path: "/api/agent/runs/\(safeID)/resume", method: "POST", body: body, timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AgentRunResponse.self, from: data)
    }

    func retryAgentRun(runID: String, githubToken: String? = nil) async throws -> AgentRunResponse {
        struct Payload: Encodable {
            let github_token: String?
        }
        let safeID = encodePathSegment(runID)
        let cleanGH = githubToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONEncoder().encode(Payload(github_token: (cleanGH?.isEmpty == false) ? cleanGH : nil))
        let req = try makeRequest(path: "/api/agent/runs/\(safeID)/retry", method: "POST", body: body, timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AgentRunResponse.self, from: data)
    }

    func cancelAgentRun(runID: String) async throws {
        let safeID = encodePathSegment(runID)
        let req = try makeRequest(path: "/api/agent/runs/\(safeID)/cancel", method: "POST", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
    }

    // MARK: - GitHub & App Factory API (IPA / APK)

    func fetchGitHubRepos(githubToken: String) async throws -> [GitHubRepoItem] {
        struct Payload: Encodable { let github_token: String }
        let body = try JSONEncoder().encode(Payload(github_token: githubToken))
        let req = try makeRequest(path: "/api/github/repos", method: "POST", body: body, timeoutInterval: 25)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(GitHubReposResponse.self, from: data).repos
    }

    func fetchGitHubRuns(owner: String, repo: String, githubToken: String) async throws -> [GitHubRunItem] {
        struct Payload: Encodable {
            let owner: String
            let repo: String
            let github_token: String
        }
        let body = try JSONEncoder().encode(Payload(owner: owner, repo: repo, github_token: githubToken))
        let req = try makeRequest(path: "/api/github/runs", method: "POST", body: body, timeoutInterval: 25)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(GitHubRunsResponse.self, from: data).runs
    }

    func cloneGitHubRepo(
        repoURL: String,
        branch: String? = nil,
        subdir: String? = nil,
        githubToken: String? = nil
    ) async throws -> GitCloneResponse {
        struct Payload: Encodable {
            let repo_url: String
            let branch: String?
            let subdir: String?
            let github_token: String?
        }
        let cleanGH = githubToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONEncoder().encode(
            Payload(
                repo_url: repoURL,
                branch: branch,
                subdir: subdir,
                github_token: (cleanGH?.isEmpty == false) ? cleanGH : nil
            )
        )
        let req = try makeRequest(path: "/api/github/clone", method: "POST", body: body, timeoutInterval: 60)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(GitCloneResponse.self, from: data)
    }

    func scaffoldAppProject(
        platform: String,
        appName: String,
        bundleID: String,
        subdir: String? = nil,
        description: String? = nil,
        primaryLanguage: String = "ar",
        template: String = "tabs_mvvm",
        accentColor: String = "#06B6D4",
        design: ScreenshotDesignSpec? = nil
    ) async throws -> AppScaffoldResponse {
        struct Payload: Encodable {
            let platform: String
            let app_name: String
            let bundle_id: String
            let subdir: String?
            let description: String?
            let primary_language: String
            let template: String
            let accent_color: String
            let design: ScreenshotDesignSpec?
        }
        let body = try JSONEncoder().encode(
            Payload(
                platform: platform,
                app_name: appName,
                bundle_id: bundleID,
                subdir: subdir,
                description: description,
                primary_language: primaryLanguage,
                template: template,
                accent_color: accentColor,
                design: design
            )
        )
        let req = try makeRequest(path: design == nil ? "/api/app/scaffold" : "/api/app/screenshot-design", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AppScaffoldResponse.self, from: data)
    }

    func prepareStoreKit(subdir: String, appName: String, metadata: StoreMetadataDraft,
                         screenshot: Data?) async throws -> StoreKitResult {
        struct Payload: Encodable {
            let subdir: String
            let app_name: String
            let description_en: String
            let description_ar: String
            let keywords_en: String
            let keywords_ar: String
            let screenshot_b64: String?
        }
        let body = try JSONEncoder().encode(Payload(
            subdir: subdir, app_name: appName,
            description_en: metadata.description_en, description_ar: metadata.description_ar,
            keywords_en: metadata.keywords_en, keywords_ar: metadata.keywords_ar,
            screenshot_b64: screenshot?.base64EncodedString()))
        let request = try makeRequest(path: "/api/app/store-kit", method: "POST", body: body, timeoutInterval: 60)
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(StoreKitResult.self, from: data)
    }


    func prepareBackendKit(subdir: String, platform: String, provider: String,
                           push: Bool, purchases: Bool, openAPIJSON: String?) async throws -> BackendKitResult {
        struct Payload: Encodable {
            let subdir: String
            let platform: String
            let provider: String
            let push: Bool
            let purchases: Bool
            let openapi_json: String?
        }
        let body = try JSONEncoder().encode(Payload(subdir: subdir, platform: platform, provider: provider,
            push: push, purchases: purchases, openapi_json: openAPIJSON))
        let request = try makeRequest(path: "/api/app/backend-kit", method: "POST", body: body, timeoutInterval: 60)
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(BackendKitResult.self, from: data)
    }

    func prepareDesignSystem(subdir: String, platform: String, accent: String,
                             appearance: String, language: String) async throws -> DesignSystemResult {
        struct Payload: Encodable {
            let subdir, platform, accent_color, appearance, language: String
        }
        let body = try JSONEncoder().encode(Payload(subdir: subdir, platform: platform, accent_color: accent,
                                                     appearance: appearance, language: language))
        let request = try makeRequest(path: "/api/app/design-system", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)
        let result = try JSONDecoder().decode(DesignSystemResult.self, from: data)
        var expected: Set<String> = ["README.md", "tokens.json"]
        if platform == "both" || platform == "ios_ipa" { expected.insert("ios/DesignSystem.swift") }
        if platform == "both" || platform == "android_apk" { expected.insert("android/DesignSystem.kt") }
        if platform == "flutter" { expected.insert("flutter/design_system.dart") }
        guard result.status == "draft", result.platform == platform,
              result.output_dir.range(of: "^design-kits/[a-f0-9]{32}$", options: .regularExpression) != nil,
              Set(result.files) == expected, result.files.count == expected.count,
              result.tokens.brand == accent.uppercased(), result.tokens.appearance == appearance,
              result.tokens.language == language else { throw URLError(.cannotParseResponse) }
        return result
    }

    func verifyAppProject(subdir: String? = nil) async throws -> AppVerifyResponse {
        struct Payload: Encodable { let subdir: String? }
        let body = try JSONEncoder().encode(Payload(subdir: subdir))
        let req = try makeRequest(path: "/api/app/verify", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AppVerifyResponse.self, from: data)
    }

    func flutterPreview(_ mediaID: String) async throws -> (URL, HTTPCookie) {
        guard mediaID.range(of: "^mobile_[0-9a-f]{32}$", options: .regularExpression) != nil else {
            throw ColabAPIError.invalidURL
        }
        let request = try makeRequest(path: "/api/app/preview/flutter/\(mediaID)", method: "POST", contentType: nil)
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)
        let ticket = try JSONDecoder().decode(FlutterPreviewTicket.self, from: data).ticket
        let url = try makeURL(path: "/flutter-preview/\(mediaID)/index.html")
        let path = url.deletingLastPathComponent().path + "/"
        let secure = url.scheme == "https" ? "; Secure" : ""
        guard ticket.range(of: "^[0-9]{10}\\.[a-f0-9]{64}$", options: .regularExpression) != nil,
              let cookie = HTTPCookie.cookies(withResponseHeaderFields: [
                "Set-Cookie": "deck_preview=\(ticket); Path=\(path); HttpOnly; Max-Age=900\(secure)"
              ], for: url).first else { throw ColabAPIError.invalidURL }
        return (url, cookie)
    }

    func simulatorScreenshots(owner: String, repo: String, runID: Int, githubToken: String) async throws -> SimulatorScreenshots {
        struct Payload: Encodable {
            let owner: String
            let repo: String
            let run_id: Int
            let github_token: String
        }
        let body = try JSONEncoder().encode(Payload(owner: owner, repo: repo, run_id: runID, github_token: githubToken))
        let request = try makeRequest(path: "/api/github/screenshots", method: "POST", body: body, timeoutInterval: 75)
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(SimulatorScreenshots.self, from: data)
    }

    func uiTestResults(owner: String, repo: String, runID: Int, githubToken: String) async throws -> AppUITestResults {
        struct Payload: Encodable {
            let owner: String
            let repo: String
            let run_id: Int
            let github_token: String
        }
        let body = try JSONEncoder().encode(Payload(owner: owner, repo: repo, run_id: runID, github_token: githubToken))
        let request = try makeRequest(path: "/api/github/ui-tests", method: "POST", body: body, timeoutInterval: 100)
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AppUITestResults.self, from: data)
    }

    func startLocalBuild(_ payload: LocalBuildRequest) async throws -> LocalBuildJob {
        let request = try makeRequest(path: "/api/app/build", method: "POST",
                                      body: JSONEncoder().encode(payload), timeoutInterval: 30)
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(LocalBuildJob.self, from: data)
    }

    func localBuildStatus(_ id: String) async throws -> LocalBuildJob {
        guard id.range(of: "^build_[0-9a-f]{32}$", options: .regularExpression) != nil else {
            throw ColabAPIError.invalidURL
        }
        let request = try makeRequest(path: "/api/jobs/\(id)", method: "GET", contentType: nil)
        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(LocalBuildJob.self, from: data)
    }

    func downloadLocalBuild(_ job: LocalBuildJob) async throws -> URL {
        guard let id = job.mediaID, let size = job.sizeBytes,
              id.range(of: "^mobile_[0-9a-f]{32}$", options: .regularExpression) != nil else {
            throw ColabAPIError.invalidURL
        }
        let request = try makeRequest(path: "/api/media/\(id)", method: "GET", contentType: nil)
        let (file, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        try validateHTTPResponse(response, data: Data())
        let values = try file.resourceValues(forKeys: [.fileSizeKey])
        guard values.fileSize == size else { throw ColabAPIError.decodingError("حجم الملف غير مطابق.") }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(job.target == "flutter_web" ? "zip" : "apk")
        try FileManager.default.moveItem(at: file, to: output)
        return output
    }

    func autoHeal(_ payload: AutoHealRequest) async throws -> AutoHealResponse {
        let req = try makeRequest(path: "/api/app/autoheal", method: "POST",
                                  body: JSONEncoder().encode(payload), timeoutInterval: 660)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AutoHealResponse.self, from: data)
    }

    func reviewAutoHeal(_ review: AutoHealReview, approve: Bool) async throws -> AutoHealDecision {
        let path = approve ? "/api/app/autoheal/approve" : "/api/app/autoheal/reject"
        let req = try makeRequest(path: path, method: "POST", body: JSONEncoder().encode(review),
                                  timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AutoHealDecision.self, from: data)
    }

    func fetchGitHubRunLogs(
        owner: String,
        repo: String,
        runID: Int,
        githubToken: String
    ) async throws -> GitHubRunLogsResponse {
        struct Payload: Encodable {
            let owner: String
            let repo: String
            let run_id: Int
            let github_token: String
        }
        let body = try JSONEncoder().encode(
            Payload(owner: owner, repo: repo, run_id: runID, github_token: githubToken)
        )
        let req = try makeRequest(path: "/api/github/run-logs", method: "POST", body: body, timeoutInterval: 45)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(GitHubRunLogsResponse.self, from: data)
    }

    func inspectMobileArtifact(
        fileName: String? = nil,
        data: Data? = nil,
        workspacePath: String? = nil,
        runMobSF: Bool = false
    ) async throws -> AppInspectResponse {
        struct Payload: Encodable {
            let file_name: String?
            let data_b64: String?
            let workspace_path: String?
            let run_mobsf: Bool
        }
        let body = try JSONEncoder().encode(
            Payload(
                file_name: fileName,
                data_b64: data?.base64EncodedString(),
                workspace_path: workspacePath,
                run_mobsf: runMobSF
            )
        )
        let req = try makeRequest(path: "/api/app/inspect", method: "POST", body: body, timeoutInterval: runMobSF ? 600 : 90)
        let (respData, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: respData)
        return try JSONDecoder().decode(AppInspectResponse.self, from: respData)
    }

    func fetchAppPreview(
        appName: String,
        description: String,
        template: String = "tabs_mvvm",
        primaryLanguage: String = "ar",
        accentColor: String = "#06B6D4",
        subdir: String? = nil
    ) async throws -> AppPreviewResponse {
        struct Payload: Encodable {
            let app_name: String
            let description: String
            let template: String
            let primary_language: String
            let accent_color: String
            let subdir: String?
        }
        let cleanSubdir = subdir?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONEncoder().encode(
            Payload(
                app_name: appName,
                description: description,
                template: template,
                primary_language: primaryLanguage,
                accent_color: accentColor,
                subdir: (cleanSubdir?.isEmpty == false) ? cleanSubdir : nil
            )
        )
        let req = try makeRequest(path: "/api/app/preview", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AppPreviewResponse.self, from: data)
    }

    func createAppSnapshot(subdir: String?, label: String? = nil) async throws -> AppSnapshotItem {
        struct Payload: Encodable {
            let subdir: String?
            let label: String?
        }
        let cleanSubdir = subdir?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONEncoder().encode(
            Payload(
                subdir: (cleanSubdir?.isEmpty == false) ? cleanSubdir : nil,
                label: (cleanLabel?.isEmpty == false) ? cleanLabel : nil
            )
        )
        let req = try makeRequest(path: "/api/app/snapshot", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AppSnapshotItem.self, from: data)
    }

    func fetchAppSnapshots(subdir: String? = nil) async throws -> [AppSnapshotItem] {
        let cleanSubdir = subdir?.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryItems: [URLQueryItem]? = (cleanSubdir?.isEmpty == false)
            ? [URLQueryItem(name: "subdir", value: cleanSubdir)]
            : nil
        let req = try makeRequest(path: "/api/app/snapshots", timeoutInterval: 20, queryItems: queryItems)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AppSnapshotsResponse.self, from: data).snapshots
    }

    func restoreAppSnapshot(snapshotID: String) async throws -> AppSnapshotRestoreResponse {
        struct Payload: Encodable {
            let snapshot_id: String
        }
        let body = try JSONEncoder().encode(Payload(snapshot_id: snapshotID))
        let req = try makeRequest(path: "/api/app/snapshot/restore", method: "POST", body: body, timeoutInterval: 45)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AppSnapshotRestoreResponse.self, from: data)
    }

    func fetchAppRepoMap(subdir: String? = nil, maxFiles: Int = 80) async throws -> AppRepoMapResponse {
        struct Payload: Encodable {
            let subdir: String?
            let max_files: Int
        }
        let cleanSubdir = subdir?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONEncoder().encode(
            Payload(
                subdir: (cleanSubdir?.isEmpty == false) ? cleanSubdir : nil,
                max_files: max(5, min(200, maxFiles))
            )
        )
        let req = try makeRequest(path: "/api/app/repo-map", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AppRepoMapResponse.self, from: data)
    }

    func fetchWorkspaceFiles() async throws -> [WorkspaceFileItem] {
        let req = try makeRequest(path: "/api/workspace/files", timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WorkspaceFilesResponse.self, from: data).files
    }

    func fetchWorkspaceFileContent(path: String) async throws -> WorkspaceFileContentResponse {
        let req = try makeRequest(
            path: "/api/workspace/file",
            timeoutInterval: 20,
            queryItems: [URLQueryItem(name: "path", value: path)]
        )
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WorkspaceFileContentResponse.self, from: data)
    }

    // MARK: - GPU Orchestrator & Model Import

    func fetchGPUOrchestrator() async throws -> GPUOrchestratorResponse {
        let req = try makeRequest(path: "/api/gpu/orchestrator", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(GPUOrchestratorResponse.self, from: data)
    }

    func planGPUModel(modelID: String, quantization: String? = nil, numCtx: Int? = nil) async throws -> GPUPlanResponse {
        struct Payload: Encodable {
            let model_id: String
            let quantization: String?
            let num_ctx: Int?
        }
        let body = try JSONEncoder().encode(Payload(model_id: modelID, quantization: quantization, num_ctx: numCtx))
        let req = try makeRequest(path: "/api/gpu/plan", method: "POST", body: body, timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(GPUPlanResponse.self, from: data)
    }

    func unloadUnusedGPU() async throws {
        let req = try makeRequest(path: "/api/gpu/unload-unused", method: "POST", timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
    }

    func importModel(
        sourceType: String,
        reference: String,
        category: String = "llm",
        quantization: String? = nil
    ) async throws -> ServerJobItem {
        struct Payload: Encodable {
            let source_type: String
            let reference: String
            let category: String
            let quantization: String?
        }
        let body = try JSONEncoder().encode(
            Payload(source_type: sourceType, reference: reference, category: category, quantization: quantization)
        )
        let req = try makeRequest(path: "/api/models/import", method: "POST", body: body, timeoutInterval: 25)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(ServerJobItem.self, from: data)
    }

    // MARK: - Checkpointed Long-Form 3D Video Projects

    func fetchFilmProjects() async throws -> [FilmProjectDetail] {
        let req = try makeRequest(path: "/api/video/projects", timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(FilmProjectsListResponse.self, from: data).projects
    }

    func fetchFilmProject(id: String) async throws -> FilmProjectDetail {
        let safeID = encodePathSegment(id)
        let req = try makeRequest(path: "/api/video/projects/\(safeID)", timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(FilmProjectDetail.self, from: data)
    }

    func planFilmProject(
        title: String,
        script: String,
        seconds: Int,
        engine: String,
        hd: Bool,
        stylePreset: String = "2.5d_cinematic",
        plannerModel: String? = nil,
        voiceEnabled: Bool = false,
        subtitlesEnabled: Bool = true
    ) async throws -> FilmProjectDetail {
        struct Payload: Encodable {
            let title: String
            let script: String
            let seconds: Int
            let engine: String
            let hd: Bool
            let style_preset: String
            let planner_model: String?
            let voice_enabled: Bool
            let subtitles_enabled: Bool
        }
        let body = try JSONEncoder().encode(
            Payload(
                title: title,
                script: script,
                seconds: seconds,
                engine: engine,
                hd: hd,
                style_preset: stylePreset,
                planner_model: plannerModel,
                voice_enabled: voiceEnabled,
                subtitles_enabled: subtitlesEnabled
            )
        )
        let req = try makeRequest(path: "/api/video/projects/plan", method: "POST", body: body, timeoutInterval: 60)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(FilmProjectDetail.self, from: data)
    }

    func updateFilmScene(
        projectID: String,
        index: Int,
        prompt: String,
        scriptText: String,
        cameraMove: String,
        lighting: String,
        durationSec: Double,
        seed: Int
    ) async throws -> FilmSceneItem {
        struct Payload: Encodable {
            let prompt: String
            let script_text: String
            let camera_move: String
            let lighting: String
            let duration_sec: Double
            let seed: Int
        }
        let safeID = encodePathSegment(projectID)
        let body = try JSONEncoder().encode(
            Payload(
                prompt: prompt,
                script_text: scriptText,
                camera_move: cameraMove,
                lighting: lighting,
                duration_sec: durationSec,
                seed: seed
            )
        )
        let req = try makeRequest(path: "/api/video/projects/\(safeID)/scenes/\(index)", method: "PATCH", body: body, timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(FilmSceneUpdateResponse.self, from: data).scene
    }

    func renderFilmProject(id: String) async throws -> FilmProjectDetail {
        let safeID = encodePathSegment(id)
        let req = try makeRequest(path: "/api/video/projects/\(safeID)/render", method: "POST", timeoutInterval: 25)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(FilmProjectDetail.self, from: data)
    }

    func pauseFilmProject(id: String) async throws -> FilmProjectDetail {
        let safeID = encodePathSegment(id)
        let req = try makeRequest(path: "/api/video/projects/\(safeID)/pause", method: "POST", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(FilmProjectDetail.self, from: data)
    }

    func retryFailedFilmScenes(id: String) async throws -> FilmProjectDetail {
        let safeID = encodePathSegment(id)
        let req = try makeRequest(path: "/api/video/projects/\(safeID)/retry-failed", method: "POST", timeoutInterval: 25)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(FilmProjectDetail.self, from: data)
    }

    func regenerateFilmScene(projectID: String, index: Int) async throws -> FilmProjectDetail {
        let safeID = encodePathSegment(projectID)
        let req = try makeRequest(path: "/api/video/projects/\(safeID)/scenes/\(index)/regenerate", method: "POST", timeoutInterval: 25)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(FilmProjectDetail.self, from: data)
    }

    func assembleFilmProject(id: String) async throws -> FilmProjectDetail {
        let safeID = encodePathSegment(id)
        let req = try makeRequest(path: "/api/video/projects/\(safeID)/assemble", method: "POST", timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(FilmProjectDetail.self, from: data)
    }

    func deleteFilmProject(id: String) async throws {
        let safeID = encodePathSegment(id)
        let req = try makeRequest(path: "/api/video/projects/\(safeID)", method: "DELETE", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
    }

    func exportFilmProjectZIP(id: String) async throws -> Data {
        let safeID = encodePathSegment(id)
        let req = try makeRequest(path: "/api/video/projects/\(safeID)/export", method: "GET", contentType: nil, timeoutInterval: 120)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return data
    }

    func importFilmProjectZIP(archiveData: Data) async throws -> FilmProjectDetail {
        struct Payload: Encodable {
            let archive_base64: String
        }
        let body = try JSONEncoder().encode(Payload(archive_base64: archiveData.base64EncodedString()))
        let req = try makeRequest(path: "/api/video/projects/import", method: "POST", body: body, timeoutInterval: 120)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(FilmProjectDetail.self, from: data)
    }

    // MARK: - Distributed llama.cpp RPC Layer Sharding

    func fetchDistributedStatus() async throws -> DistributedStatusResponse {
        let req = try makeRequest(path: "/api/distributed/status", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(DistributedStatusResponse.self, from: data)
    }

    func planDistributedSharding(
        modelID: String,
        quantization: String = "Q4",
        numCtx: Int = 8192,
        nodes: [DistributedNodeSpec]
    ) async throws -> DistributedPlanResponse {
        struct Payload: Encodable {
            let model_id: String
            let quantization: String
            let num_ctx: Int
            let nodes: [DistributedNodeSpec]
        }
        let body = try JSONEncoder().encode(
            Payload(model_id: modelID, quantization: quantization, num_ctx: numCtx, nodes: nodes)
        )
        let req = try makeRequest(path: "/api/distributed/plan", method: "POST", body: body, timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(DistributedPlanResponse.self, from: data)
    }

    func startDistributedWorker(bindHost: String = "127.0.0.1", port: Int = 50052) async throws -> DistributedStatusResponse {
        struct Payload: Encodable {
            let bind_host: String
            let port: Int
        }
        let body = try JSONEncoder().encode(Payload(bind_host: bindHost, port: port))
        let req = try makeRequest(path: "/api/distributed/worker/start", method: "POST", body: body, timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(DistributedStatusResponse.self, from: data)
    }

    func stopDistributedWorker() async throws -> DistributedStatusResponse {
        let req = try makeRequest(path: "/api/distributed/worker/stop", method: "POST", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(DistributedStatusResponse.self, from: data)
    }

    func startDistributedCoordinator(
        modelPath: String,
        alias: String,
        rpcPeers: [String],
        tensorSplit: String?,
        nGpuLayers: Int = 999,
        ctxSize: Int = 8192,
        port: Int = 8091
    ) async throws -> DistributedStatusResponse {
        struct Payload: Encodable {
            let model_path: String
            let alias: String
            let rpc_peers: [String]
            let tensor_split: String?
            let n_gpu_layers: Int
            let ctx_size: Int
            let port: Int
        }
        let body = try JSONEncoder().encode(
            Payload(
                model_path: modelPath,
                alias: alias,
                rpc_peers: rpcPeers,
                tensor_split: tensorSplit,
                n_gpu_layers: nGpuLayers,
                ctx_size: ctxSize,
                port: port
            )
        )
        let req = try makeRequest(path: "/api/distributed/coordinator/start", method: "POST", body: body, timeoutInterval: 25)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(DistributedStatusResponse.self, from: data)
    }

    func stopDistributedCoordinator() async throws -> DistributedStatusResponse {
        let req = try makeRequest(path: "/api/distributed/coordinator/stop", method: "POST", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(DistributedStatusResponse.self, from: data)
    }
}

extension ColabAPIClient {
    func clusterRequest(_ path: String, method: String = "GET", launch: RPCClusterLaunch? = nil) async throws -> Data {
        let data = try launch.map { try JSONEncoder().encode($0) }
        let req = try makeRequest(path: "/api/cluster/" + path, method: method, body: data, timeoutInterval: 30)
        let (result, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: result)
        return result
    }

    func clusterStatus() async throws -> RPCClusterSnapshot {
        let data = try await clusterRequest("status")
        return try JSONDecoder().decode(RPCClusterSnapshot.self, from: data)
    }

    func clusterWorkerCode() async throws -> String {
        struct Template: Decodable { let source, revision: String }
        let data = try await clusterRequest("worker-script")
        let template = try JSONDecoder().decode(Template.self, from: data)
        func literal(_ value: String) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            return String(decoding: try encoder.encode(value), as: UTF8.self)
        }
        return """
        # لا تشارك هذه الخلية. امسحها بعد انتهاء الجلسة.
        COORDINATOR_URL = \(try literal(baseURLString))
        COORDINATOR_TOKEN = \(try literal(token))
        TAILSCALE_AUTHKEY = ""  # اختياري إذا اتصلت بالشبكة بالفعل
        PRIVATE_IP = ""  # عنوان WireGuard أو LAN خاص، أو اتركه لاستعمال Tailscale
        WORKER_NAME = "Worker"
        \(template.source)
        run_worker(COORDINATOR_URL, COORDINATOR_TOKEN, TAILSCALE_AUTHKEY, PRIVATE_IP, WORKER_NAME, \(try literal(template.revision)))
        """
    }
}

struct DevelopmentBuildPreview: Decodable, Identifiable {
    let repository, branch, source, base, digest, nonce: String
    let files: [String]
    var id: String { nonce }
}

struct DevelopmentPublication: Decodable {
    let branch, commit: String
    let pr_number: Int?
    let pr_status: String?
}

struct DevelopmentReviewFile: Decodable, Identifiable {
    let path, status, digest: String
    let additions, deletions, bytes: Int
    let group: String?
    let publishable: Bool
    var id: String { path }
}

struct DevelopmentFileReview: Decodable, Identifiable {
    let repository, source, base, digest: String
    let files: [DevelopmentReviewFile]
    var id: String { digest }
}

struct DevelopmentDiffPage: Decodable {
    let path, digest, content: String
    let offset, end, total_bytes: Int
    let next_offset: Int?
}

struct DevelopmentReviewPlan: Decodable {
    let repository, source, base, branch, digest, full_digest, nonce: String
    let files, rejected_files: [String]
    let build_branch, create_pr: Bool
}

extension ColabAPIClient {
    private func reviewRequest<T: Decodable>(_ id: String, _ route: String, method: String = "GET",
                                              body: Data? = nil, query: [URLQueryItem]? = nil) async throws -> T {
        let req = try makeRequest(path: "/api/agent/runs/\(encodePathSegment(id))/\(route)",
                                  method: method, body: body, timeoutInterval: route == "publish-review" ? 300 : 30,
                                  queryItems: query)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func terminalPage(_ run: AgentRunResponse, after cursor: String?) async throws -> DeckTerminalPage {
        let query = cursor.map { [URLQueryItem(name: "after", value: $0)] }
        let page: DeckTerminalPage = try await reviewRequest(run.runID, "terminal", query: query)
        guard page.runID == run.runID, page.workspaceID == run.workspaceID else { throw URLError(.cannotParseResponse) }
        return page
    }

    func agentActivity(_ run: AgentRunResponse, after cursor: String? = nil) async throws -> ACPActivity {
        let query = cursor.map { [URLQueryItem(name: "after_event", value: $0)] }
        let feed: ACPActivity = try await reviewRequest(run.runID, "acp", query: query)
        guard feed.workspaceID == run.workspaceID,
              feed.messages.allSatisfy({ $0.params.sessionId == run.runID }) else {
            throw URLError(.cannotParseResponse)
        }
        return feed
    }

    func developmentFileReview(_ id: String) async throws -> DevelopmentFileReview {
        try await reviewRequest(id, "review-files")
    }

    func developmentFileDiff(_ id: String, review: DevelopmentFileReview, file: DevelopmentReviewFile,
                             offset: Int) async throws -> DevelopmentDiffPage {
        let page: DevelopmentDiffPage = try await reviewRequest(id, "review-file", query: [
            URLQueryItem(name: "digest", value: review.digest), URLQueryItem(name: "path", value: file.path),
            URLQueryItem(name: "offset", value: String(offset))
        ])
        guard page.path == file.path, page.digest == file.digest, page.offset == offset else {
            throw URLError(.cannotParseResponse)
        }
        return page
    }

    func developmentReviewPlan(_ id: String, review: DevelopmentFileReview, accepted: [String],
                               rejected: [String], buildBranch: Bool, createPR: Bool) async throws -> DevelopmentReviewPlan {
        struct Selection: Encodable {
            let digest: String
            let accepted_files, rejected_files: [String]
            let build_branch, create_pr: Bool
        }
        let selection = Selection(digest: review.digest, accepted_files: accepted, rejected_files: rejected,
                                  build_branch: buildBranch, create_pr: createPR)
        let plan: DevelopmentReviewPlan = try await reviewRequest(id, "review-preview", method: "POST",
            body: JSONEncoder().encode(selection))
        guard plan.repository == review.repository, plan.source == review.source, plan.base == review.base,
              plan.full_digest == review.digest, plan.files.sorted() == accepted.sorted(),
              plan.rejected_files.sorted() == rejected.sorted(), plan.build_branch == buildBranch,
              plan.create_pr == createPR else { throw URLError(.cannotParseResponse) }
        return plan
    }

    func publishFileReview(_ id: String, plan: DevelopmentReviewPlan, githubToken: String,
                           approvePush: Bool, approveBuild: Bool, approvePR: Bool) async throws -> DevelopmentPublication {
        struct Consent: Encodable {
            let nonce, digest, github_token: String
            let approve_push, approve_build, approve_pr: Bool
        }
        let prefix = plan.build_branch ? "build/agent-" : "review/agent-"
        guard approvePush, approveBuild, approvePR == plan.create_pr, permitsDevelopmentToken, !githubToken.isEmpty,
              plan.repository == "diabyelmagico28-lab/ColabDeck-Build-Lab",
              id.range(of: "^agent_[a-f0-9]{10}$", options: .regularExpression) != nil,
              plan.branch == prefix + String(id.dropFirst("agent_".count)),
              !["main", "master"].contains(plan.source),
              !plan.create_pr || plan.source == "lab-phase-4" else { throw URLError(.userAuthenticationRequired) }
        let consent = Consent(nonce: plan.nonce, digest: plan.digest, github_token: githubToken,
                              approve_push: approvePush, approve_build: approveBuild, approve_pr: approvePR)
        let publication: DevelopmentPublication = try await reviewRequest(id, "publish-review", method: "POST",
                                                               body: JSONEncoder().encode(consent))
        guard publication.branch == plan.branch else { throw URLError(.cannotParseResponse) }
        return publication
    }
}

extension ColabAPIClient {
    func developmentPreview(_ id: String) async throws -> DevelopmentBuildPreview {
        let req = try makeRequest(path: "/api/agent/runs/\(encodePathSegment(id))/build-preview")
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(DevelopmentBuildPreview.self, from: data)
    }

    func publishReviewedDevelopment(_ id: String, preview: DevelopmentBuildPreview,
                                    githubToken: String, approvePush: Bool, approveBuild: Bool) async throws -> DevelopmentPublication {
        struct Consent: Encodable {
            let nonce, digest, github_token: String
            let approve_push, approve_build: Bool
        }
        guard approvePush, approveBuild, permitsDevelopmentToken, !githubToken.isEmpty,
              preview.repository == "diabyelmagico28-lab/ColabDeck-Build-Lab",
              preview.branch == "build/agent-" + String(id.dropFirst("agent_".count)) else {
            throw URLError(.userAuthenticationRequired)
        }
        let consent = Consent(nonce: preview.nonce, digest: preview.digest, github_token: githubToken,
                              approve_push: approvePush, approve_build: approveBuild)
        let req = try makeRequest(path: "/api/agent/runs/\(encodePathSegment(id))/publish-build", method: "POST",
                                  body: JSONEncoder().encode(consent), timeoutInterval: 300)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(DevelopmentPublication.self, from: data)
    }
}


// MARK: - P2 Plugins/MCP, P4 Memory/RAG, P5 Studio Capabilities

extension ColabAPIClient {
    func fetchPlugins() async throws -> PluginsListResponse {
        let req = try makeRequest(path: "/api/plugins", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(PluginsListResponse.self, from: data)
    }

    func registerMCPPlugin(id: String, name: String, endpointURL: String, description: String = "", permissions: [String] = ["read"]) async throws -> PluginItem {
        struct Payload: Encodable {
            let id, name, endpoint_url, description: String
            let permissions: [String]
        }
        let body = try JSONEncoder().encode(Payload(id: id, name: name, endpoint_url: endpointURL, description: description, permissions: permissions))
        let req = try makeRequest(path: "/api/plugins", method: "POST", body: body, timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(PluginSingleResponse.self, from: data).plugin
    }

    func togglePlugin(id: String, enabled: Bool, grantedPermissions: [String]? = nil) async throws -> PluginItem {
        struct Payload: Encodable {
            let enabled: Bool
            let granted_permissions: [String]?
        }
        let body = try JSONEncoder().encode(Payload(enabled: enabled, granted_permissions: grantedPermissions))
        let req = try makeRequest(path: "/api/plugins/\(encodePathSegment(id))", method: "PATCH", body: body, timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(PluginSingleResponse.self, from: data).plugin
    }

    func deletePlugin(id: String) async throws {
        let req = try makeRequest(path: "/api/plugins/\(encodePathSegment(id))", method: "DELETE", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
    }

    func fetchMemory(scope: String? = nil, projectID: String? = nil, limit: Int = 100) async throws -> MemoryListResponse {
        var q: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(limit))]
        if let scope { q.append(URLQueryItem(name: "scope", value: scope)) }
        if let projectID { q.append(URLQueryItem(name: "project_id", value: projectID)) }
        let req = try makeRequest(path: "/api/memory", timeoutInterval: 15, queryItems: q)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(MemoryListResponse.self, from: data)
    }

    func addMemory(scope: String = "project", content: String, projectID: String? = nil, title: String = "", tags: [String] = []) async throws -> MemoryItem {
        struct Payload: Encodable {
            let scope, content, title: String
            let project_id: String?
            let tags: [String]
        }
        let body = try JSONEncoder().encode(Payload(scope: scope, content: content, title: title, project_id: projectID, tags: tags))
        let req = try makeRequest(path: "/api/memory", method: "POST", body: body, timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(MemorySingleResponse.self, from: data).item
    }

    func ingestMemory(projectID: String?, source: String, text: String, scope: String = "project") async throws -> MemoryIngestResponse {
        struct Payload: Encodable {
            let project_id: String?
            let source, text, scope: String
        }
        let body = try JSONEncoder().encode(Payload(project_id: projectID, source: source, text: text, scope: scope))
        let req = try makeRequest(path: "/api/memory/ingest", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(MemoryIngestResponse.self, from: data)
    }

    func searchMemory(query: String, projectID: String? = nil, scopes: [String]? = nil, topK: Int = 8) async throws -> MemorySearchResponse {
        struct Payload: Encodable {
            let query: String
            let project_id: String?
            let scopes: [String]?
            let top_k: Int
        }
        let body = try JSONEncoder().encode(Payload(query: query, project_id: projectID, scopes: scopes, top_k: topK))
        let req = try makeRequest(path: "/api/memory/search", method: "POST", body: body, timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(MemorySearchResponse.self, from: data)
    }

    func updateMemory(id: String, content: String? = nil, title: String? = nil, tags: [String]? = nil) async throws -> MemoryItem {
        struct Payload: Encodable {
            let content, title: String?
            let tags: [String]?
        }
        let body = try JSONEncoder().encode(Payload(content: content, title: title, tags: tags))
        let req = try makeRequest(path: "/api/memory/\(encodePathSegment(id))", method: "PATCH", body: body, timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(MemorySingleResponse.self, from: data).item
    }

    func deleteMemory(id: String) async throws {
        let req = try makeRequest(path: "/api/memory/\(encodePathSegment(id))", method: "DELETE", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
    }


    func updateMemoryPolicy(enabled: Bool, scopes: [String: Bool]) async throws -> MemoryPolicy {
        struct Payload: Encodable {
            let enabled: Bool
            let scopes: [String: Bool]
        }
        let body = try JSONEncoder().encode(Payload(enabled: enabled, scopes: scopes))
        let req = try makeRequest(path: "/api/memory/policy", method: "PUT", body: body, timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(MemoryPolicyResponse.self, from: data).policy
    }

    func importSkill(markdown: String) async throws -> SkillItem {
        struct Payload: Encodable { let markdown: String }
        let body = try JSONEncoder().encode(Payload(markdown: markdown))
        let req = try makeRequest(path: "/api/skills/import", method: "POST", body: body, timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(SingleSkillResponse.self, from: data).skill
    }

    func fetchStudioCapabilities() async throws -> StudioCapabilitiesResponse {
        let req = try makeRequest(path: "/api/studio/capabilities", timeoutInterval: 15)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(StudioCapabilitiesResponse.self, from: data)
    }

    func analyzeScreenshotLocal(imageData: Data, model: String? = nil, appName: String = "") async throws -> LocalScreenshotAnalyzeResult {
        struct Payload: Encodable {
            let image_b64: String
            let model: String?
            let app_name: String
        }
        let body = try JSONEncoder().encode(Payload(
            image_b64: imageData.base64EncodedString(),
            model: model?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? model : nil,
            app_name: appName
        ))
        let req = try makeRequest(path: "/api/app/screenshot-design/analyze-local", method: "POST", body: body, timeoutInterval: 120)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(LocalScreenshotAnalyzeResult.self, from: data)
    }

    func generateAppIcon(subdir: String, appName: String, accentColor: String) async throws -> AppIconResult {
        struct Payload: Encodable {
            let subdir: String
            let app_name: String
            let accent_color: String
        }
        let body = try JSONEncoder().encode(Payload(subdir: subdir, app_name: appName, accent_color: accentColor))
        let req = try makeRequest(path: "/api/app/icon", method: "POST", body: body, timeoutInterval: 45)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(AppIconResult.self, from: data)
    }

    func startWhatIfRun(
        filmName: String,
        scriptText: String,
        width: Int = 1280,
        height: Int = 720,
        fps: Int = 27,
        targetChapterSec: Double = 75.0,
        voiceProfile: String = "ar_male_narrator",
        preferGPU: Bool = true
    ) async throws -> WhatIfAutoRunResult {
        struct Payload: Encodable {
            let film_name: String
            let script_text: String
            let width: Int
            let height: Int
            let fps: Int
            let target_chapter_sec: Double
            let voice_profile: String
            let prefer_gpu: Bool
        }
        let body = try JSONEncoder().encode(Payload(
            film_name: filmName, script_text: scriptText, width: width, height: height,
            fps: fps, target_chapter_sec: targetChapterSec, voice_profile: voiceProfile, prefer_gpu: preferGPU
        ))
        let req = try makeRequest(path: "/api/whatif/run", method: "POST", body: body, timeoutInterval: 45)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfAutoRunResult.self, from: data)
    }

    func fetchWhatIfStatus(filmName: String) async throws -> WhatIfRunStatus {
        let req = try makeRequest(path: "/api/whatif/status/\(encodePathSegment(filmName))", timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfRunStatus.self, from: data)
    }

    func quantizeGGUF(sourcePath: String, quantType: String) async throws -> GGUFQuantizeResult {
        struct Payload: Encodable {
            let source_path: String
            let quant_type: String
        }
        let body = try JSONEncoder().encode(Payload(source_path: sourcePath, quant_type: quantType))
        let req = try makeRequest(path: "/api/models/quantize", method: "POST", body: body, timeoutInterval: 300)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(GGUFQuantizeResult.self, from: data)
    }

    func executeWhatIfRun(filmName: String, masterAudioRelpath: String? = nil) async throws -> WhatIfRunStatus {
        struct Payload: Encodable {
            let film_name: String
            let master_audio_relpath: String?
        }
        let body = try JSONEncoder().encode(Payload(film_name: filmName, master_audio_relpath: masterAudioRelpath))
        let req = try makeRequest(path: "/api/whatif/execute", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfRunStatus.self, from: data)
    }

    func mergeWhatIfChapters(filmName: String, masterAudioRelPath: String? = nil) async throws -> WhatIfMergeResult {
        struct Payload: Encodable {
            let film_name: String
            let master_audio_relpath: String?
        }
        let body = try JSONEncoder().encode(Payload(film_name: filmName, master_audio_relpath: masterAudioRelPath))
        let req = try makeRequest(path: "/api/whatif/chapters/merge", method: "POST", body: body, timeoutInterval: 180)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfMergeResult.self, from: data)
    }

    func downloadWhatIfVideo(filmName: String) async throws -> Data {
        let req = try makeRequest(path: "/api/whatif/download/\(encodePathSegment(filmName))", timeoutInterval: 180)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return data
    }

    func generateWhatIfSubtitles(
        filmName: String,
        shots: [WhatIfShotItem] = [],
        fmt: String = "srt",
        rtl: Bool = true
    ) async throws -> WhatIfSubtitlesResult {
        struct Payload: Encodable {
            let film_name: String
            let shots: [WhatIfShotItem]
            let fmt: String
            let rtl: Bool
        }
        let body = try JSONEncoder().encode(Payload(film_name: filmName, shots: shots, fmt: fmt, rtl: rtl))
        let req = try makeRequest(path: "/api/whatif/subtitles", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfSubtitlesResult.self, from: data)
    }

    func fetchWhatIfKitStatus() async throws -> WhatIfKitStatus {
        let req = try makeRequest(path: "/api/whatif/kit/status", timeoutInterval: 20)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfKitStatus.self, from: data)
    }

    func configureWhatIfKit(
        zipRelpath: String? = nil,
        width: Int = 1280,
        height: Int = 720,
        fps: Int = 27,
        preferGPU: Bool = true
    ) async throws -> WhatIfKitStatus {
        struct Payload: Encodable {
            let zip_relpath: String?
            let width: Int
            let height: Int
            let fps: Int
            let prefer_gpu: Bool
        }
        let cleanZip = zipRelpath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = Payload(
            zip_relpath: (cleanZip?.isEmpty == false) ? cleanZip : nil,
            width: width,
            height: height,
            fps: fps,
            prefer_gpu: preferGPU
        )
        let body = try JSONEncoder().encode(payload)
        let req = try makeRequest(path: "/api/whatif/kit/configure", method: "POST", body: body, timeoutInterval: 60)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfKitStatus.self, from: data)
    }

    func enrichWhatIfShots(filmName: String, shots: [WhatIfShotItem]) async throws -> WhatIfEnrichResult {
        struct Payload: Encodable {
            let film_name: String
            let shots: [WhatIfShotItem]
        }
        let body = try JSONEncoder().encode(Payload(film_name: filmName, shots: shots))
        let req = try makeRequest(path: "/api/whatif/enrich", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfEnrichResult.self, from: data)
    }

    func invalidateWhatIfShot(filmName: String, shotIndex: Int) async throws -> WhatIfInvalidateResult {
        struct Payload: Encodable {
            let film_name: String
            let shot_index: Int
        }
        let body = try JSONEncoder().encode(Payload(film_name: filmName, shot_index: max(0, shotIndex)))
        let req = try makeRequest(path: "/api/whatif/invalidate-shot", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfInvalidateResult.self, from: data)
    }

    func planWhatIfChapters(
        filmName: String,
        shots: [WhatIfShotItem],
        totalDuration: Double,
        width: Int = 1280,
        height: Int = 720,
        fps: Int = 27,
        targetChapterSec: Double = 75.0,
        voiceProfile: String = "ar_male_narrator",
        preferGPU: Bool = true
    ) async throws -> WhatIfManifest {
        struct Payload: Encodable {
            let film_name: String
            let shots: [WhatIfShotItem]
            let total_duration: Double
            let width: Int
            let height: Int
            let fps: Int
            let target_chapter_sec: Double
            let voice_profile: String
            let prefer_gpu: Bool
        }
        struct Wrapper: Decodable {
            let manifest: WhatIfManifest
        }
        let body = try JSONEncoder().encode(Payload(
            film_name: filmName,
            shots: shots,
            total_duration: max(0.2, totalDuration),
            width: width,
            height: height,
            fps: fps,
            target_chapter_sec: targetChapterSec,
            voice_profile: voiceProfile,
            prefer_gpu: preferGPU
        ))
        let req = try makeRequest(path: "/api/whatif/chapters/plan", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(Wrapper.self, from: data).manifest
    }

    func saveWhatIfAsset(filmName: String, kind: String, assetID: String, spec: [String: String]) async throws -> Data {
        struct Payload: Encodable {
            let film_name: String
            let kind: String
            let asset_id: String
            let spec: [String: String]
        }
        let body = try JSONEncoder().encode(Payload(film_name: filmName, kind: kind, asset_id: assetID, spec: spec))
        let req = try makeRequest(path: "/api/whatif/assets", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return data
    }

    func lockWhatIfAssets(filmName: String, characters: [String: [String: String]], sets: [String: [String: String]], verifyOnly: Bool = false) async throws -> WhatIfLockResult {
        struct Payload: Encodable {
            let film_name: String
            let characters: [String: [String: String]]
            let sets: [String: [String: String]]
            let verify_only: Bool
        }
        let body = try JSONEncoder().encode(Payload(film_name: filmName, characters: characters, sets: sets, verify_only: verifyOnly))
        let req = try makeRequest(path: "/api/whatif/lock", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfLockResult.self, from: data)
    }

    func dispatchWhatIfChapters(filmName: String, nodeIDs: [String]) async throws -> WhatIfDispatchResult {
        struct NodeSpec: Encodable {
            let node_id: String
            let healthy: Bool
        }
        struct Payload: Encodable {
            let film_name: String
            let nodes: [NodeSpec]
        }
        let body = try JSONEncoder().encode(Payload(film_name: filmName, nodes: nodeIDs.map { NodeSpec(node_id: $0, healthy: true) }))
        let req = try makeRequest(path: "/api/whatif/dispatch", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfDispatchResult.self, from: data)
    }

    func saveWhatIfSeriesBible(filmName: String, spec: [String: String]) async throws -> Data {
        struct Payload: Encodable {
            let film_name: String
            let spec: [String: String]
        }
        let body = try JSONEncoder().encode(Payload(film_name: filmName, spec: spec))
        let req = try makeRequest(path: "/api/whatif/series-bible", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return data
    }

    func qaWhatIfFrame(relpath: String, expectedWidth: Int = 1280, expectedHeight: Int = 720) async throws -> WhatIfQAResult {
        struct Payload: Encodable {
            let relpath: String
            let expected_width: Int
            let expected_height: Int
        }
        let body = try JSONEncoder().encode(Payload(relpath: relpath, expected_width: expectedWidth, expected_height: expectedHeight))
        let req = try makeRequest(path: "/api/whatif/qa-frame", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfQAResult.self, from: data)
    }

    func validateWhatIf3D(relpath: String) async throws -> WhatIf3DValidationResult {
        struct Payload: Encodable {
            let relpath: String
        }
        let body = try JSONEncoder().encode(Payload(relpath: relpath))
        let req = try makeRequest(path: "/api/whatif/validate-3d", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIf3DValidationResult.self, from: data)
    }

    func buildWhatIfMetadata(filmName: String, title: String, scriptText: String, language: String = "ar") async throws -> WhatIfMetadataResult {
        struct Payload: Encodable {
            let film_name: String
            let title: String
            let script_text: String
            let language: String
        }
        let body = try JSONEncoder().encode(Payload(film_name: filmName, title: title, script_text: scriptText, language: language))
        let req = try makeRequest(path: "/api/whatif/metadata", method: "POST", body: body, timeoutInterval: 30)
        let (data, response) = try await session.data(for: req)
        try validateHTTPResponse(response, data: data)
        return try JSONDecoder().decode(WhatIfMetadataResult.self, from: data)
    }
}
