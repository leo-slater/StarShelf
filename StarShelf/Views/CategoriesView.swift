import SwiftUI
import SwiftData

struct CategoriesView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.modelContext) private var context
    @State private var newCategory = ""
    @State private var renaming: String?
    @State private var renameText = ""
    @State private var confirmReset = false

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("New category", text: $newCategory)
                        .onSubmit(add)
                    Button("Add", action: add).disabled(!canAdd)
                }
            }
            Section {
                ForEach(settings.categories, id: \.self) { cat in
                    Text(cat)
                        .swipeActions(edge: .leading) {
                            Button("Rename") { renaming = cat; renameText = cat }.tint(.blue)
                        }
                }
                .onDelete { settings.categories.remove(atOffsets: $0) }
                .onMove { settings.categories.move(fromOffsets: $0, toOffset: $1) }
            } footer: {
                Text("The AI assigns each repository exactly one of these. Renaming updates repositories already in that category. Swipe right to rename.")
            }
            Section {
                Button("Restore Defaults", role: .destructive) { confirmReset = true }
            }
        }
        .navigationTitle("Categories")
        .toolbar { EditButton() }
        .alert("Rename Category", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") { rename() }
        }
        .confirmationDialog("Restore the default categories?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Restore Defaults", role: .destructive) { settings.resetCategories() }
        }
    }

    private var canAdd: Bool {
        let n = newCategory.trimmed
        return !n.isEmpty && !settings.categories.contains { $0.caseInsensitiveCompare(n) == .orderedSame }
    }

    private func add() {
        guard canAdd else { return }
        settings.categories.append(newCategory.trimmed)
        newCategory = ""
    }

    private func rename() {
        guard let old = renaming else { return }
        let new = renameText.trimmed
        renaming = nil
        guard !new.isEmpty, new != old, !settings.categories.contains(new),
              let idx = settings.categories.firstIndex(of: old) else { return }
        settings.categories[idx] = new
        let target: String? = old
        let descriptor = FetchDescriptor<Repo>(predicate: #Predicate { $0.category == target })
        for repo in (try? context.fetch(descriptor)) ?? [] {
            repo.category = new
            repo.refreshSearchBlob()
        }
        try? context.save()
    }
}
