import Foundation
import SwiftData
import Observation

/// Batch AI analysis with pause/resume, progress and retries.
@Observable
@MainActor
final class AnalysisEngine {
    enum State: Equatable { case idle, running, pausing, paused, finished }

    struct LogEntry: Identifiable {
        let id = UUID()
        let date = Date()
        let text: String
        let isError: Bool
    }

    private(set) var state: State = .idle
    private(set) var total = 0
    private(set) var completed = 0
    private(set) var failed = 0
    private(set) var inFlight = 0
    private(set) var log: [LogEntry] = []

    private var queue: [Int] = []
    private var task: Task<Void, Never>?
    private var settings: AppSettings?
    private var context: ModelContext?

    var progress: Double { total == 0 ? 0 : Double(completed + failed) / Double(total) }
    var isActive: Bool { state == .running || state == .pausing }
    var remaining: Int { queue.count }

    /// Starts analysing the given repos (by id). Re-analyses even analysed ones when `force`.
    func start(repos: [Repo], settings: AppSettings, context: ModelContext) {
        guard !isActive else { return }
        self.settings = settings
        self.context = context
        queue = repos.map(\.id)
        total = queue.count
        completed = 0
        failed = 0
        log.removeAll()
        guard total > 0 else {
            state = .finished
            append("Nothing to analyse.")
            return
        }
        append("Queued \(total) repositories.")
        resume()
    }

    func pause() {
        guard state == .running else { return }
        state = .pausing
        append("Pausing after in-flight batches finish…")
    }

    func resume() {
        guard state == .paused || state == .idle || state == .finished,
              !queue.isEmpty, let settings, let context else { return }
        state = .running
        task = Task { await runWorkers(settings: settings, context: context) }
    }

    func stop() {
        task?.cancel()
        task = nil
        queue.removeAll()
        inFlight = 0
        state = .idle
        append("Stopped.")
    }

    private func append(_ text: String, error: Bool = false) {
        log.append(LogEntry(text: text, isError: error))
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    private func nextBatch(size: Int) -> [Int] {
        let n = min(size, queue.count)
        let batch = Array(queue.prefix(n))
        queue.removeFirst(n)
        return batch
    }

    private func runWorkers(settings: AppSettings, context: ModelContext) async {
        let workers = max(1, min(settings.concurrency, 6))
        let batchSize = max(1, min(settings.batchSize, 20))
        let ai = AIClient(config: settings.aiConfig)
        let gh: GitHubClient? = settings.includeReadme && settings.hasGitHubToken
            ? GitHubClient(token: settings.githubToken.trimmed) : nil
        let categories = settings.categories

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<workers {
                group.addTask { [weak self] in
                    while let self, !Task.isCancelled {
                        let ids: [Int]? = await MainActor.run {
                            guard self.state == .running, !self.queue.isEmpty else { return nil }
                            self.inFlight += 1
                            return self.nextBatch(size: batchSize)
                        }
                        guard let ids else { break }
                        await self.process(ids: ids, ai: ai, github: gh, categories: categories, context: context)
                        await MainActor.run { self.inFlight -= 1 }
                    }
                }
            }
        }

        if Task.isCancelled {
            queue.removeAll()
            try? context.save()
            return
        }
        if queue.isEmpty {
            state = .finished
            try? context.save()
            append("Done. \(completed) analysed, \(failed) failed.")
        } else {
            state = .paused
            try? context.save()
            append("Paused. \(queue.count) remaining.")
        }
    }

    private func fetchRepos(_ ids: [Int], context: ModelContext) -> [Repo] {
        let idSet = Set(ids)
        let descriptor = FetchDescriptor<Repo>(predicate: #Predicate { idSet.contains($0.id) })
        return (try? context.fetch(descriptor)) ?? []
    }

    private func process(ids: [Int], ai: AIClient, github: GitHubClient?, categories: [String],
                         context: ModelContext) async {
        let repos = fetchRepos(ids, context: context)
        guard !repos.isEmpty else { return }
        let inputs = repos.map {
            RepoPromptInput(id: $0.id, fullName: $0.fullName, description: $0.repoDescription,
                            language: $0.language, topics: $0.topics, readme: nil)
        }
        var enriched = inputs
        if let github {
            enriched = await withTaskGroup(of: (Int, String?).self, returning: [RepoPromptInput].self) { group in
                for input in inputs {
                    group.addTask { (input.id, await github.readme(fullName: input.fullName, maxChars: 1200)) }
                }
                var map: [Int: String] = [:]
                for await (id, text) in group { if let text { map[id] = text } }
                return inputs.map { var i = $0; i.readme = map[$0.id]; return i }
            }
        }

        let names = repos.map(\.fullName).joined(separator: ", ")
        do {
            let results = try await Prompts.analyze(enriched, categories: categories, client: ai) { [weak self] attempt, error in
                await MainActor.run {
                    self?.append("Retry \(attempt) for \(names): \(error.localizedDescription)", error: true)
                }
            }
            let byID = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for repo in repos {
                guard let r = byID[repo.id] else {
                    repo.analysisError = "Model skipped this repository."
                    failed += 1
                    append("No result for \(repo.fullName)", error: true)
                    continue
                }
                repo.aiSummary = r.summary.trimmed
                repo.tags = Self.normalizeTags(r.tags)
                if !repo.categoryLocked {
                    repo.category = Self.matchCategory(r.category, in: categories)
                }
                repo.analyzedAt = .now
                repo.analysisError = nil
                repo.refreshSearchBlob()
                completed += 1
            }
            append("Analysed \(names)")
        } catch is CancellationError {
            queue.insert(contentsOf: ids, at: 0)
        } catch {
            // A batch with several repos may fail because one confuses the model: retry them singly later.
            if repos.count > 1 {
                append("Batch failed (\(error.localizedDescription)); retrying individually.", error: true)
                for id in ids {
                    if Task.isCancelled { queue.append(id); continue }
                    await process(ids: [id], ai: ai, github: github, categories: categories, context: context)
                }
            } else {
                for repo in repos { repo.analysisError = error.localizedDescription }
                failed += repos.count
                append("Failed \(names): \(error.localizedDescription)", error: true)
            }
        }
        try? context.save()
    }

    static func normalizeTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for t in tags {
            let tag = t.trimmed.lowercased()
                .replacingOccurrences(of: "#", with: "")
                .replacingOccurrences(of: " ", with: "-")
            guard !tag.isEmpty, tag.count <= 32, seen.insert(tag).inserted else { continue }
            out.append(tag)
            if out.count == 6 { break }
        }
        return out
    }

    static func matchCategory(_ value: String?, in categories: [String]) -> String? {
        guard let value = value?.trimmed, !value.isEmpty else { return nil }
        if let exact = categories.first(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) { return exact }
        let v = value.lowercased()
        if let partial = categories.first(where: { v.contains($0.lowercased()) || $0.lowercased().contains(v) }) {
            return partial
        }
        return categories.first(where: { $0.caseInsensitiveCompare("Other") == .orderedSame }) ?? categories.first
    }
}
