import Foundation
import Observation
import SwiftData

@Model
final class StoredRecord {
    @Attribute(.unique) var key: String
    var data: Data
    var dirty: Bool

    init(key: String, data: Data, dirty: Bool) {
        self.key = key
        self.data = data
        self.dirty = dirty
    }
}

struct LibraryArticle: Identifiable {
    let id: String
    let article: Article
    let state: ArticleState
    let position: Position
    let lastRead: Int64
}

struct LibraryAnnotation: Identifiable {
    let id: String
    let value: Annotation
}

@MainActor @Observable
final class Library {
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private var rows: [String: StoredRecord] = [:]
    @ObservationIgnored private var clock: Int64 = 0
    @ObservationIgnored private let writer: String
    @ObservationIgnored private var localAccount: String?
    @ObservationIgnored private var syncCursor: Int64 = 0
    private(set) var records: [String: Record] = [:]
    var failure: String?

    init(container: ModelContainer, deviceID: String? = nil) throws {
        context = ModelContext(container)
        context.autosaveEnabled = false
        let defaults = UserDefaults.standard
        if let deviceID {
            writer = deviceID
        } else {
            writer = defaults.string(forKey: "deviceWriter") ?? UUID().uuidString.lowercased()
            defaults.set(writer, forKey: "deviceWriter")
        }
        for row in try context.fetch(FetchDescriptor<StoredRecord>()) {
            rows[row.key] = row
            switch row.key {
            case "$cursor": syncCursor = Int64(String(decoding: row.data, as: UTF8.self)) ?? 0
            case "$account": localAccount = String(decoding: row.data, as: UTF8.self)
            default:
                let record = try Wire.decoder().decode(Record.self, from: row.data)
                records[row.key] = record
                clock = max(clock, record.version)
            }
        }
    }

    var articles: [LibraryArticle] {
        records.compactMap { key, value in
            guard case let .article(article) = value.payload, !value.deleted else { return nil }
            return LibraryArticle(id: key, article: article, state: state(key), position: position(key),
                                  lastRead: records["position:" + key]?.version ?? 0)
        }
    }

    var intervals: [ReadingInterval] {
        records.values.compactMap {
            if case let .interval(value) = $0.payload { return value }
            return nil
        }
    }

    var preferences: Preferences {
        if case let .settings(value) = records["settings"]?.payload { return value }
        return Preferences()
    }

    func statistics(now: Date = .now) -> Statistics {
        Statistics(intervals, categories: Dictionary(uniqueKeysWithValues: articles.map { ($0.id, $0.article.category) }), now: now)
    }

    func article(_ id: String) -> LibraryArticle? {
        guard case let .article(article) = records[id]?.payload else { return nil }
        return LibraryArticle(id: id, article: article, state: state(id), position: position(id),
                              lastRead: records["position:" + id]?.version ?? 0)
    }

    func annotations(for articleID: String? = nil) -> [LibraryAnnotation] {
        records.compactMap { key, record in
            guard case let .annotation(item) = record.payload,
                  articleID == nil || item.articleID == articleID, article(item.articleID) != nil else { return nil }
            return LibraryAnnotation(id: key, value: item)
        }.sorted { $0.value.created > $1.value.created }
    }

    func existingArticleID(for url: URL) -> String? {
        let key = availableArticleKey(base: ArticleIdentity.key(url: url, text: ""))
        return article(key) == nil ? nil : key
    }

    func add(_ article: Article) throws -> (id: String, existing: Bool) {
        let id = availableArticleKey(base: ArticleIdentity.key(url: article.url, text: article.text))
        if records[id] != nil { return (id, true) }
        try write(make(id, .article(article)))
        return (id, false)
    }

    private func availableArticleKey(base: String) -> String {
        var id = base
        // An explicit re-import can start a new copy without reviving a deleted copy on another device.
        while let record = records[id], record.deleted {
            id = base + "-\(record.version)-\(record.writer)"
        }
        return id
    }

    func update(_ id: String, article: Article) {
        guard self.article(id) != nil else { return }
        perform { try write(make(id, .article(article))) }
    }
    func repairImport(_ id: String, replacing original: Article, with imported: Article) throws -> Bool {
        guard article(id)?.article == original, original.needsImportRepair, original.url == imported.url,
              !imported.needsImportRepair else { return false }
        var replacement = original
        replacement.title = imported.title
        replacement.text = imported.text
        replacement.author = imported.author.isEmpty ? original.author : imported.author
        if let cover = imported.cover {
            replacement.cover = cover
            replacement.coverData = imported.coverData ?? (cover == original.cover ? original.coverData : nil)
        }
        try write([make(id, .article(replacement)), make("position:" + id, .position(Position()))])
        return true
    }

    func setPreferences(_ value: Preferences) { perform { try write(make("settings", .settings(value))) } }

    func deleteArticle(_ id: String) {
        perform {
            let notes = annotations(for: id).map { make($0.id, nil) }
            try write([make(id, nil), make("position:" + id, nil), make("state:" + id, nil)] + notes)
        }
    }

    func setState(_ id: String, _ state: ArticleState) {
        guard article(id) != nil else { return }
        perform { try write(make("state:" + id, .state(state))) }
    }

    func setPosition(_ id: String, _ position: Position) {
        guard article(id) != nil, position != self.position(id) || records["position:" + id] == nil else { return }
        perform { try write(make("position:" + id, .position(position))) }
    }

    func beginArticle(_ id: String) {
        guard records["position:" + id] == nil else { return }
        setPosition(id, Position())
    }

    func addAnnotation(_ annotation: Annotation) {
        guard article(annotation.articleID) != nil else { return }
        perform { try write(make("note:" + UUID().uuidString.lowercased(), .annotation(annotation))) }
    }

    func updateAnnotation(_ id: String, _ value: Annotation) {
        guard article(value.articleID) != nil, records[id]?.deleted == false else { return }
        perform { try write(make(id, .annotation(value))) }
    }
    func deleteAnnotation(_ id: String) { perform { try write(make(id, nil)) } }
    func recordInterval(_ interval: ReadingInterval, id: UUID) throws {
        let key = "interval:" + id.uuidString.lowercased()
        if case let .interval(previous) = records[key]?.payload, previous.end >= interval.end { return }
        try write(make(key, .interval(interval)))
    }

    private func state(_ id: String) -> ArticleState {
        if case let .state(value) = records["state:" + id]?.payload { return value }
        return ArticleState()
    }

    private func position(_ id: String) -> Position {
        if case let .position(value) = records["position:" + id]?.payload { return value }
        return Position()
    }

    private func make(_ key: String, _ payload: Payload?) -> Record {
        clock = max(clock + 1, Int64(Date.now.timeIntervalSince1970 * 1000))
        return Record(key: key, version: clock, writer: writer, deleted: payload == nil, payload: payload)
    }

    private func perform(_ body: () throws -> Void) {
        do { try body() } catch { failure = error.localizedDescription }
    }

    private func write(_ record: Record) throws { try write([record]) }

    private func write(_ updates: [Record]) throws {
        do {
            for record in updates { try stage(record, dirty: true) }
            try context.save()
            for record in updates { records[record.key] = record }
        } catch {
            try rollback()
            throw error
        }
    }

    private func stage(_ record: Record, dirty: Bool) throws {
        stageRow(record.key, data: try Wire.encoder().encode(record), dirty: dirty)
    }

    private func stageRow(_ key: String, data: Data, dirty: Bool = false) {
        if let row = rows[key] {
            row.data = data
            row.dirty = dirty
        } else {
            let row = StoredRecord(key: key, data: data, dirty: dirty)
            context.insert(row)
            rows[key] = row
        }
    }

    private func rollback() throws {
        context.rollback()
        rows = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<StoredRecord>()).map { ($0.key, $0) })
    }
}

extension Library: SyncStore {
    var cursor: Int64 { syncCursor }
    var hasPending: Bool { rows.values.contains(where: \.dirty) }

    func bind(account: String) throws {
        if let localAccount, localAccount != account { throw SyncError.differentAccount }
        guard localAccount == nil else { return }
        do {
            stageRow("$account", data: Data(account.utf8))
            try context.save()
            localAccount = account
        } catch {
            try rollback()
            throw error
        }
    }

    func pending() -> [Record] {
        rows.values.filter(\.dirty).compactMap { records[$0.key] }.sorted { $0.version < $1.version }
    }

    func acknowledge(_ sent: [Record]) throws {
        do {
            for record in sent where records[record.key] == record { rows[record.key]?.dirty = false }
            try context.save()
        } catch {
            try rollback()
            throw error
        }
    }

    func merge(_ incoming: [Record], cursor: Int64) throws {
        var accepted: [Record] = []
        do {
            for record in incoming {
                clock = max(clock, record.version)
                if let old = records[record.key], !record.wins(over: old) {
                    if old == record { rows[record.key]?.dirty = false }
                    continue
                }
                try stage(record, dirty: false)
                accepted.append(record)
            }
            stageRow("$cursor", data: Data(String(cursor).utf8))
            try context.save()
            syncCursor = cursor
            for record in accepted { records[record.key] = record }
        } catch {
            try rollback()
            throw error
        }
    }
}
