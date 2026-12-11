import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(SyncService.self) private var sync
    @Environment(\.modelContext) private var context

    @State private var githubStatus: TestStatus = .idle
    @State private var aiStatus: TestStatus = .idle
    @State private var exportFile: JSONFile?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var message: String?
    @State private var confirmWipe = false

    enum TestStatus: Equatable {
        case idle, testing, ok(String), failed(String)
    }

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    SecureField("Personal access token", text: $settings.githubToken)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    testRow(status: githubStatus, title: "Test GitHub Token", action: testGitHub)
                        .disabled(!settings.hasGitHubToken)
                } header: {
                    Text("GitHub")
                } footer: {
                    Text("Classic token with no scopes (public stars) or `public_repo`, or a fine-grained token with Starring read/write. Needed write access to unstar. Stored in the Keychain.")
                }

                Section {
                    TextField("Base URL", text: $settings.aiBaseURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("API key", text: $settings.aiAPIKey)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Model", text: $settings.aiModel)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    testRow(status: aiStatus, title: "Test AI Connection", action: testAI)
                        .disabled(!settings.hasAIConfig)
                    Button("Restore OpenRouter Defaults") {
                        settings.aiBaseURL = AppSettings.defaultBaseURL
                        settings.aiModel = AppSettings.defaultModel
                    }
                } header: {
                    Text("AI Provider (OpenAI-compatible)")
                } footer: {
                    Text("Any /chat/completions endpoint works: OpenRouter, OpenAI, Groq, LM Studio, Ollama… The API key is stored in the Keychain.")
                }

                Section {
                    Stepper("Repos per request: \(settings.batchSize)", value: $settings.batchSize, in: 1...20)
                    Stepper("Parallel requests: \(settings.concurrency)", value: $settings.concurrency, in: 1...6)
                    Stepper("Timeout: \(Int(settings.aiTimeout))s", value: $settings.aiTimeout, in: 30...1800, step: 30)
                    Toggle("Include README excerpt", isOn: $settings.includeReadme)
                    Toggle("Force JSON mode", isOn: $settings.aiJSONMode)
                    NavigationLink {
                        CategoriesView()
                    } label: {
                        LabeledContent("Categories", value: "\(settings.categories.count)")
                    }
                } header: {
                    Text("Analysis")
                } footer: {
                    Text("Reasoning models can take minutes per request: raise the timeout and keep batches small. JSON mode sends response_format, which not every provider supports.")
                }

                Section("Library") {
                    Button("Full Sync", systemImage: "arrow.triangle.2.circlepath") {
                        sync.start(mode: .full, settings: settings, context: context)
                    }
                    .disabled(sync.isSyncing || !settings.hasGitHubToken)
                    if sync.isSyncing || sync.lastError != nil || !sync.status.isEmpty {
                        SyncStatusRow()
                    }
                    Button("Export Library (JSON)", systemImage: "square.and.arrow.up") { export() }
                    Button("Import Library (JSON)", systemImage: "square.and.arrow.down") { showImporter = true }
                    Button("Delete Local Library", systemImage: "trash", role: .destructive) { confirmWipe = true }
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                    if let login = settings.githubLogin { LabeledContent("Signed in as", value: login) }
                }
            }
            .navigationTitle("Settings")
            .fileExporter(isPresented: $showExporter, document: exportFile, contentType: .json,
                          defaultFilename: "StarShelf-\(Date.now.formatted(.iso8601.year().month().day()))") { result in
                if case .failure(let error) = result { message = error.localizedDescription }
                else { message = "Library exported." }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                importFile(result)
            }
            .alert("StarShelf", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
            .confirmationDialog("Delete every repository from this device?", isPresented: $confirmWipe,
                                titleVisibility: .visible) {
                Button("Delete Local Library", role: .destructive) { wipe() }
            } message: {
                Text("Your GitHub stars are not affected. AI summaries and tags will be lost unless exported.")
            }
        }
    }

    @ViewBuilder
    private func testRow(status: TestStatus, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                switch status {
                case .idle: EmptyView()
                case .testing: ProgressView()
                case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                }
            }
        }
        .disabled(status == .testing)
        switch status {
        case .ok(let msg): Text(msg).font(.caption).foregroundStyle(.secondary)
        case .failed(let msg): Text(msg).font(.caption).foregroundStyle(.red)
        default: EmptyView()
        }
    }

    private func testGitHub() {
        githubStatus = .testing
        let client = GitHubClient(token: settings.githubToken.trimmed)
        Task {
            do {
                let user = try await client.currentUser()
                settings.githubLogin = user.login
                githubStatus = .ok("Authenticated as \(user.login)")
            } catch {
                githubStatus = .failed(error.localizedDescription)
            }
        }
    }

    private func testAI() {
        aiStatus = .testing
        let client = AIClient(config: settings.aiConfig)
        let started = Date()
        Task {
            do {
                let text = try await client.complete(messages: [
                    .init(role: "user", content: "Reply with exactly: {\"ok\":true}"),
                ], temperature: 0)
                let secs = Date().timeIntervalSince(started)
                aiStatus = .ok("Responded in \(String(format: "%.1f", secs))s: \(text.prefix(60))")
            } catch {
                aiStatus = .failed(error.localizedDescription)
            }
        }
    }

    private func export() {
        do {
            exportFile = JSONFile(data: try LibraryTransfer.exportData(context: context, categories: settings.categories))
            showExporter = true
        } catch {
            message = "Export failed: \(error.localizedDescription)"
        }
    }

    private func importFile(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            message = error.localizedDescription
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let s = try LibraryTransfer.importData(data, context: context, settings: settings)
                message = "Imported: \(s.added) new, \(s.updated) updated, \(s.categoriesAdded) new categories."
            } catch {
                message = "Import failed: \(error.localizedDescription)"
            }
        }
    }

    private func wipe() {
        try? context.delete(model: Repo.self)
        try? context.save()
        settings.lastSyncAt = nil
        settings.starredETag = nil
        message = "Local library deleted."
    }
}
