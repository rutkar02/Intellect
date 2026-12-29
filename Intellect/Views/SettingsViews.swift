import AuthenticationServices
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    let library: Library
    let sync: SyncController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var url = ""
    @State private var key = ""
    @State private var email = ""
    @State private var password = ""
    @State private var showLogin = false
    @State private var issue: String?
    @State private var title = "Intellect"
    @State private var exportType = UTType.json
    @State private var document: ExportDocument?
    @State private var exporting = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Reading") {
                    Stepper("Daily goal · \(library.preferences.goal) min", value: setting(\.goal), in: 5...600, step: 5)
                    Stepper("Pause after \(library.preferences.idleMinutes) min without input",
                            value: setting(\.idleMinutes), in: 1...30)
                    Text("The timer pauses when the reader loses focus. Scrolling or tapping resets inactivity.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                AppearanceControls(library: library)
                Section("Sync") {
                    LabeledContent("Status", value: sync.status)
                    if let date = sync.lastSync { LabeledContent("Last synced", value: date.formatted(date: .omitted, time: .shortened)) }
                    if let message = sync.problem { Text(message).font(.callout).foregroundStyle(.secondary) }
                    if sync.connected {
                        Button("Sync Now") { Task { await sync.sync() } }.disabled(sync.busy)
                        Button("Sign Out", role: .destructive) { sync.disconnect(); password = "" }.disabled(sync.busy)
                    }
                    if !sync.connected || sync.problem != nil {
                        if sync.canSignInWithGoogle {
                            Button("Continue with Google") { loginWithGoogle() }.disabled(sync.busy)
                        }
                        if showLogin {
                            TextField("Project URL", text: $url)
                            TextField("Publishable key", text: $key)
                            TextField("Personal account email", text: $email)
                            SecureField("Password", text: $password)
                            Button("Sign In") { login() }.disabled(sync.busy || [url, key, email, password].contains(where: \.isEmpty))
                        } else {
                            Button(sync.canSignInWithGoogle ? "Use Your Own Supabase Project…" : "Connect Supabase…") {
                                showLogin = true
                            }.disabled(sync.busy)
                        }
                    }
                    if sync.busy { ProgressView() }
                }
                Section("Export") {
                    Button("Library and reading history (JSON)") { export(.json) }
                    Button("Articles and notes (Markdown)") { export(.markdown) }
                    Button("Reading intervals and merged activity (CSV)") { export(.csv) }
                }
            }.formStyle(.grouped)
                .navigationTitle("Settings")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 530, minHeight: 570)
        #endif
        .alert("Intellect", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
        .fileExporter(isPresented: $exporting, document: document, contentType: exportType, defaultFilename: title) { result in
            if case let .failure(error) = result { issue = error.localizedDescription }
        }
    }

    private func setting<T>(_ keyPath: WritableKeyPath<Preferences, T>) -> Binding<T> {
        preferenceBinding(library, keyPath)
    }

    private func login() {
        Task {
            do {
                try await sync.signIn(url: url, key: key, email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
                password = ""
                showLogin = false
                await sync.sync()
            } catch { issue = error.localizedDescription }
        }
    }

    private func loginWithGoogle() {
        Task {
            do {
                try await sync.signInWithGoogle { url in
                    try await webAuthenticationSession.authenticate(using: url, callbackURLScheme: GoogleSignIn.callbackScheme)
                }
                password = ""
                showLogin = false
                await sync.sync()
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                return
            } catch is CancellationError {
                return
            } catch { issue = error.localizedDescription }
        }
    }

    private func export(_ format: ExportFormat) {
        do {
            document = try ExportDocument(library: library, format: format)
            exportType = format.type
            title = "Intellect-" + format.rawValue + "-" + Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash))
            exporting = true
        } catch { issue = error.localizedDescription }
    }
}

struct AppearanceView<Actions: View>: View {
    let library: Library
    @ViewBuilder let actions: Actions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                actions
                AppearanceControls(library: library)
            }.formStyle(.grouped)
                .navigationTitle("Reading Settings")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 340)
        #endif
    }
}

struct AppearanceControls: View {
    let library: Library

    var body: some View {
        Section("Reader appearance") {
            Picker("Paper", selection: preferenceBinding(library, \.theme)) {
                ForEach(Theme.allCases) { Text($0.rawValue.capitalized).tag($0) }
            }.pickerStyle(.segmented)
            Stepper("Font size · \(Int(library.preferences.fontSize))",
                    value: preferenceBinding(library, \.fontSize), in: 14...38, step: 1)
            Stepper("Line spacing · \(library.preferences.lineSpacing.formatted(.number.precision(.fractionLength(2))))",
                    value: preferenceBinding(library, \.lineSpacing), in: 1.2...2.2, step: 0.05)
            Stepper("Reading width · \(Int(library.preferences.width)) px",
                    value: preferenceBinding(library, \.width), in: 320...980, step: 20)
        }
    }
}

@MainActor private func preferenceBinding<T>(_ library: Library, _ path: WritableKeyPath<Preferences, T>) -> Binding<T> {
    Binding {
        library.preferences[keyPath: path]
    } set: { value in
        var preferences = library.preferences
        preferences[keyPath: path] = value
        library.setPreferences(preferences)
    }
}

enum ExportFormat: String {
    case json = "library", markdown = "articles", csv = "reading"

    var type: UTType {
        switch self {
        case .json: .json
        case .markdown: UTType(filenameExtension: "md", conformingTo: .text) ?? .plainText
        case .csv: .commaSeparatedText
        }
    }
}

struct ExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [ExportFormat.json.type, ExportFormat.markdown.type, ExportFormat.csv.type]
    let data: Data

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = bytes
    }

    @MainActor init(library: Library, format: ExportFormat) throws {
        let stats = library.statistics()
        let intervals = library.intervals.sorted { $0.start < $1.start }
        let articles = library.articles.sorted { $0.article.added < $1.article.added }
        switch format {
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            data = try encoder.encode(Snapshot(
                formatVersion: 1, exportedAt: .now, lifetimeSeconds: stats.lifetime, xp: stats.xp,
                level: stats.level, currentStreak: stats.streak, longestStreak: stats.longestStreak,
                dailySeconds: Dictionary(uniqueKeysWithValues: stats.days.map {
                    (Self.dayLabel($0.key, timezone: stats.calendar.timeZone), $0.value)
                }),
                settings: library.preferences,
                articles: articles.map { entry in
                    Snapshot.Item(id: entry.id, article: entry.article, state: entry.state,
                                  position: entry.position, seconds: stats.articleTimes[entry.id, default: 0],
                                  annotations: library.annotations(for: entry.id).map(\.value))
                },
                readingIntervals: intervals
            ))
        case .markdown:
            var lines = [
                "# Intellect", "", "Lifetime reading: \(durationLabel(stats.lifetime))",
                "XP: \(stats.xp)  ·  Level: \(stats.level)  ·  Longest streak: \(stats.longestStreak) days", ""
            ]
            for entry in articles {
                let article = entry.article
                lines += ["## " + article.title, ""]
                if !article.author.isEmpty { lines += ["Author: " + article.author] }
                if let url = article.url { lines += ["Source: <" + url.absoluteString + ">"] }
                if !article.tags.isEmpty { lines += ["Tags: " + article.tags.joined(separator: ", ")] }
                if !article.category.isEmpty { lines += ["Category: " + article.category] }
                lines += ["Reading time: " + durationLabel(stats.articleTimes[entry.id, default: 0]), "", article.text, ""]
                let notes = library.annotations(for: entry.id)
                if !notes.isEmpty { lines += ["### Highlights and notes", ""] }
                for note in notes {
                    if !note.value.quote.isEmpty { lines += note.value.quote.components(separatedBy: .newlines).map { "> " + $0 } + [""] }
                    if !note.value.note.isEmpty { lines += [note.value.note, ""] }
                }
            }
            data = Data(lines.joined(separator: "\n").utf8)
        case .csv:
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var lines = ["kind,start_utc,end_utc,seconds,article_id,session_id"]
            for item in intervals {
                lines.append("interval,\(formatter.string(from: item.start)),\(formatter.string(from: item.end)),\(item.duration),\(item.articleID),\(item.sessionID)")
            }
            for item in stats.ranges {
                lines.append("merged,\(formatter.string(from: item.start)),\(formatter.string(from: item.end)),\(item.duration),,")
            }
            data = Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    private static func dayLabel(_ date: Date, timezone: TimeZone) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: timezone).year().month().day().dateSeparator(.dash))
    }

    private struct Snapshot: Codable {
        struct Item: Codable {
            let id: String
            let article: Article
            let state: ArticleState
            let position: Position
            let seconds: Double
            let annotations: [Annotation]
        }
        let formatVersion: Int
        let exportedAt: Date
        let lifetimeSeconds: Double
        let xp: Int
        let level: Int
        let currentStreak: Int
        let longestStreak: Int
        let dailySeconds: [String: Double]
        let settings: Preferences
        let articles: [Item]
        let readingIntervals: [ReadingInterval]
    }
}
