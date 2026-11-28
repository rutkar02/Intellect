import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor @Observable
final class ReaderControls {
    enum Sheet: String, Identifiable {
        case appearance, edit, annotations, note
        var id: Self { self }
    }

    var selection: ReaderSelection?
    var sheet: Sheet?
    var annotationDraft = ""
    var noteDraft: ReaderSelection?

    func compose() {
        noteDraft = selection
        annotationDraft = ""
        sheet = .note
    }

    func addNote(to id: String, in library: Library, selection: ReaderSelection?, text: String) {
        library.addAnnotation(Annotation(articleID: id, quote: selection?.quote ?? "",
                                         note: String(text.prefix(40_000)), spans: selection?.spans))
        self.selection = nil
    }
}

struct ReaderScreen: View {
    let entry: LibraryArticle
    let library: Library
    let covered: Bool
    let close: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var tracker: ReadingTracker
    @State private var position: Position
    @State private var positionDirty = false
    @Bindable var controls: ReaderControls
    @State private var windowActive = true
    @State private var deviceAwake = true
    @State private var shown = false
    @State private var repairAttempt = 0
    @State private var repairError: String?

    init(entry: LibraryArticle, library: Library, covered: Bool, controls: ReaderControls, close: @escaping () -> Void) {
        self.entry = entry
        self.library = library
        self.covered = covered
        self.controls = controls
        self.close = close
        _tracker = State(initialValue: ReadingTracker(articleID: entry.id, library: library))
        _position = State(initialValue: entry.position)
    }

    var body: some View {
        observers(
            VStack(spacing: 0) {
                if entry.article.needsImportRepair {
                    incompleteImport
                } else {
                    #if os(iOS)
                    ProgressView(value: entry.state.completed ? 1 : position.fraction)
                        .progressViewStyle(.linear).tint(Palette.accent).labelsHidden()
                        .accessibilityLabel("Reading progress")
                        .accessibilityValue("\(Int((entry.state.completed ? 1 : position.fraction) * 100)) percent")
                    #endif
                    ReaderWeb(entry: entry, preferences: library.preferences, annotations: library.annotations(for: entry.id)) {
                        tracker.setReady($0)
                    } position: {
                        position = $0
                        positionDirty = true
                    } selection: {
                        controls.selection = $0
                    } interaction: {
                        tracker.interact()
                    }
                    #if os(iOS)
                    readingBar
                    #endif
                }
            }
            .navigationTitle(entry.article.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { toolbar }
            .sheet(item: $controls.sheet) { item in
                switch item {
                case .appearance: AppearanceView(library: library)
                case .edit: EditorView(entry: entry, library: library)
                case .annotations: NotesView(library: library, articleID: entry.id)
                case .note:
                    NavigationStack {
                        Form {
                            if let noteDraft = controls.noteDraft { Section("Selected text") { Text(noteDraft.quote).font(.system(.body, design: .serif)) } }
                            Section("Note") { TextEditor(text: $controls.annotationDraft).frame(minHeight: 140).accessibilityLabel("Note text") }
                        }.formStyle(.grouped)
                        .navigationTitle("Add Note")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { controls.sheet = nil } }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save") {
                                    controls.addNote(to: entry.id, in: library, selection: controls.noteDraft, text: controls.annotationDraft)
                                    controls.sheet = nil
                                }
                                    .disabled(controls.annotationDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
                    #if os(macOS)
                    .frame(minWidth: 420, minHeight: 280)
                    #endif
                }
            }
            .onAppear {
                #if os(macOS)
                windowActive = NSApp.isActive
                #endif
                library.beginArticle(entry.id)
                shown = true
            }
            .onDisappear {
                shown = false
                tracker.setVisible(false)
                savePosition()
            }
            .onChange(of: canTrack, initial: true) { _, value in
                tracker.setVisible(value)
                if !value { savePosition() }
            }
            .task(id: repairAttempt) {
                guard entry.article.needsImportRepair, let source = entry.article.url else { return }
                repairError = nil
                do {
                    let imported = try await ArticleImporter.fetch(source)
                    try Task.checkCancellation()
                    let repaired = try library.repairImport(entry.id, replacing: entry.article, with: imported)
                    if !repaired, library.article(entry.id)?.article.needsImportRepair == true {
                        repairError = "The saved entry changed while importing. Try again."
                    }
                } catch {
                    if !Task.isCancelled { repairError = error.localizedDescription }
                }
            }
            .onChange(of: entry.article.needsImportRepair) { _, incomplete in
                if !incomplete {
                    positionDirty = false
                    position = entry.position
                }
            }
            .task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { break }
                    tracker.tick()
                    savePosition()
                }
            }
        )
    }

    #if os(iOS)
    private var readingBar: some View {
        HStack {
            if tracker.idle {
                Button("Resume tracking", systemImage: "play.circle") { tracker.interact() }
                    .buttonStyle(.plain).foregroundStyle(Palette.accent)
            } else {
                Label(durationLabel(library.statistics().articleTimes[entry.id, default: 0], showSeconds: true) + " tracked", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let selection = controls.selection {
                Button("Highlight", systemImage: "highlighter") {
                    controls.addNote(to: entry.id, in: library, selection: selection, text: "")
                }
                    .buttonStyle(.borderless)
            }
            Button("Add Note", systemImage: "note.text.badge.plus", action: controls.compose)
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            Button(entry.state.completed ? "Completed" : "Mark Complete",
                   systemImage: entry.state.completed ? "checkmark.circle.fill" : "checkmark.circle") {
                changeState { $0.completed.toggle() }
            }.buttonStyle(.borderless)
        }
        .font(.caption)
        .padding(.vertical, 9).padding(.horizontal, 14)
        .background(Palette.surface)
    }
    #endif

    private var incompleteImport: some View {
        Group {
            if let repairError {
                ContentUnavailableView {
                    Label("Article text unavailable", systemImage: "doc.badge.ellipsis")
                } description: {
                    Text(repairError)
                } actions: {
                    Button("Retry Import") { repairAttempt += 1 }
                    Button("Edit Article") { controls.sheet = .edit }
                }
            } else {
                ProgressView("Fetching article text…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
    }

    private var canTrack: Bool {
        shown && phase == .active && windowActive && deviceAwake && !covered && controls.sheet == nil && !entry.article.needsImportRepair
    }

    private func savePosition() {
        if positionDirty {
            library.setPosition(entry.id, position)
            positionDirty = false
        }
    }

    private func changeState(_ modify: (inout ArticleState) -> Void) {
        var state = library.article(entry.id)?.state ?? entry.state
        modify(&state)
        library.setState(entry.id, state)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        #if os(macOS)
        ToolbarItem(placement: .navigation) {
            Button("Back", systemImage: "chevron.left", action: close)
                .keyboardShortcut("[", modifiers: .command)
        }
        #endif
        ToolbarItem(placement: .primaryAction) {
            Button("Reading Appearance", systemImage: "textformat.size") { controls.sheet = .appearance }
        }
        #if os(iOS)
        ToolbarItem(placement: .secondaryAction) {
            Button(entry.state.favorite ? "Remove Favorite" : "Favorite",
                   systemImage: entry.state.favorite ? "star.fill" : "star") { changeState { $0.favorite.toggle() } }
            Button("Highlights & Notes", systemImage: "highlighter") { controls.sheet = .annotations }
            Button("Edit Article", systemImage: "square.and.pencil") { controls.sheet = .edit }
            if let url = entry.article.url {
                Link(destination: url) { Label("Open Original", systemImage: "arrow.up.right.square") }
            }
        }
        #endif
    }

    @ViewBuilder private func observers<V: View>(_ view: V) -> some View {
        #if os(macOS)
        let workspace = NSWorkspace.shared.notificationCenter
        view
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in windowActive = NSApp.isActive }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                windowActive = false
                tracker.setVisible(false)
                savePosition()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in suspend() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                windowActive = NSApp.keyWindow != nil
            }
            .onReceive(workspace.publisher(for: NSWorkspace.willSleepNotification)) { _ in suspend() }
            .onReceive(workspace.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in suspend() }
            .onReceive(workspace.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in suspend() }
            .onReceive(workspace.publisher(for: NSWorkspace.didWakeNotification)) { _ in deviceAwake = true }
            .onReceive(workspace.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in deviceAwake = true }
            .onReceive(workspace.publisher(for: NSWorkspace.sessionDidBecomeActiveNotification)) { _ in deviceAwake = true }
        #else
        view
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                tracker.setVisible(false)
                savePosition()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in suspend() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in deviceAwake = true }
        #endif
    }

    private func suspend() {
        deviceAwake = false
        tracker.setVisible(false)
        savePosition()
    }
}

#if os(macOS)
struct ArticleSidebarActions: View {
    let entry: LibraryArticle
    let library: Library
    let controls: ReaderControls

    var body: some View {
        Section("Article Actions") {
            Button(entry.state.favorite ? "Remove Favorite" : "Favorite",
                   systemImage: entry.state.favorite ? "star.fill" : "star") {
                changeState { $0.favorite.toggle() }
            }
            Button("Highlights & Notes", systemImage: "highlighter") { controls.sheet = .annotations }
            Button("Edit Article", systemImage: "square.and.pencil") { controls.sheet = .edit }
            if let url = entry.article.url {
                Link(destination: url) { Label("Open Original", systemImage: "arrow.up.right.square") }
            }
            if !entry.article.needsImportRepair {
                if let selection = controls.selection {
                    Button("Highlight", systemImage: "highlighter") {
                        controls.addNote(to: entry.id, in: library, selection: selection, text: "")
                    }
                }
                Button("Add Note", systemImage: "note.text.badge.plus", action: controls.compose)
                Button(entry.state.completed ? "Mark Incomplete" : "Mark Complete",
                       systemImage: entry.state.completed ? "checkmark.circle.fill" : "checkmark.circle") {
                    changeState { $0.completed.toggle() }
                }.keyboardShortcut(.return, modifiers: [.command, .shift])
            }
            Button("Toggle Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                NSApp.keyWindow?.toggleFullScreen(nil)
            }.keyboardShortcut("f", modifiers: [.command, .control])
        }
        .buttonStyle(.plain)
    }

    private func changeState(_ modify: (inout ArticleState) -> Void) {
        guard var state = library.article(entry.id)?.state else { return }
        modify(&state)
        library.setState(entry.id, state)
    }
}
#endif

struct EditorView: View {
    let entry: LibraryArticle
    let library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Article
    @State private var tags: String

    init(entry: LibraryArticle, library: Library) {
        self.entry = entry
        self.library = library
        _draft = State(initialValue: entry.article)
        _tags = State(initialValue: entry.article.tags.joined(separator: ", "))
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $draft.title)
                TextField("Author", text: $draft.author)
                TextField("Category", text: $draft.category)
                TextField("Tags (comma separated)", text: $tags)
                Section("Article text") { TextEditor(text: $draft.text).frame(minHeight: 210).accessibilityLabel("Article text") }
            }.formStyle(.grouped)
                .navigationTitle("Edit Article")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            draft.title = String(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
                            draft.text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
                            draft.author = String(draft.author.prefix(200))
                            draft.category = String(draft.category.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
                            draft.tags = Array(Set(tags.split(separator: ",").map {
                                String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(70))
                            }.filter { !$0.isEmpty }).sorted().prefix(30))
                            library.update(entry.id, article: draft)
                            dismiss()
                        }
                        .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.text.utf8.count > 450_000)
                        .keyboardShortcut(.defaultAction)
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 550, minHeight: 480)
        #endif
    }
}

struct NotesView: View {
    let library: Library
    let articleID: String
    @Environment(\.dismiss) private var dismiss
    @State private var editing: LibraryAnnotation?
    @State private var note = ""

    var body: some View {
        NavigationStack {
            let items = library.annotations(for: articleID)
            Group {
                if items.isEmpty {
                    ContentUnavailableView("No highlights or notes", systemImage: "highlighter",
                                           description: Text("Select a passage to highlight it, or use Add Note in the reader."))
                } else {
                    List(items) { item in
                        Button {
                            note = item.value.note
                            editing = item
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                if !item.value.quote.isEmpty {
                                    Text(item.value.quote).font(.system(.body, design: .serif)).foregroundStyle(Palette.accent)
                                }
                                if !item.value.note.isEmpty { Text(item.value.note) }
                            }.padding(.vertical, 5)
                        }.buttonStyle(.plain)
                        .contextMenu { Button("Delete", role: .destructive) { library.deleteAnnotation(item.id) } }
                    }
                }
            }
            .navigationTitle("Highlights & Notes")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing) { item in
                NavigationStack {
                    Form {
                        if !item.value.quote.isEmpty { Text(item.value.quote).font(.system(.body, design: .serif)) }
                        TextEditor(text: $note).frame(minHeight: 130).accessibilityLabel("Note text")
                        Button("Delete", role: .destructive) { library.deleteAnnotation(item.id); editing = nil }
                    }.formStyle(.grouped)
                    .navigationTitle("Edit Note")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                var value = item.value
                                value.note = String(note.prefix(40_000))
                                if value.note.isEmpty && value.quote.isEmpty { library.deleteAnnotation(item.id) }
                                else { library.updateAnnotation(item.id, value) }
                                editing = nil
                            }
                        }
                    }
                }
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 300)
                #endif
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 450)
        #endif
    }
}
