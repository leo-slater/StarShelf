import Foundation
import Observation

/// App configuration. Secrets live in the Keychain; everything else in UserDefaults.
@Observable
@MainActor
final class AppSettings {
    static let defaultBaseURL = "https://openrouter.ai/api/v1"
    static let defaultModel = "z-ai/glm-5.3"
    static let defaultCategories = [
        "AI & ML", "Developer Tools", "Web Frontend", "Backend & APIs", "Mobile",
        "DevOps & Infra", "Databases", "Security", "Data & Analytics", "CLI & Terminal",
        "Libraries & Frameworks", "Learning Resources", "Design & UI", "Productivity",
        "Games & Graphics", "Other",
    ]

    private let defaults = UserDefaults.standard

    var githubToken: String { didSet { Keychain.set(githubToken.trimmed, for: "githubToken") } }
    var aiAPIKey: String { didSet { Keychain.set(aiAPIKey.trimmed, for: "aiAPIKey") } }

    var aiBaseURL: String { didSet { defaults.set(aiBaseURL, forKey: "aiBaseURL") } }
    var aiModel: String { didSet { defaults.set(aiModel, forKey: "aiModel") } }
    /// Seconds to wait for a single AI response. Reasoning models can be slow.
    var aiTimeout: Double { didSet { defaults.set(aiTimeout, forKey: "aiTimeout") } }
    var aiJSONMode: Bool { didSet { defaults.set(aiJSONMode, forKey: "aiJSONMode") } }
    var batchSize: Int { didSet { defaults.set(batchSize, forKey: "batchSize") } }
    var concurrency: Int { didSet { defaults.set(concurrency, forKey: "concurrency") } }
    var includeReadme: Bool { didSet { defaults.set(includeReadme, forKey: "includeReadme") } }
    var categories: [String] { didSet { defaults.set(categories, forKey: "categories") } }

    var lastSyncAt: Date? { didSet { defaults.set(lastSyncAt, forKey: "lastSyncAt") } }
    var starredETag: String? { didSet { defaults.set(starredETag, forKey: "starredETag") } }
    var githubLogin: String? { didSet { defaults.set(githubLogin, forKey: "githubLogin") } }

    init() {
        githubToken = Keychain.get("githubToken") ?? ""
        aiAPIKey = Keychain.get("aiAPIKey") ?? ""
        aiBaseURL = defaults.string(forKey: "aiBaseURL") ?? Self.defaultBaseURL
        aiModel = defaults.string(forKey: "aiModel") ?? Self.defaultModel
        let timeout = defaults.double(forKey: "aiTimeout")
        aiTimeout = timeout > 0 ? timeout : 300
        aiJSONMode = defaults.object(forKey: "aiJSONMode") as? Bool ?? false
        let bs = defaults.integer(forKey: "batchSize")
        batchSize = bs > 0 ? bs : 5
        let cc = defaults.integer(forKey: "concurrency")
        concurrency = cc > 0 ? cc : 2
        includeReadme = defaults.object(forKey: "includeReadme") as? Bool ?? true
        categories = defaults.stringArray(forKey: "categories") ?? Self.defaultCategories
        lastSyncAt = defaults.object(forKey: "lastSyncAt") as? Date
        starredETag = defaults.string(forKey: "starredETag")
        githubLogin = defaults.string(forKey: "githubLogin")
    }

    var hasGitHubToken: Bool { !githubToken.trimmed.isEmpty }
    var hasAIConfig: Bool { !aiAPIKey.trimmed.isEmpty && !aiBaseURL.trimmed.isEmpty && !aiModel.trimmed.isEmpty }

    var aiConfig: AIClient.Config {
        AIClient.Config(baseURL: aiBaseURL.trimmed, apiKey: aiAPIKey.trimmed, model: aiModel.trimmed,
                        timeout: aiTimeout, jsonMode: aiJSONMode)
    }

    func resetCategories() { categories = Self.defaultCategories }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
