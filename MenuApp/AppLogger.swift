import Foundation

/// Fire-and-forget logger that buffers events during a user interaction and POSTs
/// the batch to Supabase after the response is returned. Never blocks the user path.
actor AppLogger {
    static let shared = AppLogger()

    struct Event {
        let timestamp: Date
        let interactionId: UUID
        let sessionId: String?
        let backend: String?
        let kind: String          // "interaction" | "api_request" | "api_error" | "tool_call" | "tool_error" | "fallback" | "voice_*" (the watch's recording and transcription, VoiceLog)
        let toolName: String?
        let input: Any?           // JSON-serializable
        let output: String?
        let error: String?
        let latencyMs: Int?
        let tokensIn: Int?
        let tokensOut: Int?
        let userInput: String?
        let finalAnswer: String?
    }

    private var buffers: [UUID: [Event]] = [:]
    /// Rows whose POST failed (no network, a timeout): they go up with the next flush instead of being
    /// lost, since a bad connection is exactly when the log is needed. Capped, oldest dropped first.
    private var unsent: [Event] = []
    private static let unsentCap = 500

    /// The kinds whose failure is also on another row of the same interaction, or is a retry's to handle.
    private static let reportedElsewhere: Set<String> = ["interaction", "voice_transcribe_retry"]
    private var saidOnce: Set<String> = []

    /// A failure outside any question or recording: logged and sent on its own. `oncePerLaunch` is for a
    /// read made over and over, whose failure would otherwise repeat on every page.
    func failure(_ kind: String, _ error: Error, what: String? = nil, oncePerLaunch: Bool = false) {
        if Self.isCancel(error) { return }
        if oncePerLaunch && !saidOnce.insert(kind + (what ?? "")).inserted { return }
        let id = UUID()
        record(.init(timestamp: Date(), interactionId: id, sessionId: nil, backend: "app", kind: kind,
                     toolName: what, input: nil, output: nil, error: String(describing: error), latencyMs: nil,
                     tokensIn: nil, tokensOut: nil, userInput: nil, finalAnswer: nil))
        flush(id)
    }

    private static func isCancel(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    func record(_ event: Event) {
        buffers[event.interactionId, default: []].append(event)
    }

    /// Detach a fire-and-forget Task that POSTs the buffered events for this interaction, with any rows
    /// an earlier flush failed to send. Removes the buffer immediately so it can't be flushed twice.
    func flush(_ interactionId: UUID) {
        let new = buffers.removeValue(forKey: interactionId) ?? []
        report(new)
        let events = unsent + new
        unsent = []
        guard !events.isEmpty else { return }
        Task.detached(priority: .background) {
            if !(await Self.post(events: events)) { await self.keep(events) }
        }
    }

    private func keep(_ events: [Event]) {
        unsent = Array((events + unsent).suffix(Self.unsentCap))
    }

    // MARK: failures, to the ops responder

    /// Sends this device's failed steps to the hub, which hands them to the ops responder (status-hub
    /// `lib/menufail.js` decides what each becomes). Every event with an error goes, whatever its kind, so a new
    /// failure is reported without being listed anywhere. Owner's devices only: the hub's route is behind the
    /// owner check, and a tester's failures stay in `app_logs`. Kept on disk until the hub has them.
    private func report(_ events: [Event]) {
        guard AppGate.isOwnerDevice else { return }
        let iso = ISO8601DateFormatter()
        let failed = events.filter { e in
            guard let error = e.error else { return false }
            return !Self.reportedElsewhere.contains(e.kind) && error != "cancelled" && !error.contains("Code=-999")
        }.map { e -> [String: String] in
            var f = ["at": iso.string(from: e.timestamp), "device": Self.device, "kind": e.kind,
                     "error": String((e.error ?? "").prefix(1000)), "interaction_id": e.interactionId.uuidString.lowercased(),
                     "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""]
            if let tool = e.toolName { f["tool"] = tool }
            return f
        }
        if !failed.isEmpty { FailureOutbox.save(FailureOutbox.load() + failed) }
        sendFailures()
    }

    private var sendingFailures = false

    /// Sends what is waiting. Runs with every flush and at launch, so a failure the network held back goes out
    /// the next time the app is used.
    func sendFailures() {
        let waiting = FailureOutbox.load()
        guard !waiting.isEmpty, !sendingFailures, AppGate.isOwnerDevice else { return }
        sendingFailures = true
        Task {
            // A failure to send is not reported by this same route: the list stays and goes with the next one.
            let sent = (try? await OwnerHub.call("failures", body: ["failures": waiting])) != nil
            if sent { FailureOutbox.save(FailureOutbox.load().filter { !waiting.contains($0) }) }
            sendingFailures = false
        }
    }

    #if os(watchOS)
    private static let device = "watch"
    #else
    private static let device = "phone"
    #endif

    /// False only when the network failed, so the rows are worth sending again. A refused insert is
    /// dropped: kept, it would sink every later batch with it.
    private static func post(events: [Event]) async -> Bool {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // PostgREST rejects a bulk insert unless every object has the same keys
        // (PGRST102), and one interaction's events fill different fields — an
        // api_request has tokens, a tool_call has a tool name. So every row names
        // every column, with JSON null where this event has no value.
        func orNull(_ value: Any?) -> Any { value ?? NSNull() }
        let rows: [[String: Any]] = events.map { e in
            [
                "timestamp":      iso.string(from: e.timestamp),
                "interaction_id": e.interactionId.uuidString,
                "kind":           e.kind,
                "session_id":     orNull(e.sessionId),
                "backend":        orNull(e.backend),
                "tool_name":      orNull(e.toolName),
                "input":          orNull(e.input),
                "output":         orNull(e.output),
                "error":          orNull(e.error),
                "latency_ms":     orNull(e.latencyMs),
                "tokens_in":      orNull(e.tokensIn),
                "tokens_out":     orNull(e.tokensOut),
                "user_input":     orNull(e.userInput),
                "final_answer":   orNull(e.finalAnswer),
            ]
        }
        do {
            try await SupabaseClient.shared.insert(path: "app_logs", body: rows)
            return true
        } catch is URLError {
            return false
        } catch {
            // Logging must never crash anything. The rows are gone, so that is what gets reported.
            await shared.report([Event(
                timestamp: Date(), interactionId: events[0].interactionId, sessionId: nil, backend: "app",
                kind: "app_logs_refused", toolName: nil, input: nil, output: nil, error: "\(events.count) rows: \(error)",
                latencyMs: nil, tokensIn: nil, tokensOut: nil, userInput: nil, finalAnswer: nil)])
            return true
        }
    }
}

/// Failures waiting for the hub, on disk because the app is often gone before the network is back. Oldest
/// dropped past the cap.
enum FailureOutbox {
    private static let cap = 200
    static var url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("unsent-failures.json")
    }()

    static func load() -> [[String: String]] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([[String: String]].self, from: $0) } ?? []
    }

    static func save(_ failures: [[String: String]]) {
        try? JSONEncoder().encode(Array(failures.suffix(cap))).write(to: url, options: .atomic)
    }
}
