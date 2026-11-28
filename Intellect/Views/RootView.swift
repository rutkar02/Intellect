import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum AppSection: String, CaseIterable, Identifiable {
    case today = "Today", library = "Library", insights = "Insights", achievements = "Achievements"
    var id: Self { self }
    var icon: String {
        switch self {
        case .today: "circle.dotted.circle"
        case .library: "books.vertical"
        case .insights: "chart.bar.xaxis"
        case .achievements: "sparkle"
        }
    }
}

enum Palette {
    static let accent = Color("AccentColor")
    static let background = Color(red: 10.0 / 255, green: 7.0 / 255, blue: 5.0 / 255)
    static let surface = Color(red: 19.0 / 255, green: 14.0 / 255, blue: 11.0 / 255)
    static let ink = Color(red: 240.0 / 255, green: 231.0 / 255, blue: 214.0 / 255)
    static let border = accent.opacity(0.16)
}

enum Clipboard {
    static var text: String {
        #if os(macOS)
        NSPasteboard.general.string(forType: .string) ?? ""
        #else
        UIPasteboard.general.string ?? ""
        #endif
    }
}

struct RootView: View {
    let library: Library
    @Environment(\.scenePhase) private var phase
    @State private var sync: SyncController
    #if os(macOS)
    @AppStorage("macLastSection") private var section: AppSection = .today
    @AppStorage("macLastArticle") private var articleID: String?
    #else
    @State private var section: AppSection = .today
    @State private var articleID: String?
    #endif
    @State private var readerControls = ReaderControls()
    @State private var sheet: Sheet?
    @State private var milestonePulse = 0
    @AppStorage(SharedImport.key) private var sharedInput: String?

    enum Sheet: Identifiable {
        case save, paste, settings, shared(String)
        var id: String {
            switch self {
            case .save: "save"
            case .paste: "paste"
            case .settings: "settings"
            case .shared: "shared"
            }
        }
    }

    init(library: Library) {
        self.library = library
        _sync = State(initialValue: SyncController(library: library))
    }

    var body: some View {
        navigation
            .tint(Palette.accent)
            .foregroundStyle(Palette.ink)
            .preferredColorScheme(.dark)
            .sheet(item: $sheet, onDismiss: acceptSharedImport) { item in
                switch item {
                case .save: importSheet("")
                case .paste: importSheet(Clipboard.text)
                case .shared(let input): importSheet(input)
                case .settings: SettingsView(library: library, sync: sync)
                }
            }
            .onChange(of: sharedInput, initial: true) { _, _ in acceptSharedImport() }
            .alert("Couldn’t save to the library", isPresented: Binding(
                get: { library.failure != nil }, set: { if !$0 { library.failure = nil } }
            )) {
                Button("OK") { library.failure = nil }
            } message: { Text(library.failure ?? "") }
            .onReceive(NotificationCenter.default.publisher(for: .saveArticle)) { _ in sheet = .save }
            .onReceive(NotificationCenter.default.publisher(for: .pasteArticle)) { _ in sheet = .paste }
            .onReceive(NotificationCenter.default.publisher(for: .intellectSettings)) { _ in sheet = .settings }
            .onChange(of: sync.connected) { _, connected in
                if connected { Task { await sync.sync() } }
            }
            .onChange(of: phase) { _, next in
                if next == .active {
                    acceptSharedImport()
                    Task { await sync.sync() }
                }
            }
            .task {
                while !Task.isCancelled {
                    if phase == .active { await sync.sync() }
                    do { try await Task.sleep(for: .seconds(15)) } catch { break }
                }
            }
            .onChange(of: unlocked) { old, new in
                if new > old {
                    milestonePulse += 1
                    #if os(iOS)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    #endif
                }
            }
    }

    private func importSheet(_ value: String) -> some View {
        ImportView(library: library, initial: value) { id in
            section = .library
            open(id)
        }
    }

    private func acceptSharedImport() {
        guard sheet == nil, let sharedInput else { return }
        sheet = .shared(sharedInput)
        self.sharedInput = nil
    }

    private var unlocked: Int {
        let seconds = Statistics.union(library.intervals).reduce(0) { $0 + $1.duration }
        return Milestone.all.last { seconds >= Double($0.hours) * 3600 }?.hours ?? 0
    }

    private func open(_ id: String) {
        if articleID != id { readerControls = ReaderControls() }
        articleID = id
    }

    @ViewBuilder private var navigation: some View {
        #if os(macOS)
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image("SpiralMark")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 25, height: 25)
                        .foregroundStyle(Palette.accent)
                        .accessibilityHidden(true)
                    Text("Intellect").font(.title2.weight(.semibold))
                }.padding(.horizontal, 18).padding(.vertical, 18)
                List(selection: Binding<AppSection?>(
                    get: { section }, set: { if let choice = $0 { section = choice; articleID = nil } }
                )) {
                    ForEach(AppSection.allCases) { item in
                        Label(item.rawValue, systemImage: item.icon).tag(item)
                    }
                    if let articleID, let entry = library.article(articleID) {
                        ArticleActions(entry: entry, library: library, controls: readerControls, selection: readerControls.selection) {
                            readerControls.sheet = $0
                        }
                    }
                }.listStyle(.sidebar).scrollContentBackground(.hidden)
                Button { sheet = .settings } label: {
                    Label(sync.status, systemImage: sync.connected ? "arrow.triangle.2.circlepath" : "internaldrive")
                        .font(.caption)
                }.buttonStyle(.borderless).foregroundStyle(.secondary).padding(16)
            }
            .background(Palette.background)
            .navigationSplitViewColumnWidth(min: 185, ideal: 215, max: 260)
        } detail: {
            if let articleID, let entry = library.article(articleID) {
                ReaderScreen(entry: entry, library: library, covered: sheet != nil, controls: readerControls) { self.articleID = nil }
                    .id(articleID)
            } else {
                page(section)
                    .navigationTitle(section.rawValue)
                    .toolbar { homeToolbar }
            }
        }.navigationSplitViewStyle(.balanced)
        #else
        NavigationStack {
            TabView(selection: $section) {
                ForEach(AppSection.allCases) { item in
                    page(item)
                        .tabItem { Label(item.rawValue, systemImage: item.icon) }
                        .tag(item)
                }
            }
            .navigationTitle(section.rawValue)
            .toolbar { homeToolbar }
            .navigationDestination(isPresented: Binding(
                get: { articleID != nil }, set: { if !$0 { articleID = nil } }
            )) {
                if let articleID, let entry = library.article(articleID) {
                    ReaderScreen(entry: entry, library: library, covered: sheet != nil, controls: readerControls) { self.articleID = nil }
                        .id(articleID)
                } else {
                    ContentUnavailableView("Article unavailable", systemImage: "doc")
                }
            }
        }
        #endif
    }

    @ToolbarContentBuilder private var homeToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button("Save Article", systemImage: "plus") { sheet = .save }
                .labelStyle(.iconOnly)
        }
        #if os(iOS)
        ToolbarItem(placement: .topBarLeading) {
            Button("Settings", systemImage: "gearshape") { sheet = .settings }
        }
        #endif
    }

    @ViewBuilder private func page(_ item: AppSection) -> some View {
        switch item {
        case .today:
            TodayView(library: library, sync: sync, add: { sheet = .save }, open: open)
        case .library:
            LibraryView(library: library, add: { sheet = .save }, open: open)
        case .insights:
            InsightsView(library: library)
        case .achievements:
            AchievementsView(library: library)
                .animation(.easeOut(duration: 0.35), value: milestonePulse)
        }
    }
}

struct DashboardLayout<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content }
                .frame(maxWidth: 970)
                .padding(.horizontal, 22)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
    }
}

struct Panel<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(17)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Palette.border) }
    }
}

func durationLabel(_ seconds: Double, showSeconds: Bool = false) -> String {
    let minutes = Int(max(0, seconds) / 60)
    if showSeconds && minutes == 0 { return "\(Int(max(0, seconds)))s" }
    if minutes < 60 { return "\(minutes)m" }
    if minutes.isMultiple(of: 60) { return "\(minutes / 60)h" }
    return "\(minutes / 60)h \(minutes % 60)m"
}
