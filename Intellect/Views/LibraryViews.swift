import SwiftUI

struct LibraryView: View {
    let library: Library
    let add: () -> Void
    let open: (String) -> Void
    var collection: Filter? = nil
    @State private var selectedFilter: Filter = .all
    @State private var sort: Sort = .newest
    @State private var search = ""
    @State private var tag: String?
    @State private var deleting: LibraryArticle?

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", unread = "Unread", reading = "Reading", completed = "Completed"
        case favorites = "Favorites", archived = "Archived", history = "Reading History", vault = "Highlights & Notes"
        var id: Self { self }

        func includes(_ entry: LibraryArticle) -> Bool {
            if self == .archived { return entry.state.archived }
            if entry.state.archived { return false }
            switch self {
            case .all: return true
            case .unread: return entry.lastRead == 0 && !entry.state.completed
            case .reading: return entry.lastRead > 0 && !entry.state.completed
            case .completed: return entry.state.completed
            case .favorites: return entry.state.favorite
            case .archived, .history, .vault: return false
            }
        }
    }

    enum Sort: String, CaseIterable, Identifiable {
        case newest = "Recently saved", recent = "Recently read", title = "Title"
        var id: Self { self }
    }

    private var filter: Filter { collection ?? selectedFilter }

    private var visible: [LibraryArticle] {
        library.articles.filter { entry in
            guard filter.includes(entry), tag == nil || entry.article.tags.contains(tag ?? "") else { return false }
            let article = entry.article
            return search.isEmpty || [article.title, article.author, article.category, article.text,
                                      article.url?.host ?? "", article.tags.joined(separator: " ")].contains {
                $0.localizedStandardContains(search)
            }
        }.sorted { a, b in
            switch sort {
            case .newest: a.article.added > b.article.added
            case .recent: a.lastRead == b.lastRead ? a.article.added > b.article.added : a.lastRead > b.lastRead
            case .title: a.article.title.localizedStandardCompare(b.article.title) == .orderedAscending
            }
        }
    }

    private var vault: [LibraryAnnotation] {
        library.annotations().filter {
            search.isEmpty || $0.value.quote.localizedStandardContains(search) || $0.value.note.localizedStandardContains(search)
                || library.article($0.value.articleID)?.article.title.localizedStandardContains(search) == true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 15) {
                if collection == nil {
                    Menu {
                        Picker("Collection", selection: $selectedFilter) {
                            ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                        }
                    } label: { Label(filter == .all ? "All articles" : filter.rawValue, systemImage: "line.3.horizontal.decrease") }
                }
                Spacer()
                if filter != .vault && filter != .history {
                    Menu {
                        Picker("Sort", selection: $sort) {
                            ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                        }
                        let tags = Set(library.articles.flatMap { $0.article.tags }).sorted()
                        if !tags.isEmpty {
                            Picker("Tag", selection: $tag) {
                                Text("All tags").tag(nil as String?)
                                ForEach(tags, id: \.self) { Text($0).tag(Optional($0)) }
                            }
                        }
                    } label: { Label("Sort and filter tags", systemImage: "arrow.up.arrow.down").labelStyle(.iconOnly) }
                }
            }.padding(.horizontal, 20).padding(.vertical, 12)
            if filter == .history {
                ReadingHistory(library: library, open: open, search: search)
            } else if filter == .vault {
                if vault.isEmpty {
                    ContentUnavailableView("No highlights or notes", systemImage: "highlighter",
                                           description: Text("Select text or add a note while reading."))
                        .frame(maxHeight: .infinity)
                } else {
                    List(vault) { annotation in
                        Button { open(annotation.value.articleID) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(library.article(annotation.value.articleID)?.article.title ?? "Article").font(.headline)
                                if !annotation.value.quote.isEmpty {
                                    Text(annotation.value.quote).font(.system(.body, design: .serif)).lineLimit(3)
                                }
                                if !annotation.value.note.isEmpty { Text(annotation.value.note).foregroundStyle(.secondary).lineLimit(3) }
                            }.padding(.vertical, 5)
                        }.buttonStyle(.plain)
                    }.scrollContentBackground(.hidden)
                }
            } else if visible.isEmpty {
                if collection == .favorites {
                    if library.articles.contains(where: Filter.favorites.includes) {
                        ContentUnavailableView("No matching favorites", systemImage: "star",
                                               description: Text("Adjust your search or tag filter."))
                            .frame(maxHeight: .infinity)
                    } else {
                        ContentUnavailableView("No favorites yet", systemImage: "star",
                                               description: Text("Mark an article as a favorite to see it here."))
                            .frame(maxHeight: .infinity)
                    }
                } else {
                    ContentUnavailableView {
                        Label(library.articles.isEmpty ? "Your reading library" : "No matching articles", systemImage: "books.vertical")
                    } description: {
                        Text(library.articles.isEmpty ? "Save a link or paste an article to read offline." : "Choose another collection or adjust your search.")
                    } actions: {
                        if library.articles.isEmpty { Button("Save Article", action: add).buttonStyle(.borderedProminent) }
                    }.frame(maxHeight: .infinity)
                }
            } else {
                let times = library.statistics().articleTimes
                List {
                    ForEach(visible) { entry in
                        Button { open(entry.id) } label: {
                            ArticleRow(entry: entry, seconds: times[entry.id, default: 0])
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(entry.state.favorite ? "Remove Favorite" : "Favorite", systemImage: "star") {
                                var state = entry.state
                                state.favorite.toggle()
                                library.setState(entry.id, state)
                            }
                            Button(entry.state.archived ? "Unarchive" : "Archive", systemImage: "archivebox") {
                                var state = entry.state
                                state.archived.toggle()
                                library.setState(entry.id, state)
                            }
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = entry }
                        }
                    }
                    if collection == nil {
                        Button("Save Article", systemImage: "plus", action: add)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.circle)
                            .controlSize(.large)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .listRowSeparator(.hidden)
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }
        .background(Palette.background)
        .searchable(text: $search, prompt: "Search library")
        .confirmationDialog("Delete this article?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            Button("Delete Article", role: .destructive) { if let deleting { library.deleteArticle(deleting.id) }; deleting = nil }
        } message: {
            Text("The article and its annotations are deleted from synced devices. Reading history is preserved.")
        }
    }
}

private struct ReadingHistory: View {
    let library: Library
    let open: (String) -> Void
    let search: String
    @State private var limit = 50

    private var history: [ReadingInterval] {
        library.intervals.filter {
            search.isEmpty || title($0).localizedStandardContains(search)
        }.sorted { $0.start > $1.start }
    }

    var body: some View {
        let history = history
        if history.isEmpty {
            ContentUnavailableView(search.isEmpty ? "No reading history yet" : "No matching sessions", systemImage: "clock")
                .frame(maxHeight: .infinity)
        } else {
            List {
                ForEach(history.prefix(limit), id: \.sessionID) { entry in
                    if library.article(entry.articleID) != nil {
                        Button { open(entry.articleID) } label: { row(entry) }.buttonStyle(.plain)
                    } else {
                        row(entry)
                    }
                }
                if limit < history.count { Button("Show More") { limit += 50 } }
            }.listStyle(.plain).scrollContentBackground(.hidden)
        }
    }

    private func title(_ entry: ReadingInterval) -> String {
        library.article(entry.articleID)?.article.title ?? "Deleted article"
    }

    private func row(_ entry: ReadingInterval) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(title(entry)).font(.headline).lineLimit(2)
                Text(entry.start.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(durationLabel(entry.duration, showSeconds: true)).font(.callout.monospacedDigit()).foregroundStyle(Palette.accent)
        }.padding(.vertical, 5).contentShape(Rectangle())
    }
}

struct ArticleRow: View {
    let entry: LibraryArticle
    var seconds: TimeInterval = 0

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: entry.state.completed ? "checkmark.circle" : "doc.text")
                .font(.system(size: 18)).foregroundStyle(Palette.accent)
                .frame(width: 42, height: 42)
                .background(Palette.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.article.title).font(.headline).lineLimit(2)
                Text(metadata).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 5)
            if entry.state.favorite {
                Image(systemName: "star.fill").foregroundStyle(Palette.accent).font(.caption).accessibilityLabel("Favorite")
            }
            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private var metadata: String {
        [entry.article.url?.host ?? entry.article.author, "\(entry.article.minutes) min read",
         seconds >= 1 ? durationLabel(seconds, showSeconds: true) + " tracked" : "",
         entry.position.fraction > 0 && !entry.state.completed ? "\(Int(entry.position.fraction * 100))%" : ""]
            .filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
}

struct ImportView: View {
    let library: Library
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode
    @State private var link: String
    @State private var content: String
    @State private var fallbackSource: URL?
    @FocusState private var focusedMode: Mode?
    @State private var problem: String?
    @State private var busy = false
    @State private var pending: Task<Void, Never>?
    @State private var duplicate: String?

    enum Mode: String, CaseIterable { case link = "Link", text = "Text" }

    init(library: Library, initial: String, onSave: @escaping (String) -> Void) {
        self.library = library
        self.onSave = onSave
        let looksLikeLink = !initial.isEmpty && (try? ArticleImporter.url(initial)) != nil
        _mode = State(initialValue: initial.isEmpty || looksLikeLink ? .link : .text)
        _link = State(initialValue: looksLikeLink ? initial : "")
        _content = State(initialValue: looksLikeLink ? "" : initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Import", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).disabled(busy)
                if mode == .link {
                    Section("Article URL") {
                        TextField("", text: $link)
                            .accessibilityLabel("Article URL")
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focused($focusedMode, equals: .link)
                            #if os(iOS)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            #endif
                            .onSubmit(save)
                    }.disabled(busy)
                } else {
                    Section("Article text") {
                        TextEditor(text: $content)
                            .frame(minHeight: 180)
                            .accessibilityLabel("Article text")
                            .focused($focusedMode, equals: .text)
                    }
                }
                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.circle").font(.callout)
                        if mode == .link {
                            Button("Paste Article Text Instead") { switchToTextFallback() }
                            if let url = try? ArticleImporter.url(link) { Link("Open Original", destination: url) }
                        }
                    }
                }
                if busy {
                    let isVideo = (try? ArticleImporter.url(link)).flatMap(YouTubeVideo.init) != nil
                    ProgressView(isVideo ? "Fetching transcript…" : "Fetching article…")
                }
            }.formStyle(.grouped)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(mode == .link ? "Import" : "Save", action: save)
                            .disabled(!canSave)
                            .keyboardShortcut(.defaultAction)
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 335)
        #endif
        .onChange(of: mode, initial: true) { _, mode in
            if mode == .link { fallbackSource = nil }
            focusedMode = mode
        }
        .onDisappear { pending?.cancel() }
        .alert("Already in your library", isPresented: Binding(
            get: { duplicate != nil }, set: { if !$0 { duplicate = nil } }
        ), presenting: duplicate) { id in
            Button("Open Article") { finish(id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You can open the saved copy and edit its content.")
        }
    }

    private var canSave: Bool {
        let value = mode == .link ? link : content
        return !busy && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func switchToTextFallback() {
        fallbackSource = try? ArticleImporter.url(link)
        mode = .text
        problem = nil
    }

    private func save() {
        guard canSave else { return }
        busy = true
        problem = nil
        pending = Task {
            defer { busy = false }
            do {
                let entry: Article
                if mode == .link {
                    let url = try ArticleImporter.url(link)
                    if let id = library.existingArticleID(for: url) {
                        duplicate = id
                        return
                    }
                    entry = try await ArticleImporter.fetch(url)
                } else {
                    let isVideo = fallbackSource.flatMap(YouTubeVideo.init) != nil
                    let body = isVideo ? YouTubeTranscript.pastedArticleText(content) : content
                    entry = try ArticleImporter.text(body, title: "", url: fallbackSource)
                }
                try Task.checkCancellation()
                let result = try library.add(entry)
                if result.existing { duplicate = result.id } else { finish(result.id) }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func finish(_ id: String) {
        onSave(id)
        dismiss()
    }
}
