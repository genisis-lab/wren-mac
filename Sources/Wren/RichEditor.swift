import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit
import WrenKit

/// Which formatting applies where the caret is, for the format bar.
struct FormatState: Equatable {
    var heading = false
    var bold = false
    var italic = false
    var underline = false
    var strikethrough = false
    var bullets = false
    var numbers = false
    var quote = false
    var code = false
}

/// The message editor: formatted text in a web view, as in Mail. The page's own scripts are off, so nothing in a
/// quoted message runs; the editor's script runs in the app's own script world. Nothing loads from the web: pictures
/// in the text (cid:) come from the app.
struct RichEditor: NSViewRepresentable {
    /// What to start with (read once; give the view a new id to start over).
    let html: String
    let startFocused: Bool
    let controller: EditorController
    @Binding var state: FormatState
    let onChange: (String) -> Void
    /// Files dropped or pasted on the editor: pictures to put in the text, other files to attach.
    let onFiles: ([URL]) -> Void
    /// A picture pasted from another app (a screenshot, say), with its MIME type.
    var onPicture: (Data, String) -> Void = { _, _ in }
    /// The draft's pictures (cid: in the text), and how to get one that wasn't put in here (a forward's, a saved draft's).
    var pictures: [Draft.File] = []
    var picture: @MainActor (Draft.File) async throws -> Data = { _ in throw URLError(.fileDoesNotExist) }

    /// Settings → Composing → Check spelling: "typing" marks misspellings as you write.
    @AppStorage("spellCheck") private var spellCheck = "typing"
    private var checksAsYouType: Bool { spellCheck == "typing" }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> EditorWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(context.coordinator, forURLScheme: "cid")
        let scripts = config.userContentController
        scripts.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: controller.world))
        scripts.add(context.coordinator, contentWorld: controller.world, name: "html")
        scripts.add(context.coordinator, contentWorld: controller.world, name: "state")
        scripts.add(context.coordinator, contentWorld: controller.world, name: "paste")
        let view = EditorWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.onFiles = onFiles
        view.controller = controller
        view.setAccessibilityLabel("Message")
        controller.view = view
        context.coordinator.spelling = checksAsYouType
        view.loadHTMLString(Self.document(html, spelling: checksAsYouType), baseURL: nil)
        return view
    }

    func updateNSView(_ view: EditorWebView, context: Context) {
        context.coordinator.parent = self
        view.onFiles = onFiles
        if context.coordinator.spelling != checksAsYouType {
            context.coordinator.spelling = checksAsYouType
            controller.call("document.getElementById('wren-editor').spellcheck = on", ["on": checksAsYouType])
        }
    }

    /// Whether a file is a picture, to go in the text rather than be attached.
    nonisolated static func isPicture(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    static func document(_ html: String, spelling: Bool = true) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src cid: data:; style-src 'unsafe-inline'; font-src data:; form-action 'none'">
        <style>
        :root { color-scheme: light dark; }
        html, body { margin: 0; padding: 0; height: 100%; background: -apple-system-text-background; }
        body { font: 14px/1.45 -apple-system, BlinkMacSystemFont, sans-serif; color: -apple-system-label; }
        #wren-editor { box-sizing: border-box; min-height: 100%; padding: 8px 16px 24px; outline: none; word-wrap: break-word; }
        blockquote { margin: 0 0 0 4px; padding-left: 12px; border-left: 2px solid -apple-system-separator; color: -apple-system-secondary-label; }
        img { max-width: 100%; height: auto; }
        h2 { font-size: 1.3em; margin: 0.5em 0 0.3em; }
        pre { margin: 0.3em 0; white-space: pre-wrap; font: 12px/1.45 ui-monospace, Menlo, monospace; }
        a { color: -apple-system-blue; }
        </style></head><body><div id="wren-editor" contenteditable="true" role="textbox" aria-multiline="true" aria-label="Message" spellcheck="\(spelling)">\(html)</div></body></html>
        """
    }

    /// The editor's side: reports the HTML as it changes and which formats apply, and runs the format bar's commands.
    private static let script = """
    (() => {
      const ed = document.getElementById('wren-editor');
      if (!ed) return;
      const send = () => webkit.messageHandlers.html.postMessage(ed.innerHTML);
      // The element around the caret with one of these names, if any.
      const around = (...names) => {
        for (let n = getSelection().anchorNode; n && n !== ed; n = n.parentNode) if (names.includes(n.nodeName)) return n;
        return null;
      };
      const quoteAround = () => around('BLOCKQUOTE');
      const headings = ['H1', 'H2', 'H3', 'H4', 'H5', 'H6'];
      const on = (c) => { try { return document.queryCommandState(c); } catch { return false; } };
      const report = () => webkit.messageHandlers.state.postMessage({
        heading: !!around(...headings), bold: on('bold'), italic: on('italic'), underline: on('underline'),
        strikethrough: on('strikeThrough'), bullets: on('insertUnorderedList'), numbers: on('insertOrderedList'),
        quote: !!quoteAround(), code: !!around('PRE'),
      });
      ed.addEventListener('input', send);
      // Files and pictures pasted are the app's to add, as on the web: pictures go in the text (shown from the app,
      // as they're sent), other files are attached.
      ed.addEventListener('paste', (e) => {
        const data = e.clipboardData;
        if (!data || !(data.files.length || [...data.types].includes('Files'))) return;
        e.preventDefault();
        webkit.messageHandlers.paste.postMessage(null);
      });
      document.addEventListener('selectionchange', report);
      let saved = null;
      // A selection kept while a dialog is up is stale once you type or click in the text again.
      for (const type of ['keydown', 'mousedown', 'input']) ed.addEventListener(type, () => { saved = null; });
      const restore = () => {
        ed.focus();
        if (!saved) return;
        const s = getSelection();
        s.removeAllRanges();
        s.addRange(saved);
        saved = null;
      };
      const esc = (t) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
      window.wrenEditor = {
        run(command) { restore(); document.execCommand(command, false, null); send(); report(); },
        // A colour or size (foreColor, fontSize) as inline CSS spans, which the sent HTML keeps as they are.
        style(command, value) {
          restore();
          document.execCommand('styleWithCSS', false, true);
          document.execCommand(command, false, value);
          document.execCommand('styleWithCSS', false, false);
          send(); report();
        },
        // Automatic text colour: takes any colour off the selected text, so it shows in the reader's own.
        clearColor() {
          restore();
          const s = getSelection();
          if (!s.rangeCount) return;
          const r = s.getRangeAt(0);
          for (const el of ed.querySelectorAll('span[style*="color"], font[color]')) {
            if (!r.intersectsNode(el)) continue;
            el.style.removeProperty('color');
            el.removeAttribute('color');
          }
          send(); report();
        },
        // Heading and Code make the paragraph an h2 or a pre, as on the web; again makes it a plain one.
        block(tag) {
          restore();
          const off = tag === 'h2' ? around(...headings) : around(tag.toUpperCase());
          document.execCommand('formatBlock', false, off ? 'div' : tag);
          send(); report();
        },
        quote() {
          restore();
          const q = quoteAround();
          // shortcut: taking a quote away isn't in the editor's undo; use execCommand if that's missed.
          if (q) { while (q.firstChild) q.parentNode.insertBefore(q.firstChild, q); q.remove(); }
          else document.execCommand('formatBlock', false, 'blockquote');
          send(); report();
        },
        save() {
          const s = getSelection();
          saved = s.rangeCount && ed.contains(s.anchorNode) ? s.getRangeAt(0).cloneRange() : null;
        },
        link(url) {
          restore();
          if (getSelection().isCollapsed) document.execCommand('insertHTML', false, '<a href="' + esc(url) + '">' + esc(url) + '</a>');
          else document.execCommand('createLink', false, url);
          send();
        },
        // A picture where you were typing, shown by its Content-ID (the app has it), as it's sent.
        picture(cid, name) {
          restore();
          document.execCommand('insertHTML', false, '<img src="cid:' + esc(cid) + '" alt="' + esc(name) + '" style="max-width:100%">');
          send();
        },
        // A saved reply's HTML where you were typing; the page runs no scripts, so it can't do anything but show.
        insert(html) {
          restore();
          document.execCommand('insertHTML', false, html);
          send();
        },
        unpicture(cid) {
          for (const img of ed.querySelectorAll('img')) if (img.getAttribute('src') === 'cid:' + cid) img.remove();
          send();
        },
        // Where pictures are dropped, for them to go in there.
        caretAt(x, y) {
          const r = document.caretRangeFromPoint(x, y);
          if (!r || !ed.contains(r.startContainer)) return;
          ed.focus();
          const s = getSelection();
          s.removeAllRanges();
          s.addRange(r);
        },
        // Another From address: its signature in place of the last one (or added above the quote, if there was none).
        signature(html) {
          let sig = ed.querySelector('.wren-signature');
          if (!html) { if (sig) sig.remove(); send(); return; }
          if (!sig) {
            sig = document.createElement('div');
            sig.className = 'wren-signature';
            const quote = ed.querySelector('.wren-quote, .wren-forward');
            for (const n of [document.createElement('br'), document.createElement('br'), sig]) ed.insertBefore(n, quote);
          }
          sig.innerHTML = html;
          send();
        },
        focusStart() {
          ed.focus();
          const r = document.createRange();
          r.setStart(ed, 0);
          r.collapse(true);
          const s = getSelection();
          s.removeAllRanges();
          s.addRange(r);
        },
      };
    })();
    """

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKURLSchemeHandler {
        var parent: RichEditor
        /// Whether the page marks misspellings now (see `RichEditor.spellCheck`).
        var spelling: Bool?
        private var stopped = Set<ObjectIdentifier>()

        init(_ parent: RichEditor) {
            self.parent = parent
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "html", let html = message.body as? String {
                parent.onChange(html)
            } else if message.name == "state", let s = message.body as? [String: Bool] {
                let state = FormatState(
                    heading: s["heading"] ?? false, bold: s["bold"] ?? false, italic: s["italic"] ?? false,
                    underline: s["underline"] ?? false, strikethrough: s["strikethrough"] ?? false,
                    bullets: s["bullets"] ?? false, numbers: s["numbers"] ?? false, quote: s["quote"] ?? false, code: s["code"] ?? false
                )
                if state != parent.state { parent.state = state }
            } else if message.name == "paste" {
                paste(NSPasteboard.general)
            }
        }

        /// A paste with files in it: the files, or else a picture copied from another app (a screenshot, say).
        private func paste(_ board: NSPasteboard) {
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            if !urls.isEmpty {
                parent.onFiles(urls)
            } else if let png = board.data(forType: .png) {
                parent.onPicture(png, "image/png")
            } else if let jpeg = board.data(forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier)) {
                parent.onPicture(jpeg, "image/jpeg")
            } else if let image = NSImage(pasteboard: board), let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                // TIFF, PDF and the like go as PNG, which every mail app shows.
                parent.onPicture(png, "image/png")
            }
        }

        /// The text's pictures (cid:): ones put in here come from this Mac, the rest (a forward's, a saved draft's) from
        /// the draft's account, as the reader gets them. Nothing else loads.
        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            let id = ObjectIdentifier(task)
            let cid = task.request.url.map { String($0.absoluteString.dropFirst("cid:".count)) }.map { $0.removingPercentEncoding ?? $0 }
            let controller = parent.controller
            guard let url = task.request.url, let cid else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            if let kept = controller.pictures[cid] {
                Self.respond(task, url: url, data: kept.data, type: kept.type)
                return
            }
            guard let file = parent.pictures.first(where: { $0.cid == cid }) else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let load = parent.picture
            Task {
                do {
                    let data = try await load(file)
                    controller.pictures[cid] = (data, file.type)
                    guard !stopped.contains(id) else { return }
                    Self.respond(task, url: url, data: data, type: file.type)
                } catch {
                    if !stopped.contains(id) { task.didFailWithError(error) }
                }
            }
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
            stopped.insert(ObjectIdentifier(task))
        }

        private static func respond(_ task: any WKURLSchemeTask, url: URL, data: Data, type: String) {
            task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: nil))
            task.didReceive(data)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard parent.startFocused else { return }
            webView.window?.makeFirstResponder(webView)
            parent.controller.call("wrenEditor.focusStart()")
        }

        /// Only the editor's own page: links in the text don't go anywhere while you write.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            navigationAction.request.url?.scheme == "about" && navigationAction.navigationType == .other ? .allow : .cancel
        }
    }
}

/// Sends the format bar's commands to the editor.
@MainActor
final class EditorController {
    weak var view: WKWebView?
    let world = WKContentWorld.world(name: "editor")

    func call(_ code: String, _ arguments: [String: Any] = [:]) {
        view?.callAsyncJavaScript(code, arguments: arguments, in: nil, in: world, completionHandler: nil)
    }

    /// Formatting applies where you're typing: not when a shortcut is pressed in the To or Subject field.
    private var isTyping: Bool {
        guard let view, let responder = view.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: view)
    }

    func run(_ command: String) { if isTyping { call("wrenEditor.run(command)", ["command": command]) } }
    /// Text colour (a CSS colour; empty for Automatic) or size (1 to 7) for the selected text, from the format bar.
    func color(_ value: String) {
        if value.isEmpty { call("wrenEditor.clearColor()") } else { call("wrenEditor.style('foreColor', value)", ["value": value]) }
    }
    func size(_ value: Int) { call("wrenEditor.style('fontSize', value)", ["value": value]) }
    /// Heading (h2) or Code (pre) for the paragraph, or back to a plain one.
    func block(_ tag: String) { if isTyping { call("wrenEditor.block(tag)", ["tag": tag]) } }
    func toggleQuote() { if isTyping { call("wrenEditor.quote()") } }
    /// Swap the signature (HTML from `Draft.signatureInner`; empty takes it away).
    func setSignature(_ html: String) { call("wrenEditor.signature(html)", ["html": html]) }
    func saveSelection() { call("wrenEditor.save()") }

    /// Pictures put in while writing, and ones already shown, by Content-ID: the editor shows them from here.
    var pictures: [String: (data: Data, type: String)] = [:]

    /// A picture into the text where you were typing (or at the top), shown from here straight away.
    func insertPicture(_ data: Data, type: String, cid: String, name: String) {
        pictures[cid] = (data, type)
        if let view { view.window?.makeFirstResponder(view) }
        call("wrenEditor.picture(cid, name)", ["cid": cid, "name": name])
    }

    /// A saved reply's HTML where you were typing (at the caret, or replacing the selection).
    func insertHTML(_ html: String) {
        if let view { view.window?.makeFirstResponder(view) }
        call("wrenEditor.insert(html)", ["html": html])
    }

    /// Takes a picture out of the text again (when it couldn't be uploaded).
    func removePicture(_ cid: String) {
        pictures[cid] = nil
        call("wrenEditor.unpicture(cid)", ["cid": cid])
    }

    /// Puts the caret at a point in the editor (from its top left), where something was dropped.
    func caret(at point: CGPoint) { call("wrenEditor.caretAt(x, y)", ["x": Double(point.x), "y": Double(point.y)]) }

    func link(_ text: String) {
        guard let url = Self.linkURL(text) else { return }
        call("wrenEditor.link(url)", ["url": url.absoluteString])
    }

    /// What's typed as a link: web and mail addresses only (never javascript: and the like).
    static func linkURL(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.contains(":") { text = (text.contains("@") && !text.contains("/") ? "mailto:" : "https://") + text }
        guard let url = URL(string: text), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
}

/// Files dropped on the editor: pictures go in the text where they're dropped, and other files are attached, as
/// anywhere else on the window.
final class EditorWebView: WKWebView {
    var onFiles: ([URL]) -> Void = { _ in }
    weak var controller: EditorController?

    private func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = files(sender)
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        if urls.contains(where: RichEditor.isPicture) {
            window?.makeFirstResponder(self)
            let point = convert(sender.draggingLocation, from: nil)
            controller?.caret(at: CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y))
        }
        onFiles(urls)
        return true
    }
}

/// The web app's formatting for the editor: headings, bold, italic, underline, strikethrough, links, lists, quotes and
/// code, colour and size, and Remove Formatting. (Bold, Italic, Underline, lists and Quote have their shortcuts in the Format menu.)
struct FormatBar: View {
    let state: FormatState
    let editor: EditorController
    @State private var linking = false
    @State private var link = ""

    var body: some View {
        HStack(spacing: 2) {
            styles
            Divider().frame(height: 16).padding(.horizontal, 4)
            blocks
            Divider().frame(height: 16).padding(.horizontal, 4)
            textStyle
            Divider().frame(height: 16).padding(.horizontal, 4)
            button("Remove Formatting", "eraser", on: false) { editor.run("removeFormat") }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .alert("Add Link", isPresented: $linking) {
            TextField("Web or email address", text: $link)
            Button("Add") { editor.link(link) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Selected text becomes the link; otherwise the address is added.")
        }
    }

    /// How the words look.
    @ViewBuilder private var styles: some View {
        button("Heading", "textformat.size", on: state.heading) { editor.block("h2") }
        button("Bold", "bold", on: state.bold) { editor.run("bold") }
        button("Italic", "italic", on: state.italic) { editor.run("italic") }
        button("Underline", "underline", on: state.underline) { editor.run("underline") }
        button("Strikethrough", "strikethrough", on: state.strikethrough) { editor.run("strikeThrough") }
    }

    private static let colors: [(name: String, css: String)] = [
        ("Red", "#FF3B30"), ("Orange", "#FF9500"), ("Green", "#34C759"), ("Blue", "#007AFF"),
        ("Purple", "#AF52DE"), ("Pink", "#FF2D55"), ("Brown", "#A2845E"), ("Gray", "#8E8E93"),
    ]
    private static let sizes: [(name: String, value: Int)] = [("Small", 2), ("Normal", 3), ("Large", 5), ("Huge", 6)]

    /// Text colour and size.
    @ViewBuilder private var textStyle: some View {
        Menu {
            Button("Automatic") { editor.color("") }
            Divider()
            ForEach(Self.colors, id: \.name) { item in
                Button(item.name) { editor.color(item.css) }
            }
        } label: {
            Image(systemName: "paintpalette").frame(width: 24, height: 20)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Text Color")
        .accessibilityLabel("Text Color")
        Menu {
            ForEach(Self.sizes, id: \.name) { item in
                Button(item.name) { editor.size(item.value) }
            }
        } label: {
            Image(systemName: "textformat.size.larger").frame(width: 24, height: 20)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Text Size")
        .accessibilityLabel("Text Size")
    }

    /// Links, lists, quotes and code.
    @ViewBuilder private var blocks: some View {
        button("Add Link", "link", on: false, key: "k") {
            editor.saveSelection()
            link = ""
            linking = true
        }
        button("Bulleted List", "list.bullet", on: state.bullets) { editor.run("insertUnorderedList") }
        button("Numbered List", "list.number", on: state.numbers) { editor.run("insertOrderedList") }
        button("Quote", "text.quote", on: state.quote) { editor.toggleQuote() }
        button("Code", "chevron.left.forwardslash.chevron.right", on: state.code) { editor.block("pre") }
    }

    private func button(_ title: String, _ symbol: String, on: Bool, key: Character? = nil, shift: Bool = false, action: @escaping () -> Void) -> some View {
        let shortcut: KeyboardShortcut? = key.map { KeyboardShortcut(KeyEquivalent($0), modifiers: shift ? [.command, .shift] : .command) }
        return Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 24, height: 20)
                .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .background(on ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.borderless)
        .keyboardShortcut(shortcut)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
