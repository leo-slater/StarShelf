import Foundation
import SwiftData

@Model
final class Repo {
    @Attribute(.unique) var id: Int
    var fullName: String
    var name: String
    var owner: String
    var repoDescription: String?
    var htmlURL: String
    var homepage: String?
    var language: String?
    var stargazers: Int
    var forks: Int
    var topics: [String]
    var license: String?
    var isArchived: Bool
    var isFork: Bool
    var starredAt: Date?
    var pushedAt: Date?
    var lastSyncedAt: Date

    // AI-derived
    var aiSummary: String?
    var tags: [String]
    var category: String?
    var categoryLocked: Bool
    var analyzedAt: Date?
    var analysisError: String?

    /// Lowercased text used for instant local search.
    var searchBlob: String

    init(id: Int, fullName: String, name: String, owner: String, htmlURL: String) {
        self.id = id
        self.fullName = fullName
        self.name = name
        self.owner = owner
        self.htmlURL = htmlURL
        self.stargazers = 0
        self.forks = 0
        self.topics = []
        self.isArchived = false
        self.isFork = false
        self.lastSyncedAt = .now
        self.tags = []
        self.categoryLocked = false
        self.searchBlob = fullName.lowercased()
    }

    var needsAnalysis: Bool { analyzedAt == nil }

    var url: URL? { URL(string: htmlURL) }

    func refreshSearchBlob() {
        let parts: [String] = [
            fullName,
            repoDescription ?? "",
            aiSummary ?? "",
            tags.joined(separator: " "),
            topics.joined(separator: " "),
            category ?? "",
            language ?? "",
        ]
        searchBlob = parts.joined(separator: " \u{1F} ").lowercased()
    }

    func apply(_ dto: GitHubRepoDTO, starredAt: Date?) {
        fullName = dto.fullName
        name = dto.name
        owner = dto.owner.login
        repoDescription = dto.description
        htmlURL = dto.htmlURL
        homepage = (dto.homepage?.isEmpty ?? true) ? nil : dto.homepage
        language = dto.language
        stargazers = dto.stargazersCount
        forks = dto.forksCount
        topics = dto.topics ?? []
        license = dto.license?.spdxID
        isArchived = dto.archived ?? false
        isFork = dto.fork ?? false
        if let starredAt { self.starredAt = starredAt }
        pushedAt = dto.pushedAt
        lastSyncedAt = .now
        refreshSearchBlob()
    }
}
