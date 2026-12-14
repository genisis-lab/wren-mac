import AppKit
import SwiftUI
import WebKit
import WrenKit

/// An HTML message body, locked down: no scripts, no cookies or storage, nothing from the web unless you ask,
/// and links open in your browser. Inline images (cid:) come from Wren. It's as tall as its content.
/// As on the web: designed mail keeps the white page it was made for and other mail takes the app's colours (dark in
/// dark mode, see `Look`); mail wider than the reader shrinks to fit, or scrolls sideways; quotes marked by
/// `Quotes.mark` fold until shown; and hovering a link shows where it really goes. The only scripts are Wren's own,
/// in the app's own script world.
struct MessageWebView: NSViewRepresentable {
    /// How the message is coloured: on the white paper it was made for, or in the app's own light or dark colours.
    enum Look: String {
        case paper, light, dark
    }

    let html: String
    let allowRemote: Bool
    /// Non-nil on servers with a proxy, even if this email has no signed pictures.
    var proxy: RemotePictures.Proxy? = nil
    let inline: [BodyPart]
    let download: @MainActor (BodyPart) async throws -> Data
    /// The email shown, so what's selected in it can be quoted in a reply (see `ReaderSelection`).
    var emailId: String? = nil
    let openLink: (URL) -> Void
    @Binding var height: CGFloat
    /// Text size in the reader (View → Bigger and Smaller), 1 for as sent.
    var zoom: CGFloat = 1
    /// Words to mark (Find), which of the matches is current, and where to say how many there are and where the
    /// current one is (from the top of the message).
    var find = ""
    var findCurrent: Int? = nil
    var onFound: ((_ count: Int, _ currentY: CGFloat?) -> Void)? = nil
    var look: Look = .paper
    /// Whether the quotes `Quotes.mark` marked show ("•••").
    var showQuotes = false
    /// What Settings → Fonts & Colors adds to the page: its default fonts, and the colours of quote levels (after
    /// the look's own). The page loads again when either changes.
    var fontCSS = ""
    var quoteCSS = ""
    /// A link whose text names another site, to check before it opens: the site its text names, and where it goes.
    var checkLink: ((_ shows: String, _ url: URL) -> Void)? = nil

    /// The folded quotes show when asked, and while Find looks (it finds words in them too).
    var quotesShown: Bool { showQuotes || !find.isEmpty }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MessageWKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(context.coordinator, forURLScheme: "cid")
        config.setURLSchemeHandler(context.coordinator, forURLScheme: "wren-image")
        // The message's scripts are off; these run in the app's own script world: they colour ordinary mail for dark
        // mode, fit the message to the reader and report its height, mark what Find looks for, and handle links.
        for source in [Self.darkScript, Self.fitScript, Self.findScript, Self.linkScript, Self.selectionScript] {
            config.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "height")
        config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "link")
        config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "selection")
        let view = MessageWKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.pageZoom = zoom
        context.coordinator.load(into: view)
        return view
    }

    func updateNSView(_ view: MessageWKWebView, context: Context) {
        context.coordinator.parent = self
        if view.pageZoom != zoom {
            view.pageZoom = zoom
            context.coordinator.resized()
        }
        context.coordinator.load(into: view)
        context.coordinator.quotesIfChanged(in: view)
        context.coordinator.findIfChanged(in: view)
    }

    /// Dark mode for ordinary mail, as on the web (adaptForDark): text colours meant for white paper (near-black,
    /// dark grey, dark link blue) become light, and white highlight boxes from pasted text go away; colours that
    /// read well on dark already (a red warning, say) stay. Only when Wren's own page is set to dark.
    private static let darkScript = #"""
    (() => {
      if (document.documentElement.getAttribute('data-wren-look') !== 'dark' || !document.body) return;
      const rgb = (v) => {
        const m = /rgba?\(\s*([\d.]+)[,\s]+([\d.]+)[,\s]+([\d.]+)(?:[,\s/]+([\d.]+))?/.exec(v);
        return m ? [Number(m[1]), Number(m[2]), Number(m[3]), m[4] === undefined ? 1 : Number(m[4])] : null;
      };
      const channel = (c) => { const s = c / 255; return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4; };
      const luminance = ([r, g, b]) => 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b);
      for (const el of document.body.querySelectorAll('*')) {
        if (!el.style) continue;
        const cs = getComputedStyle(el);
        const fg = rgb(cs.color);
        if (fg && luminance(fg) < 0.18) el.style.setProperty('color', el.closest('a') ? '\#(DarkMail.link)' : '\#(DarkMail.text)', 'important');
        const bg = rgb(cs.backgroundColor);
        if (bg && bg[3] > 0 && luminance(bg) > 0.7) el.style.setProperty('background-color', 'transparent', 'important');
      }
    })();
    """#

    /// Fits the message to the reader and reports its height, as on the web: a fixed-width layout wider than the
    /// reader (a 600–700px newsletter) shrinks to fit; overflow that grows with the width isn't cured by shrinking,
    /// so that scrolls sideways instead. Measured again as the message, the window, pictures and fonts change.
    private static let fitScript = #"""
    (() => {
      const fit = document.getElementById('wren-fit'), mail = document.getElementById('wren-message');
      if (!fit || !mail) return;
      // scrollWidth misses some overflow (a cell made display:block with width:100% plus padding), so the
      // right-most element edge counts too.
      const naturalWidth = () => {
        const left = mail.getBoundingClientRect().left;
        let right = mail.scrollWidth;
        const all = mail.getElementsByTagName('*');
        for (let i = 0; i < all.length && i < 4000; i++) {
          const r = all[i].getBoundingClientRect();
          if (r.width > 0 && r.height > 0) right = Math.max(right, r.right - left);
        }
        return Math.ceil(right);
      };
      let last = 0, step = 0, repeats = 0, seen = '', wide = false;
      const state = () => `${fit.clientWidth}:${mail.offsetHeight}:${mail.scrollHeight}:${mail.scrollWidth}`;
      const measure = () => {
        // Nothing moved since the last look: skip the (full relayout) measurement.
        if (state() === seen) return;
        mail.style.width = '';
        mail.style.transform = '';
        fit.style.height = '';
        fit.style.overflowX = '';
        const room = fit.clientWidth;
        const natural = naturalWidth();
        let scale = 1;
        if (room > 0 && natural > room + 1) {
          mail.style.width = `${natural}px`;
          if (naturalWidth() <= natural + 1) {
            scale = room / natural;
            mail.style.transformOrigin = '0 0';
            mail.style.transform = `scale(${scale})`;
          } else mail.style.width = '';
        }
        // Content can spill out of a box sized to the page (height:100vh): count it too.
        const content = Math.ceil(Math.max(mail.getBoundingClientRect().height, mail.scrollHeight * scale));
        if (scale < 1) {
          // Shrunk to fit: nothing is left to the side (the unshrunk box would still scroll).
          fit.style.overflowX = 'hidden';
          fit.style.height = `${content}px`;
        }
        seen = state();
        const box = fit.getBoundingClientRect().height;
        // The page's own padding around the message (on white paper).
        const around = Math.max(0, document.documentElement.getBoundingClientRect().height - box);
        const h = Math.ceil(Math.max(content, box) + around);
        // Shrunk, it fits; otherwise it scrolls sideways when it's still wider than the reader.
        const sideways = scale === 1 && fit.scrollWidth > fit.clientWidth + 1;
        if (h <= 0) {
          seen = '';
          return;
        }
        if (h === last && sideways === wide) return;
        // Content sized by the page itself (min-height:100vh) grows it by the same step every round, forever;
        // pictures and fonts loading grow it by varying amounts.
        const grew = h - last;
        repeats = last > 0 && grew > 0 && Math.abs(grew - step) <= 2 ? repeats + 1 : 0;
        step = grew;
        if (repeats >= 3) return;
        last = h;
        wide = sideways;
        webkit.messageHandlers.height.postMessage({ height: h, wide: sideways });
      };
      new ResizeObserver(measure).observe(mail);
      window.addEventListener('resize', measure);
      for (const img of mail.querySelectorAll('img')) {
        img.addEventListener('load', measure);
        img.addEventListener('error', measure);
      }
      if (document.fonts) document.fonts.ready.then(measure);
      measure();
    })();
    """#

    /// Find: marks every match of the words in the message's text (not its tags), the current one in orange, and
    /// returns how many there are and where the current one is.
    private static let findScript = """
    window.wrenFind = (q, current) => {
      const root = document.getElementById('wren-message');
      if (!root) return { count: 0, y: null };
      for (const m of root.querySelectorAll('mark.wren-find')) m.replaceWith(document.createTextNode(m.textContent));
      root.normalize();
      if (!q) return { count: 0, y: null };
      const lower = q.toLowerCase();
      const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
      const nodes = [];
      while (walker.nextNode()) nodes.push(walker.currentNode);
      const hits = [];
      for (let node of nodes) {
        let at = node.nodeValue.toLowerCase().indexOf(lower);
        while (at >= 0) {
          const match = node.splitText(at);
          node = match.splitText(q.length);
          const mark = document.createElement('mark');
          mark.className = 'wren-find';
          match.replaceWith(mark);
          mark.appendChild(match);
          hits.push(mark);
          at = node.nodeValue.toLowerCase().indexOf(lower);
        }
      }
      let y = null;
      if (current >= 0 && current < hits.length) {
        hits[current].classList.add('current');
        y = hits[current].getBoundingClientRect().top + window.scrollY;
      }
      return { count: hits.length, y };
    };
    """

    /// What's selected, told to the app a moment after it changes, so a reply can quote just that.
    private static let selectionScript = #"""
    (() => {
      let timer = null;
      document.addEventListener('selectionchange', () => {
        clearTimeout(timer);
        timer = setTimeout(() => webkit.messageHandlers.selection.postMessage(String(window.getSelection())), 150);
      });
    })();
    """#

    static func dismantleNSView(_ view: MessageWKWebView, coordinator: Coordinator) {
        if let id = coordinator.parent.emailId { ReaderSelection.shared.text[id] = nil }
    }

    /// Links: hovering one shows where it really goes (see `showWhereLinksGo`), and a click comes to Wren with the
    /// link's text, so one whose text names another site is checked before it opens.
    private static let linkScript = #"""
    (() => {
      const links = () => document.querySelectorAll('#wren-message a[href]');
      window.wrenLinks = () => [...new Set([...links()].map((a) => a.href))];
      window.wrenShowWhere = (real) => {
        for (const a of links()) {
          const to = real[a.href];
          if (!to) continue;
          a.title = to;
          if (to !== a.href) a.setAttribute('href', to);
        }
      };
      const click = (e) => {
        if (e.button > 1) return;
        const a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
        if (!a) return;
        e.preventDefault();
        webkit.messageHandlers.link.postMessage({ href: a.href, text: a.textContent || '' });
      };
      document.addEventListener('click', click, true);
      document.addEventListener('auxclick', click, true);
    })();
    """#

    /// The page around the message. The Content-Security-Policy is what keeps remote content out: email can add
    /// its own policies, but policies only ever add up, so it can't loosen this one. Wren's <html> always carries
    /// its class and look: a stray <html> tag in the mail only adds attributes that aren't there yet.
    static func document(_ html: String, allowRemote: Bool, look: Look = .paper, showQuotes: Bool = true, usesProxy: Bool = false, fontCSS: String = "", quoteCSS: String = "") -> String {
        let remotePolicy: String
        if usesProxy {
            // Through the proxy nothing else may be fetched from the sender: not pictures, style sheets, fonts or
            // media. The same as with remote content off, but pictures may come from Wren's proxy.
            remotePolicy = "default-src 'none'; img-src wren-image: cid: data:; style-src 'unsafe-inline'; font-src data:; form-action 'none'"
        } else {
            remotePolicy = "script-src 'none'; object-src 'none'; frame-src 'none'; form-action 'none'"
        }
        let policy = allowRemote
            ? remotePolicy
            : "default-src 'none'; img-src cid: data:; style-src 'unsafe-inline'; font-src data:; form-action 'none'"
        return """
        <!doctype html><html class="\(showQuotes ? "wren-show-quotes" : "")" data-wren-look="\(look.rawValue)"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        html, body { margin: 0; padding: 0; }
        html, body { height: auto !important; min-height: 0 !important; max-height: none !important; }
        html { overflow-x: hidden !important; }
        body { font: 14px/1.45 -apple-system, BlinkMacSystemFont, sans-serif; word-wrap: break-word; }
        #wren-fit { display: block; overflow-x: auto; overflow-y: hidden; }
        #wren-message { display: flow-root; }
        #wren-message > :first-child { margin-top: 0; }
        #wren-message > :last-child { margin-bottom: 0; }
        img { max-width: 100%; height: auto; }
        table { max-width: 100%; }
        pre { white-space: pre-wrap; }
        \(fontCSS)
        blockquote { margin: 0 0 0 4px; padding-left: 12px; border-left: 2px solid #c7c7cc; color: #555; }
        mark.wren-find { background: #ffe45c; color: #000; border-radius: 2px; }
        mark.wren-find.current { background: #ff9f0a; }
        html:not(.wren-show-quotes) [\(Quotes.marker)] { display: none !important; }
        \(colours(look))
        \(quoteCSS)
        </style></head><body><div id="wren-fit"><div id="wren-message">\(html)</div></div></body></html>
        """
    }

    /// Each look's colours: the white paper (and its margin), the system's own colours, or the web's dark ones
    /// on the reader's background.
    private static func colours(_ look: Look) -> String {
        switch look {
        case .paper:
            return """
            :root { color-scheme: light; }
            html, body { background: #fff; }
            body { color: #1d1d1f; padding: 14px 16px; }
            """
        case .light:
            return """
            :root { color-scheme: light dark; }
            html, body { background: -apple-system-text-background; }
            body { color: -apple-system-label; }
            blockquote { color: -apple-system-secondary-label; border-left-color: -apple-system-separator; }
            """
        case .dark:
            return """
            :root { color-scheme: dark; }
            html, body { background: -apple-system-text-background !important; }
            body { color: \(DarkMail.text) !important; }
            a { color: \(DarkMail.link); }
            blockquote { border-left-color: #444; color: \(DarkMail.muted); }
            """
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKURLSchemeHandler, WKScriptMessageHandler {
        var parent: MessageWebView
        private var loaded: (html: String, allowRemote: Bool, look: Look, proxy: RemotePictures.Proxy?, style: String)?
        private var stopped = Set<ObjectIdentifier>()
        /// The page has finished loading, what Find last marked in it, and whether its folded quotes show.
        private var ready = false
        private var found: (query: String, current: Int?)?
        private var pageShowsQuotes = false

        init(_ parent: MessageWebView) {
            self.parent = parent
        }

        /// Load the message, unless it's already showing as asked.
        func load(into view: WKWebView) {
            if let loaded, loaded.html == parent.html, loaded.allowRemote == parent.allowRemote, loaded.look == parent.look, loaded.proxy == parent.proxy, loaded.style == parent.fontCSS + parent.quoteCSS { return }
            loaded = (parent.html, parent.allowRemote, parent.look, parent.proxy, parent.fontCSS + parent.quoteCSS)
            ready = false
            found = nil
            pageShowsQuotes = parent.quotesShown
            (view as? MessageWKWebView)?.scrollsSideways = false
            view.loadHTMLString(MessageWebView.document(parent.html, allowRemote: parent.allowRemote, look: parent.look, showQuotes: pageShowsQuotes, usesProxy: parent.proxy != nil, fontCSS: parent.fontCSS, quoteCSS: parent.quoteCSS), baseURL: nil)
        }

        /// The page's height in its own (CSS) pixels; on screen it's that times the zoom.
        private var pageHeight: CGFloat = 0

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "selection" {
                if let id = parent.emailId {
                    let picked = (message.body as? String) ?? ""
                    ReaderSelection.shared.text[id] = picked.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : picked
                }
                return
            }
            if message.name == "link" {
                if let body = message.body as? [String: Any], let href = body["href"] as? String { clicked(href, text: body["text"] as? String ?? "") }
                return
            }
            // The height, and whether the message scrolls sideways (wider than the reader, and not shrunk to fit).
            let body = message.body as? [String: Any]
            if let wide = body?["wide"] as? Bool { (message.webView as? MessageWKWebView)?.scrollsSideways = wide }
            if let height = ((body?["height"] ?? message.body) as? NSNumber)?.doubleValue {
                pageHeight = CGFloat(height)
                resized()
            }
        }

        func resized() {
            if pageHeight > 0 { parent.height = (pageHeight * parent.zoom).rounded(.up) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            quotesIfChanged(in: webView)
            findIfChanged(in: webView)
            showWhereLinksGo(in: webView)
        }

        /// Show or hide the folded quotes, when that changed ("•••", or Find starting or stopping).
        func quotesIfChanged(in view: WKWebView) {
            let show = parent.quotesShown
            guard ready, show != pageShowsQuotes else { return }
            pageShowsQuotes = show
            Task { [weak view] in
                _ = try? await view?.callAsyncJavaScript("document.documentElement.classList.toggle('wren-show-quotes', show)", arguments: ["show": show], in: nil, contentWorld: .defaultClient)
            }
        }

        /// Mark what Find is looking for, when that changed (or the page just loaded).
        func findIfChanged(in view: WKWebView) {
            guard ready else { return }
            let query = parent.find, current = parent.findCurrent
            if let found, found.query == query, found.current == current { return }
            // Nothing marked and nothing asked: leave the page alone.
            if found == nil, query.isEmpty { return }
            found = (query, current)
            Task { [weak self, weak view] in
                guard let view, let value = try? await view.callAsyncJavaScript("return wrenFind(q, current)", arguments: ["q": query, "current": current ?? -1], in: nil, contentWorld: .defaultClient),
                      let r = value as? [String: Any], let self
                else { return }
                let count = (r["count"] as? NSNumber)?.intValue ?? 0
                let y = (r["y"] as? NSNumber).map { CGFloat($0.doubleValue) }
                parent.onFound?(count, y)
            }
        }

        /// Hovering a link shows where it really goes: its address without tracking, out of known redirect wrappers.
        private func showWhereLinksGo(in view: WKWebView) {
            Task { [weak view] in
                guard let view, let hrefs = (try? await view.callAsyncJavaScript("return wrenLinks()", in: nil, contentWorld: .defaultClient)) as? [String], !hrefs.isEmpty else { return }
                var real: [String: String] = [:]
                for href in hrefs {
                    guard let url = URL(string: href), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
                    real[href] = Trackers.clean(url).absoluteString
                }
                _ = try? await view.callAsyncJavaScript("wrenShowWhere(real)", arguments: ["real": real], in: nil, contentWorld: .defaultClient)
            }
        }

        /// A click on a link (the page script stopped its own handling): it opens, unless its text names another
        /// site, which is checked with you first.
        private func clicked(_ href: String, text: String) {
            guard let url = URL(string: href), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return }
            let real = Trackers.clean(url)
            if let shows = LinkCheck.mismatch(text: text, href: real.absoluteString) {
                parent.checkLink?(shows, real)
            } else {
                parent.openLink(url)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { parent.openLink(url) }
                return .cancel
            }
            // Only the message itself loads here: no redirects, refreshes or pages from the web.
            return navigationAction.request.url?.scheme == "about" ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            let id = ObjectIdentifier(task)
            Task { [parent] in
                defer { stopped.remove(id) }
                guard !stopped.contains(id) else { return }
                do {
                    guard let url = task.request.url else { throw URLError(.badURL) }
                    let data: Data, type: String
                    if url.scheme == "wren-image" {
                        guard parent.allowRemote, let proxy = parent.proxy else { throw URLError(.fileDoesNotExist) }
                        (data, type) = try await proxy.picture(url)
                    } else {
                        let cid = String(url.absoluteString.dropFirst("cid:".count))
                        guard let part = parent.inline.first(where: { $0.cid == (cid.removingPercentEncoding ?? cid) }) else {
                            throw URLError(.fileDoesNotExist)
                        }
                        data = try await parent.download(part)
                        type = part.type
                    }
                    guard !stopped.contains(id) else { return }
                    task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: nil))
                    task.didReceive(data)
                    task.didFinish()
                } catch {
                    if !stopped.contains(id) { task.didFailWithError(error) }
                }
            }
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
            stopped.insert(ObjectIdentifier(task))
        }
    }
}

/// Passes scrolling to the conversation around it, except sideways scrolling of a message wider than the reader,
/// which the message does itself.
final class MessageWKWebView: WKWebView {
    /// Whether the message scrolls sideways (the page says so as it lays out).
    var scrollsSideways = false
    /// Whether the scroll under way is a sideways one, for the message.
    private var sideways = false

    override func scrollWheel(with event: NSEvent) {
        // A trackpad gesture is settled as it begins and kept to its end, momentum and all; a mouse wheel, each turn.
        if event.phase == .mayBegin {
            sideways = false
        } else if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            sideways = scrollsSideways && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        }
        if sideways {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}


/// What's selected in each message the reader shows (by email id), for "Include selected text" when replying.
@MainActor
final class ReaderSelection {
    static let shared = ReaderSelection()
    var text: [String: String] = [:]
}
