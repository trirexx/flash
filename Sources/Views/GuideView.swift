import SwiftUI
import WebKit

/// The bundled "Realtime Voice Writing — Block 1 Study Guide", with find-in-page.
struct GuideView: View {
    @StateObject private var web = WebController()

    var body: some View {
        NavigationStack {
            GuideWebView(controller: web)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Study Guide")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button {
                            web.evaluate("window.scrollTo({top:0,behavior:'smooth'})")
                        } label: {
                            Image(systemName: "list.bullet")
                        }
                        .accessibilityLabel("Contents")
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            web.webView?.findInteraction?.presentFindNavigator(showingReplace: false)
                        } label: {
                            Image(systemName: "magnifyingglass")
                        }
                        .accessibilityLabel("Find in guide")
                    }
                }
        }
    }
}

private struct GuideWebView: UIViewRepresentable {
    let controller: WebController

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.isFindInteractionEnabled = true
        web.allowsBackForwardNavigationGestures = false
        controller.webView = web
        if let url = Bundle.main.url(forResource: "study_guide", withExtension: "html") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            web.loadHTMLString("<p style='font-family:-apple-system;padding:20px'>Study guide not found.</p>", baseURL: nil)
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
