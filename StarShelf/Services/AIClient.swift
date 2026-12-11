import Foundation

enum AIError: LocalizedError {
    case notConfigured
    case badURL
    case http(Int, String)
    case emptyResponse
    case invalidJSON(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Add an AI base URL, API key and model in Settings."
        case .badURL: "The AI base URL is invalid."
        case .http(let code, let msg): "AI provider error \(code): \(msg)"
        case .emptyResponse: "The model returned an empty response."
        case .invalidJSON(let snippet): "Could not parse the model's JSON: \(snippet.prefix(160))"
        case .timedOut: "The model took too long to respond. Try raising the timeout in Settings."
        }
    }

    /// Whether retrying the same request might succeed.
    var isRetryable: Bool {
        switch self {
        case .http(let code, _): code == 408 || code == 409 || code == 429 || code >= 500
        case .emptyResponse, .invalidJSON, .timedOut: true
        default: false
        }
    }
}

/// OpenAI-compatible chat completions client (OpenRouter, OpenAI, LM Studio, Ollama, …).
struct AIClient: Sendable {
    struct Config: Sendable {
        var baseURL: String
        var apiKey: String
        var model: String
        var timeout: TimeInterval
        var jsonMode: Bool
    }

    struct Message: Codable, Sendable {
        let role: String
        let content: String
    }

    let config: Config

    private func makeSession() -> URLSession {
        let c = URLSessionConfiguration.default
        // Reasoning models may think for minutes before the first byte.
        c.timeoutIntervalForRequest = config.timeout
        c.timeoutIntervalForResource = config.timeout * 2
        c.waitsForConnectivity = true
        return URLSession(configuration: c)
    }

    /// Sends a chat request and returns the assistant's text (reasoning stripped).
    func complete(messages: [Message], temperature: Double = 0.2) async throws -> String {
        guard !config.apiKey.isEmpty, !config.model.isEmpty else { throw AIError.notConfigured }
        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/chat/completions") { base.removeLast("/chat/completions".count) }
        guard let url = URL(string: base + "/chat/completions"), url.scheme?.hasPrefix("http") == true else {
            throw AIError.badURL
        }

        var body: [String: Any] = [
            "model": config.model,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            "temperature": temperature,
            "stream": false,
        ]
        if config.jsonMode { body["response_format"] = ["type": "json_object"] }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = config.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("https://github.com/leo-slater/StarShelf", forHTTPHeaderField: "HTTP-Referer")
        req.setValue("StarShelf", forHTTPHeaderField: "X-Title")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let error as URLError where error.code == .timedOut {
            throw AIError.timedOut
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        guard let http = response as? HTTPURLResponse else { throw AIError.emptyResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw AIError.http(http.statusCode, Self.errorMessage(data))
        }
        return try Self.extractText(from: data)
    }

    static func errorMessage(_ data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String { return msg }
            if let msg = obj["error"] as? String { return msg }
            if let msg = obj["message"] as? String { return msg }
        }
        return String(decoding: data.prefix(300), as: UTF8.self)
    }

    /// Pulls the assistant text out of a chat completion. Falls back to reasoning fields when
    /// a reasoning model leaves `content` empty.
    static func extractText(from data: Data) throws -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIError.invalidJSON(String(decoding: data.prefix(200), as: UTF8.self))
        }
        // Some providers return 200 with an error body.
        if let err = obj["error"] as? [String: Any] {
            let code = err["code"] as? Int ?? 500
            throw AIError.http(code, err["message"] as? String ?? "Unknown error")
        }
        guard let choices = obj["choices"] as? [[String: Any]], let first = choices.first else {
            throw AIError.emptyResponse
        }
        let message = first["message"] as? [String: Any] ?? [:]
        var text = ""
        if let s = message["content"] as? String {
            text = s
        } else if let parts = message["content"] as? [[String: Any]] {
            text = parts.compactMap { $0["text"] as? String }.joined()
        }
        text = stripThinking(text)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            for key in ["reasoning", "reasoning_content"] {
                if let r = message[key] as? String, r.contains("{") { text = r; break }
            }
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AIError.emptyResponse }
        return text
    }

    static func stripThinking(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: .regularExpression)
        // Unclosed think block: keep whatever comes after the last close tag, if any.
        if let r = t.range(of: "</think>") { t = String(t[r.upperBound...]) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Finds the outermost JSON object (or array) in model output, tolerating code fences and prose.
    static func extractJSON(_ text: String) -> Data? {
        var t = text
        if let fence = t.range(of: "```(?:json)?\\s*", options: .regularExpression),
           let end = t.range(of: "```", range: fence.upperBound..<t.endIndex) {
            t = String(t[fence.upperBound..<end.lowerBound])
        }
        let chars = Array(t)
        for opener in ["{", "["] as [Character] {
            let closer: Character = opener == "{" ? "}" : "]"
            guard let start = chars.firstIndex(of: opener) else { continue }
            var depth = 0
            var inString = false
            var escaped = false
            for i in start..<chars.count {
                let c = chars[i]
                if inString {
                    if escaped { escaped = false }
                    else if c == "\\" { escaped = true }
                    else if c == "\"" { inString = false }
                    continue
                }
                if c == "\"" { inString = true }
                else if c == opener { depth += 1 }
                else if c == closer {
                    depth -= 1
                    if depth == 0 {
                        let candidate = String(chars[start...i])
                        if let d = candidate.data(using: .utf8),
                           (try? JSONSerialization.jsonObject(with: d)) != nil { return d }
                        break
                    }
                }
            }
        }
        return nil
    }

    /// Completes and decodes a JSON response, retrying with backoff on transient failures.
    func completeJSON<T: Decodable>(_ type: T.Type, messages: [Message], retries: Int = 2,
                                    onRetry: (@Sendable (Int, Error) async -> Void)? = nil) async throws -> T {
        var lastError: Error = AIError.emptyResponse
        for attempt in 0...retries {
            try Task.checkCancellation()
            do {
                let text = try await complete(messages: messages)
                guard let json = Self.extractJSON(text) else { throw AIError.invalidJSON(text) }
                do {
                    return try JSONDecoder().decode(T.self, from: json)
                } catch {
                    throw AIError.invalidJSON(String(decoding: json.prefix(200), as: UTF8.self))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as AIError where !error.isRetryable {
                throw error
            } catch {
                lastError = error
                if attempt < retries {
                    await onRetry?(attempt + 1, error)
                    var delay = pow(2, Double(attempt + 1)) * 2
                    if case AIError.http(429, _) = error { delay *= 3 }
                    try await Task.sleep(for: .seconds(delay))
                }
            }
        }
        throw lastError
    }
}
