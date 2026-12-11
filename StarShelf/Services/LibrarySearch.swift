import Foundation

enum LibrarySort: String, CaseIterable, Identifiable {
    case starred = "Recently starred"
    case stars = "Most stars"
    case name = "Name"
    case pushed = "Recently updated"
    var id: String { rawValue }
}

struct LibraryFilter: Equatable {
    var text = ""
    var language: String?
    var category: String?
    var tag: String?
    var onlyUnanalyzed = false

    var isFiltering: Bool { language != nil || category != nil || tag != nil || onlyUnanalyzed }

    static let uncategorized = "—Uncategorized—"
}

enum LibrarySearch {
    static func terms(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    static func apply(_ filter: LibraryFilter, sort: LibrarySort, to repos: [Repo]) -> [Repo] {
        let words = terms(filter.text)
        var result = repos.filter { repo in
            if let lang = filter.language, repo.language != lang { return false }
            if let cat = filter.category {
                if cat == LibraryFilter.uncategorized { if repo.category != nil { return false } }
                else if repo.category != cat { return false }
            }
            if let tag = filter.tag, !repo.tags.contains(tag) { return false }
            if filter.onlyUnanalyzed && repo.analyzedAt != nil { return false }
            if !words.isEmpty {
                let blob = repo.searchBlob
                for w in words where !blob.contains(w) { return false }
            }
            return true
        }
        switch sort {
        case .starred: result.sort { ($0.starredAt ?? .distantPast) > ($1.starredAt ?? .distantPast) }
        case .stars: result.sort { $0.stargazers > $1.stargazers }
        case .name: result.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .pushed: result.sort { ($0.pushedAt ?? .distantPast) > ($1.pushedAt ?? .distantPast) }
        }
        // When searching, float name matches to the top.
        if let first = words.first {
            let nameHits = result.filter { $0.name.lowercased().contains(first) }
            if !nameHits.isEmpty && nameHits.count < result.count {
                let ids = Set(nameHits.map(\.id))
                result = nameHits + result.filter { !ids.contains($0.id) }
            }
        }
        return result
    }

    private static let stopwords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "what", "which", "something", "some", "want",
        "need", "looking", "find", "show", "repo", "repos", "repository", "repositories", "library",
        "tool", "tools", "app", "can", "use", "using", "are", "how", "best", "good", "any", "from",
        "into", "about", "like", "help", "make", "makes", "have", "has", "you", "your", "mine",
    ]

    /// Picks the candidates to send to the model for Ask mode: keyword matches first, then
    /// the rest of the library up to `limit`.
    static func askCandidates(question: String, repos: [Repo], limit: Int = 300) -> [Repo] {
        if repos.count <= limit { return repos }
        let words = terms(question)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { $0.count >= 3 && !stopwords.contains($0) }
            .map { $0.count > 4 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 }
        var scored: [(Repo, Int)] = repos.map { repo in
            var score = 0
            let name = repo.fullName.lowercased()
            for w in words {
                if name.contains(w) { score += 3 }
                if repo.tags.contains(where: { $0.contains(w) }) { score += 3 }
                if repo.searchBlob.contains(w) { score += 1 }
            }
            return (repo, score)
        }
        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return ($0.0.starredAt ?? .distantPast) > ($1.0.starredAt ?? .distantPast)
        }
        return Array(scored.prefix(limit).map(\.0))
    }

    static func candidateLine(_ r: Repo) -> String {
        let summary = (r.aiSummary ?? r.repoDescription ?? "").replacingOccurrences(of: "\n", with: " ")
        let tags = (r.tags.isEmpty ? r.topics : r.tags).prefix(6).joined(separator: ",")
        return "\(r.id) | \(r.fullName) | \(r.language ?? "-") | \(r.category ?? "-") | \(summary.prefix(160)) | \(tags)"
    }
}
