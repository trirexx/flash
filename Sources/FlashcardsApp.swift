import SwiftUI

@main
struct FlashcardsApp: App {
    @StateObject private var store = Store.shared
    @StateObject private var importer = ImportController()

    init() {
        BundledDeck.installIfNeeded(store: Store.shared)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(importer)
                .onOpenURL { url in
                    // .apkg opened from Files, Mail, Safari, AirDrop…
                    if url.isFileURL { importer.importFile(url, store: store) }
                }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var importer: ImportController

    var body: some View {
        TabView {
            DeckListView()
                .tabItem { Label("Decks", systemImage: "rectangle.stack") }
            BrowseView()
                .tabItem { Label("Browse", systemImage: "magnifyingglass") }
            GuideView()
                .tabItem { Label("Guide", systemImage: "book") }
            StatsView()
                .tabItem { Label("Stats", systemImage: "chart.bar") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .fileImporter(isPresented: $importer.showPicker,
                      allowedContentTypes: ImportController.allowedTypes,
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                importer.importFile(url, store: store)
            }
        }
        .overlay {
            if importer.isImporting {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView(value: importer.progress)
                            .frame(width: 220)
                        Text(importer.status)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .padding(24)
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .alert("Import", isPresented: Binding(get: { importer.resultMessage != nil },
                                              set: { if !$0 { importer.resultMessage = nil } })) {
            Button("OK") { importer.resultMessage = nil }
        } message: {
            Text(importer.resultMessage ?? "")
        }
    }
}
