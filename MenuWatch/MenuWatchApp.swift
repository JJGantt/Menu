import SwiftUI

@main
struct MenuWatchApp: App {
    init() {
        // First, so a crash in what follows is caught. An exception's own words go along: only the owner's devices report.
        CrashReport.start(ownerOnly: true) { r in Task { await AppLogger.shared.ended(r) } }
        APIKeyStore.seedFromSecretsIfNeeded()
        // Activates WCSession early and picks up the API key the phone has already pushed.
        _ = PhoneKeyReceiver.shared
        // Gating decides which models are permitted. Unapplied, it
        // stays on the bundled restricted profile (Haiku only) and silently
        // overrides whatever is picked in Settings.
        AppGate.apply()
        Task { await AppGate.refreshFromSupabase() }
        Task { await AppLogger.shared.sendFailures() }
    }

    var body: some Scene {
        WindowGroup {
            WatchContentView()
        }
    }
}
