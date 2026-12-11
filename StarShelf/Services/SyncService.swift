import Foundation
import SwiftData
import Observation

@Observable
@MainActor
final class SyncService {
    enum Mode { case incremental, full }

    private(set) var isSyncing = false
    private(set) var status: String = ""
    private(set) var lastError: String?
    private(set) var fetchedCount = 0
    private var task: Task<Void, Never>?

    func start(mode: Mode, settings: AppSettings, context: ModelContext) {
        guard !isSyncing else { return }
        isSyncing = true
        lastError = nil
        fetchedCount = 0
        status = "Starting…"
        task = Task {
            do {
                try await run(mode: mode, settings: settings, context: context)
            } catch is CancellationError {
                status = "Cancelled"
            } catch {
                lastError = error.localizedDescription
                status = "Failed"
            }
            try? context.save()
            isSyncing = false
        }
    }

    func cancel() { task?.cancel() }

    private func setStatus(_ text: String) { status = text }

    private func run(mode: Mode, settings: AppSettings, context: ModelContext) async throws {
        let client = GitHubClient(token: settings.githubToken.trimmed, onWait: { [weak self] msg in
            await self?.setStatus(msg)
        })
        if settings.githubLogin == nil {
            settings.githubLogin = try? await client.currentUser().login
        }

        let existing = try context.fetch(FetchDescriptor<Repo>())
        var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let hadLibrary = !existing.isEmpty
        let effectiveMode: Mode = hadLibrary ? mode : .full

        var seen = Set<Int>()
        var page = 1
        var added = 0
        var updated = 0

        pageLoop: while true {
            try Task.checkCancellation()
            status = "Fetching page \(page)…"
            // Only use the ETag for page 1 of an incremental sync: a 304 means nothing changed.
            let useETag = page == 1 && effectiveMode == .incremental ? settings.starredETag : nil
            let result = try await client.starred(page: page, etag: useETag)
            if page == 1, let etag = result.etag { settings.starredETag = etag }
            if result.notModified {
                status = "Up to date"
                break
            }

            var allKnownOnPage = !result.items.isEmpty
            for item in result.items {
                let dto = item.repo
                seen.insert(dto.id)
                if let repo = byID[dto.id] {
                    repo.apply(dto, starredAt: item.starredAt)
                    updated += 1
                } else {
                    let repo = Repo(id: dto.id, fullName: dto.fullName, name: dto.name,
                                    owner: dto.owner.login, htmlURL: dto.htmlURL)
                    repo.apply(dto, starredAt: item.starredAt)
                    context.insert(repo)
                    byID[dto.id] = repo
                    added += 1
                    allKnownOnPage = false
                }
            }
            fetchedCount += result.items.count
            try? context.save()

            // Stars are newest-first: once a whole page is already known, older pages are too.
            if effectiveMode == .incremental && allKnownOnPage { break pageLoop }
            guard result.hasNext else { break }
            page += 1
        }

        var removed = 0
        if effectiveMode == .full {
            for repo in existing where !seen.contains(repo.id) {
                context.delete(repo)
                removed += 1
            }
        }
        try context.save()
        settings.lastSyncAt = .now
        if status != "Up to date" {
            var parts = ["\(added) new", "\(updated) updated"]
            if effectiveMode == .full { parts.append("\(removed) removed") }
            status = "Synced: " + parts.joined(separator: ", ")
        }
    }
}
