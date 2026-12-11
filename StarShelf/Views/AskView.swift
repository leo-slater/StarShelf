import SwiftUI
import SwiftData

struct AskView: View {
    @Environment(AppSettings.self) private var settings
    @Query(sort: \Repo.starredAt, order: .reverse) private var repos: [Repo]

    @State private var question = ""
    @State private var askedQuestion = ""
    @State private var answer: String?
    @State private var matches: [(repo: Repo, reason: String)] = []
    @State private var isAsking = false
    @State private var startedAt: Date?
    @State private var errorMessage: String?
    @State private var task: Task<Void, Never>?
    @FocusState private var focused: Bool

    private let examples = [
        "A fast terminal file manager",
        "Something to self-host my photos",
        "Libraries for building LLM agents in Python",
        "Pretty charts for SwiftUI",
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("What are you looking for?", text: $question, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($focused)
                        .submitLabel(.search)
                        .onSubmit(ask)
                    HStack {
                        Button(action: ask) {
                            Label("Ask", systemImage: "sparkles")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(question.trimmed.isEmpty || isAsking || !settings.hasAIConfig || repos.isEmpty)
                        if isAsking {
                            Button("Cancel", role: .cancel) { task?.cancel() }
                        }
                        Spacer()
                        if isAsking, let startedAt {
                            TimelineView(.periodic(from: startedAt, by: 1)) { ctx in
                                HStack(spacing: 6) {
                                    ProgressView()
                                    Text("\(Int(ctx.date.timeIntervalSince(startedAt)))s")
                                        .monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } footer: {
                    if !settings.hasAIConfig {
                        Text("Configure an AI provider in Settings to use Ask.")
                    } else if repos.isEmpty {
                        Text("Sync your stars first.")
                    } else {
                        Text("The AI picks the best matches from your \(repos.count) starred repositories. Analyzed repos give better answers.")
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }

                if let answer {
                    Section {
                        Text(answer)
                    } header: {
                        Text(askedQuestion)
                    }
                }

                if !matches.isEmpty {
                    Section("Matches") {
                        ForEach(matches, id: \.repo.id) { match in
                            NavigationLink(value: match.repo.id) {
                                RepoRow(repo: match.repo, reason: match.reason)
                            }
                        }
                    }
                }

                if answer == nil && !isAsking && matches.isEmpty {
                    Section("Try") {
                        ForEach(examples, id: \.self) { ex in
                            Button(ex) { question = ex; ask() }
                        }
                    }
                }
            }
            .navigationTitle("Ask")
            .navigationDestination(for: Int.self) { id in
                if let repo = repos.first(where: { $0.id == id }) {
                    RepoDetailView(repo: repo)
                }
            }
        }
    }

    private func ask() {
        let q = question.trimmed
        guard !q.isEmpty, !isAsking, settings.hasAIConfig else { return }
        focused = false
        isAsking = true
        startedAt = .now
        errorMessage = nil
        askedQuestion = q
        let candidates = LibrarySearch.askCandidates(question: q, repos: repos)
        let lines = candidates.map(LibrarySearch.candidateLine)
        let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let client = AIClient(config: settings.aiConfig)
        task = Task {
            defer { isAsking = false }
            do {
                let response = try await Prompts.ask(question: q, candidates: lines, client: client)
                answer = response.answer.isEmpty ? nil : response.answer
                var seen = Set<Int>()
                matches = response.matches.compactMap { m in
                    guard let repo = byID[m.id], seen.insert(m.id).inserted else { return nil }
                    return (repo, m.reason)
                }
                if matches.isEmpty && answer == nil { answer = "No matching repositories found." }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
