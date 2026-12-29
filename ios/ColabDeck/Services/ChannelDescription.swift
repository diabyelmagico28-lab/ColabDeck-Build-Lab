import Foundation

struct ChannelDescription: Equatable {
    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ value: String) { errorDescription = value }
    }

    let id: String
    let name: String
    let properties: [String: String]
    var text: String { properties["description"] ?? "" }

    init(response: Data) throws {
        guard let body = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              let rows = body["items"] as? [[String: Any]], rows.count == 1,
              let row = rows.first, let id = row["id"] as? String, !id.isEmpty,
              let branding = row["brandingSettings"] as? [String: Any],
              let channel = branding["channel"] as? [String: Any],
              let title = channel["title"] as? String else {
            throw Problem("اختر حسابًا بقناة واحدة يمكن التحقق منها.")
        }
        self.id = id
        name = title
        // channels.update replaces every writable property in this part.
        var values = [String: String]()
        for key in ["country", "defaultLanguage", "description", "keywords",
                    "trackingAnalyticsAccountId", "unsubscribedTrailer"] where channel[key] != nil {
            guard let value = channel[key] as? String else { throw Problem("تعذّر حفظ إعدادات القناة الحالية.") }
            values[key] = value
        }
        properties = values
    }

    func replacement(_ value: String, current: ChannelDescription) throws -> Data {
        guard current == self else { throw Problem("تغيّرت القناة أو إعداداتها. أعد القراءة قبل الحفظ.") }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.count <= 1000, value != text else { throw Problem("راجع طول الوصف والتغييرات.") }
        var updated = properties
        updated["description"] = value
        return try JSONSerialization.data(withJSONObject: ["id": id, "brandingSettings": ["channel": updated]])
    }
}

private final class ChannelDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum ChannelAPI {
    private static func request(token: String, data: Data? = nil) async throws -> Data {
        let path = "https://www.googleapis.com/youtube/v3/channels?part=brandingSettings"
        let endpoint = data == nil ? path + "&mine=true&maxResults=2" : path
        var request = URLRequest(url: URL(string: endpoint)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let data {
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
        }
        let session = URLSession(configuration: .ephemeral, delegate: ChannelDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw ChannelDescription.Problem("تعذّر تأكيد طلب YouTube (\(code)). راجع القناة والصلاحيات.") }
        return bytes
    }

    static func read(token: String) async throws -> ChannelDescription {
        let data = try await request(token: token)
        return try ChannelDescription(response: data)
    }

    static func update(_ original: ChannelDescription, text: String, token: String) async throws -> ChannelDescription {
        let current = try await read(token: token)
        let data = try original.replacement(text, current: current)
        try Task.checkCancellation()
        _ = try await request(token: token, data: data)
        let after = try await read(token: token)
        var expected = original.properties
        expected["description"] = text
        guard after.id == original.id && after.properties == expected else {
            throw ChannelDescription.Problem("تعذّر التحقق من نتيجة الحفظ. راجع YouTube Studio.")
        }
        return after
    }
}
