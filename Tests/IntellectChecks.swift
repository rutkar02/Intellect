import AppKit
import Foundation
import WebKit
import SwiftData

struct CheckFailure: LocalizedError {
    let label: String
    var errorDescription: String? { label }
}

func check(_ condition: Bool, _ label: String) throws {
    if !condition { throw CheckFailure(label: label) }
}

func close(_ lhs: Double, _ rhs: Double) -> Bool { abs(lhs - rhs) < 0.0001 }

@main @MainActor
struct IntellectChecks {
    static func main() async throws {
        try testStatistics()
        try testReadingClock()
        try testGoogleCallback()
        try await testStoreAndReplication()
        try await testImport()
        try testXImportAndRepair()
        try testYouTubeFormatting()
        try await testReader()
        if let address = ProcessInfo.processInfo.environment["INTELLECT_TEST_ARTICLE_URL"] {
            let url = try ArticleImporter.url(address)
            let article = try await ArticleImporter.fetch(url)
            try check(article.url == url && !article.title.isEmpty && article.text.count > 300,
                      "Live public URL returned readable content and retained its source")
            if url.path.hasSuffix("/2126380579512057911") {
                try check(article.title == "Machine architecture and the objectivity crisis of Machine Hermeneutics" &&
                          article.author.contains("Jack Clark") && article.text.split(whereSeparator: \.isWhitespace).count > 800 &&
                          article.coverData != nil && !article.needsImportRepair && !article.text.hasPrefix("Author:"),
                          "Exact X article imports its real body, byline and offline cover")
                try await testReader(article: article)
                print("Jack Clark’s X article imported and rendered in the Mac reader.")
            }
            if url.host == "paulgraham.com", url.path == "/greatwork.html" {
                let words = article.text.split(whereSeparator: \.isWhitespace).count
                try check(article.title == "How to Do Great Work" && words > 11_000 &&
                          article.text.components(separatedBy: "\n\n").count > 200,
                          "Paul Graham’s essay imports with its full body and paragraph breaks")
                print("How to Do Great Work imported with \(words.formatted()) words.")
            }
            if YouTubeVideo(url)?.id == "ZgpMtombn9A" {
                let words = article.text.split(whereSeparator: \.isWhitespace).count
                try check(article.title == "AI's Strange Obsession with Enlightenment" && article.author == "hands" &&
                          words > 1_000 && article.text.components(separatedBy: "\n\n").count > 8,
                          "The exact YouTube video retains its title, channel, and full caption text as paragraphs")
                print("YouTube transcript imported with \(words.formatted()) words.")
            }
            print("Live public URL import passed.")
        }
        print("All Intellect checks passed.")
    }

    static func testGoogleCallback() throws {
        let project = try Project(url: "https://intellect-tests.supabase.co", key: "sb_publishable_test_key")
        let signIn = try GoogleSignIn(project: project)
        let callback = "\(GoogleSignIn.callbackScheme)://callback"
        let code = try signIn.code(from: URL(string: "\(callback)?code=test-code#")!)
        try check(code == "test-code", "Google callback accepts an iPhone redirect with a trailing fragment")

        for suffix in ["#code=wrong", "?code=first&code=second", "?error=access_denied&code=unexpected"] {
            do {
                _ = try signIn.code(from: URL(string: callback + suffix)!)
                throw CheckFailure(label: "Google callback must contain one query code and no provider error")
            } catch SyncError.googleSignInFailed {}
        }
    }

    static func testStatistics() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let midnight = UTC("2025-01-02T00:00:00Z")
        let spans = [
            span("a", midnight - 90, midnight + 60),
            span("b", midnight - 30, midnight + 120),
            span("a", midnight - 90, midnight + 60), // A retransmission contributes no time.
            span("a", midnight + 120, midnight + 180)
        ]
        let stats = Statistics(spans, categories: ["a": "Science", "b": "History"], now: midnight + 240, calendar: utc)
        try check(close(stats.lifetime, 270) && stats.xp == 4, "Overlap, duplicate and accumulated XP")
        try check(close(stats.today, 180) && stats.streak == 2 && stats.longestStreak == 2, "Midnight split and streak")
        try check(close(stats.articleTimes["a", default: 0], 210), "Article overlap")
        try check(close(stats.categoryTimes.values.reduce(0, +), 270), "Category total counts time once")
        try check(close(stats.average, 135) && close(stats.bestDay, 180), "Records and average")
        try check(close(stats.total(.month), 270) && close(stats.total(.year), 270), "Calendar totals")
        try check(Statistics(spans, now: midnight + 86_400, calendar: utc).streak == 2, "Yesterday keeps streak active")
        try check(Statistics(spans, now: midnight + 172_800, calendar: utc).streak == 0, "Missing a day ends streak")

        var india = utc
        india.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        let shifted = Statistics(spans, now: midnight + 240, calendar: india)
        try check(shifted.streak == 1 && close(shifted.today, 270) && close(shifted.lifetime, stats.lifetime), "Time zone reassignment")

        var pacific = utc
        pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let spring = span("a", UTC("2025-03-09T08:00:00Z"), UTC("2025-03-10T07:00:00Z"))
        let dst = Statistics([spring], now: spring.end + 1, calendar: pacific)
        try check(dst.days.count == 1 && close(dst.bestDay, 23 * 3600), "Daylight saving day boundary")
        let hour = Statistics([span("a", midnight, midnight + 3600)], now: midnight + 3600, calendar: utc)
        try check(hour.xp == 60 && hour.level == 2 && hour.next?.hours == 5, "Lifetime milestone and level")
    }

    static func testReadingClock() throws {
        let start = UTC("2025-03-09T08:00:00Z")
        var timer = ReadingClock(articleID: "article:test")
        timer.resume(at: start)
        let first = timer.checkpoint(elapsed: 10, idleSeconds: 300)!
        try check(close(first.interval.duration, 10), "First checkpoint duration")
        timer.commit(first)
        timer.interact(elapsed: 21)
        let idle = timer.checkpoint(elapsed: 420, idleSeconds: 300)!
        try check(close(idle.interval.duration, 321), "Cap at inactivity deadline")
        try check(first.id == idle.id && first.interval.sessionID == idle.interval.sessionID, "Stable session across checkpoints")
        try check(first.interval.start == idle.interval.start, "Checkpoint preserves the session start")
        timer.commit(idle)
        try check(timer.checkpoint(elapsed: 600, idleSeconds: 300) == nil, "Idle is not counted twice")
        timer.resume(at: start + 800)
        try check(timer.sessionID != idle.interval.sessionID, "Resuming has a new session")
        try check(timer.checkpoint(elapsed: 0, idleSeconds: 300) == nil, "Zero length ignored")
    }

    static func testStoreAndReplication() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "intellect-tests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "library.store")
        var first = try open(path)
        let second = try open(folder.appending(path: "second.store"))
        let remote = FakeTransport()
        let connection = try makeConnection()
        let x = URL(string: "https://twitter.com/first/status/1234?s=20&utm_source=one")!
        let alias = URL(string: "https://x.com/second/status/1234?ref=foo")!
        let original = Article(title: "Saved offline", text: "An article saved without a network.", url: x)
        let saved = try first.add(original)
        let duplicate = try first.add(Article(title: "Duplicate", text: "Different extraction", url: alias))
        try check(saved.id == duplicate.id && duplicate.existing && first.existingArticleID(for: alias) == saved.id,
                  "X link canonicalization and offline duplicate lookup")
        let id = saved.id
        first.setPosition(id, Position(block: 7, offset: 0.5, fraction: 0.28))
        first.addAnnotation(Annotation(articleID: id, quote: "An article", note: "Worth revisiting", block: 1, start: 0, end: 10))
        first.setState(id, ArticleState(favorite: true))
        var prefs = Preferences()
        prefs.goal = 25
        first.setPreferences(prefs)
        let start = UTC("2025-03-09T08:00:00Z")
        try first.recordInterval(span(id, start, start + 110), id: UUID())
        for index in 0..<9 { _ = try first.add(Article(title: "Page \(index)", text: "Unique text \(index)")) }

        first = try open(path)
        try check(first.article(id)?.article.text == original.text && first.hasPending && first.intervals.count == 1,
                  "Disk restart preserves library, timer checkpoint and upload queue")
        remote.dropAfterCommit = true
        do {
            try await Replication.run(store: first, transport: remote, connection: connection)
            throw CheckFailure(label: "Expected disconnect after server commit")
        } catch URLError.networkConnectionLost {}
        try check(first.hasPending && first.cursor == 0, "Disconnection leaves unsent acknowledgements and cursor intact")
        let revision = remote.rows[id]?.revision ?? 0
        try await Replication.run(store: first, transport: remote, connection: connection)
        try check(!first.hasPending && remote.rows[id]?.revision == revision, "Pushing an acknowledged-by-server batch again is idempotent")

        remote.failPullAfterPage = true
        do {
            try await Replication.run(store: second, transport: remote, connection: connection)
            throw CheckFailure(label: "Expected interrupted pagination")
        } catch URLError.networkConnectionLost {}
        try check(second.cursor > 0 && second.articles.count < first.articles.count, "First page saved before interruption")
        try await Replication.run(store: second, transport: remote, connection: connection)
        try check(first.articles.count == second.articles.count && second.article(id)?.position.block == 7,
                  "Resume pages and restore position on a second device")
        try check(second.preferences.goal == 25 && second.article(id)?.state.favorite == true &&
                  second.annotations(for: id).first?.value.note == "Worth revisiting", "Replicate preferences, favorite and note")

        try second.recordInterval(span(id, start + 60, start + 165), id: UUID())
        try await Replication.run(store: second, transport: remote, connection: connection)
        try await Replication.run(store: first, transport: remote, connection: connection)
        try check(close(first.statistics().lifetime, 165) && first.statistics().xp == second.statistics().xp,
                  "Cross-device overlapping time converges")

        var modified = original
        modified.title = "Before upload"
        first.update(id, article: modified)
        remote.onPush = {
            modified.title = "Edited during upload"
            first.update(id, article: modified)
        }
        try await Replication.run(store: first, transport: remote, connection: connection)
        try check(first.hasPending && first.article(id)?.article.title == "Edited during upload", "Upload cannot clear newer local edit")
        try await Replication.run(store: first, transport: remote, connection: connection)
        try await Replication.run(store: second, transport: remote, connection: connection)
        try check(second.article(id)?.article.title == "Edited during upload", "Later edit converges")

        first.deleteArticle(id)
        modified.title = "Edited while offline"
        second.update(id, article: modified)
        try await Replication.run(store: first, transport: remote, connection: connection)
        try await Replication.run(store: second, transport: remote, connection: connection)
        try check(second.article(id) == nil && second.annotations(for: id).isEmpty, "Tombstone wins even against a newer stale write")
        try check(close(second.statistics().lifetime, 165), "Deleting an article retains reading history")

        let recovered = try open(folder.appending(path: "reinstalled.store"))
        try await Replication.run(store: recovered, transport: remote, connection: connection)
        try check(recovered.article(id) == nil && close(recovered.statistics().lifetime, 165), "Fresh install restores history and tombstones")
        let reimported = try recovered.add(original)
        try check(!reimported.existing && reimported.id != id && recovered.existingArticleID(for: alias) == reimported.id,
                  "Intentional re-import creates a new copy")
        do {
            try first.bind(account: "another account")
            throw CheckFailure(label: "Unexpected reassociation")
        } catch SyncError.differentAccount {}
    }

    static func testImport() async throws {
        let article = try ArticleImporter.text("  First line\n\nMain text. ", title: "", url: nil)
        try check(article.title == "First line" && article.text.hasSuffix("Main text."), "Pasted text title and body")
        let parsed = try await HTMLExtractor().parse("""
          <html><head><meta property="og:title" content="An article"><meta name="author" content="A Writer">
          <meta property="og:image" content="/cover.jpg"><script>alert('never executes')</script></head>
          <body><nav>Menu to somewhere</nav><article><h1>An article</h1>
          <p>This is some example prose that can be saved for the reader without preserving irrelevant navigation content.</p>
          <p>A second paragraph makes the structure visible in the stored article.</p></article></body></html>
          """, social: false)
        try check(parsed["title"] as? String == "An article" && parsed["author"] as? String == "A Writer" &&
                  parsed["cover"] as? String == "/cover.jpg", "HTML metadata extracted")
        let text = parsed["text"] as? String ?? ""
        try check(text.contains("A second paragraph") && !text.contains("Menu") && !text.contains("never executes"), "Page chrome and scripts are removed")
        let legacy = try await HTMLExtractor().parse("""
          <title>A legacy essay</title><table><tr>
          <td><a href="/">Home</a><br><br><a href="/essays">Essays</a><br><br></td>
          <td><font>July 2023<br><br>
          The first paragraph is ordinary text with <em>inline emphasis</em> and source wrapping
          inside the same paragraph.<br> <br>
          The second paragraph continues the essay. It is long enough to be content rather than a menu.
          <br><br>End of essay.</font></td>
          </tr></table>
          """, social: false)
        let legacyText = legacy["text"] as? String ?? ""
        try check(legacy["title"] as? String == "A legacy essay" &&
                  legacyText.components(separatedBy: "\n\n").count == 4 &&
                  legacyText.contains("inline emphasis and source wrapping inside") &&
                  legacyText.hasSuffix("End of essay.") && !legacyText.contains("Home"),
                  "Legacy table layouts keep paragraphs while excluding the navigation cell")
        let limited = try await HTMLExtractor().parse("""
          <script type="application/ld+json">{"@graph":[{"isAccessibleForFree":false}]}</script>
          <article><p>A paid article body.</p></article>
          """, social: false)
        try check(limited["limited"] as? Bool == true, "Declared paywall respected")
        let social = try await HTMLExtractor().parse("<title>Sign in to continue</title>", social: true)
        try check(social["limited"] as? Bool == true, "X login wall falls back to paste")
    }

    static func testYouTubeFormatting() throws {
        let watch = URL(string: "https://www.youtube.com/watch?v=ZgpMtombn9A&t=37")!
        let short = URL(string: "https://youtu.be/ZgpMtombn9A?si=test")!
        try check(ArticleIdentity.key(url: watch, text: "") == ArticleIdentity.key(url: short, text: ""),
                  "Watch and share links identify the same YouTube article")
        try check(YouTubeVideo(URL(string: "https://youtube.com.example.net/watch?v=ZgpMtombn9A")!) == nil &&
                  YouTubeVideo(URL(string: "https://www.youtube.com/watch?v=wrong")!) == nil,
                  "YouTube matching checks the host and video ID")
        let words = String(repeating: "speech ", count: 75) + "ends."
        let text = YouTubeTranscript.articleText([
            .init(text: words, seconds: 0),
            .init(text: "Another thought begins.\nIt stays with this paragraph.", seconds: 15)
        ])
        try check(text.hasSuffix("ends.\n\nAnother thought begins. It stays with this paragraph."),
                  "Captions are joined into readable paragraphs at sentence boundaries")
        try check(YouTubeTranscript.timestamp("1:02:03") == 3723 && YouTubeTranscript.timestamp("0:80") == nil &&
                  YouTubeTranscript.pastedArticleText("0:00\nThe first line.\n0:05 The next line.") ==
                      "The first line. The next line.",
                  "Pasted YouTube transcripts lose their cue timestamps")
    }

    static func testXImportAndRepair() throws {
        let url = URL(string: "https://x.com/sample/status/1234?s=20")!
        let endpoint = XPostImport.endpoint(for: url)
        try check(endpoint?.absoluteString == "https://xtracticle.com/api/markdown/1234?format=text&thread=1&front_matter=1",
                  "Xtracticle receives the public post ID without the link’s tracking parameters")
        try check(XPostImport.endpoint(for: URL(string: "https://x.com.example.net/sample/status/1234")!) == nil &&
                  XPostImport.endpoint(for: URL(string: "https://x.com/i/article/1234")!) == nil,
                  "Unrelated hosts and standalone article IDs do not use the post API")
        let response = """
            ---
            title: "A public article"
            author: "An Author (@sample)"
            ---

            A public article

            Author: An Author (@sample)
            Date: November 27, 2026
            Source: https://x.com/sample/status/1234

            ----------------------------------------

            [Image: https://pbs.twimg.com/media/test.jpg]

            This is the article text.

            A second paragraph.
            """
        let article = try XPostImport.parse(response, source: url)
        try check(article.title == "A public article" && article.author == "An Author (@sample)" &&
                  article.text == "This is the article text.\n\nA second paragraph." &&
                  article.cover?.host == "pbs.twimg.com" && article.url == url, "Read API document and strip the export header")
        do {
            _ = try XPostImport.parse("---\ntitle: \"Shell\"\n---\n\nArticle\n\nConversation", source: url)
            throw CheckFailure(label: "Expected X page chrome to be rejected")
        } catch ImportError.xUnavailable {}

        let schema = Schema([StoredRecord.self])
        let config = ModelConfiguration("Repair test", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let library = try Library(container: ModelContainer(for: schema, configurations: config))
        let old = Article(title: "X page title", text: "Article\n\nConversation", url: url,
                          category: "Research", tags: ["AI"])
        let id = try library.add(old).id
        library.setState(id, ArticleState(favorite: true))
        library.setPosition(id, Position(block: 2, offset: 0.4, fraction: 0.5))
        library.addAnnotation(Annotation(articleID: id, quote: "", note: "Keep this"))
        let repaired = try library.repairImport(id, replacing: old, with: article)
        let saved = library.article(id)
        try check(repaired && saved?.article.text == article.text && saved?.position == Position() &&
                  saved?.state.favorite == true && saved?.article.category == old.category &&
                  saved?.article.tags == old.tags && saved?.article.added == old.added &&
                  library.annotations(for: id).first?.value.note == "Keep this" && library.articles.count == 1,
                  "Repair updates the existing entry, preserves its organization and starts the real text at the top")
        let stale = try library.repairImport(id, replacing: old, with: article)
        try check(!stale, "A stale repair cannot overwrite the current entry")
    }

    static func testReader(article liveArticle: Article? = nil) async throws {
        let schema = Schema([StoredRecord.self])
        let config = ModelConfiguration("Reader test", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let library = try Library(container: ModelContainer(for: schema, configurations: config),
                                  deviceID: UUID().uuidString.lowercased())
        let article = Article(title: "Offline reader test", text: (1...22).map {
            "Paragraph \($0) · Readable words saved as local content. " + String(repeating: "Testing scroll position. ", count: 15)
        }.joined(separator: "\n\n") + "\n\n<script>window.hostile = true</script>")
        let restore = Position(block: 8, offset: 0.25, fraction: 0.4, character: 100)
        let saved: (id: String, existing: Bool)
        if let liveArticle {
            let shell = Article(title: "X page shell", text: "Article\n\nConversation", url: liveArticle.url)
            saved = try library.add(shell)
            let repaired = try library.repairImport(saved.id, replacing: shell, with: liveArticle)
            try check(repaired && library.articles.count == 1, "The live article repairs the saved shell in place")
        } else {
            saved = try library.add(article)
            library.setPosition(saved.id, restore)
            library.addAnnotation(Annotation(articleID: saved.id, quote: "Paragraph 8", note: "", block: 8, start: 0, end: 11))
        }
        let tracker = ReadingTracker(articleID: saved.id, library: library)
        var ready = false
        var positions: [Position] = []
        var selection: ReaderSelection?
        var readingTaps = 0
        var pointerInText: [Bool] = []
        let host = ReaderWeb(entry: library.article(saved.id)!, preferences: library.preferences,
                             annotations: library.annotations(for: saved.id), ready: {
            ready = $0
            tracker.setReady($0)
        }, position: { positions.append($0) }, selection: { selection = $0 }, interaction: { tracker.interact() },
           readingTap: { readingTaps += 1 }, readingTextHover: { pointerInText.append($0) })
        let coordinator = host.makeCoordinator()
        let web = host.makeWeb(coordinator)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = web
        window.center()
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        host.update(web, coordinator: coordinator)
        defer {
            tracker.setVisible(false)
            ReaderWeb.dismantle(web)
            window.orderOut(nil)
        }
        for _ in 0..<40 {
            if ready { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try check(ready, "Reader becomes ready after WebKit renders offline content")
        if let liveArticle {
            let rendered = try await web.callAsyncJavaScript("""
                return { title: document.querySelector('h1').textContent,
                         words: Array.from(document.querySelectorAll('main p')).map(p => p.textContent).join(' ').split(/\\s+/).length,
                         cover: document.querySelector('main img')?.complete };
                """, arguments: [:], in: nil, contentWorld: .defaultClient) as? [String: Any]
            try check(rendered?["title"] as? String == liveArticle.title && (rendered?["words"] as? Int ?? 0) > 800 &&
                      rendered?["cover"] as? Bool == true, "Mac WebKit displays the live X article body and cover")
            return
        }
        let render = try await web.callAsyncJavaScript("""
            return { title: document.querySelector('h1')?.textContent, marker: document.querySelector('mark')?.textContent,
                     escaped: document.querySelector('main').textContent.includes('<script>'), y: scrollY,
                     target: document.getElementById('b8').offsetTop };
            """, arguments: [:], in: nil, contentWorld: .defaultClient) as? [String: Any]
        try check(render?["title"] as? String == article.title && render?["marker"] as? String == "Paragraph 8" &&
                  render?["escaped"] as? Bool == true, "Reader renders escaped article and a saved highlight")
        let y = render?["y"] as? Double ?? 0
        let target = render?["target"] as? Double ?? .infinity
        try check(y >= target - 20 && y < target + 260, "Reader restores a saved position inside the expected paragraph")
        try await Task.sleep(for: .milliseconds(250))
        let movement = try await web.callAsyncJavaScript("""
            const before = scrollY;
            window.scrollBy(0, 500);
            window.dispatchEvent(new Event('scroll'));
            return scrollY - before;
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try check((movement as? Double ?? 0) > 300, "Reader scrolls through offline content")
        for _ in 0..<20 {
            if !positions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try check(positions.last?.character != nil && (positions.last?.block ?? 0) >= 8, "Scroll bridge returns a portable text anchor")

        _ = try await web.callAsyncJavaScript("""
            const range = document.createRange(), selection = getSelection();
            const eighth = document.getElementById('b8'), ninth = document.getElementById('b9');
            range.setStart(eighth.lastChild, eighth.lastChild.length - 12);
            range.setEnd(ninth.firstChild, 11);
            selection.removeAllRanges();
            selection.addRange(range);
            document.dispatchEvent(new Event('selectionchange'));
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        for _ in 0..<20 {
            if selection?.spans.count == 2 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try check(selection?.spans.map(\.block) == [8, 9], "A multi-paragraph selection produces one anchor per paragraph")

        _ = try await web.callAsyncJavaScript("""
            window.testTouch = (type, id, x = 40) => document.body.dispatchEvent(new PointerEvent(type, {
                bubbles: true, pointerType: 'touch', pointerId: id, isPrimary: true, clientX: x, clientY: 40
            }));
            testTouch('pointerdown', 1); testTouch('pointerup', 1);
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await Task.sleep(for: .milliseconds(400))
        try check(readingTaps == 0, "Tapping while text is selected leaves the reader controls alone")
        _ = try await web.callAsyncJavaScript("""
            getSelection().removeAllRanges();
            testTouch('pointerdown', 2); testTouch('pointermove', 2, 65); testTouch('pointerup', 2, 65);
            testTouch('pointerdown', 3); testTouch('pointerup', 3);
            testTouch('pointerdown', 4); testTouch('pointerup', 4);
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        try await Task.sleep(for: .milliseconds(400))
        try check(readingTaps == 0, "Drag and double tap do not toggle full-screen reading")
        _ = try await web.callAsyncJavaScript(
            "testTouch('pointerdown', 5); testTouch('pointerup', 5);",
            arguments: [:], in: nil, contentWorld: .defaultClient
        )
        for _ in 0..<12 {
            if readingTaps > 0 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try check(readingTaps == 1, "A single tap toggles the reader controls once")

        _ = try await web.callAsyncJavaScript("""
            const article = document.querySelector('article').getBoundingClientRect();
            const move = x => document.body.dispatchEvent(new PointerEvent('pointermove', {
                bubbles: true, pointerType: 'mouse', clientX: x, clientY: innerHeight / 2
            }));
            move(article.left + 20);
            move(article.left + 30);
            move(article.left - 10);
            move(article.left + 20);
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        for _ in 0..<20 {
            if pointerInText.count >= 3 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try check(pointerInText == [true, false, true], "The reader reports each crossing of the article text boundary once")

        tracker.setVisible(true)
        try await Task.sleep(for: .milliseconds(710))
        tracker.setVisible(false)
        let first = library.statistics().lifetime
        try check(first >= 0.65 && first < 1.6, "Foreground elapsed time is persisted on pause")
        try await Task.sleep(for: .milliseconds(170))
        tracker.tick()
        try check(close(library.statistics().lifetime, first), "Reader accrues no time while inactive")
        tracker.setVisible(true)
        try await Task.sleep(for: .milliseconds(210))
        tracker.setVisible(false)
        try check(library.intervals.count == 2 && library.statistics().lifetime >= first + 0.17, "Focus regain resumes with a distinct session")
    }

    private static func open(_ path: URL) throws -> Library {
        let schema = Schema([StoredRecord.self])
        let config = ModelConfiguration("Test", schema: schema, url: path, cloudKitDatabase: .none)
        return try Library(container: ModelContainer(for: schema, configurations: config), deviceID: UUID().uuidString.lowercased())
    }

    private static func span(_ id: String, _ start: Date, _ end: Date) -> ReadingInterval {
        ReadingInterval(articleID: id, sessionID: UUID(), start: start, end: end)
    }

    private static func UTC(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private static func makeConnection() throws -> Connection {
        Connection(project: try Project(url: "https://intellect-tests.supabase.co", key: "sb_publishable_test_key"),
                   auth: Auth(access_token: "test-token", refresh_token: "refresh-token", expires_at: nil,
                              user: Auth.User(id: "00000000-0000-0000-0000-000000000001")))
    }
}

@MainActor final class FakeTransport: SyncTransport {
    var rows: [String: RemoteRow] = [:]
    var revision: Int64 = 0
    var dropAfterCommit = false
    var failPullAfterPage = false
    var onPush: (() -> Void)?

    func push(_ records: [Record], connection: Connection) async throws {
        for record in records {
            if let prior = rows[record.key], !record.wins(over: prior.record) { continue }
            revision += 1
            rows[record.key] = RemoteRow(revision: revision, record: record)
        }
        if let action = onPush {
            onPush = nil
            action()
        }
        if dropAfterCommit {
            dropAfterCommit = false
            throw URLError(.networkConnectionLost)
        }
    }

    func pull(after cursor: Int64, limit: Int, connection: Connection) async throws -> [RemoteRow] {
        if failPullAfterPage && cursor != 0 {
            failPullAfterPage = false
            throw URLError(.networkConnectionLost)
        }
        return Array(rows.values.filter { $0.revision > cursor }.sorted { $0.revision < $1.revision }.prefix(limit))
    }
}
