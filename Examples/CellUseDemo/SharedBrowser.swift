#if os(iOS)
import AuthenticationServices
import UIKit

/// The registered redirect is HTTP loopback. Only BrowserLogin can deliver a
/// grant. Never consume an ASWebAuthenticationSession callback as a token.
@MainActor final class SharedBrowser: NSObject, LoginBrowser, ASWebAuthenticationPresentationContextProviding {
    private let anchor: UIWindow
    private var session: ASWebAuthenticationSession?
    private var generation: UUID?

    static func current() -> SharedBrowser? {
        let windows = UIApplication.shared.connectedScenes.compactMap { scene -> UIWindow? in
            guard scene.activationState == .foregroundActive else { return nil }
            return (scene as? UIWindowScene)?.keyWindow
        }
        guard windows.count == 1, let window = windows.first else { return nil }
        return SharedBrowser(window: window)
    }

    init(window: UIWindow) { anchor = window }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }

    func open(_ url: URL, onClose: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard session == nil, anchor.windowScene?.activationState == .foregroundActive else { return false }
        let id = UUID()
        // iOS doesn't expose HTTP loopback as a callback matcher. Use a
        // nonmatching private scheme so the browser can reach our listener.
        let scheme = "skyphone-unused-\(id.uuidString.lowercased())"
        let completed: ASWebAuthenticationSession.CompletionHandler = { [weak self] _, error in
            let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.generation = nil
                self.session = nil
                onClose(cancelled)
            }
        }
        let web: ASWebAuthenticationSession
        if #available(iOS 17.4, *) {
            web = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme), completionHandler: completed)
        } else {
            web = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme, completionHandler: completed)
        }
        web.presentationContextProvider = self
        web.prefersEphemeralWebBrowserSession = false
        generation = id
        session = web
        guard web.start() else {
            session = nil
            generation = nil
            return false
        }
        return true
    }

    func close() {
        generation = nil
        let web = session
        session = nil
        web?.cancel()
    }
}
#endif
