import Foundation

/// The status hub's owner-gated routes (`/api/cg/...`, status-hub `server/routes/public.js`): the order list
/// and every change to the restock list, the bottles and the areas. The hub recognises the owner by this
/// device's Anthropic key, so the database key inside the app, which every tester has, is not what allows
/// a change.
enum OwnerHub {
    private static let base = "https://jared-status-hub.fly.dev/api/cg/"

    /// Answers with the response's body; throws `AnthropicError.httpError` with the hub's reason when refused.
    @discardableResult
    static func call(_ path: String, method: String = "POST", body: [String: Any]? = nil) async throws -> Data {
        guard let key = APIKeyStore.current else { throw AnthropicError.noAPIKey }
        var r = URLRequest(url: URL(string: base + path)!)
        r.httpMethod = method
        r.setValue(key, forHTTPHeaderField: "X-Owner-Key")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        r.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        CrashReport.step("hub-request", code)
        guard (200..<300).contains(code) else { throw AnthropicError.httpError(code, String(data: data, encoding: .utf8) ?? "") }
        return data
    }

    /// Changes a bottle already in the catalog. False when no bottle has that id.
    static func updateBottle(_ id: String, _ fields: [String: Any]) async throws -> Bool {
        do {
            try await call("bottles/update", body: fields.merging(["id": id]) { _, id in id })
            return true
        } catch AnthropicError.httpError(404, _) {
            return false
        }
    }
}
