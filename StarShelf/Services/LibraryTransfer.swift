import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct LibraryExport: Codable {
    var app = "StarShelf"
    var version = 1
    var exportedAt = Date()
    var categories: [String]
    var repos: [RepoExport]
}

struct RepoExport: Codable {
    var id: Int
    var fullName: String
    var name: String
    var owner: String
    var description: String?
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
    var summary: String?
    var tags: [String]
    var category: String?
    var categoryLocked: Bool
    var analyzedAt: Date?

    init(_ r: Repo) {
        id = r.id; fullName = r.fullName; name = r.name; owner = r.owner
        description = r.repoDescription; htmlURL = r.htmlURL; homepage = r.homepage
        language = r.language; stargazers = r.stargazers; forks = r.forks; topics = r.topics
        license = r.license; isArchived = r.isArchived; isFork = r.isFork
        starredAt = r.starredAt; pushedAt = r.pushedAt
        summary = r.aiSummary; tags = r.tags; category = r.category
        categoryLocked = r.categoryLocked; analyzedAt = r.analyzedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        fullName = try c.decode(String.self, forKey: .fullName)
        let parts = fullName.split(separator: "/").map(String.init)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? parts.last ?? fullName
        owner = try c.decodeIfPresent(String.self, forKey: .owner) ?? parts.first ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description)
        htmlURL = try c.decodeIfPresent(String.self, forKey: .htmlURL) ?? "https://github.com/\(fullName)"
        homepage = try c.decodeIfPresent(String.self, forKey: .homepage)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        stargazers = try c.decodeIfPresent(Int.self, forKey: .stargazers) ?? 0
        forks = try c.decodeIfPresent(Int.self, forKey: .forks) ?? 0
        topics = try c.decodeIfPresent([String].self, forKey: .topics) ?? []
        license = try c.decodeIfPresent(String.self, forKey: .license)
        isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        isFork = try c.decodeIfPresent(Bool.self, forKey: .isFork) ?? false
        starredAt = try c.decodeIfPresent(Date.self, forKey: .starredAt)
        pushedAt = try c.decodeIfPresent(Date.self, forKey: .pushedAt)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        category = try c.decodeIfPresent(String.self, forKey: .category)
        categoryLocked = try c.decodeIfPresent(Bool.self, forKey: .categoryLocked) ?? false
        analyzedAt = try c.decodeIfPresent(Date.self, forKey: .analyzedAt)
    }
}

enum LibraryTransfer {
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    @MainActor
    static func exportData(context: ModelContext, categories: [String]) throws -> Data {
        let repos = try context.fetch(FetchDescriptor<Repo>(sortBy: [SortDescriptor(\.fullName)]))
        let export = LibraryExport(categories: categories, repos: repos.map(RepoExport.init))
        return try encoder().encode(export)
    }

    struct ImportSummary { var added = 0; var updated = 0; var categoriesAdded = 0 }

    /// Merges an export into the library. Existing repos are updated; nothing is deleted.
    @MainActor
    static func importData(_ data: Data, context: ModelContext, settings: AppSettings) throws -> ImportSummary {
        let export = try decoder().decode(LibraryExport.self, from: data)
        var summary = ImportSummary()
        let existing = try context.fetch(FetchDescriptor<Repo>())
        let byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        var categories = settings.categories
        for c in export.categories where !categories.contains(c) {
            categories.append(c)
            summary.categoriesAdded += 1
        }
        if summary.categoriesAdded > 0 { settings.categories = categories }

        for item in export.repos {
            let repo: Repo
            if let r = byID[item.id] {
                repo = r
                summary.updated += 1
            } else {
                repo = Repo(id: item.id, fullName: item.fullName, name: item.name, owner: item.owner,
                            htmlURL: item.htmlURL)
                context.insert(repo)
                summary.added += 1
            }
            repo.fullName = item.fullName; repo.name = item.name; repo.owner = item.owner
            repo.repoDescription = item.description; repo.htmlURL = item.htmlURL; repo.homepage = item.homepage
            repo.language = item.language; repo.stargazers = item.stargazers; repo.forks = item.forks
            repo.topics = item.topics; repo.license = item.license
            repo.isArchived = item.isArchived; repo.isFork = item.isFork
            repo.starredAt = item.starredAt ?? repo.starredAt
            repo.pushedAt = item.pushedAt ?? repo.pushedAt
            if item.analyzedAt != nil || item.summary != nil {
                repo.aiSummary = item.summary
                repo.tags = item.tags
                repo.analyzedAt = item.analyzedAt ?? repo.analyzedAt ?? .now
                repo.analysisError = nil
            }
            if item.category != nil || item.categoryLocked {
                repo.category = item.category
                repo.categoryLocked = item.categoryLocked
            }
            repo.refreshSearchBlob()
        }
        try context.save()
        return summary
    }
}

struct JSONFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
