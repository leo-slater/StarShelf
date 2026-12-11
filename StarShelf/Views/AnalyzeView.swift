import SwiftUI
import SwiftData

struct AnalyzeView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    @Environment(AnalysisEngine.self) private var engine
    @Query(sort: \Repo.starredAt, order: .reverse) private var repos: [Repo]

    @State private var confirmReanalyze = false

    private var pending: [Repo] { repos.filter { $0.analyzedAt == nil } }
    private var failedRepos: [Repo] { repos.filter { $0.analyzedAt == nil && $0.analysisError != nil } }
    private var unlockedAnalyzedCount: Int { repos.filter { $0.analyzedAt != nil }.count }

    var body: some View {
        NavigationStack {
            List {
                Section("Library") {
                    LabeledContent("Repositories", value: "\(repos.count)")
                    LabeledContent("Analyzed", value: "\(repos.count - pending.count)")
                    LabeledContent("Pending", value: "\(pending.count)")
                    if !failedRepos.isEmpty {
                        LabeledContent("Failed", value: "\(failedRepos.count)")
                    }
                }

                if engine.state != .idle {
                    Section("Progress") { progressView }
                }

                Section {
                    controls
                } footer: {
                    if !settings.hasAIConfig {
                        Text("Configure an AI provider in Settings first.")
                    } else {
                        Text("Model: \(settings.aiModel) · \(settings.batchSize) repos per request · \(settings.concurrency) parallel. Locked categories are never changed.")
                    }
                }

                if !engine.log.isEmpty {
                    Section("Log") {
                        ForEach(engine.log.reversed()) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.text)
                                    .font(.caption)
                                    .foregroundStyle(entry.isError ? Color.orange : Color.primary)
                                Text(entry.date.formatted(date: .omitted, time: .standard))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Analyze")
            .confirmationDialog("Re-analyze all \(repos.count) repositories?", isPresented: $confirmReanalyze,
                                titleVisibility: .visible) {
                Button("Re-analyze All") { engine.start(repos: repos, settings: settings, context: context) }
            } message: {
                Text("Summaries and tags will be regenerated. Locked categories are kept.")
            }
        }
    }

    private var progressView: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: engine.progress)
            HStack {
                Text("\(engine.completed + engine.failed) / \(engine.total)").monospacedDigit()
                Spacer()
                if engine.failed > 0 { Text("\(engine.failed) failed").foregroundStyle(.orange) }
                Text(stateText).foregroundStyle(.secondary)
            }
            .font(.caption)
        }
    }

    private var stateText: String {
        switch engine.state {
        case .idle: "Idle"
        case .running: engine.inFlight > 0 ? "Waiting on model (\(engine.inFlight) in flight)…" : "Running"
        case .pausing: "Pausing…"
        case .paused: "Paused · \(engine.remaining) left"
        case .finished: "Finished"
        }
    }

    @ViewBuilder private var controls: some View {
        switch engine.state {
        case .running:
            Button { engine.pause() } label: { Label("Pause", systemImage: "pause.fill") }
            Button(role: .destructive) { engine.stop() } label: { Label("Stop", systemImage: "stop.fill") }
        case .pausing:
            Label("Finishing in-flight requests…", systemImage: "hourglass")
            Button(role: .destructive) { engine.stop() } label: { Label("Stop Now", systemImage: "stop.fill") }
        case .paused:
            Button { engine.resume() } label: { Label("Resume", systemImage: "play.fill") }
            Button(role: .destructive) { engine.stop() } label: { Label("Stop", systemImage: "stop.fill") }
        case .idle, .finished:
            Button {
                engine.start(repos: pending, settings: settings, context: context)
            } label: {
                Label("Analyze \(pending.count) Pending", systemImage: "wand.and.stars")
            }
            .disabled(pending.isEmpty || !settings.hasAIConfig)
            if !failedRepos.isEmpty {
                Button {
                    engine.start(repos: failedRepos, settings: settings, context: context)
                } label: {
                    Label("Retry \(failedRepos.count) Failed", systemImage: "arrow.counterclockwise")
                }
                .disabled(!settings.hasAIConfig)
            }
            Button { confirmReanalyze = true } label: {
                Label("Re-analyze All", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(unlockedAnalyzedCount == 0 || !settings.hasAIConfig)
        }
    }
}
