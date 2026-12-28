import Foundation

/// Answers every request the app's code makes, so a test never reaches a real server. A request no answer was
/// given for fails as if there were no network.
final class StubNetwork: URLProtocol {
    struct Call { let url: String; let body: [String: Any] }
    /// What answers a request: its status and body, or nil for no network.
    nonisolated(unsafe) static var answer: (Call) -> (Int, Any)? = { _ in nil }
    nonisolated(unsafe) private static var made: [Call] = []
    private static let lock = NSLock()

    static func calls(to part: String) -> [Call] { lock.withLock { made.filter { $0.url.contains(part) } } }
    static func reset(_ answer: @escaping (Call) -> (Int, Any)?) { lock.withLock { made = []; self.answer = answer } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let s = request.httpBodyStream {
            s.open(); defer { s.close() }
            var buf = [UInt8](repeating: 0, count: 65536)
            while case let n = s.read(&buf, maxLength: buf.count), n > 0 { data.append(buf, count: n) }
        }
        let call = Call(url: request.url!.absoluteString, body: (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        let reply = Self.lock.withLock { Self.made.append(call); return Self.answer }(call)
        guard let (status, body) = reply else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let out = body as? String ?? String(data: try! JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed), encoding: .utf8)!
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(out.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// The model's streamed answer: one tool call (two, with `second` as the other's input), or text, ending for `stop`.
    static func model(tool: String? = nil, input: String = "{}", second: String? = nil, text: String = "", stop: String) -> String {
        func event(_ o: [String: Any]) -> String {
            "data: " + String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)! + "\n\n"
        }
        let blocks = [input, second].compactMap { $0 }.enumerated().map { i, input -> String in
            let start: [String: Any] = tool.map { ["type": "tool_use", "id": "t\(i + 1)", "name": $0] } ?? ["type": "text", "text": ""]
            let delta: [String: Any] = tool == nil ? ["type": "text_delta", "text": text] : ["type": "input_json_delta", "partial_json": input]
            return event(["type": "content_block_start", "index": i, "content_block": start])
                + event(["type": "content_block_delta", "index": i, "delta": delta])
                + event(["type": "content_block_stop", "index": i])
        }
        return event(["type": "message_start", "message": ["usage": ["input_tokens": 1]]])
            + blocks.joined()
            + event(["type": "message_delta", "delta": ["stop_reason": stop], "usage": ["output_tokens": 1]])
    }
}

// Stand-ins for what needs a watch or the keychain.
enum APIKeyStore {
    static var current: String? { "test-key" }
    static func looksValid(_ key: String) -> Bool { true }
}
enum Recorder { struct Clip { let url: URL; let duration: TimeInterval } }
enum VoiceLog {
    static func record(_ kind: String, id: UUID, sessionId: String, output: String? = nil, error: String? = nil,
                       latencyMs: Int? = nil, ends: Bool = false) {}
}
