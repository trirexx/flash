import SwiftUI
import WebKit

/// Lets the study screen talk to the web view (read typed answers, replay audio).
final class WebController: ObservableObject {
    weak var webView: WKWebView?

    func evaluate(_ js: String, completion: ((Any?) -> Void)? = nil) {
        webView?.evaluateJavaScript(js) { result, _ in completion?(result) }
    }

    func typedAnswer(_ completion: @escaping (String?) -> Void) {
        evaluate("(function(){var e=document.getElementById('typeans');return e?e.value:null;})()") {
            completion($0 as? String)
        }
    }

    func replayAudio() { evaluate("playAll()") }
}

/// Renders a card's HTML with its note type CSS, media and Anki-style classes.
struct CardWebView: UIViewRepresentable {
    let html: String
    let css: String
    let cardOrd: Int
    let mediaFolder: URL
    var autoplay: [String] = []
    var typedAnswer: String? = nil
    var controller: WebController
    var onTap: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(context.coordinator, name: "tap")
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.navigationDelegate = context.coordinator
        controller.webView = web
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.onTap = onTap
        controller.webView = web
        let page = fullPage()
        guard page != context.coordinator.lastPage else { return }
        context.coordinator.lastPage = page
        let file = mediaFolder.appendingPathComponent(".card-render-\(UUID().uuidString.prefix(8)).html")
        do {
            if let old = context.coordinator.lastFile { try? FileManager.default.removeItem(at: old) }
            try page.write(to: file, atomically: true, encoding: .utf8)
            context.coordinator.lastFile = file
            web.loadFileURL(file, allowingReadAccessTo: mediaFolder)
        } catch {
            web.loadHTMLString(page, baseURL: mediaFolder)
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "tap")
        if let f = coordinator.lastFile { try? FileManager.default.removeItem(at: f) }
    }

    private func jsString(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        let arr = String(data: data, encoding: .utf8) ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }

    private func fullPage() -> String {
        let dark = colorScheme == .dark
        let bodyClass = dark ? "card nightMode night_mode" : "card"
        let sounds = "[" + autoplay.map(jsString).joined(separator: ",") + "]"
        let typed = typedAnswer.map(jsString) ?? "null"
        return """
        <!DOCTYPE html>
        <html><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=4">
        <style>
        html, body { margin: 0; padding: 0; }
        body { padding: 16px; -webkit-text-size-adjust: 100%; word-wrap: break-word; }
        img { max-width: 100%; height: auto; }
        hr#answer { margin: 16px 0; }
        .replay-button { display: inline-block; vertical-align: middle; margin: 4px; }
        .typed-answer code { font-size: 1.1em; }
        .typed-good { background: #b8f5b8; color: black; }
        .typed-bad { background: #f5b8b8; color: black; }
        \(css)
        \(dark ? ".card { background-color: transparent !important; color: #e8e8e8 !important; } a { color: #8ab4f8; } .replay-button circle { fill: #555; } .replay-button path { fill: #eee; }" : ".card { background-color: transparent !important; }")
        </style>
        </head>
        <body class="\(bodyClass) card\(cardOrd + 1)">
        <div id="qa">\(html)</div>
        <script>
        var currentAudio = null;
        function playSound(f) {
            try {
                if (currentAudio) { currentAudio.pause(); }
                currentAudio = new Audio(encodeURI(f));
                currentAudio.play();
            } catch (e) {}
        }
        var autoplayQueue = \(sounds);
        function playQueue(list) {
            if (!list.length) return;
            var a = new Audio(encodeURI(list[0]));
            currentAudio = a;
            a.onended = function() { playQueue(list.slice(1)); };
            a.play().catch(function(){});
        }
        function playAll() {
            var links = document.querySelectorAll('[data-sound]');
            var files = []; links.forEach(function(l){ files.push(l.getAttribute('data-sound')); });
            playQueue(files);
        }
        document.addEventListener('click', function(e) {
            var t = e.target;
            while (t) {
                if (t.tagName === 'A' || t.tagName === 'INPUT' || t.tagName === 'BUTTON' || t.tagName === 'TEXTAREA' || t.tagName === 'SELECT' || t.tagName === 'VIDEO' || t.tagName === 'AUDIO') return;
                t = t.parentElement;
            }
            window.webkit.messageHandlers.tap.postMessage('tap');
        });
        (function() {
            var typed = \(typed);
            var target = document.getElementById('typedans');
            if (typed !== null && target) {
                var code = target.parentElement.querySelector('code');
                var correct = code ? code.textContent.trim() : '';
                target.textContent = typed;
                target.className = (typed.trim().toLowerCase() === correct.toLowerCase()) ? 'typed-good' : 'typed-bad';
            }
            var input = document.getElementById('typeans');
            if (input) {
                input.addEventListener('keydown', function(e) {
                    if (e.key === 'Enter') { e.preventDefault(); window.webkit.messageHandlers.tap.postMessage('tap'); }
                });
            }
            setTimeout(function(){ playQueue(autoplayQueue); }, 150);
        })();
        </script>
        </body></html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onTap: () -> Void
        var lastPage: String?
        var lastFile: URL?

        init(onTap: @escaping () -> Void) { self.onTap = onTap }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "tap" { onTap() }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // open web links in Safari, keep local navigation inside
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url,
               let scheme = url.scheme, ["http", "https", "mailto"].contains(scheme) {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
