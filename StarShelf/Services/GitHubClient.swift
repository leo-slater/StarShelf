import Foundation

struct GitHubOwnerDTO: Codable, Sendable { let login: String }
struct GitHubLicenseDTO: Codable, Sendable {
    let spdxID: String?
    enum CodingKeys: String, CodingKey { case spdxID = "spdx_id" }
}

struct GitHubRepoDTO: Codable, Sendable {
    let id: Int
    let name: String
    let fullName: String
    let owner: GitHubOwnerDTO
    let description: String?
    let htmlURL: String
    let homepage: String?
    let language: String?
    let stargazersCount: Int
    let forksCount: Int
    let topics: [String]?
    let license: GitHubLicenseDTO?
    let archived: Bool?
    let fork: Bool?
    let pushedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, name, owner, description, homepage, language, topics, license, archived, fork
        case fullName = "full_name"
        case htmlURL = "html_url"
        case stargazersCount = "stargazers_count"
        case forksCount = "forks_count"
        case pushedAt = "pushed_at"
    }
}

struct StarredItemDTO: Codable, Sendable {
    let starredAt: Date?
    let repo: GitHubRepoDTO
    enum CodingKeys: String, CodingKey {
        case starredAt = "starred_at"
        case repo
    }
}

struct GitHubUserDTO: Codable, Sendable { let login: String }

enum GitHubError: LocalizedError {
    case missingToken
    case unauthorized
    case rateLimited(reset: Date?)
    case http(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingToken: "Add a GitHub token in Settings."
        case .unauthorized: "GitHub rejected the token (401). Check it in Settings."
        case .rateLimited(let reset):
            if let reset {
                "GitHub rate limit reached. Resets at \(reset.formatted(date: .omitted, time: .shortened))."
            } else {
                "GitHub rate limit reached. Try again later."
            }
        case .http(let code, let msg): "GitHub error \(code): \(msg)"
        case .invalidResponse: "Unexpected response from GitHub."
        }
    }
}

struct StarredPage: Sendable {
    let items: [StarredItemDTO]
    let hasNext: Bool
    let etag: String?
    let notModified: Bool
}

/// Minimal GitHub REST client with rate-limit handling.
struct GitHubClient: Sendable {
    let token: String
    var onWait: (@Sendable (String) async -> Void)? = nil

    private static let api = URL(string: "https://api.github.com")!
    /// Longest we'll sleep waiting for a primary rate-limit reset before giving up.
    private static let maxRateLimitWait: TimeInterval = 15 * 60

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    private func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET",
                         accept: String = "application/vnd.github+json") -> URLRequest {
        var comps = URLComponents(url: Self.api.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("StarShelf-iOS", forHTTPHeaderField: "User-Agent")
        return req
    }

    /// Sends a request, transparently waiting out rate limits (bounded) and retrying transient errors.
    private func send(_ req: URLRequest, attempt: Int = 0) async throws -> (Data, HTTPURLResponse) {
        guard !token.isEmpty else { throw GitHubError.missingToken }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: req)
        } catch {
            if (error as? URLError)?.code == .cancelled || Task.isCancelled { throw CancellationError() }
            if attempt < 3 {
                try await Task.sleep(for: .seconds(pow(2, Double(attempt))))
                return try await send(req, attempt: attempt + 1)
            }
            throw error
        }
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }

        switch http.statusCode {
        case 200..<300, 304:
            return (data, http)
        case 401:
            throw GitHubError.unauthorized
        case 403, 429:
            let remaining = http.value(forHTTPHeaderField: "x-ratelimit-remaining").flatMap(Int.init)
            let resetEpoch = http.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(Double.init)
            let retryAfter = http.value(forHTTPHeaderField: "retry-after").flatMap(Double.init)
            let reset = resetEpoch.map { Date(timeIntervalSince1970: $0) }
            let isRateLimit = retryAfter != nil || remaining == 0 || http.statusCode == 429
                || String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("rate limit")
            guard isRateLimit else { throw GitHubError.http(http.statusCode, Self.message(from: data)) }

            var wait: TimeInterval
            if let retryAfter { wait = retryAfter }
            else if remaining == 0, let reset { wait = reset.timeIntervalSinceNow + 1 }
            else { wait = 60 * pow(2, Double(attempt)) } // secondary limit with no hint
            wait = max(wait, 1)
            guard wait <= Self.maxRateLimitWait, attempt < 5 else { throw GitHubError.rateLimited(reset: reset) }
            await onWait?("Rate limited by GitHub — waiting \(Int(wait))s…")
            try await Task.sleep(for: .seconds(wait))
            return try await send(req, attempt: attempt + 1)
        case 500..<600:
            if attempt < 3 {
                try await Task.sleep(for: .seconds(pow(2, Double(attempt + 1))))
                return try await send(req, attempt: attempt + 1)
            }
            throw GitHubError.http(http.statusCode, Self.message(from: data))
        default:
            throw GitHubError.http(http.statusCode, Self.message(from: data))
        }
    }

    private static func message(from data: Data) -> String {
        struct Msg: Decodable { let message: String? }
        return (try? JSONDecoder().decode(Msg.self, from: data))?.message
            ?? String(decoding: data.prefix(200), as: UTF8.self)
    }

    func currentUser() async throws -> GitHubUserDTO {
        let (data, _) = try await send(request("user"))
        return try Self.decoder.decode(GitHubUserDTO.self, from: data)
    }

    /// One page of the authenticated user's stars, newest first, including `starred_at`.
    func starred(page: Int, perPage: Int = 100, etag: String? = nil) async throws -> StarredPage {
        var req = request("user/starred",
                          query: [.init(name: "per_page", value: "\(perPage)"),
                                  .init(name: "page", value: "\(page)"),
                                  .init(name: "sort", value: "created"),
                                  .init(name: "direction", value: "desc")],
                          accept: "application/vnd.github.star+json")
        if let etag { req.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, http) = try await send(req)
        let etagOut = http.value(forHTTPHeaderField: "etag")
        if http.statusCode == 304 {
            return StarredPage(items: [], hasNext: false, etag: etag, notModified: true)
        }
        let items = try Self.decoder.decode([StarredItemDTO].self, from: data)
        let link = http.value(forHTTPHeaderField: "link") ?? ""
        return StarredPage(items: items, hasNext: link.contains("rel=\"next\""), etag: etagOut, notModified: false)
    }

    /// Plain-text README, truncated. Returns nil if missing.
    func readme(fullName: String, maxChars: Int = 1500) async -> String? {
        let req = request("repos/\(fullName)/readme", accept: "application/vnd.github.raw+json")
        guard let (data, http) = try? await send(req), http.statusCode == 200 else { return nil }
        let text = String(decoding: data.prefix(maxChars * 4), as: UTF8.self)
        return String(Self.cleanReadme(text).prefix(maxChars))
    }

    func unstar(fullName: String) async throws {
        _ = try await send(request("user/starred/\(fullName)", method: "DELETE"))
    }

    static func cleanReadme(_ text: String) -> String {
        var t = text
        // Drop HTML tags, images and badge lines, collapse whitespace.
        t = t.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "!\\[[^\\]]*\\]\\([^)]*\\)", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\n{2,}", with: "\n", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
