import Foundation

@main
struct GeminiChecks {
    static func main() throws {
        let client = GeminiClient(key: "fixture-only")
        let req = try client.request(model: "gemini-example")
        precondition(req.url?.host == "generativelanguage.googleapis.com")
        precondition(req.url?.path == "/v1beta/models/gemini-example:streamGenerateContent")
        precondition(req.url?.query == "alt=sse")
        precondition(req.value(forHTTPHeaderField: "x-goog-api-key") == client.key)
        precondition((try? client.request(model: "gemini-../bad?")) == nil)
        let page = try JSONDecoder().decode(GeminiClient.Page.self, from: Data(#"{"models":[{"name":"models/gemini-test","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-embed","supportedGenerationMethods":["embedContent"]}]}"#.utf8))
        precondition(page.names == ["gemini-test"])
        let body = try GeminiClient.payload([OutgoingChatMessage(role: "assistant", content: "قبل"),
                                            OutgoingChatMessage(role: "user", content: "الآن")],
                                           prompt: "instruction", images: ["/9j/"])
        let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        let contents = object?["contents"] as? [[String: Any]]
        precondition(contents?.first?["role"] as? String == "model")
        precondition((contents?.last?["parts"] as? [[String: Any]])?.count == 2)
        precondition(object?["systemInstruction"] != nil)
        let event = try GeminiClient.event(Data(#"{"candidates":[{"content":{"parts":[{"text":"skip","thought":true},{"text":"جواب"}]},"finishReason":"STOP"}]}"#.utf8))
        precondition(event?.done == true && event?.token == "جواب" && event?.error == nil)
        let truncated = try GeminiClient.event(Data(#"{"candidates":[{"finishReason":"MAX_TOKENS"}]}"#.utf8))
        precondition(truncated?.error != nil)
        let blocked = try? GeminiClient.event(Data(#"{"promptFeedback":{"blockReason":"SAFETY"}}"#.utf8))
        precondition(blocked == nil)
        let (instruction, messages) = try GeminiClient.agentMessages(#"[{"role":"system","content":"task"},{"role":"user","content":"hello"}]"#)
        precondition(instruction == "task" && messages.last?.content == "hello")
        precondition((try? GeminiClient.agentMessages(#"[{"role":"user","content":"invalid"}]"#)) == nil)
        print("Gemini request, model discovery and stream fixtures passed")
    }
}
