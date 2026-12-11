import SwiftUI
import SwiftData

@main
struct StarShelfApp: App {
    @State private var settings = AppSettings()
    @State private var sync = SyncService()
    @State private var analysis = AnalysisEngine()

    let container: ModelContainer = {
        do {
            return try ModelContainer(for: Repo.self)
        } catch {
            fatalError("Could not open the StarShelf database: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(sync)
                .environment(analysis)
        }
        .modelContainer(container)
    }
}

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @State private var tab: AppTab = .library

    enum AppTab: Hashable { case library, ask, analyze, settings }

    var body: some View {
        TabView(selection: $tab) {
            LibraryView()
                .tabItem { Label("Library", systemImage: "star.square.on.square") }
                .tag(AppTab.library)
            AskView()
                .tabItem { Label("Ask", systemImage: "sparkle.magnifyingglass") }
                .tag(AppTab.ask)
            AnalyzeView()
                .tabItem { Label("Analyze", systemImage: "wand.and.stars") }
                .tag(AppTab.analyze)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .onAppear {
            if !settings.hasGitHubToken { tab = .settings }
        }
    }
}
