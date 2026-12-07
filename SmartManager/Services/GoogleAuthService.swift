import GoogleSignIn
import Observation
import UIKit

enum GoogleAuthError: LocalizedError {
    case notSignedIn
    case noPresenter

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Увійдіть у Google-акаунт у налаштуваннях."
        case .noPresenter: return "Не вдалося показати вікно входу Google."
        }
    }
}

/// Вхід у Google і отримання токена з доступом до календаря.
@MainActor
@Observable
final class GoogleAuthService {
    static let calendarScope = "https://www.googleapis.com/auth/calendar.events"

    private(set) var user: GIDGoogleUser?
    var isSignedIn: Bool { user != nil }
    var email: String? { user?.profile?.email }
    var name: String? { user?.profile?.name }

    var isConfigured: Bool {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String else { return false }
        return !id.isEmpty && !id.hasPrefix("YOUR_")
    }

    func restore() async {
        guard isConfigured, GIDSignIn.sharedInstance.hasPreviousSignIn() else { return }
        user = try? await GIDSignIn.sharedInstance.restorePreviousSignIn()
    }

    func signIn() async throws {
        let presenter = try Self.topViewController()
        let result = try await GIDSignIn.sharedInstance.signIn(
            withPresenting: presenter,
            hint: nil,
            additionalScopes: [Self.calendarScope]
        )
        user = result.user
    }

    func signOut() {
        GIDSignIn.sharedInstance.signOut()
        user = nil
    }

    func handle(url: URL) -> Bool {
        GIDSignIn.sharedInstance.handle(url)
    }

    /// Актуальний access token (оновлюється автоматично; за потреби дозапитує доступ до календаря).
    func accessToken() async throws -> String {
        guard var current = user else { throw GoogleAuthError.notSignedIn }
        if !(current.grantedScopes ?? []).contains(Self.calendarScope) {
            let presenter = try Self.topViewController()
            current = try await current.addScopes([Self.calendarScope], presenting: presenter).user
            user = current
        }
        let refreshed = try await current.refreshTokensIfNeeded()
        user = refreshed
        return refreshed.accessToken.tokenString
    }

    private static func topViewController() throws -> UIViewController {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        guard var top = window?.rootViewController else { throw GoogleAuthError.noPresenter }
        while let presented = top.presentedViewController { top = presented }
        return top
    }
}
