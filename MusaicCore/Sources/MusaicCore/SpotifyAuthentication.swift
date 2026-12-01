import CryptoKit
import Foundation
import Security

public struct SpotifyCallbackError: Error, LocalizedError, CustomNSError, Sendable, Equatable {
    private enum Kind: Int, Sendable {
        case unexpectedCallback = 3, duplicateParameter, stateMismatch
        case contradictoryResponse, accessDenied, providerError, missingCode
    }

    private let kind: Kind
    private let providerIdentifier: String?
    public var rawValue: Int { kind.rawValue }
    public static let errorDomain = "com.obrhoff.MusaicFM.Auth"
    public var errorCode: Int { rawValue }
    public var errorUserInfo: [String: Any] { [NSLocalizedDescriptionKey: errorDescription ?? ""] }

    private init(_ kind: Kind, providerIdentifier: String? = nil) {
        self.kind = kind
        self.providerIdentifier = providerIdentifier
    }

    public static let unexpectedCallback = Self(.unexpectedCallback)
    public static let duplicateParameter = Self(.duplicateParameter)
    public static let stateMismatch = Self(.stateMismatch)
    public static let contradictoryResponse = Self(.contradictoryResponse)
    public static let accessDenied = Self(.accessDenied)
    public static let providerError = Self(.providerError)
    public static let missingCode = Self(.missingCode)

    fileprivate static func providerFailure(identifier: String?) -> Self {
        let known = Set(["invalid_request", "invalid_client", "unauthorized_client", "unsupported_response_type",
                         "invalid_scope", "server_error", "temporarily_unavailable"])
        return Self(.providerError, providerIdentifier: identifier.flatMap { known.contains($0) ? $0 : nil })
    }

    public var errorDescription: String? {
        switch kind {
        case .unexpectedCallback: "Spotify returned an unexpected sign-in address (Auth 3). Please try again."
        case .duplicateParameter: "Spotify returned an ambiguous sign-in response (Auth 4). Please try again."
        case .stateMismatch: "Spotify’s response did not match this sign-in attempt (Auth 5). Please start sign-in again."
        case .contradictoryResponse: "Spotify returned conflicting sign-in results (Auth 6). Please try again."
        case .accessDenied: "Spotify sign-in was declined or cancelled (Auth 7). Try again and approve the requested access."
        case .providerError:
            if let providerIdentifier {
                "Spotify reported a sign-in error: \(providerIdentifier) (Auth 8). Please try again."
            } else {
                "Spotify reported a sign-in error (Auth 8). Please try again."
            }
        case .missingCode: "Spotify’s sign-in response was missing its authorization code (Auth 9). Please try again."
        }
    }
}

public enum SpotifyCallbackValidator {
    /// Returns the authorization code only after origin, ambiguity and state
    /// checks. Untrusted provider errors, descriptions and codes never enter an
    /// error's diagnostic text. Token exchange must use the original redirect.
    public static func validate(callbackURL: URL?, redirectURL: URL, expectedState: String) throws -> String {
        guard let callbackURL,
              let callback = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              let expected = URLComponents(url: redirectURL, resolvingAgainstBaseURL: false),
              let scheme = callback.scheme, !scheme.isEmpty,
              scheme.lowercased() == expected.scheme?.lowercased(),
              (callback.host ?? "") == (expected.host ?? ""),
              callback.path == expected.path || (expected.path.isEmpty && !(expected.host ?? "").isEmpty && callback.path == "/"),
              (callback.port ?? 0) == (expected.port ?? 0),
              callback.user == nil, callback.password == nil, callback.fragment == nil
        else { throw SpotifyCallbackError.unexpectedCallback }

        var query: [String: String] = [:]
        var seen: Set<String> = []
        for item in callback.queryItems ?? [] {
            guard seen.insert(item.name).inserted else { throw SpotifyCallbackError.duplicateParameter }
            if let value = item.value { query[item.name] = value }
        }
        guard !expectedState.isEmpty, query["state"] == expectedState else { throw SpotifyCallbackError.stateMismatch }
        let hasError = seen.contains("error"), hasCode = seen.contains("code")
        if hasError && hasCode { throw SpotifyCallbackError.contradictoryResponse }
        if hasError {
            throw query["error"] == "access_denied"
                ? SpotifyCallbackError.accessDenied
                : .providerFailure(identifier: query["error"])
        }
        guard let code = query["code"], !code.isEmpty else { throw SpotifyCallbackError.missingCode }
        return code
    }
}

public enum SpotifyPKCE {
    public enum RandomnessError: Error, Sendable { case unavailable }

    /// 256 bits of system randomness encoded as a 43-character RFC 7636 verifier.
    public static func randomVerifier() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw RandomnessError.unavailable
        }
        return base64URL(Data(bytes))
    }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
