import SwiftUI
import WebKit
#if os(macOS)
import AppKit
#endif

struct ReaderSelection: Equatable {
    let quote: String
    let spans: [HighlightSpan]
}

struct ReaderWeb {
    let entry: LibraryArticle
    let preferences: Preferences
    let annotations: [LibraryAnnotation]
    var extendsIntoSafeArea = false
    var cursorHidingEnabled = true
    let ready: (Bool) -> Void
    let position: (Position) -> Void
    let selection: (ReaderSelection?) -> Void
    let interaction: () -> Void
    var readingTap: (() -> Void)? = nil
    var readingTextHover: ((Bool) -> Void)? = nil

    @MainActor func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor func makeWeb(_ coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let bridge = configuration.userContentController
        bridge.add(coordinator, contentWorld: .defaultClient, name: "intellect")
        bridge.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentEnd,
                                         forMainFrameOnly: true, in: .defaultClient))
        #if os(macOS)
        let web = MacReaderWebView(frame: .zero, configuration: configuration)
        #else
        let web = WKWebView(frame: .zero, configuration: configuration)
        #endif
        web.navigationDelegate = coordinator
        #if os(iOS)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        #endif
        return web
    }

    @MainActor func update(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.parent = self
        #if os(macOS)
        (web as? MacReaderWebView)?.cursorHidingEnabled = cursorHidingEnabled
        #endif
        #if os(iOS)
        let insetBehavior: UIScrollView.ContentInsetAdjustmentBehavior = extendsIntoSafeArea ? .never : .automatic
        if web.scrollView.contentInsetAdjustmentBehavior != insetBehavior {
            web.scrollView.contentInsetAdjustmentBehavior = insetBehavior
        }
        #endif
        let content = Content(article: entry.article, preferences: preferences, annotations: annotations.map(\.value))
        guard coordinator.content != content else { return }
        let sameText = coordinator.content?.article.text == entry.article.text
        coordinator.content = content
        coordinator.restore = sameText ? (coordinator.currentPosition ?? entry.position) : entry.position
        coordinator.currentPosition = coordinator.restore
        if let rgb = UInt32(preferences.theme.colors.paper.dropFirst(), radix: 16) {
            let red = CGFloat((rgb >> 16) & 0xff) / 255
            let green = CGFloat((rgb >> 8) & 0xff) / 255
            let blue = CGFloat(rgb & 0xff) / 255
            #if os(macOS)
            web.underPageBackgroundColor = NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
            #else
            web.underPageBackgroundColor = UIColor(red: red, green: green, blue: blue, alpha: 1)
            #endif
        }
        coordinator.navigation = web.loadHTMLString(Self.html(content), baseURL: nil)
    }

    @MainActor static func dismantle(_ web: WKWebView) {
        #if os(macOS)
        (web as? MacReaderWebView)?.stopCursorTracking()
        #endif
        web.stopLoading()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "intellect", contentWorld: .defaultClient)
        web.navigationDelegate = nil
    }

    struct Content: Equatable {
        let article: Article
        let preferences: Preferences
        let annotations: [Annotation]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.article == rhs.article && lhs.annotations == rhs.annotations &&
            lhs.preferences.theme == rhs.preferences.theme && lhs.preferences.fontSize == rhs.preferences.fontSize &&
            lhs.preferences.width == rhs.preferences.width && lhs.preferences.lineSpacing == rhs.preferences.lineSpacing
        }
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: ReaderWeb
        var content: Content?
        var restore = Position()
        var currentPosition: Position?
        var navigation: WKNavigation?
        var initialized = false
        var failed = false
        init(_ parent: ReaderWeb) { self.parent = parent }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            guard self.navigation === navigation else { return }
            initialized = false
            failed = false
            parent.ready(false)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard self.navigation === navigation else { return }
            let position = restore
            webView.callAsyncJavaScript("window.intellectRestore(block, offset, character);", arguments: [
                "block": position.block, "offset": position.offset, "character": position.character ?? -1
            ], in: nil, in: .defaultClient) { [weak self] result in
                guard let self, self.navigation === navigation, !self.failed else { return }
                if case .success = result {
                    self.initialized = true
                    self.parent.ready(true)
                } else {
                    self.parent.ready(false)
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            didFail(navigation)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            didFail(navigation)
        }

        private func didFail(_ navigation: WKNavigation?) {
            guard self.navigation === navigation else { return }
            initialized = false
            failed = true
            parent.ready(false)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            didFail(navigation)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .other && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard initialized, let data = message.body as? [String: Any] else { return }
            switch data["type"] as? String {
            case "scroll":
                guard let block = data["block"] as? Int, let offset = data["offset"] as? Double,
                      let fraction = data["fraction"] as? Double else { return }
                let next = Position(block: max(0, block), offset: min(1, max(0, offset)),
                                    fraction: min(1, max(0, fraction)), character: data["character"] as? Int)
                currentPosition = next
                parent.position(next)
                parent.interaction()
            case "activity":
                parent.interaction()
            case "readingTap":
                parent.readingTap?()
            case "readingTextHover":
                if let inside = data["inside"] as? Bool { parent.readingTextHover?(inside) }
            case "selection":
                let quote = data["quote"] as? String ?? ""
                let spans = (data["spans"] as? [[String: Any]] ?? []).compactMap { value -> HighlightSpan? in
                    guard let block = value["block"] as? Int, let start = value["start"] as? Int,
                          let end = value["end"] as? Int, let quote = value["quote"] as? String else { return nil }
                    return HighlightSpan(block: block, start: start, end: end, quote: quote)
                }
                parent.selection(quote.isEmpty ? nil : ReaderSelection(quote: quote, spans: spans))
            default: break
            }
        }
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func marked(_ text: String, block: Int, annotations: [Annotation]) -> String {
        let value = text as NSString
        let spans = annotations.flatMap { item -> [HighlightSpan] in
            if let spans = item.spans { return spans }
            if let block = item.block, let start = item.start, let end = item.end {
                return [HighlightSpan(block: block, start: start, end: end, quote: item.quote)]
            }
            return []
        }
        let ranges = spans.compactMap { span -> NSRange? in
            guard span.block == block, span.start >= 0, span.end > span.start, span.end <= value.length else { return nil }
            let range = NSRange(location: span.start, length: span.end - span.start)
            return value.substring(with: range) == span.quote ? range : nil
        }.sorted { $0.location < $1.location }
        var merged: [NSRange] = []
        for range in ranges {
            if let last = merged.last, range.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else { merged.append(range) }
        }
        var output = ""
        var cursor = 0
        for range in merged {
            output += escape(value.substring(with: NSRange(location: cursor, length: range.location - cursor)))
            output += "<mark>" + escape(value.substring(with: range)) + "</mark>"
            cursor = NSMaxRange(range)
        }
        return output + escape(value.substring(from: cursor))
    }

    private static func html(_ content: Content) -> String {
        let article = content.article
        let prefs = content.preferences
        let theme = prefs.theme.colors
        let normalized = article.text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let text = normalized.split(separator: "\n").enumerated().map { index, line in
            "<p id=\"b\(index + 1)\">\(marked(String(line), block: index + 1, annotations: content.annotations))</p>"
        }.joined()
        let cover = article.coverData.map { "<img alt=\"\" src=\"data:image/jpeg;base64,\($0.base64EncodedString())\">" } ?? ""
        let byline = [article.author, article.url?.host ?? "", "\(article.minutes) min read"].filter { !$0.isEmpty }
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        #if os(macOS)
        let sidePadding = "48px"
        #else
        let sidePadding = "clamp(22px,6vw,48px)"
        #endif
        return #"""
        <!doctype html><html lang="\#(escape(language))"><head>
        <meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
        <style>
          :root { color-scheme: \#(prefs.theme == .dark ? "dark" : "light"); }
          html { background: \#(theme.paper); color: \#(theme.ink); overflow-wrap: anywhere; }
          body { margin: 0; font-family: ui-serif, Georgia, serif; font-size: \#(prefs.fontSize)px;
                 line-height: \#(prefs.lineSpacing); }
          main { max-width: \#(prefs.width)px; margin: auto; padding: clamp(28px,8vw,80px) \#(sidePadding) 26vh; }
          h1 { font-weight: 650; font-size: clamp(2.1em, 6vw, 3em); line-height: 1.13; letter-spacing: -.035em; margin: 0 0 .35em; }
          .byline { font: 500 13px/1.6 -apple-system, sans-serif; opacity: .75; margin: 0 0 34px; }
          p { white-space: pre-wrap; margin: 0 0 1.15em; }
          img { display: block; width: 100%; max-height: 370px; object-fit: cover; border-radius: 12px; margin: 0 0 1.5em; }
          mark { color: inherit; background: \#(theme.highlight); border-radius: .15em; }
        </style></head><body><main><article>
        <header id="b0"><h1>\#(escape(article.title))</h1><div class="byline">\#(escape(byline.joined(separator: "  ·  ")))</div>\#(cover)</header>
        \#(text)
        </article></main></body></html>
        """#
    }

    private static let script = #"""
    (() => {
      const bridge = window.webkit.messageHandlers.intellect;
      const blocks = Array.from(document.querySelectorAll('[id^=b]'));
      let enabled = false, queued = false, lastActivity = 0, restoredY = null;
      const lineAt = (block, index) => {
        const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT);
        let node;
        while ((node = walker.nextNode())) {
          if (index < node.length) {
            const range = document.createRange();
            range.setStart(node, index);
            range.setEnd(node, index + 1);
            return range.getBoundingClientRect().top + scrollY;
          }
          index -= node.length;
        }
        return null;
      };
      const characterAtTop = (block, top) => {
        if (!block.matches('p') || top < block.offsetTop) return 0;
        let low = 0, high = Math.max(0, block.textContent.length - 1);
        // Find the first character on the visible line. Text offsets survive width changes.
        while (low < high) {
          const mid = Math.floor((low + high) / 2);
          if ((lineAt(block, mid) ?? top) < top - 1) low = mid + 1;
          else high = mid;
        }
        return low;
      };
      window.intellectRestore = (index, offset, character) => {
        if (index > 0 || offset > 0) {
          const item = blocks[Math.min(blocks.length - 1, Math.max(index, 0))];
          const top = item.matches('p') && character >= 0 ? lineAt(item, character) : null;
          window.scrollTo(0, (top ?? (item.offsetTop + offset * item.offsetHeight)) - 14);
        }
        restoredY = scrollY;
        enabled = true;
      };
      addEventListener('scroll', () => {
        if (!enabled || queued || (restoredY !== null && Math.abs(scrollY - restoredY) < 1)) return;
        restoredY = null;
        queued = true;
        setTimeout(() => {
          queued = false;
          const top = scrollY + 14;
          let low = 0, high = blocks.length - 1;
          while (low < high) {
            const mid = Math.floor((low + high + 1) / 2);
            if (blocks[mid].offsetTop <= top) low = mid;
            else high = mid - 1;
          }
          const block = blocks[low];
          const max = document.documentElement.scrollHeight - innerHeight;
          const offset = scrollY <= 0 ? 0 : (top - block.offsetTop) / Math.max(1, block.offsetHeight);
          const character = characterAtTop(block, top - parseFloat(getComputedStyle(block).lineHeight) * 0.55);
          bridge.postMessage({type: 'scroll', block: low, offset, character, fraction: max > 0 ? scrollY / max : 0});
        }, 35);
      }, {passive:true});
      const activity = () => {
        if (enabled && Date.now() - lastActivity > 1000) {
          lastActivity = Date.now();
          bridge.postMessage({type:'activity'});
        }
      };
      const notifySelection = () => {
        const selection = getSelection();
        const quote = selection?.toString().slice(0, 5000) || '';
        const range = selection?.rangeCount ? selection.getRangeAt(0) : null;
        const parent = node => (node?.nodeType === Node.ELEMENT_NODE ? node : node?.parentElement)?.closest('p[id]');
        const first = parent(range?.startContainer);
        const last = parent(range?.endContainer);
        const spans = [];
        if (quote && first && last && selection.toString().length === quote.length) {
          const start = Number(first.id.slice(1)), end = Number(last.id.slice(1));
          for (const item of blocks.slice(start, end + 1)) {
            const partial = document.createRange();
            partial.selectNodeContents(item);
            if (item === first) partial.setStart(range.startContainer, range.startOffset);
            if (item === last) partial.setEnd(range.endContainer, range.endOffset);
            const quote = partial.toString();
            if (!quote) continue;
            const prefix = document.createRange();
            prefix.selectNodeContents(item);
            prefix.setEnd(partial.startContainer, partial.startOffset);
            const start = prefix.toString().length;
            spans.push({block: Number(item.id.slice(1)), start, end: start + quote.length, quote});
          }
        }
        bridge.postMessage({type:'selection', quote, spans});
      };
      addEventListener('pointerdown', activity);
      // Only a short, stationary single touch toggles the reader controls.
      let touch = null, tapTimer = null;
      addEventListener('pointerdown', event => {
        if (event.pointerType !== 'touch') return;
        const previousTap = tapTimer !== null;
        clearTimeout(tapTimer);
        tapTimer = null;
        touch = null;
        if (!enabled || previousTap || !event.isPrimary || getSelection()?.isCollapsed === false ||
            event.target.closest?.('a,button,input,textarea,select,[role=button]')) return;
        touch = { id: event.pointerId, x: event.clientX, y: event.clientY, time: performance.now() };
      }, {passive:true});
      addEventListener('pointermove', event => {
        if (touch?.id === event.pointerId && Math.hypot(event.clientX - touch.x, event.clientY - touch.y) > 10) {
          touch = null;
        }
      }, {passive:true});
      addEventListener('pointercancel', () => { touch = null; }, {passive:true});
      addEventListener('pointerup', event => {
        if (touch?.id !== event.pointerId) return;
        const tap = touch;
        touch = null;
        if (performance.now() - tap.time > 360 || Math.hypot(event.clientX - tap.x, event.clientY - tap.y) > 10) return;
        tapTimer = setTimeout(() => {
          tapTimer = null;
          if (getSelection()?.isCollapsed !== false) bridge.postMessage({type:'readingTap'});
        }, 280);
      }, {passive:true});
      addEventListener('wheel', activity, {passive:true});
      addEventListener('keydown', activity);
      const article = document.querySelector('article');
      let mouse = null, insideText = null;
      const reportTextHover = () => {
        if (!enabled) return;
        const bounds = article.getBoundingClientRect();
        const inside = mouse !== null && mouse.x >= bounds.left && mouse.x < bounds.right &&
          mouse.y >= bounds.top && mouse.y < bounds.bottom;
        if (inside === insideText) return;
        insideText = inside;
        bridge.postMessage({type:'readingTextHover', inside});
      };
      addEventListener('pointermove', event => {
        if (event.pointerType !== 'mouse' || event.buttons) return;
        mouse = {x: event.clientX, y: event.clientY};
        reportTextHover();
      }, {passive:true});
      document.documentElement.addEventListener('pointerleave', event => {
        if (event.pointerType !== 'mouse') return;
        mouse = null;
        reportTextHover();
      });
      addEventListener('scroll', () => { if (mouse !== null) reportTextHover(); }, {passive:true});
      addEventListener('resize', () => { if (mouse !== null) reportTextHover(); });
      document.addEventListener('selectionchange', notifySelection);
    })();
    """#
}

#if os(macOS)
private final class MacReaderWebView: WKWebView {
    var cursorHidingEnabled = true {
        didSet {
            if !cursorHidingEnabled { resetCursorIdle() }
        }
    }

    private var trackingTask: Task<Void, Never>?
    private var activityMonitor: Any?
    private var lastMouseLocation: NSPoint?
    private var lastActivity = ContinuousClock.now
    private var cursorHidden = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopCursorTracking()
        guard window != nil else { return }

        activityMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved, .mouseExited, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel, .keyDown
        ]) { [weak self] event in
            self?.resetCursorIdle()
            return event
        }
        trackingTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.updateCursorIdle()
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
    }

    func stopCursorTracking() {
        trackingTask?.cancel()
        trackingTask = nil
        if let activityMonitor { NSEvent.removeMonitor(activityMonitor) }
        activityMonitor = nil
        lastMouseLocation = nil
        resetCursorIdle()
    }

    private func updateCursorIdle() {
        guard cursorHidingEnabled, NSApp.isActive, let window, window.isKeyWindow,
              NSEvent.pressedMouseButtons == 0,
              bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else {
            lastMouseLocation = nil
            resetCursorIdle()
            return
        }
        let location = NSEvent.mouseLocation
        if lastMouseLocation != location {
            lastMouseLocation = location
            resetCursorIdle()
        } else if !cursorHidden, ContinuousClock.now - lastActivity >= .seconds(5) {
            NSCursor.hide()
            cursorHidden = true
        }
    }

    private func resetCursorIdle() {
        lastActivity = .now
        if cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
    }
}

extension ReaderWeb: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeWeb(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) { update(view, coordinator: context.coordinator) }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view) }
}
#else
extension ReaderWeb: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWeb(context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) { update(view, coordinator: context.coordinator) }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view) }
}
#endif
