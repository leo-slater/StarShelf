import SwiftUI
import SwiftData

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    @Environment(SyncService.self) private var sync
    @Query(sort: \Repo.starredAt, order: .reverse) private var repos: [Repo]

    @State private var filter = LibraryFilter()
    @State private var sort: LibrarySort = .starred

    private var results: [Repo] { LibrarySearch.apply(filter, sort: sort, to: repos) }

    private var languages: [String] {
        Array(Set(repos.compactMap(\.language))).sorted()
    }

    private var tagCounts: [(String, Int)] {
        var counts: [String: Int] = [:]
        for r in repos { for t in r.tags { counts[t, default: 0] += 1 } }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
    }

    var body: some View {
        NavigationStack {
            let results = self.results
            List {
                if sync.isSyncing || sync.lastError != nil || !sync.status.isEmpty {
                    Section { SyncStatusRow() }
                }
                if filter.isFiltering {
                    Section { activeFilters }
                }
                Section {
                    ForEach(results) { repo in
                        NavigationLink(value: repo.id) { RepoRow(repo: repo) }
                    }
                } header: {
                    if !repos.isEmpty {
                        Text("\(results.count) of \(repos.count)")
                    }
                }
            }
            .listStyle(.plain)
            .overlay { emptyState }
            .navigationTitle("StarShelf")
            .navigationDestination(for: Int.self) { id in
                if let repo = repos.first(where: { $0.id == id }) {
                    RepoDetailView(repo: repo)
                } else {
                    ContentUnavailableView("Repository removed", systemImage: "star.slash")
                }
            }
            .searchable(text: $filter.text, prompt: "Search name, summary, tags")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .refreshable { await refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { filterMenu }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Quick Sync", systemImage: "arrow.clockwise") {
                            sync.start(mode: .incremental, settings: settings, context: context)
                        }
                        Button("Full Sync", systemImage: "arrow.triangle.2.circlepath") {
                            sync.start(mode: .full, settings: settings, context: context)
                        }
                        if sync.isSyncing {
                            Button("Cancel Sync", systemImage: "xmark", role: .destructive) { sync.cancel() }
                        }
                    } label: {
                        if sync.isSyncing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(!settings.hasGitHubToken)
                }
            }
        }
    }

    private func refresh() async {
        guard settings.hasGitHubToken else { return }
        sync.start(mode: .incremental, settings: settings, context: context)
        while sync.isSyncing { try? await Task.sleep(for: .milliseconds(250)) }
    }

    @ViewBuilder private var emptyState: some View {
        if repos.isEmpty {
            if settings.hasGitHubToken {
                ContentUnavailableView {
                    Label("No stars yet", systemImage: "star")
                } description: {
                    Text("Pull to refresh or tap Sync to download your starred repositories.")
                } actions: {
                    Button("Sync Now") { sync.start(mode: .full, settings: settings, context: context) }
                        .buttonStyle(.borderedProminent)
                        .disabled(sync.isSyncing)
                }
            } else {
                ContentUnavailableView("Add a GitHub token", systemImage: "key",
                                       description: Text("Open Settings and paste a personal access token to sync your stars."))
            }
        } else if results.isEmpty {
            ContentUnavailableView.search(text: filter.text)
        }
    }

    private var activeFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                if let l = filter.language { removable("Language: \(l)") { filter.language = nil } }
                if let c = filter.category {
                    removable(c == LibraryFilter.uncategorized ? "Uncategorized" : c) { filter.category = nil }
                }
                if let t = filter.tag { removable("#\(t)") { filter.tag = nil } }
                if filter.onlyUnanalyzed { removable("Not analyzed") { filter.onlyUnanalyzed = false } }
                Button("Clear") {
                    filter.language = nil; filter.category = nil; filter.tag = nil; filter.onlyUnanalyzed = false
                }
                .font(.caption)
            }
        }
    }

    private func removable(_ title: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "xmark.circle.fill")
            }
            .font(.caption)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.2), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var filterMenu: some View {
        Menu {
            Picker("Sort", selection: $sort) {
                ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)

            Menu("Category") {
                Picker("Category", selection: $filter.category) {
                    Text("Any").tag(String?.none)
                    ForEach(settings.categories, id: \.self) { Text($0).tag(String?.some($0)) }
                    Text("Uncategorized").tag(String?.some(LibraryFilter.uncategorized))
                }
            }
            Menu("Language") {
                Picker("Language", selection: $filter.language) {
                    Text("Any").tag(String?.none)
                    ForEach(languages, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
            Menu("Tag") {
                Picker("Tag", selection: $filter.tag) {
                    Text("Any").tag(String?.none)
                    ForEach(tagCounts.prefix(150), id: \.0) { item in
                        Text("#\(item.0) (\(item.1))").tag(String?.some(item.0))
                    }
                }
            }
            Toggle("Only not analyzed", isOn: $filter.onlyUnanalyzed)
        } label: {
            Image(systemName: filter.isFiltering
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
    }
}

struct SyncStatusRow: View {
    @Environment(SyncService.self) private var sync
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 10) {
            if sync.isSyncing {
                ProgressView()
            } else if sync.lastError != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(sync.lastError ?? sync.status).font(.subheadline)
                if sync.isSyncing {
                    Text("\(sync.fetchedCount) fetched").font(.caption).foregroundStyle(.secondary)
                } else if let last = settings.lastSyncAt {
                    Text("Last sync \(last.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
