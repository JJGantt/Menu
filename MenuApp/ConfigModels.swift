import Foundation
import CryptoKit

/// App configuration that can be overridden from Supabase without an app rebuild.
/// Ships with bundled defaults so the app works first-launch / offline — the DB
/// is an override layer, never a hard dependency.
struct AppConfig {
    var allowedModels: [String]     // subset of ["haiku","sonnet","opus"]
    var defaultModel: String        // "haiku" | "sonnet" | "opus"

    /// Owner (Jared's device): everything unlocked.
    static let owner = AppConfig(
        allowedModels:   ["haiku", "sonnet", "opus"],
        defaultModel:    "opus"
    )

    /// Everyone else: Haiku only.
    static let restricted = AppConfig(
        allowedModels:   ["haiku"],
        defaultModel:    "haiku"
    )
}

/// Resolves device identity (owner vs everyone else) and publishes the active
/// gating that `AIModel` clamps to. Fails closed: until `apply()` runs,
/// only Haiku is permitted.
enum AppGate {
    /// SHA-256 of each Anthropic API key the owner's devices have held. Hashes only — safe to ship, they
    /// reveal nothing. The same list as the hub's `CG_OWNER_KEY_SHA256`: a key missing here hides the
    /// owner's screens, one missing there refuses the owner's writes.
    static let ownerKeyHashes: Set<String> = [
        "0c4eb3445e20e7d8b5164aca839f65fad2d05683f7556addbf4ca774d9a9c990",
        "d32e5e97af51902afd4c979291824914940d9d37641b46954a18f6586f16c8c8",
        "1c770ede165d3bee84e3cf175e76d85b0fe6074d440410fb23ed4252a918b592",
    ]

    private(set) static var config: AppConfig = .restricted

    static var allowedModels: Set<String> { Set(config.allowedModels) }
    static var defaultModel: String { config.defaultModel }
    static var isOwnerDevice: Bool { isOwner(APIKeyStore.current) }

    static func isOwner(_ key: String?) -> Bool {
        guard let key, !key.isEmpty else { return false }
        let hex = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return ownerKeyHashes.contains(hex)
    }

    /// Resolve the bundled-default config from the current key, then the saved Supabase rows over
    /// it. Synchronous and instant — call at launch and whenever the key changes.
    static func apply(key: String? = APIKeyStore.current) {
        config = isOwner(key) ? .owner : .restricted
        applyCached(key: key)
    }

    /// Pull the `app_config` rows from Supabase (kept on disk for offline launches), apply this
    /// device's profile (owner|default) and the restaurant's name. Graceful: with no answer and no
    /// saved copy, the bundled config stays.
    static func refreshFromSupabase(key: String? = APIKeyStore.current) async {
        guard let rows: [AppConfigRow] = await SupabaseClient.shared.getCached(
                path: AppConfigRow.path, key: AppConfigRow.cacheKey, usable: { !$0.isEmpty }) else { return }
        applyRows(rows, key: key)
    }

    /// The saved rows, applied without waiting on the network — what a launch starts from.
    static func applyCached(key: String? = APIKeyStore.current) {
        if let rows: [AppConfigRow] = SupabaseClient.shared.cached(key: AppConfigRow.cacheKey) { applyRows(rows, key: key) }
    }

    private static func applyRows(_ rows: [AppConfigRow], key: String?) {
        let profile = isOwner(key) ? "owner" : "default"
        if let r = rows.first(where: { $0.profile == profile }) {
            config = AppConfig(allowedModels: r.allowed_models, defaultModel: r.default_model)
        }
        if let name = rows.compactMap(\.restaurant_name).first(where: { !$0.isEmpty }) { Restaurant.name = name }
    }
}

/// One `app_config` row: a profile's model gating, and on the `default` row the restaurant's name.
struct AppConfigRow: Decodable {
    static let path = "app_config?select=profile,allowed_models,default_model,restaurant_name"
    static let cacheKey = "app_config"
    let profile: String
    let allowed_models: [String]
    let default_model: String
    let restaurant_name: String?
}

/// The restaurant the app is for. Its name lives in Supabase (`app_config.restaurant_name`) and is
/// put into every prompt that names it.
enum Restaurant {
    static var name = "the restaurant"
}

enum AIModel: String, CaseIterable, Identifiable {
    case haiku  = "claude-haiku-4-5"
    case sonnet = "claude-sonnet-5"
    case opus   = "claude-opus-5-5"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .haiku:  return "Haiku"
        case .sonnet: return "Sonnet"
        case .opus:   return "Opus"
        }
    }

    /// Settings added to every request on this model. Answers here are short lookups where speed
    /// matters most: thinking is off wherever the model allows it, and Opus 5.5, which cannot turn it
    /// off (the API rejects `disabled`), runs at the lowest effort and in fast mode, which answered in
    /// about half the time of standard speed at twice the per-token price. Haiku 4.5 thinks only when
    /// asked.
    var requestParams: [String: Any] {
        switch self {
        case .haiku:  return [:]
        case .sonnet: return ["thinking": ["type": "disabled"]]
        case .opus:   return ["output_config": ["effort": "low"], "speed": "fast"]
        }
    }

    /// Short stable key used by the gating config (independent of the model id,
    /// which can change on a version bump).
    var key: String {
        switch self {
        case .haiku:  return "haiku"
        case .sonnet: return "sonnet"
        case .opus:   return "opus"
        }
    }

    init?(key: String) {
        switch key {
        case "haiku":  self = .haiku
        case "sonnet": self = .sonnet
        case "opus":   self = .opus
        default:       return nil
        }
    }

    /// Bumped when the default model changes, so a choice stored under an older default gives way
    /// to the new one once.
    private static let defaultsVersion = 2

    static var current: AIModel {
        get {
            let d = UserDefaults.standard
            if d.integer(forKey: "modelDefaultsVersion") < defaultsVersion {
                d.removeObject(forKey: "model")
                d.set(defaultsVersion, forKey: "modelDefaultsVersion")
            }
            // Enforce gating — a stored model that isn't permitted, or none at all, falls back to
            // the configured default.
            if let raw = d.string(forKey: "model"), let m = AIModel(rawValue: raw),
               AppGate.allowedModels.contains(m.key) { return m }
            return AIModel(key: AppGate.defaultModel) ?? .haiku
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "model") }
    }
}
