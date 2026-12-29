import Foundation

private final class NoGeminiRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct GeminiClient {
    static let account = "gemini.personal.v1"
    let key: String

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func valid(_ name: String) -> Bool {
        name.range(of: #"^gemini-[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil &&
        !name.contains(where: { $0.isWhitespace })
    }

    func request(model: String? = nil, page: String? = nil) throws -> URLRequest {
        guard !key.isEmpty, !key.contains(where: { $0.isWhitespace }) else { throw Failure("راجع مفتاح Gemini.") }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "generativelanguage.googleapis.com"
        parts.path = "/v1beta/models"
        if let model {
            guard Self.valid(model) else { throw Failure("معرّف النموذج غير صالح.") }
            parts.path += "/\(model):streamGenerateContent"
            parts.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        } else {
            parts.queryItems = [URLQueryItem(name: "pageSize", value: "100")]
            if let page { parts.queryItems?.append(URLQueryItem(name: "pageToken", value: page)) }
        }
        guard let url = parts.url else { throw Failure("تعذر تكوين عنوان Google.") }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        req.httpMethod = model == nil ? "GET" : "POST"
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bundle = Bundle.main.bundleIdentifier { req.setValue(bundle, forHTTPHeaderField: "X-Ios-Bundle-Identifier") }
        return req
    }

    private func check(_ response: URLResponse) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            switch code {
            case 401, 403: throw Failure("راجع المفتاح وصلاحيات مشروع Google.")
            case 429: throw Failure("بلغت حد الطلبات أو الحصة المتاحة في Gemini.")
            case 404: throw Failure("النموذج غير متاح. حدّث قائمة Gemini.")
            default: throw Failure("تعذّر تنفيذ طلب Gemini (\(code)). راجع المفتاح والنموذج والمدخلات.")
            }
        }
    }

    struct Usage: Sendable, Equatable {
        let promptTokens: Int
        let candidatesTokens: Int
        let totalTokens: Int
    }

    static func parseUsage(_ body: [String: Any]) -> Usage? {
        guard let meta = body["usageMetadata"] as? [String: Any] else { return nil }
        let prompt = meta["promptTokenCount"] as? Int ?? 0
        let candidates = meta["candidatesTokenCount"] as? Int ?? 0
        let total = meta["totalTokenCount"] as? Int ?? (prompt + candidates)
        return Usage(promptTokens: prompt, candidatesTokens: candidates, totalTokens: total)
    }

    private func retryDelayNanoseconds(response: URLResponse, attempt: Int) -> UInt64? {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard attempt < 2, [429, 500, 502, 503, 504].contains(code) else { return nil }
        if let retryAfter = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After"),
           let seconds = Double(retryAfter), seconds > 0 {
            return UInt64(min(seconds, 4.0) * 1_000_000_000)
        }
        return UInt64((attempt == 0 ? 0.6 : 1.5) * 1_000_000_000)
    }

    struct Page: Decodable {
        struct Model: Decodable { let name: String; let supportedGenerationMethods: [String]? }
        let models: [Model]?
        let nextPageToken: String?
        var names: [String] {
            (models ?? []).compactMap { model in
                guard model.name.hasPrefix("models/"), model.supportedGenerationMethods?.contains("generateContent") == true else { return nil }
                let name = String(model.name.dropFirst(7))
                guard GeminiClient.valid(name), !["image", "tts", "robotics", "audio", "embedding"].contains(where: { name.contains($0) }) else { return nil }
                return name
            }
        }
    }

    func models() async throws -> [String] {
        let session = URLSession(configuration: .ephemeral, delegate: NoGeminiRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var names = Set<String>()
        var page: String?
        for _ in 0..<10 {
            let req = try request(page: page)
            var lastData: Data?
            var lastResponse: URLResponse?
            for attempt in 0..<3 {
                try Task.checkCancellation()
                let (data, response) = try await session.data(for: req)
                lastData = data
                lastResponse = response
                if let delay = retryDelayNanoseconds(response: response, attempt: attempt) {
                    try await Task.sleep(nanoseconds: delay)
                    continue
                }
                break
            }
            guard let data = lastData, let response = lastResponse else {
                throw Failure("تعذّر الاتصال بخدمة Gemini.")
            }
            try check(response)
            let result = try JSONDecoder().decode(Page.self, from: data)
            names.formUnion(result.names)
            page = result.nextPageToken
            if page?.isEmpty != false { break }
        }
        guard !names.isEmpty else { throw Failure("لم تُرجع Google نماذج محادثة متاحة.") }
        return names.sorted()
    }

    static func payload(_ messages: [OutgoingChatMessage], prompt: String, images: [String]?, maxOutputTokens: Int? = nil) throws -> Data {
        var contents = [[String: Any]]()
        for (index, msg) in messages.enumerated() {
            var parts: [[String: Any]] = [["text": msg.content]]
            let photos = msg.images ?? (index == messages.count - 1 ? images : nil)
            for photo in photos ?? [] {
                let mime: String
                if photo.hasPrefix("/9j/") { mime = "image/jpeg" }
                else if photo.hasPrefix("iVBOR") { mime = "image/png" }
                else { throw Failure("اختر صورة JPEG أو PNG.") }
                parts.append(["inlineData": ["mimeType": mime, "data": photo]])
            }
            contents.append(["role": msg.role == "assistant" ? "model" : "user", "parts": parts])
        }
        var body: [String: Any] = ["contents": contents]
        if !prompt.isEmpty { body["systemInstruction"] = ["parts": [["text": prompt]]] }
        if let maxOutputTokens {
            guard (1...4096).contains(maxOutputTokens) else { throw Failure("حد التوليد غير صالح.") }
            body["generationConfig"] = ["maxOutputTokens": maxOutputTokens]
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    static func event(_ data: Data) throws -> ChatStreamEvent? {
        guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure("بيانات Gemini غير صالحة.")
        }
        let usage = parseUsage(body)
        guard let first = (body["candidates"] as? [[String: Any]])?.first else {
            if let usage, body["promptFeedback"] == nil && body["error"] == nil {
                return ChatStreamEvent(
                    token: "",
                    done: false,
                    tokensPerSec: nil,
                    error: nil,
                    promptTokens: usage.promptTokens,
                    completionTokens: usage.candidatesTokens,
                    totalTokens: usage.totalTokens
                )
            }
            if body["usageMetadata"] != nil && body["promptFeedback"] == nil && body["error"] == nil { return nil }
            throw Failure("لم ترجع Google إجابة متاحة لهذا الطلب.")
        }
        let content = first["content"] as? [String: Any]
        let parts = content?["parts"] as? [[String: Any]] ?? []
        let token = parts.compactMap { part -> String? in
            guard part["thought"] as? Bool != true else { return nil }
            return part["text"] as? String
        }.joined()
        let reason = first["finishReason"] as? String
        let error = reason.flatMap { $0 == "STOP" ? nil : "توقف Gemini قبل اكتمال الرد (\($0))." }
        return ChatStreamEvent(
            token: token,
            done: reason != nil,
            tokensPerSec: nil,
            error: error,
            promptTokens: usage?.promptTokens,
            completionTokens: usage?.candidatesTokens,
            totalTokens: usage?.totalTokens
        )
    }

    func stream(model: String, messages: [OutgoingChatMessage], prompt: String, images: [String]?, maxOutputTokens: Int? = nil) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { output in
            let task = Task {
                let session = URLSession(configuration: .ephemeral, delegate: NoGeminiRedirect(), delegateQueue: nil)
                defer { session.invalidateAndCancel() }
                do {
                    var req = try request(model: model)
                    req.httpBody = try Self.payload(messages, prompt: prompt, images: images, maxOutputTokens: maxOutputTokens)
                    var opened: (URLSession.AsyncBytes, URLResponse)?
                    for attempt in 0..<(maxOutputTokens == nil ? 3 : 1) {
                        try Task.checkCancellation()
                        let candidate = try await session.bytes(for: req)
                        if maxOutputTokens == nil, let delay = retryDelayNanoseconds(response: candidate.1, attempt: attempt) {
                            try await Task.sleep(nanoseconds: delay)
                            continue
                        }
                        opened = candidate
                        break
                    }
                    guard let (bytes, response) = opened else {
                        throw Failure("تعذّر فتح بث Gemini.")
                    }
                    try check(response)
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        guard let packet = try Self.event(Data(line.dropFirst(5).utf8)) else { continue }
                        output.yield(packet)
                        if packet.done { break }
                    }
                    output.finish()
                } catch { output.finish(throwing: error) }
            }
            output.onTermination = { _ in task.cancel() }
        }
    }
}

extension GeminiClient {
    static func agentMessages(_ payload: String) throws -> (String, [OutgoingChatMessage]) {
        guard payload.utf8.count <= 200_000 else { throw Failure("سياق المهمة كبير جدًا.") }
        let decoded = try JSONDecoder().decode([OutgoingChatMessage].self, from: Data(payload.utf8))
        let turns = Array(decoded.dropFirst())
        guard decoded.first?.role == "system", turns.first?.role == "user", turns.last?.role == "user",
              turns.allSatisfy({ ["user", "assistant"].contains($0.role) && $0.images == nil }) else {
            throw Failure("صيغة طلب الوكيل غير مدعومة.")
        }
        return (decoded[0].content, turns)
    }

    struct AgentReply {
        let text: String
        let totalTokens: Int?
    }

    func agentReplyWithUsage(model: String, payload: String, maxOutputTokens: Int? = nil) async throws -> AgentReply {
        let (prompt, turns) = try Self.agentMessages(payload)
        var result = ""
        var usage: Int?
        for try await packet in stream(model: model, messages: turns, prompt: prompt, images: nil, maxOutputTokens: maxOutputTokens) {
            try Task.checkCancellation()
            if let error = packet.error { throw Failure(error) }
            if let total = packet.totalTokens, total > 0 { usage = total }
            result += packet.token
            guard result.utf8.count <= 100_000 else { throw Failure("رد الوكيل أكبر من الحد المتاح.") }
            if packet.done && !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return AgentReply(text: result, totalTokens: usage)
            }
        }
        throw Failure("انقطع رد Gemini. لم يُنفّذ أي أمر من الرد الناقص.")
    }

    func agentReply(model: String, payload: String) async throws -> String {
        let reply = try await agentReplyWithUsage(model: model, payload: payload)
        return reply.text
    }
}
