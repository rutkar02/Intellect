import Foundation
import CryptoKit

struct Article: Codable, Equatable {
    var title: String
    var text: String
    var url: URL? = nil
    var author: String = ""
    var cover: URL? = nil
    var coverData: Data? = nil
    var category: String = ""
    var tags: [String] = []
    var added = Date()

    var needsImportRepair: Bool {
        guard let host = url?.host?.lowercased(),
              host == "x.com" || host.hasSuffix(".x.com") ||
              host == "twitter.com" || host.hasSuffix(".twitter.com") else { return false }
        let blocks = text.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty }
        let pageLabels: Set<String> = ["article", "conversation", "post", "thread"]
        return blocks.isEmpty || ((blocks.contains("conversation") || title.hasSuffix(" / X")) &&
                                  blocks.allSatisfy(pageLabels.contains))
    }

    var minutes: Int {
        max(1, Int(ceil(Double(text.split(whereSeparator: \.isWhitespace).count) / 230)))
    }
}

struct Position: Codable, Equatable {
    var block = 0
    var offset = 0.0
    var fraction = 0.0
    var character: Int? = nil
}

struct ArticleState: Codable, Equatable {
    var favorite = false
    var archived = false
    var completed = false
}

struct HighlightSpan: Codable, Equatable {
    let block: Int
    let start: Int
    let end: Int
    let quote: String
}

struct Annotation: Codable, Equatable {
    var articleID: String
    var quote: String
    var note: String
    var block: Int?
    var start: Int?
    var end: Int?
    var spans: [HighlightSpan]? = nil
    var created = Date()
}

enum Theme: String, Codable, CaseIterable, Identifiable {
    case light, dark, sepia
    var id: Self { self }

    var colors: (paper: String, ink: String, highlight: String) {
        switch self {
        case .light: ("#fcfaf6", "#27201a", "#f3dcae")
        case .dark: ("#141210", "#f0e7d6", "#4f3815")
        case .sepia: ("#f2e6ce", "#35291d", "#e7c179")
        }
    }
}

struct Preferences: Codable, Equatable {
    var goal = 60
    var idleMinutes = 5
    var theme = Theme.dark
    var fontSize = 21.0
    var lineSpacing = 1.65
    var width = 680.0
}

struct ReadingInterval: Codable, Equatable {
    var articleID: String
    var sessionID: UUID
    var start: Date
    var end: Date
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

enum Payload: Codable, Equatable {
    case article(Article)
    case state(ArticleState)
    case position(Position)
    case annotation(Annotation)
    case interval(ReadingInterval)
    case settings(Preferences)
}

struct Record: Codable, Equatable {
    var key: String
    var version: Int64
    var writer: String
    var deleted = false
    var payload: Payload?

    func wins(over other: Record) -> Bool {
        if deleted != other.deleted { return deleted }
        if version != other.version { return version > other.version }
        return writer > other.writer
    }
}

enum ArticleIdentity {
    static func canonical(_ url: URL) -> URL {
        if let video = YouTubeVideo(url) { return video.url }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        parts.fragment = nil
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        if parts.scheme == "https", parts.port == 443 { parts.port = nil }
        if parts.scheme == "http", parts.port == 80 { parts.port = nil }
        let socialHosts = ["twitter.com", "www.twitter.com", "mobile.twitter.com", "x.com", "www.x.com", "mobile.x.com"]
        if socialHosts.contains(parts.host ?? "") {
            let path = parts.path.split(separator: "/")
            if let index = path.firstIndex(where: { $0 == "status" || $0 == "article" }),
               path.indices.contains(index + 1), path[index + 1].allSatisfy(\.isNumber) {
                parts.scheme = "https"
                parts.host = "x.com"
                parts.path = path[index] == "status" ? "/i/status/\(path[index + 1])" : "/i/article/\(path[index + 1])"
                parts.query = nil
                return parts.url ?? url
            }
        }
        let ignored = ["fbclid", "gclid", "mc_cid", "mc_eid"]
        let items = parts.queryItems?.filter {
            let name = $0.name.lowercased()
            return !name.hasPrefix("utm_") && !ignored.contains(name)
        }
        parts.queryItems = items.flatMap { $0.isEmpty ? nil : $0 }
        if parts.path.isEmpty { parts.path = "/" }
        return parts.url ?? url
    }

    static func key(url: URL?, text: String) -> String {
        let source = url.map { canonical($0).absoluteString } ??
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "article:" + SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum Wire {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}
