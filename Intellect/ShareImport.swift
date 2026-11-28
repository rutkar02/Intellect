import AppIntents
import Foundation

enum SharedImport {
    static let key = "pendingSharedImport"
}

struct ReviewIntellectImport: AppIntent {
    static let title: LocalizedStringResource = "Review Intellect Import"
    static let description = IntentDescription("Open Intellect with a link or article text ready to save.")

    @available(iOS 26.0, macOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Article link or text") var input: String

    static var parameterSummary: some ParameterSummary {
        Summary("Review \(\.$input) in Intellect")
    }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw ImportError.empty }
        guard value.utf8.count <= 450_000 else { throw ImportError.tooLarge }
        UserDefaults.standard.set(value, forKey: SharedImport.key)
        return .result(dialog: "Review the article in Intellect.")
    }
}

@available(*, deprecated)
extension ReviewIntellectImport {
    static var openAppWhenRun: Bool { true }
}
