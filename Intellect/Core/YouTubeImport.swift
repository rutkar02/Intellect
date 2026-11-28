import Foundation
import WebKit

struct YouTubeVideo {
    let id: String

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host?.lowercased(), parts.user == nil, parts.password == nil else { return nil }

        let path = parts.path.split(separator: "/")
        let videoID: String?
        switch host {
        case "youtu.be" where path.count == 1:
            videoID = String(path[0])
        case "youtube.com", "www.youtube.com", "m.youtube.com":
            if parts.path == "/watch" {
                videoID = parts.queryItems?.first(where: { $0.name == "v" })?.value
            } else if path.count == 2, ["shorts", "live", "embed"].contains(path[0]) {
                videoID = String(path[1])
            } else { videoID = nil }
        default:
            videoID = nil
        }

        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard let videoID, videoID.utf8.count == 11,
              videoID.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        id = videoID
    }

    var url: URL {
        // The validated ID contains only URL-safe ASCII.
        URL(string: "https://www.youtube.com/watch?v=\(id)")!
    }
}

enum YouTubeTranscript {
    struct Cue {
        let text: String
        let seconds: Double?
    }

    static func articleText(_ cues: [Cue]) -> String {
        var paragraphs: [String] = []
        var paragraph: [String] = []
        var words = 0
        var previousTime: Double?
        func finishParagraph() {
            if !paragraph.isEmpty { paragraphs.append(paragraph.joined(separator: " ")) }
            paragraph = []
            words = 0
        }

        for cue in cues {
            let pieces = cue.text.split(whereSeparator: \.isWhitespace)
            guard !pieces.isEmpty else { continue }
            if words >= 120 || (words >= 70 && paragraph.last?.last.map({ ".!?。！？".contains($0) }) == true) {
                finishParagraph()
            } else if words >= 30, let time = cue.seconds, let previousTime, time - previousTime >= 9 {
                finishParagraph()
            }
            paragraph.append(pieces.joined(separator: " "))
            words += pieces.count
            previousTime = cue.seconds ?? previousTime
        }
        finishParagraph()
        return paragraphs.joined(separator: "\n\n")
    }

    static func timestamp(_ text: String) -> Double? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), (1...2).contains(parts[0].count),
              parts.dropFirst().allSatisfy({ $0.count == 2 }),
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers[0] >= 0,
              numbers.dropFirst().allSatisfy({ (0..<60).contains($0) }) else { return nil }
        return Double(numbers.reduce(0) { $0 * 60 + $1 })
    }

    static func pastedArticleText(_ text: String) -> String {
        var cues: [Cue] = []
        var starts: Double?
        var sawTimestamp = false
        for line in text.split(whereSeparator: \.isNewline) {
            let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let time = timestamp(value) {
                starts = time
                sawTimestamp = true
                continue
            }
            if let split = value.firstIndex(where: \.isWhitespace),
               let time = timestamp(String(value[..<split])) {
                cues.append(Cue(text: String(value[split...]), seconds: time))
                sawTimestamp = true
            } else {
                cues.append(Cue(text: value, seconds: starts))
            }
            starts = nil
        }
        return sawTimestamp ? articleText(cues) : text
    }
}

@MainActor final class YouTubeTranscriptReader {
    struct Result {
        let title: String
        let author: String
        let cover: URL?
        let body: String
    }

    func read(_ video: YouTubeVideo) async throws -> Result {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        #if os(iOS)
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        #endif
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1100, height: 730), configuration: config)
        let address = video.url.appending(queryItems: [.init(name: "hl", value: "en")])
        web.load(URLRequest(url: address, timeoutInterval: 15))
        defer { web.stopLoading() }

        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        var priorCues: [String] = []
        try await Task.sleep(for: .seconds(1))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(500))
            guard let current = web.url, YouTubeVideo(current)?.id == video.id else {
                if web.isLoading { continue }
                throw ImportError.youtubeUnavailable
            }
            guard let state = try? await web.callAsyncJavaScript(Self.readPanel, arguments: [:],
                                                                 in: nil, contentWorld: .defaultClient) as? [String: Any] else { continue }
            let segments = state["rows"] as? [[String: String]] ?? []
            let texts = segments.map { $0["text"] ?? "" }
            // Wait a poll after the panel populates so a partially rendered transcript is never saved.
            if !texts.isEmpty, texts == priorCues {
                let body = YouTubeTranscript.articleText(segments.map {
                    YouTubeTranscript.Cue(text: $0["text"] ?? "", seconds: $0["time"].flatMap(YouTubeTranscript.timestamp))
                })
                guard !body.isEmpty else { throw ImportError.youtubeUnavailable }
                let cover = (state["cover"] as? String).flatMap { URL(string: $0) }.flatMap {
                    $0.scheme == "https" && $0.host == "i.ytimg.com" && $0.user == nil && $0.password == nil ? $0 : nil
                }
                return Result(title: state["title"] as? String ?? "", author: state["author"] as? String ?? "",
                              cover: cover, body: body)
            }
            priorCues = texts
        }
        throw ImportError.youtubeUnavailable
    }

    private static let readPanel = #"""
    const expand = document.querySelector('ytd-text-inline-expander #expand, #description-inline-expander #expand');
    if (!window.intellectExpandedDescription && expand) {
      expand.click();
      window.intellectExpandedDescription = true;
    }
    const trigger = Array.from(document.querySelectorAll('button,[role=button]')).find(element =>
      /\bshow transcript\b/i.test(element.getAttribute('aria-label') || element.textContent)
    );
    if (!window.intellectOpenedTranscript && trigger) {
      trigger.click();
      window.intellectOpenedTranscript = true;
    }
    const rows = Array.from(document.querySelectorAll('ytd-transcript-segment-renderer,transcript-segment-view-model')).map(row => {
      const timestamp = row.querySelector('.segment-timestamp,[class*="TranscriptSegmentViewModelTimestamp"]');
      const content = row.querySelector('.segment-text,#segment-text,.ytAttributedStringHost,yt-attributed-string,[class*="TranscriptSegmentViewModelText"]');
      return {
        time: timestamp?.textContent?.match(/\d+:\d\d(?::\d\d)?/)?.[0] || '',
        text: content?.textContent?.trim() || ''
      };
    }).filter(row => row.text);
    const meta = key => document.querySelector('meta[property="' + key + '"]')?.content || '';
    return {
      rows,
      title: meta('og:title') || document.title.replace(/\s+-\s+YouTube$/, '').trim(),
      author: document.querySelector('ytd-channel-name a')?.textContent?.trim() || '',
      cover: meta('og:image')
    };
    """#
}
