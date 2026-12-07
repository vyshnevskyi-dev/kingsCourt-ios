import SwiftUI

struct ConcreteLeagueRootView<Content: View>: View {

    @ObservedObject private var router = ConcreteLeagueAppRouter.shared
    let nativeContent: () -> Content

    init(@ViewBuilder nativeContent: @escaping () -> Content) {
        self.nativeContent = nativeContent
    }

    var body: some View {
        let r = router
        return ZStack {
            // Adaptive safe-area fill: matches the WebView page colour
            // so notch / Dynamic Island area blends seamlessly.
            r.webViewBackgroundColor.ignoresSafeArea()

            if !r.isReady {
                ConcreteLeagueLoadingView()
                    .transition(.opacity)
            }
            if r.isReady, (r.state as ConcreteLeagueAppState) != .loading {
                switch r.state as ConcreteLeagueAppState {
                case .blocked(let payload):
                    ConcreteLeagueSecurityUpdateNoticeView(payload: payload)
                        .ignoresSafeArea()
                        .transition(.opacity)
                case .webContent(let url):
                    ConcreteLeagueWebContentView(url: url, allowClose: false, redirectPolicy: r.redirectPolicy,
                                   reportFinalURL: r.currentConfig?.contentRole == "offer") {
                        r.closeWebContent()
                    }
                    .transition(.opacity)
                case .unavailable(let reason, let retryAllowed, let closeAllowed):
                    ConcreteLeagueRuntimeUnavailableView(
                        reason: reason,
                        retryAllowed: retryAllowed,
                        closeAllowed: closeAllowed,
                        onRetry: { Task { await r.retry() } },
                        onClose: { r.closeUnavailable() }
                    )
                    .transition(.opacity)
                default:
                    nativeContent()
                        .withConcreteLeagueFlow()
                        .transition(.opacity)
                }
            }
            // Overlay layer — renders on top of any state (webContent, native, loading).
            // Fortune wheel, rate us, push, privacy, update prompts appear here.
            ConcreteLeagueOverlayHub(router: r)
        }
        .animation(.easeInOut(duration: 0.3), value: r.isReady)
        .animation(.easeInOut(duration: 0.3), value: r.state)
        .onOpenURL { url in
            ConcreteLeagueDeepLinkRouter.shared.handle(url: url)
        }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            ConcreteLeagueDeepLinkRouter.shared.handle(userActivity: activity)
        }
    }
}

private struct ConcreteLeagueLoadingView: View {
    @State private var isAnimating = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 20) {
                Circle()
                    .trim(from: 0, to: 0.7)
                    .stroke(
                        LinearGradient(
                            colors: [ConcreteLeagueAppTheme.Colors.accent, ConcreteLeagueAppTheme.Colors.gradientStart],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        style: StrokeStyle(lineWidth: 4, lineCap: .round)
                    )
                    .frame(width: 50, height: 50)
                    .rotationEffect(.degrees(isAnimating ? 360 : 0))
                    .onAppear {
                        withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) {
                            isAnimating = true
                        }
                    }
            }
        }
    }
}
