import Foundation

struct RepoPromptInput: Sendable {
    let id: Int
    let fullName: String
    let description: String?
    let language: String?
    let topics: [String]
    var readme: String?
}

struct AnalysisResult: Decodable, Sendable {
    let id: Int
    let summary: String
    let tags: [String]
    let category: String?

    enum CodingKeys: String, CodingKey { case id, summary, tags, category }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let i = try? c.decode(Int.self, forKey: .id) { id = i }
        else if let s = try? c.decode(String.self, forKey: .id), let i = Int(s) { id = i }
        else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "missing id") }
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        if let arr = try? c.decode([String].self, forKey: .tags) { tags = arr }
        else if let s = try? c.decode(String.self, forKey: .tags) {
            tags = s.split(separator: ",").map { String($0) }
        } else { tags = [] }
        category = try? c.decode(String.self, forKey: .category)
    }
}

private struct AnalysisEnvelope: Decodable {
    let results: [AnalysisResult]

    enum CodingKeys: String, CodingKey { case results, repos, items }

    init(from decoder: Decoder) throws {
        if let arr = try? decoder.singleValueContainer().decode([AnalysisResult].self) {
            results = arr
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = (try? c.decode([AnalysisResult].self, forKey: .results))
            ?? (try? c.decode([AnalysisResult].self, forKey: .repos))
            ?? (try? c.decode([AnalysisResult].self, forKey: .items))
            ?? []
    }
}

struct AskMatch: Decodable, Sendable {
    let id: Int
    let reason: String

    enum CodingKeys: String, CodingKey { case id, reason }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let i = try? c.decode(Int.self, forKey: .id) { id = i }
        else if let s = try? c.decode(String.self, forKey: .id), let i = Int(s) { id = i }
        else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "missing id") }
        reason = (try? c.decode(String.self, forKey: .reason)) ?? ""
    }
}

struct AskResponse: Decodable, Sendable {
    let answer: String
    let matches: [AskMatch]

    enum CodingKeys: String, CodingKey { case answer, matches }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        answer = (try? c.decode(String.self, forKey: .answer)) ?? ""
        matches = (try? c.decode([AskMatch].self, forKey: .matches)) ?? []
    }
}

enum Prompts {
    static func analyze(_ repos: [RepoPromptInput], categories: [String], client: AIClient,
                        onRetry: (@Sendable (Int, Error) async -> Void)? = nil) async throws -> [AnalysisResult] {
        let system = """
        You catalogue GitHub repositories. For each repository produce:
        - "summary": one plain sentence (max 140 characters) saying what it is and what it is for. No marketing fluff, do not start with the repo name.
        - "tags": 3 to 6 short lowercase keyword tags (single words or hyphenated), specific and useful for search.
        - "category": exactly one value copied verbatim from this list: \(categories.joined(separator: " | "))

        Respond with JSON only, no prose, in this exact shape:
        {"results":[{"id":123,"summary":"...","tags":["a","b"],"category":"..."}]}
        Include every repository id you were given, exactly once.
        """
        var lines: [String] = []
        for r in repos {
            var block = "id: \(r.id)\nname: \(r.fullName)"
            if let d = r.description, !d.isEmpty { block += "\ndescription: \(d)" }
            if let l = r.language { block += "\nlanguage: \(l)" }
            if !r.topics.isEmpty { block += "\ntopics: \(r.topics.joined(separator: ", "))" }
            if let readme = r.readme, !readme.isEmpty { block += "\nreadme excerpt: \(readme)" }
            lines.append(block)
        }
        let user = "Repositories:\n\n" + lines.joined(separator: "\n---\n")
        let envelope = try await client.completeJSON(
            AnalysisEnvelope.self,
            messages: [.init(role: "system", content: system), .init(role: "user", content: user)],
            onRetry: onRetry)
        if envelope.results.isEmpty { throw AIError.invalidJSON("no results") }
        return envelope.results
    }

    static func ask(question: String, candidates: [String], client: AIClient) async throws -> AskResponse {
        let system = """
        You help a developer find repositories in their personal library of GitHub stars.
        You are given the question and a list of candidate repositories, one per line, formatted as
        id | name | language | category | summary | tags.
        Pick up to 8 repositories that best answer the question, best first. Only use ids from the list.
        For each, give a short reason (max 25 words) explaining why it fits.
        If nothing fits, return an empty matches array and say so in the answer.
        Respond with JSON only, in this shape:
        {"answer":"one or two sentence overview","matches":[{"id":123,"reason":"..."}]}
        """
        let user = "Question: \(question)\n\nCandidates:\n" + candidates.joined(separator: "\n")
        return try await client.completeJSON(
            AskResponse.self,
            messages: [.init(role: "system", content: system), .init(role: "user", content: user)])
    }
}
