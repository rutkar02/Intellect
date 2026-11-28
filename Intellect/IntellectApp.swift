import SwiftUI
import SwiftData

@main @MainActor
struct IntellectApp: App {
    private let startup: Result<Library, Error>

    init() {
        // Keep this URL stable between app updates and signing renewals.
        startup = Result {
            let schema = Schema([StoredRecord.self])
            let configuration = ModelConfiguration("Intellect", schema: schema, cloudKitDatabase: .none)
            return try Library(container: ModelContainer(for: schema, configurations: configuration))
        }
    }

    var body: some Scene {
        #if os(macOS)
        Window("Intellect", id: "intellect") { content }
            .defaultSize(width: 1120, height: 780)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("Save Article…") { NotificationCenter.default.post(name: .saveArticle, object: nil) }
                        .keyboardShortcut("n")
                    Button("Import from Clipboard") { NotificationCenter.default.post(name: .pasteArticle, object: nil) }
                        .keyboardShortcut("v", modifiers: [.command, .shift])
                }
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { NotificationCenter.default.post(name: .intellectSettings, object: nil) }
                        .keyboardShortcut(",")
                }
            }
        #else
        WindowGroup { content }
        #endif
    }

    @ViewBuilder private var content: some View {
        switch startup {
        case .success(let library):
            RootView(library: library)
        case .failure(let error):
            ContentUnavailableView("Library couldn’t open", systemImage: "externaldrive.badge.exclamationmark",
                                   description: Text(error.localizedDescription))
        }
    }
}

extension Notification.Name {
    static let saveArticle = Self("com.intellect.saveArticle")
    static let pasteArticle = Self("com.intellect.pasteArticle")
    static let intellectSettings = Self("com.intellect.settings")
}
