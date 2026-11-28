import Foundation
import WebKit
import ImageIO
import UniformTypeIdentifiers

enum ImportError: LocalizedError {
    case invalidURL, limited, tooLarge, empty, unavailable, xUnavailable, youtubeUnavailable
    var errorDescription: String? {
        switch self {
        case .invalidURL: "Enter a valid web link."
        case .limited: "The site requires sign-in or restricts access. You can open the original and paste the text you can access."
        case .tooLarge: "This page is too large. Try pasting the article text."
        case .empty: "Enter some article text."
        case .unavailable: "Readable text could not be extracted. You can paste the article instead."
        case .xUnavailable: "The X post could not be retrieved through Xtracticle. Try again later or paste the text from the original."
        case .youtubeUnavailable: "YouTube’s transcript could not be loaded. Open the original, choose Show transcript if available, and paste it here."
        }
    }
}

@MainActor enum ArticleImporter {
    static func url(_ value: String) throws -> URL {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let parts = URLComponents(string: address), let host = parts.host, host.contains("."),
              parts.user == nil, parts.password == nil, ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              !trimmed.contains(where: \.isWhitespace), let url = parts.url else { throw ImportError.invalidURL }
        return url
    }

    static func text(_ value: String, title: String, url: URL?) throws -> Article {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ImportError.empty }
        guard text.utf8.count <= 450_000 else { throw ImportError.tooLarge }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? "Untitled"
        return Article(title: String((title.isEmpty ? firstLine : title).prefix(200)), text: text, url: url)
    }

    static func fetch(_ source: URL) async throws -> Article {
        if let video = YouTubeVideo(source) {
            let transcript = try await YouTubeTranscriptReader().read(video)
            var article = try text(transcript.body, title: transcript.title, url: source)
            article.author = String(transcript.author.prefix(200))
            article.cover = transcript.cover
            if let cover = transcript.cover { article.coverData = await thumbnail(cover) }
            return article
        }
        if let endpoint = XPostImport.endpoint(for: source) {
            return try await fetchXPost(source, endpoint: endpoint)
        }
        let (data, response) = try await download(source, limit: 4_000_000)
        let encoding: String.Encoding
        if let name = response.textEncodingName {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            encoding = cf == kCFStringEncodingInvalidId ? .utf8 :
                String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        } else { encoding = .utf8 }
        let html = String(data: data, encoding: encoding) ?? String(decoding: data, as: UTF8.self)
        if response.mimeType == "text/plain" { return try text(html, title: "", url: source) }
        guard response.mimeType?.contains("html") ?? true else { throw ImportError.unavailable }
        let parser = HTMLExtractor()
        let origin = response.url ?? source
        let result = try await parser.parse(html, social: isSocial(origin))
        guard result["limited"] as? Bool != true else { throw ImportError.limited }
        guard let body = result["text"] as? String, !body.isEmpty else { throw ImportError.unavailable }
        var article = try text(body, title: result["title"] as? String ?? "", url: source)
        guard !article.needsImportRepair else { throw ImportError.unavailable }
        article.author = String((result["author"] as? String ?? "").prefix(200))
        if let raw = result["cover"] as? String, !raw.isEmpty,
           let url = URL(string: raw, relativeTo: origin)?.absoluteURL,
           url.scheme == "https", url.user == nil, url.password == nil {
            article.cover = url
            article.coverData = await thumbnail(url)
        }
        return article
    }

    private static func fetchXPost(_ source: URL, endpoint: URL) async throws -> Article {
        do {
            let (data, response) = try await download(endpoint, limit: 1_000_000, allowRedirects: false)
            guard ["text/plain", "text/markdown"].contains(response.mimeType ?? "") else {
                throw ImportError.xUnavailable
            }
            var article = try XPostImport.parse(String(decoding: data, as: UTF8.self), source: source)
            if let cover = article.cover { article.coverData = await thumbnail(cover) }
            return article
        } catch {
            try Task.checkCancellation()
            if let failure = error as? ImportError, case .tooLarge = failure { throw failure }
            throw ImportError.xUnavailable
        }
    }

    private static func isSocial(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "x.com" || host.hasSuffix(".x.com") || host == "twitter.com" || host.hasSuffix(".twitter.com")
    }

    private nonisolated static func download(_ url: URL, limit: Int, allowRedirects: Bool = true) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await Network.session.bytes(for: request, delegate: allowRedirects ? nil : NoRedirects.shared)
        guard let http = response as? HTTPURLResponse else { throw ImportError.unavailable }
        if [401, 402, 403, 429, 451].contains(http.statusCode) { throw ImportError.limited }
        guard (200..<300).contains(http.statusCode) else { throw ImportError.unavailable }
        guard http.expectedContentLength <= Int64(limit) else { throw ImportError.tooLarge }
        var data = Data()
        data.reserveCapacity(max(0, Int(http.expectedContentLength)))
        for try await byte in bytes {
            guard data.count < limit else { throw ImportError.tooLarge }
            data.append(byte)
        }
        return (data, http)
    }

    private nonisolated static func thumbnail(_ url: URL) async -> Data? {
        guard let (bytes, response) = try? await download(url, limit: 2_500_000),
              response.mimeType?.hasPrefix("image/") == true,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 900
              ] as CFDictionary) else { return nil }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.68] as CFDictionary)
        guard CGImageDestinationFinalize(destination), buffer.length <= 180_000 else { return nil }
        return buffer as Data
    }
}

@MainActor enum XPostImport {
    static func endpoint(for source: URL) -> URL? {
        guard let host = source.host?.lowercased(),
              ["x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"].contains(host),
              source.user == nil, source.password == nil,
              ["https", "http"].contains(source.scheme?.lowercased() ?? "") else { return nil }
        let parts = ArticleIdentity.canonical(source).path.split(separator: "/")
        guard parts.count == 3, parts[0] == "i", parts[1] == "status",
              !parts[2].isEmpty, parts[2].count <= 20,
              parts[2].utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return URL(string: "https://xtracticle.com/api/markdown/\(parts[2])")?.appending(queryItems: [
            .init(name: "format", value: "text"), .init(name: "thread", value: "1"),
            .init(name: "front_matter", value: "1")
        ])
    }

    static func parse(_ response: String, source: URL) throws -> Article {
        let lines = response.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else {
            throw ImportError.xUnavailable
        }
        let fields = lines[1..<end]
        func value(_ key: String) -> String {
            guard let line = fields.first(where: { $0.hasPrefix(key + ": ") }) else { return "" }
            let raw = String(line.dropFirst(key.count + 2))
            return (try? JSONDecoder().decode(String.self, from: Data(raw.utf8))) ?? raw
        }
        let title = value("title")
        let author = value("author")
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ImportError.xUnavailable }

        var body = lines.dropFirst(end + 1).drop(while: \.isEmpty)
        // The plain-text export can repeat its metadata before a divider.
        if body.first == title, let divider = body.prefix(12).firstIndex(of: String(repeating: "-", count: 40)),
           body[..<divider].contains(where: { $0.hasPrefix("Source: https://") }) {
            body = body[(divider + 1)...].drop(while: \.isEmpty)
        }

        var cover: URL?
        if let first = body.first, first.hasPrefix("[Image: "), first.hasSuffix("]"),
           let candidate = URL(string: String(first.dropFirst(8).dropLast())),
           candidate.scheme == "https", candidate.host == "pbs.twimg.com",
           candidate.user == nil, candidate.password == nil {
            cover = candidate
            body = body.dropFirst()
        }
        var article = try ArticleImporter.text(body.joined(separator: "\n"), title: title, url: source)
        article.author = String(author.prefix(200))
        article.cover = cover
        guard !article.needsImportRepair else { throw ImportError.xUnavailable }
        return article
    }
}

@MainActor final class HTMLExtractor: NSObject, WKNavigationDelegate {
    private let web = WKWebView(frame: .zero, configuration: {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        return config
    }())
    private var ready: CheckedContinuation<Void, Error>?

    func parse(_ html: String, social: Bool) async throws -> [String: Any] {
        web.navigationDelegate = self
        try await withCheckedThrowingContinuation { continuation in
            ready = continuation
            web.loadHTMLString("<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'\">", baseURL: nil)
        }
        let value = try await web.callAsyncJavaScript(Self.script, arguments: ["html": html, "social": social],
                                                      in: nil, contentWorld: .defaultClient)
        guard let result = value as? [String: Any] else { throw ImportError.unavailable }
        return result
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finish(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(ImportError.unavailable) }

    private func finish(_ error: (any Error)? = nil) {
        let continuation = ready
        ready = nil
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
    }

    private static let script = #"""
    // Source markup is parsed into an inert template inside a page with network access disabled.
    const template = document.createElement('template');
    template.innerHTML = html;
    const root = template.content;
    const clean = value => (value || '').replace(/\s+/g, ' ').trim();
    const meta = (...keys) => keys.map(key => root.querySelector(
      'meta[property="' + key + '"],meta[name="' + key + '"]')?.content).find(Boolean) || '';
    const inspect = value => {
      if (!value || typeof value !== 'object') return false;
      if (value.isAccessibleForFree === false || value.isAccessibleForFree === 'false') return true;
      return Object.values(value).some(inspect);
    };
    for (const schema of root.querySelectorAll('script[type="application/ld+json"]')) {
      try { if (inspect(JSON.parse(schema.textContent))) return {limited: true}; } catch {}
    }
    const title = clean(meta('og:title', 'twitter:title') || root.querySelector('article h1,main h1,h1,title')?.textContent);
    const author = clean(meta('author', 'article:author', 'twitter:creator') ||
      root.querySelector('[rel=author],[itemprop=author]')?.textContent);
    const cover = meta('og:image', 'twitter:image');
    if (/subscribe to continue|sign in to continue|log in to continue|just a moment/i.test(title)) return {limited: true};
    const accessNotice = /subscribe to (continue reading|read (this|the full))|sign in to (continue reading|read the full)|already a subscriber/i;
    const visible = clean(root.querySelector('article,main')?.textContent).slice(-4000);
    if (!social && accessNotice.test(visible)) {
      return {limited: true};
    }
    root.querySelectorAll('script,style,noscript,svg,nav,header,footer,aside,form,dialog,[hidden],[aria-hidden=true],[style*="display:none"],[style*="display: none"],[style*="visibility:hidden"]').forEach(node => node.remove());
    const selectors = 'p,h2,h3,h4,li,pre,blockquote,figcaption,[data-testid=tweetText]';
    const nodes = candidate => Array.from(candidate.querySelectorAll(selectors)).filter(node =>
      !node.parentElement?.closest('li,pre,blockquote,[data-testid=tweetText]'));
    function blocks(candidate) {
      return nodes(candidate).map(node => {
        if (node.nodeName === 'PRE') return node.textContent.trim();
        return (node.nodeName === 'LI' ? '• ' : '') + clean(node.textContent);
      }).filter(value => value.length > 1);
    }
    function breakSeparatedBlocks(candidate) {
      const chunks = [];
      const walker = document.createTreeWalker(candidate, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        if (node.nodeType === Node.TEXT_NODE) chunks.push(node.textContent.replace(/\s+/g, ' '));
        else if (node.nodeName === 'BR') chunks.push('\n');
        else if (node.matches('p,div,blockquote,h2,h3,h4,li,hr')) chunks.push('\n\n');
      }
      return chunks.join('').split(/\n(?:[ \t]*\n)+/).map(part =>
        part.split('\n').map(clean).filter(Boolean).join('\n')
      ).filter(Boolean);
    }
    function legacyBlocks(candidates) {
      const breakCounts = new Map();
      for (const node of root.querySelectorAll('br')) {
        if (node.parentElement) breakCounts.set(node.parentElement, (breakCounts.get(node.parentElement) || 0) + 1);
      }
      const containers = new Set([...candidates, ...root.querySelectorAll('td')]);
      for (const [parent, count] of breakCounts) {
        if (count >= 4) containers.add(parent);
      }
      let best = [], bestScore = 0;
      for (const candidate of containers) {
        if (candidate.querySelectorAll('br').length < 4) continue;
        const parts = breakSeparatedBlocks(candidate);
        const length = parts.join(' ').length;
        const links = Array.from(candidate.querySelectorAll('a')).reduce((sum, link) => sum + clean(link.textContent).length, 0);
        const score = length - 3 * links;
        if (parts.length >= 2 && length >= 150 && score > bestScore) {
          best = parts;
          bestScore = score;
        }
      }
      return best;
    }
    const candidates = Array.from(root.querySelectorAll('article,main,[role=main],[itemprop=articleBody]'));
    const primary = candidates.map(candidate => {
      const parts = blocks(candidate);
      const length = parts.join(' ').length;
      const links = Array.from(candidate.querySelectorAll('a')).reduce((sum, link) => sum + clean(link.textContent).length, 0);
      return {parts, score: length - 2 * links + (candidate.matches('article,[itemprop=articleBody]') ? 100 : 0)};
    }).sort((a,b) => b.score - a.score)[0];
    let parts = primary?.parts || [];
    if (!social && parts.join(' ').length < 150) {
      const generic = blocks(root);
      const legacy = legacyBlocks(candidates);
      if (legacy.join(' ').length > generic.join(' ').length) parts = legacy;
      else if (generic.join(' ').length >= 150) parts = generic;
    }
    const text = parts.filter((part,index) => index === 0 || part !== parts[index-1]).join('\n\n');
    if (!social && accessNotice.test(clean(text).slice(-4000))) return {limited: true};
    if ((!social && text.length < 100) || (social && (!text || /javascript is not available|something went wrong/i.test(text)))) {
      return {limited: social};
    }
    return { title, author, cover, text };
    """#
}
