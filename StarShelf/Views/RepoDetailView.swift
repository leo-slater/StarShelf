import SwiftUI
import SwiftData

struct RepoDetailView: View {
    @Bindable var repo: Repo
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(AppSettings.self) private var settings

    @State private var isAnalyzing = false
    @State private var isUnstarring = false
    @State private var confirmUnstar = false
    @State private var errorMessage: String?
    @State private var newTag = ""

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(repo.fullName).font(.title3.bold()).textSelection(.enabled)
                    if let desc = repo.repoDescription, !desc.isEmpty {
                        Text(desc).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    HStack(spacing: 14) {
                        Label(repo.stargazers.compactFormatted, systemImage: "star.fill")
                        Label(repo.forks.compactFormatted, systemImage: "tuningfork")
                        if let lang = repo.language { Label(lang, systemImage: "chevron.left.forwardslash.chevron.right") }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if repo.isArchived {
                        Label("Archived", systemImage: "archivebox").font(.caption).foregroundStyle(.orange)
                    }
                }
            }

            Section("AI Summary") {
                if let summary = repo.aiSummary, !summary.isEmpty {
                    Text(summary).textSelection(.enabled)
                } else {
                    Text("Not analyzed yet").foregroundStyle(.secondary)
                }
                if let err = repo.analysisError {
                    Label(err, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                Button {
                    Task { await analyze() }
                } label: {
                    HStack {
                        Label(repo.analyzedAt == nil ? "Analyze" : "Re-analyze", systemImage: "wand.and.stars")
                        if isAnalyzing { Spacer(); ProgressView() }
                    }
                }
                .disabled(isAnalyzing || !settings.hasAIConfig)
            }

            Section {
                Picker("Category", selection: categoryBinding) {
                    Text("None").tag(String?.none)
                    ForEach(categoryOptions, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                Toggle(isOn: $repo.categoryLocked) {
                    Label("Lock category", systemImage: repo.categoryLocked ? "lock.fill" : "lock.open")
                }
            } header: {
                Text("Category")
            } footer: {
                Text("A locked category is never overwritten by AI analysis.")
            }

            Section("Tags") {
                if !repo.tags.isEmpty {
                    FlowLayout {
                        ForEach(repo.tags, id: \.self) { tag in
                            Button {
                                repo.tags.removeAll { $0 == tag }
                                repo.refreshSearchBlob()
                            } label: {
                                HStack(spacing: 3) {
                                    Text("#" + tag)
                                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                                }
                                .font(.caption)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                HStack {
                    TextField("Add tag", text: $newTag)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(addTag)
                    Button("Add", action: addTag).disabled(newTag.trimmed.isEmpty)
                }
            }

            if !repo.topics.isEmpty {
                Section("GitHub Topics") {
                    FlowLayout {
                        ForEach(repo.topics, id: \.self) { TagChip(text: $0) }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("Details") {
                if let starred = repo.starredAt {
                    LabeledContent("Starred", value: starred.formatted(date: .abbreviated, time: .omitted))
                }
                if let pushed = repo.pushedAt {
                    LabeledContent("Last push", value: pushed.formatted(.relative(presentation: .named)))
                }
                if let license = repo.license, license != "NOASSERTION" {
                    LabeledContent("License", value: license)
                }
                if let analyzed = repo.analyzedAt {
                    LabeledContent("Analyzed", value: analyzed.formatted(.relative(presentation: .named)))
                }
            }

            Section {
                if let url = repo.url {
                    Button { openURL(url) } label: { Label("Open on GitHub", systemImage: "safari") }
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                }
                if let home = repo.homepage, let url = URL(string: home) {
                    Button { openURL(url) } label: { Label("Open Homepage", systemImage: "house") }
                }
                Button(role: .destructive) {
                    confirmUnstar = true
                } label: {
                    HStack {
                        Label("Unstar", systemImage: "star.slash")
                        if isUnstarring { Spacer(); ProgressView() }
                    }
                }
                .disabled(isUnstarring || !settings.hasGitHubToken)
            }
        }
        .navigationTitle(repo.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Unstar \(repo.fullName)?", isPresented: $confirmUnstar, titleVisibility: .visible) {
            Button("Unstar on GitHub", role: .destructive) { Task { await unstar() } }
        } message: {
            Text("This removes the star on GitHub and deletes it from your library.")
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var categoryOptions: [String] {
        var options = settings.categories
        if let current = repo.category, !options.contains(current) { options.append(current) }
        return options
    }

    private var categoryBinding: Binding<String?> {
        Binding(
            get: { repo.category },
            set: { newValue in
                repo.category = newValue
                // A manual choice is a statement of intent: keep AI from overwriting it.
                repo.categoryLocked = newValue != nil
                repo.refreshSearchBlob()
            })
    }

    private func addTag() {
        let tags = AnalysisEngine.normalizeTags([newTag])
        guard let tag = tags.first, !repo.tags.contains(tag) else { newTag = ""; return }
        repo.tags.append(tag)
        repo.refreshSearchBlob()
        newTag = ""
    }

    private func analyze() async {
        isAnalyzing = true
        defer { isAnalyzing = false }
        var input = RepoPromptInput(id: repo.id, fullName: repo.fullName, description: repo.repoDescription,
                                    language: repo.language, topics: repo.topics, readme: nil)
        if settings.includeReadme && settings.hasGitHubToken {
            input.readme = await GitHubClient(token: settings.githubToken.trimmed)
                .readme(fullName: repo.fullName, maxChars: 2000)
        }
        do {
            let results = try await Prompts.analyze([input], categories: settings.categories,
                                                   client: AIClient(config: settings.aiConfig))
            guard let r = results.first(where: { $0.id == repo.id }) ?? results.first else { return }
            repo.aiSummary = r.summary.trimmed
            repo.tags = AnalysisEngine.normalizeTags(r.tags)
            if !repo.categoryLocked {
                repo.category = AnalysisEngine.matchCategory(r.category, in: settings.categories)
            }
            repo.analyzedAt = .now
            repo.analysisError = nil
            repo.refreshSearchBlob()
            try? context.save()
        } catch is CancellationError {
        } catch {
            repo.analysisError = error.localizedDescription
            errorMessage = error.localizedDescription
        }
    }

    private func unstar() async {
        isUnstarring = true
        defer { isUnstarring = false }
        do {
            try await GitHubClient(token: settings.githubToken.trimmed).unstar(fullName: repo.fullName)
            // Leave the screen before deleting so nothing renders a deleted model.
            let doomed = repo
            dismiss()
            try? await Task.sleep(for: .milliseconds(600))
            context.delete(doomed)
            try? context.save()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
